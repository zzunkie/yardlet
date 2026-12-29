import Foundation
import Observation

enum PersonalAgentNotificationPreference {
    static let key = "YardletPersonalAgentNotifications"
    static let accountKey = "Yardlet.personalAgentsAccount"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

enum PersonalAgentUnread: Int, Comparable, Sendable {
    case message, request
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct PersonalAgentAnnouncement: Equatable, Sendable {
    let agent: PersonalAgent
    let accountChoiceID: String
    let preview: String
    let isRequest: Bool

    var identifier: String { Self.identifier(room: agent.id, isRequest: isRequest) }

    static func identifier(room identity: PersonalAgentIdentity, isRequest: Bool) -> String {
        let room = identity.provider == .dots ? identity.roomID : identity.provider.rawValue + "-" + identity.roomID
        return "yardlet-dot-\(room)" + (isRequest ? "-request" : "")
    }
}

@MainActor @Observable
final class PersonalAgentWatch {
    struct Source: Equatable {
        let key: String
        let accountChoiceID: String
    }

    private(set) var unread: [PersonalAgentIdentity: PersonalAgentUnread] = [:]
    private(set) var hasUnread = false

    @ObservationIgnored private(set) var source: Source?
    @ObservationIgnored private var makeClient: (() -> any PersonalAgentClient)?
    @ObservationIgnored private var client: (any PersonalAgentClient)?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored var preparing: Task<Void, Never>?
    @ObservationIgnored var uploads: (any ConnectorHTTPTransport)?
    @ObservationIgnored private var agents: [String: PersonalAgent] = [:]
    @ObservationIgnored private var rooms: [String: Room] = [:]
    @ObservationIgnored private var shown: [ObjectIdentifier: PersonalAgentIdentity] = [:]
    @ObservationIgnored private var pending: [String: Pending] = [:]
    @ObservationIgnored var coalescing: Duration = .seconds(2)
    @ObservationIgnored var isActive: @MainActor () -> Bool = { false }
    @ObservationIgnored var canSee: @MainActor (_ reporter: ObjectIdentifier) -> Bool = { _ in true }
    @ObservationIgnored var onUnseen: @MainActor (_ reporter: ObjectIdentifier) -> Void = { _ in }
    @ObservationIgnored var announce: @MainActor (PersonalAgentAnnouncement) async -> Void = { _ in }
    @ObservationIgnored var withdraw: @MainActor (PersonalAgentIdentity) -> Void = { _ in }
#if DEBUG
    @ObservationIgnored private(set) var roomReads = 0
#endif

    private struct Room {
        var seen: Set<String> = []
        var newest: Date?
        var isBaselined = false
        var isReading = false
        var readsAgain = false
    }

    private struct Pending {
        var announcement: PersonalAgentAnnouncement
        let task: Task<Void, Never>
    }

    var isRunning: Bool { task != nil }

    var reading: (reader: any PersonalAgentClient, accountChoiceID: String)? {
        guard task != nil, let client, let source else { return nil }
        return (client, source.accountChoiceID)
    }

    func follow(_ source: Source, makeClient: @escaping () -> any PersonalAgentClient) {
        guard source != self.source else { return }
        stop()
        self.source = source
        self.makeClient = makeClient
        start()
    }

    func restart() {
        guard source != nil, task == nil else { return }
        start()
    }

    func stop() {
        preparing?.cancel()
        preparing = nil
        end()
        source = nil
        makeClient = nil
        if !unread.isEmpty { unread = [:] }
        if hasUnread { hasUnread = false }
    }

    func setShown(_ identity: PersonalAgentIdentity?, by reporter: ObjectIdentifier) {
        guard shown[reporter] != identity else { return }
        shown[reporter] = identity
        guard let identity else { return }
        if canSee(reporter) { markSeen(identity) } else { onUnseen(reporter) }
    }

    func windowCameForward(of reporter: ObjectIdentifier) {
        if let identity = shown[reporter] { markSeen(identity) }
    }

    private func markSeen(_ identity: PersonalAgentIdentity) {
        for isRequest in [false, true] {
            pending.removeValue(forKey: PersonalAgentAnnouncement.identifier(room: identity, isRequest: isRequest))?
                .task.cancel()
        }
        if unread.removeValue(forKey: identity) != nil { updateHasUnread() }
        withdraw(identity)
    }

    private func reporters(of identity: PersonalAgentIdentity) -> [ObjectIdentifier] {
        shown.filter { $0.value == identity }.map(\.key)
    }

    private func start() {
        guard let makeClient else { return }
        generation += 1
        let current = generation
        let reader = makeClient()
        client = reader
        task = Task { [weak self] in await self?.run(reader, generation: current) }
    }

    private func end(clearing: Bool = false) {
        generation += 1
        task?.cancel()
        task = nil
        pending.values.forEach { $0.task.cancel() }
        pending = [:]
        agents = [:]
        rooms = [:]
        if let old = client { Task { await old.stop() } }
        client = nil
        if clearing, !unread.isEmpty { unread = [:]; updateHasUnread() }
    }

    private static func endsTheWatch(_ error: Error) -> Bool {
        switch error as? PersonalAgentFailure {
        case .network?, .unavailable?, .gatewayUnavailable?: false
        default: true
        }
    }

    private func run(_ reader: any PersonalAgentClient, generation current: Int) async {
        var values: [PersonalAgent] = []
        var delay = 2
        while true {
            do { values = try await reader.agents(); break } catch {
                guard current == generation, !Task.isCancelled else { return }
                guard !Self.endsTheWatch(error) else { return end(clearing: true) }
                try? await Task.sleep(for: .seconds(delay))
                guard current == generation, !Task.isCancelled else { return }
                delay = min(60, delay * 2)
            }
        }
        guard current == generation, !values.isEmpty else { return current == generation ? end() : () }
        agents = Dictionary(values.map { ($0.id.roomKey, $0) }, uniquingKeysWith: { first, _ in first })
        let stream = await reader.roomUpdates(for: values)
        for room in agents.keys.sorted() {
            await read(room, from: reader, generation: current)
            guard current == generation else { return }
        }
        var connections = 0
        for await update in stream {
            guard current == generation, !Task.isCancelled else { return }
            switch update {
            case .connected:
                connections += 1
                if connections > 1 { for room in agents.keys.sorted() { schedule(room, from: reader, generation: current) } }
            case let .changed(room):
                schedule(room, from: reader, generation: current)
            case .reconnecting:
                break
            case .failed:
                return end(clearing: true)
            }
        }
        if current == generation { end() }
    }

    private func schedule(_ room: String, from reader: any PersonalAgentClient, generation current: Int) {
        guard agents[room] != nil, var state = rooms[room] else { return }
        if state.isReading {
            if !state.readsAgain { state.readsAgain = true; rooms[room] = state }
            return
        }
        Task { [weak self] in await self?.read(room, from: reader, generation: current) }
    }

    private func read(_ room: String, from reader: any PersonalAgentClient, generation current: Int) async {
        guard let agent = agents[room] else { return }
        rooms[room, default: Room()].isReading = true
#if DEBUG
        roomReads += 1
#endif
        do {
            let page = try await reader.messages(for: agent, before: nil)
            guard current == generation else { return }
            note(page.messages, of: agent)
        } catch {
            guard current == generation else { return }
            let failure = error as? PersonalAgentFailure
            if failure == .accountChanged || failure == .signInRequired { return drop(agent.provider) }
        }
        guard current == generation, var state = rooms[room] else { return }
        state.isReading = false
        let again = state.readsAgain
        state.readsAgain = false
        rooms[room] = state
        if again { await read(room, from: reader, generation: current) }
    }

    private func note(_ messages: [PersonalAgentMessage], of agent: PersonalAgent) {
        let room = agent.id.roomKey
        var state = rooms[room] ?? Room()
        let fresh = state.isBaselined ? messages.filter { message in
            guard message.author == .agent, !message.isDeleted, !message.isUnfinished,
                  !state.seen.contains(message.id) else { return false }
            guard let newest = state.newest, let created = message.createdAt else { return true }
            return created > newest
        } : []
        state.seen = Set(messages.map(\.id))
        if let latest = messages.compactMap(\.createdAt).max(), state.newest.map({ latest > $0 }) ?? true {
            state.newest = latest
        }
        state.isBaselined = true
        rooms[room] = state
        guard !fresh.isEmpty, let source else { return }
        let requests = fresh.filter(Self.asks)
        let reporters = reporters(of: agent.id)
        if reporters.contains(where: canSee) {
            if isActive() { return }
        } else {
            let mark: PersonalAgentUnread = requests.isEmpty ? .message : .request
            if unread[agent.id].map({ $0 < mark }) ?? true {
                unread[agent.id] = mark
                updateHasUnread()
            }
            reporters.forEach(onUnseen)
        }
        if let latest = fresh.last, requests.last?.id != latest.id {
            enqueue(.init(agent: agent, accountChoiceID: source.accountChoiceID, preview: Self.preview(latest), isRequest: false))
        }
        if let request = requests.last {
            enqueue(.init(agent: agent, accountChoiceID: source.accountChoiceID, preview: Self.preview(request), isRequest: true))
        }
    }

    private func drop(_ provider: PersonalAgentProviderID) {
        let gone = agents.filter { $0.value.provider == provider }
        for (room, agent) in gone {
            agents[room] = nil
            rooms[room] = nil
            for isRequest in [false, true] {
                pending.removeValue(forKey: PersonalAgentAnnouncement.identifier(room: agent.id, isRequest: isRequest))?.task.cancel()
            }
        }
        let before = unread.count
        unread = unread.filter { $0.key.provider != provider }
        if unread.count != before { updateHasUnread() }
        if agents.isEmpty { end(clearing: true) }
    }

    private func enqueue(_ announcement: PersonalAgentAnnouncement) {
        let key = announcement.identifier
        if pending[key] != nil {
            pending[key]?.announcement = announcement
            return
        }
        let current = generation
        let delay = coalescing
        let task = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, current == self.generation,
                  let latest = self.pending.removeValue(forKey: key)?.announcement else { return }
            await self.announce(latest)
        }
        pending[key] = Pending(announcement: announcement, task: task)
    }

    private func updateHasUnread() {
        if hasUnread != !unread.isEmpty { hasUnread = !unread.isEmpty }
    }

    static func asks(_ message: PersonalAgentMessage) -> Bool {
        if let request = message.inputRequest.flatMap(DotsInputRequest.init), !request.isClosedByMessage { return true }
        if let picker = DotsOptionPicker(metadata: message.metadata), picker.selected == nil { return true }
        return false
    }

    static let previewLimit = 160

    static func preview(_ message: PersonalAgentMessage) -> String {
        let words = message.text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if words.isEmpty {
            return message.attachments.isEmpty ? "" : L10n.string("Sent an attachment.")
        }
        guard words.count > previewLimit else { return words }
        return String(words.prefix(previewLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

#if DEBUG
    func useFixture(unread values: [PersonalAgentIdentity: PersonalAgentUnread]) {
        unread = values
        updateHasUnread()
    }
#endif
}
