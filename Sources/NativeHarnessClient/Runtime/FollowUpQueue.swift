import Foundation
import Observation

enum FollowUpMode: String, CaseIterable, Identifiable, Sendable {
    case queue
    case steer

    static let preferenceKey = "YardletFollowUpMode"

    static func current(in defaults: UserDefaults = .yardlet) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .steer
    }

    var id: Self { self }

    var title: String {
        switch self {
        case .queue: L10n.string("After the turn")
        case .steer: L10n.string("Send now")
        }
    }

    var other: Self {
        switch self {
        case .queue: .steer
        case .steer: .queue
        }
    }

    var action: CodexComposerAction {
        switch self {
        case .queue: .queue
        case .steer: .steer
        }
    }
}

typealias CodexFollowUpMode = FollowUpMode

enum QueuedFollowUpState: String, Codable, Equatable, Sendable {
    case pending
    case failed
    case sent
}

struct QueuedFollowUp: Identifiable, Sendable {
    let id: UUID
    var draft: CodexComposerDraft { didSet { _isNotFromPerson = Self.isNotFromPerson(draft.text) } }
    let enqueuedAt: Date
    var state: QueuedFollowUpState
    var failureMessage: String?
    let unstartedEntryID: UUID?
    var providerMessageID: String?
    var steered: Bool?

    private var _isNotFromPerson: Bool

    private enum CodingKeys: String, CodingKey {
        case id, draft, enqueuedAt, state, failureMessage, unstartedEntryID, providerMessageID, steered
    }

    init(
        id: UUID = UUID(),
        draft: CodexComposerDraft,
        enqueuedAt: Date = Date(),
        state: QueuedFollowUpState = .pending,
        failureMessage: String? = nil,
        unstartedEntryID: UUID? = nil,
        providerMessageID: String? = nil,
        steered: Bool? = nil
    ) {
        self.id = id
        self.draft = draft
        self.enqueuedAt = enqueuedAt
        self.state = state
        self.failureMessage = failureMessage
        self.unstartedEntryID = unstartedEntryID
        self.providerMessageID = providerMessageID
        self.steered = steered
        self._isNotFromPerson = Self.isNotFromPerson(draft.text)
    }

    var waitsToBeSteered: Bool { state == .pending && steered == true }

    var isNotFromPerson: Bool { _isNotFromPerson }

    static func isNotFromPerson(_ text: String) -> Bool {
        TaskMessage.parse(text) != nil || YardletSystemNotice.parse(text) != nil
    }

    var isListedInComposer: Bool { !isNotFromPerson || state == .failed }

    var heldAgain: QueuedFollowUp {
        guard state == .sent else { return self }
        var held = self
        held.state = .pending
        held.providerMessageID = nil
        held.steered = true
        return held
    }
}

extension QueuedFollowUp: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        draft = try container.decode(CodexComposerDraft.self, forKey: .draft)
        enqueuedAt = try container.decode(Date.self, forKey: .enqueuedAt)
        state = try container.decode(QueuedFollowUpState.self, forKey: .state)
        failureMessage = try container.decodeIfPresent(String.self, forKey: .failureMessage)
        unstartedEntryID = try container.decodeIfPresent(UUID.self, forKey: .unstartedEntryID)
        providerMessageID = try container.decodeIfPresent(String.self, forKey: .providerMessageID)
        steered = try container.decodeIfPresent(Bool.self, forKey: .steered)
        _isNotFromPerson = Self.isNotFromPerson(draft.text)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(draft, forKey: .draft)
        try container.encode(enqueuedAt, forKey: .enqueuedAt)
        try container.encode(state, forKey: .state)
        try container.encodeIfPresent(failureMessage, forKey: .failureMessage)
        try container.encodeIfPresent(unstartedEntryID, forKey: .unstartedEntryID)
        try container.encodeIfPresent(providerMessageID, forKey: .providerMessageID)
        try container.encodeIfPresent(steered, forKey: .steered)
    }
}

extension QueuedFollowUp: Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.draft == rhs.draft && lhs.enqueuedAt == rhs.enqueuedAt
            && lhs.state == rhs.state && lhs.failureMessage == rhs.failureMessage
            && lhs.unstartedEntryID == rhs.unstartedEntryID && lhs.providerMessageID == rhs.providerMessageID
            && lhs.steered == rhs.steered
    }
}

typealias CodexQueuedSubmission = QueuedFollowUp

protocol CodexQueueRepository {
    func load(for sessionID: UUID) -> [QueuedFollowUp]
    func save(_ queue: [QueuedFollowUp], for sessionID: UUID)
    func remove(for sessionID: UUID)
    func isPaused(for sessionID: UUID) -> Bool
    func setPaused(_ paused: Bool, for sessionID: UUID)
    func loadShellDeliveries(for sessionID: UUID) -> [ClaudeShellDelivery]
    func saveShellDeliveries(_ deliveries: [ClaudeShellDelivery], for sessionID: UUID)
}

struct UserDefaultsCodexQueueRepository: CodexQueueRepository {
    let defaults: UserDefaults
    let keyPrefix: String

    init(defaults: UserDefaults = .yardlet, keyPrefix: String = "NativeHarnessClient.codexQueue.") {
        self.defaults = defaults
        self.keyPrefix = keyPrefix
    }

    func load(for sessionID: UUID) -> [QueuedFollowUp] {
        StateFileWriter.shared.flush()
        guard let data = defaults.data(forKey: keyPrefix + sessionID.uuidString) else { return [] }
        return (try? JSONDecoder().decode([QueuedFollowUp].self, from: data)) ?? []
    }

    func save(_ queue: [QueuedFollowUp], for sessionID: UUID) {
        change(keyPrefix + sessionID.uuidString) { defaults, key in
            guard let data = try? JSONEncoder().encode(queue) else { return }
            defaults.set(data, forKey: key)
        }
    }

    func remove(for sessionID: UUID) {
        change(keyPrefix + sessionID.uuidString) { $0.removeObject(forKey: $1) }
        setPaused(false, for: sessionID)
    }

    func isPaused(for sessionID: UUID) -> Bool {
        StateFileWriter.shared.flush()
        return defaults.bool(forKey: pausedKey(for: sessionID))
    }

    func setPaused(_ paused: Bool, for sessionID: UUID) {
        change(pausedKey(for: sessionID)) { paused ? $0.set(true, forKey: $1) : $0.removeObject(forKey: $1) }
    }

    func loadShellDeliveries(for sessionID: UUID) -> [ClaudeShellDelivery] {
        StateFileWriter.shared.flush()
        guard let data = defaults.data(forKey: shellDeliveriesKey(for: sessionID)) else { return [] }
        return (try? JSONDecoder().decode([ClaudeShellDelivery].self, from: data)) ?? []
    }

    func saveShellDeliveries(_ deliveries: [ClaudeShellDelivery], for sessionID: UUID) {
        change(shellDeliveriesKey(for: sessionID)) { defaults, key in
            guard !deliveries.isEmpty, let data = try? JSONEncoder().encode(deliveries) else {
                defaults.removeObject(forKey: key)
                return
            }
            defaults.set(data, forKey: key)
        }
    }

    private func change(_ key: String, _ apply: @escaping @Sendable (UserDefaults, String) -> Void) {
        nonisolated(unsafe) let defaults = defaults
        StateFileWriter.shared.write(key, in: defaults) { apply(defaults, key) }
    }

    private func pausedKey(for sessionID: UUID) -> String {
        keyPrefix + "paused." + sessionID.uuidString
    }

    private func shellDeliveriesKey(for sessionID: UUID) -> String {
        keyPrefix + "shell." + sessionID.uuidString
    }
}

enum FollowUpPolicy: Equatable, Sendable {
    case codex
    case claudeCode
    case antigravity
    case afterTurn

    init?(harness: HarnessKind, antigravitySteers: Bool = AntigravityLiveSteer.isEnabled()) {
        switch harness {
        case .codex: self = .codex
        case .claudeCode: self = .claudeCode
        case .antigravityCLI where antigravitySteers: self = .antigravity
        default: self = .afterTurn
        }
    }

    var steers: Bool { self != .afterTurn }

    var holdsSentMessages: Bool { self == .claudeCode || self == .antigravity }

    var stopsTurnToSendNow: Bool { self == .afterTurn || self == .antigravity }

    var canReorderSent: Bool { !holdsSentMessages }

    var steerPhrase: String? {
        switch self {
        case .codex: L10n.string("Add to the running task")
        case .claudeCode, .antigravity: L10n.string("Deliver at the next step")
        case .afterTurn: nil
        }
    }

    static var afterTurnPhrase: String { L10n.string("Send when this turn ends") }

    func phrase(for mode: FollowUpMode) -> String {
        switch mode {
        case .steer: steerPhrase ?? Self.afterTurnPhrase
        case .queue: Self.afterTurnPhrase
        }
    }

    var sendLabel: String? {
        steers ? L10n.string("Send now") : nil
    }

    var sendHelp: String? {
        switch self {
        case .codex: L10n.string("Send now: add it to the running task without stopping it")
        case .claudeCode: L10n.string("Send now: Claude reads it at its next step without stopping")
        case .antigravity: L10n.string("Send now: Antigravity reads it at its next step without stopping")
        case .afterTurn: nil
        }
    }

    var stopAndSendLabel: String? {
        switch self {
        case .claudeCode, .antigravity, .afterTurn: L10n.string("Stop and send")
        case .codex: nil
        }
    }

    var heldStatus: String {
        self == .antigravity ? L10n.string("Delivered · Antigravity reads it at its next step")
            : L10n.string("Delivered · Claude reads it at its next step")
    }

    var pendingHelp: String { Self.afterTurnPhrase }

    var removeLabel: String {
        switch self {
        case .codex: L10n.string("Delete queued message")
        case .claudeCode, .antigravity, .afterTurn: L10n.string("Remove from queue")
        }
    }

    func runningPlaceholder(preferred: FollowUpMode, keys: SendShortcut) -> String {
        func label(_ key: String, _ text: String) -> String { key.isEmpty ? text : "\(key) \(text)" }
        guard steers else { return label(keys.sendSymbol, Self.afterTurnPhrase) }
        return [label(keys.sendSymbol, phrase(for: preferred)), label(keys.alternateSymbol, phrase(for: preferred.other))].joined(separator: " · ")
    }

    func returnHint(preferred: FollowUpMode, keys: SendShortcut) -> String {
        let primary = keys.sendKeyName
        let alternate = keys.alternateKeyName
        guard !primary.isEmpty else {
            return steers && !alternate.isEmpty ? L10n.format("%@ key: %@.", alternate, phrase(for: preferred.other)) : ""
        }
        guard steers && !alternate.isEmpty else { return L10n.format("%@ key: %@.", primary, steers ? phrase(for: preferred) : Self.afterTurnPhrase) }
        return L10n.format("%@ key: %@. %@ key: %@.", keys.sendKeyName, phrase(for: preferred),
                           keys.alternateKeyName, phrase(for: preferred.other))
    }

    var droppedMessage: String {
        self == .antigravity ? L10n.string("Antigravity did not take this message.")
            : L10n.string("Claude Code did not take this message.")
    }

    var recordsMessagesWhenQueued: Bool { self == .codex }

    @MainActor
    func delivery(adapter: any HarnessAdapter, handle: HarnessSessionHandle) -> (any FollowUpDelivery)? {
        switch self {
        case .codex: CodexFollowUpDelivery(adapter: adapter, handle: handle)
        case .claudeCode: ClaudeFollowUpDelivery(adapter: adapter, handle: handle)
        case .antigravity:
            ClaudeFollowUpDelivery(adapter: adapter, handle: handle, policy: .antigravity)
                ?? TurnByTurnFollowUpDelivery(adapter: adapter, handle: handle)
        case .afterTurn: TurnByTurnFollowUpDelivery(adapter: adapter, handle: handle)
        }
    }
}

struct FollowUpTurn: Equatable, Sendable {
    var providerTurnID: String?
}

@MainActor
protocol FollowUpDelivery {
    var policy: FollowUpPolicy { get }

    func runningTurn(reportedRunning: Bool) async -> FollowUpTurn?

    func start(
        _ draft: CodexComposerDraft,
        contextualize: (CodexComposerDraft) throws -> CodexComposerDraft
    ) async throws

    func steer(_ item: QueuedFollowUp, into turn: FollowUpTurn, priority: HarnessFollowUpPriority) async throws

    func withdraw(_ item: QueuedFollowUp) async throws -> Bool

    func canSendHeldNow() async -> Bool

    func sendHeldNow(_ item: QueuedFollowUp) async throws
}

struct CodexFollowUpDelivery: FollowUpDelivery {
    let adapter: any HarnessAdapter
    let handle: HarnessSessionHandle

    var policy: FollowUpPolicy { .codex }

    private var composer: (any CodexComposerProviding)? { adapter as? any CodexComposerProviding }

    func runningTurn(reportedRunning: Bool) async -> FollowUpTurn? {
        guard let composer, let turnID = await composer.activeTurnID(for: handle) else { return nil }
        return FollowUpTurn(providerTurnID: turnID)
    }

    func start(
        _ draft: CodexComposerDraft,
        contextualize: (CodexComposerDraft) throws -> CodexComposerDraft
    ) async throws {
        if let composer {
            try await composer.submit(contextualize(draft), submission: .start, to: handle)
        } else {
            try await adapter.send(contextualize(draft).text, to: handle)
        }
    }

    func steer(_ item: QueuedFollowUp, into turn: FollowUpTurn, priority: HarnessFollowUpPriority) async throws {
        guard let composer else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Codex steer is unavailable for this runtime"))
        }
        guard let turnID = turn.providerTurnID else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Codex steer requires an active turn"))
        }
        try await composer.submit(item.draft, submission: .steer(expectedTurnID: turnID), to: handle)
    }

    func withdraw(_ item: QueuedFollowUp) async throws -> Bool { true }

    func canSendHeldNow() async -> Bool { false }

    func sendHeldNow(_ item: QueuedFollowUp) async throws {}
}

struct ClaudeFollowUpDelivery: FollowUpDelivery {
    let adapter: any HarnessAdapter
    let provider: any HarnessFollowUpQueueing
    let handle: HarnessSessionHandle
    let policy: FollowUpPolicy

    init?(adapter: any HarnessAdapter, handle: HarnessSessionHandle, policy: FollowUpPolicy = .claudeCode) {
        guard let provider = adapter as? any HarnessFollowUpQueueing else { return nil }
        self.adapter = adapter
        self.provider = provider
        self.handle = handle
        self.policy = policy
    }

    func runningTurn(reportedRunning: Bool) async -> FollowUpTurn? {
        reportedRunning ? FollowUpTurn() : nil
    }

    func start(
        _ draft: CodexComposerDraft,
        contextualize: (CodexComposerDraft) throws -> CodexComposerDraft
    ) async throws {
        let input = HarnessUserInput.projecting(draft).input
        var outgoing = input
        outgoing.text = try contextualize(CodexComposerDraft(input.text)).text
        try await adapter.send(outgoing, to: handle)
    }

    func steer(_ item: QueuedFollowUp, into turn: FollowUpTurn, priority: HarnessFollowUpPriority) async throws {
        guard let messageID = item.providerMessageID else {
            throw HarnessAdapterError.invalidProviderEvent(policy.droppedMessage)
        }
        try await provider.sendFollowUp(HarnessUserInput.projecting(item.draft).input, messageID: messageID,
                                        priority: priority, to: handle)
    }

    func withdraw(_ item: QueuedFollowUp) async throws -> Bool {
        guard let messageID = item.providerMessageID else { return true }
        return try await provider.cancelFollowUp(messageID: messageID, in: handle)
    }

    func canSendHeldNow() async -> Bool {
        await provider.canSendFollowUpNow(in: handle)
    }

    func sendHeldNow(_ item: QueuedFollowUp) async throws {
        guard let messageID = item.providerMessageID else { return }
        _ = try await provider.sendFollowUpNow(messageID: messageID, in: handle)
    }
}

struct TurnByTurnFollowUpDelivery: FollowUpDelivery {
    let adapter: any HarnessAdapter
    let handle: HarnessSessionHandle

    var policy: FollowUpPolicy { .afterTurn }

    func runningTurn(reportedRunning: Bool) async -> FollowUpTurn? {
        reportedRunning ? FollowUpTurn() : nil
    }

    func start(
        _ draft: CodexComposerDraft,
        contextualize: (CodexComposerDraft) throws -> CodexComposerDraft
    ) async throws {
        let input = HarnessUserInput.projecting(draft).input
        var outgoing = input
        outgoing.text = try contextualize(CodexComposerDraft(input.text)).text
        try await adapter.send(outgoing, to: handle)
    }

    func steer(_ item: QueuedFollowUp, into turn: FollowUpTurn, priority: HarnessFollowUpPriority) async throws {
        throw HarnessAdapterError.capabilityUnavailable(L10n.string("Send when this turn ends"))
    }

    func withdraw(_ item: QueuedFollowUp) async throws -> Bool { true }

    func canSendHeldNow() async -> Bool { false }

    func sendHeldNow(_ item: QueuedFollowUp) async throws {}
}

@MainActor
@Observable
final class FollowUpQueueStore {
    private var queues: [UUID: [QueuedFollowUp]] = [:]
    private var pausedSessionIDs = Set<UUID>()
    @ObservationIgnored private var claimed = Set<UUID>()
    @ObservationIgnored private let repository: any CodexQueueRepository
    @ObservationIgnored var queueDidEmpty: (@MainActor (UUID) -> Void)?
    @ObservationIgnored var queueDidChange: (@MainActor (UUID) -> Void)?
    @ObservationIgnored var pauseDidEnd: (@MainActor (UUID) -> Void)?

    init(repository: any CodexQueueRepository = UserDefaultsCodexQueueRepository()) {
        self.repository = repository
    }

    func queue(for sessionID: UUID) -> [QueuedFollowUp] {
        queues[sessionID] ?? []
    }

    func item(_ itemID: UUID, in sessionID: UUID) -> QueuedFollowUp? {
        queues[sessionID]?.first { $0.id == itemID }
    }

    func sentItem(messageID: String, in sessionID: UUID) -> QueuedFollowUp? {
        queues[sessionID]?.first { $0.state == .sent && $0.providerMessageID == messageID }
    }

    func isPaused(_ sessionID: UUID) -> Bool {
        pausedSessionIDs.contains(sessionID)
    }

    func claim(_ itemID: UUID) -> Bool {
        claimed.insert(itemID).inserted
    }

    func finish(_ itemID: UUID) {
        claimed.remove(itemID)
    }

    func isClaimed(_ itemID: UUID) -> Bool {
        claimed.contains(itemID)
    }

    func load(for sessionIDs: some Sequence<UUID>) {
        queues = Dictionary(uniqueKeysWithValues: sessionIDs.compactMap { sessionID in
            let queue = repository.load(for: sessionID).map(\.heldAgain)
            return queue.isEmpty ? nil : (sessionID, queue)
        })
        pausedSessionIDs = Set(queues.keys.filter { repository.isPaused(for: $0) })
        for sessionID in pausedSessionIDs where !holdsPersonsMessage(sessionID) {
            pausedSessionIDs.remove(sessionID)
            repository.setPaused(false, for: sessionID)
        }
    }

    func seed(_ queues: [UUID: [QueuedFollowUp]]) {
        self.queues = queues.filter { !$0.value.isEmpty }
    }

    func append(_ item: QueuedFollowUp, to sessionID: UUID) {
        queues[sessionID, default: []].append(item)
        save(sessionID)
    }

    @discardableResult
    func remove(_ itemID: UUID, from sessionID: UUID) -> QueuedFollowUp? {
        guard let index = queues[sessionID]?.firstIndex(where: { $0.id == itemID }) else { return nil }
        let item = queues[sessionID]?.remove(at: index)
        save(sessionID)
        return item
    }

    @discardableResult
    func move(_ itemID: UUID, in sessionID: UUID, to index: Int, policy: FollowUpPolicy) -> Bool {
        guard var queue = queues[sessionID], let source = queue.firstIndex(where: { $0.id == itemID }),
              policy.canReorderSent || queue[source].state != .sent, !claimed.contains(itemID) else { return false }
        let item = queue.remove(at: source)
        let firstMovable = policy.canReorderSent ? 0 : (queue.lastIndex { $0.state == .sent } ?? -1) + 1
        queue.insert(item, at: min(max(index, firstMovable), queue.count))
        queues[sessionID] = queue
        save(sessionID)
        return true
    }

    @discardableResult
    func editText(_ itemID: UUID, in sessionID: UUID, text: String) -> Bool {
        guard let index = queues[sessionID]?.firstIndex(where: { $0.id == itemID }),
              let item = queues[sessionID]?[index], item.state != .sent,
              !claimed.contains(itemID), !item.isNotFromPerson else { return false }
        let attachments = item.draft.inputs.filter { if case .text = $0 { return false }; return true }
        queues[sessionID]?[index].draft = CodexComposerDraft(inputs: [.text(text)] + attachments)
        save(sessionID)
        return true
    }

    @discardableResult
    func retry(_ itemID: UUID, in sessionID: UUID) -> Bool {
        guard let index = queues[sessionID]?.firstIndex(where: { $0.id == itemID }),
              queues[sessionID]?[index].state == .failed else { return false }
        queues[sessionID]?[index].state = .pending
        queues[sessionID]?[index].failureMessage = nil
        save(sessionID)
        return true
    }

    @discardableResult
    func markFailed(_ itemID: UUID, message: String, in sessionID: UUID) -> Bool {
        guard let index = queues[sessionID]?.firstIndex(where: { $0.id == itemID }) else { return false }
        queues[sessionID]?[index].state = .failed
        queues[sessionID]?[index].failureMessage = message
        queues[sessionID]?[index].providerMessageID = nil
        queues[sessionID]?[index].steered = nil
        save(sessionID)
        return true
    }

    func markSent(_ itemID: UUID, messageID: String, first: Bool, in sessionID: UUID) {
        guard var queue = queues[sessionID], let index = queue.firstIndex(where: { $0.id == itemID }) else { return }
        var item = queue.remove(at: index)
        item.state = .sent
        item.failureMessage = nil
        item.providerMessageID = messageID
        queue.insert(item, at: first ? 0 : (queue.lastIndex { $0.state == .sent } ?? -1) + 1)
        queues[sessionID] = queue
        save(sessionID)
    }

    func hold(_ itemID: UUID, in sessionID: UUID, at place: Int? = nil) {
        guard let index = queues[sessionID]?.firstIndex(where: { $0.id == itemID }) else { return }
        queues[sessionID]?[index].state = .pending
        queues[sessionID]?[index].providerMessageID = nil
        queues[sessionID]?[index].steered = nil
        if let place, place != index, var queue = queues[sessionID] {
            let item = queue.remove(at: index)
            queue.insert(item, at: min(max(place, 0), queue.count))
            queues[sessionID] = queue
        }
        save(sessionID)
    }

    func holdAgain(_ itemID: UUID, in sessionID: UUID) {
        guard let index = queues[sessionID]?.firstIndex(where: { $0.id == itemID }),
              let item = queues[sessionID]?[index] else { return }
        queues[sessionID]?[index] = item.heldAgain
        save(sessionID)
    }

    func holdAllSent(in sessionID: UUID) {
        guard let queue = queues[sessionID], queue.contains(where: { $0.state == .sent }) else { return }
        queues[sessionID] = queue.map(\.heldAgain)
        save(sessionID)
    }

    @discardableResult
    func pause(_ sessionID: UUID) -> Bool {
        guard holdsPersonsMessage(sessionID), !pausedSessionIDs.contains(sessionID) else { return false }
        pausedSessionIDs.insert(sessionID)
        repository.setPaused(true, for: sessionID)
        return true
    }

    @discardableResult
    func resume(_ sessionID: UUID) -> Bool {
        guard pausedSessionIDs.contains(sessionID) else { return false }
        pausedSessionIDs.remove(sessionID)
        repository.setPaused(false, for: sessionID)
        return true
    }

    func discard(_ sessionID: UUID) {
        if queues[sessionID] != nil { queues.removeValue(forKey: sessionID) }
        if pausedSessionIDs.contains(sessionID) { pausedSessionIDs.remove(sessionID) }
        repository.remove(for: sessionID)
        repository.saveShellDeliveries([], for: sessionID)
    }

    func setAside(_ sessionID: UUID) {
        let kept = queue(for: sessionID).filter { !$0.isNotFromPerson }.map { item in
            var item = item.heldAgain
            item.steered = nil
            return item
        }
        discard(sessionID)
        guard !kept.isEmpty else { return }
        repository.save(kept, for: sessionID)
        repository.setPaused(true, for: sessionID)
    }

    func takeBack(_ sessionID: UUID) {
        let kept = repository.load(for: sessionID)
        guard !kept.isEmpty, queues[sessionID] == nil else { return }
        queues[sessionID] = kept
        pausedSessionIDs.insert(sessionID)
    }

    func savedShellDeliveries(for sessionID: UUID) -> [ClaudeShellDelivery] {
        repository.loadShellDeliveries(for: sessionID)
    }

    func saveShellDeliveries(_ deliveries: [ClaudeShellDelivery], for sessionID: UUID) {
        repository.saveShellDeliveries(deliveries, for: sessionID)
    }

    private func save(_ sessionID: UUID) {
        queueDidChange?(sessionID)
        let queue = queues[sessionID] ?? []
        guard queue.isEmpty else {
            repository.save(queue, for: sessionID)
            if pausedSessionIDs.contains(sessionID), !holdsPersonsMessage(sessionID), resume(sessionID) {
                pauseDidEnd?(sessionID)
            }
            return
        }
        if queues[sessionID] != nil { queues.removeValue(forKey: sessionID) }
        if pausedSessionIDs.contains(sessionID) { pausedSessionIDs.remove(sessionID) }
        repository.remove(for: sessionID)
        queueDidEmpty?(sessionID)
    }

    private func holdsPersonsMessage(_ sessionID: UUID) -> Bool {
        queues[sessionID]?.contains { !$0.isNotFromPerson } == true
    }
}
