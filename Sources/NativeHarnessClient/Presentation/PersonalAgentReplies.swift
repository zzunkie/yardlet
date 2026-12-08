import Foundation
import Observation

@MainActor @Observable
final class PersonalAgentReplyThread {
    enum Cursor: Equatable { case unread, before(String), end }

    let rootID: String
    private(set) var messages: [PersonalAgentMessage] = []
    var cursor: Cursor = .unread
    var isLoadingOlder = false
    var olderFailure: PersonalAgentFailure?
    var latestFailure: PersonalAgentFailure?
    @ObservationIgnored var oldestRead: String?
    @ObservationIgnored var read: [String: (message: PersonalAgentMessage, epoch: Int)] = [:]
    @ObservationIgnored var readOrder: [String] = []
    @ObservationIgnored var olderLoad: UUID?
    @ObservationIgnored var latestLoad: UUID?
    @ObservationIgnored var wantsLatest = false

    init(rootID: String) { self.rootID = rootID }

    var hasRead: Bool { cursor != .unread }

    func show(_ value: [PersonalAgentMessage]) {
        if value != messages { messages = value }
    }

    func ingest(_ page: [PersonalAgentMessage], epoch: Int) {
        for var message in page {
            if message.isDeleted, message.id != rootID, message.replyToMessageID == nil, message.replyRootMessageID == nil {
                message.replyRootMessageID = rootID
            }
            if let existing = read[message.id] {
                if message.supersedes(existing.message, epoch: epoch, otherEpoch: existing.epoch) {
                    read[message.id] = (message, epoch)
                }
            } else {
                read[message.id] = (message, epoch)
                readOrder.append(message.id)
            }
        }
    }
}

enum PersonalAgentReplyQuote: Equatable {
    case text(String)
    case attachment
    case deleted
}

@MainActor @Observable
final class PersonalAgentReplies {
    struct Focus: Equatable {
        let rootID: String
        let targetID: String

        var target: PersonalAgentReplyTarget { .init(messageID: targetID, rootID: rootID) }
    }

    var focus: Focus?
    private(set) var indicators: [String: Int?] = [:]
    private(set) var quoted: Set<String> = []
    @ObservationIgnored private(set) var threads: [String: PersonalAgentReplyThread] = [:]

    private struct Relation { var parentID: String?; var rootID: String? }
    @ObservationIgnored private var known: [String: PersonalAgentMessage] = [:]
    @ObservationIgnored private var order: [String: Int] = [:]
    @ObservationIgnored private var relations: [String: Relation] = [:]
    @ObservationIgnored private var aliases: [String: String] = [:]
    @ObservationIgnored private var roots: [String: String] = [:]
    @ObservationIgnored private var members: [String: [String]] = [:]
    @ObservationIgnored private(set) var roomIDs: Set<String> = []
    @ObservationIgnored private var epochCounter = 0
    @ObservationIgnored private var roomEpochs: [String: Int] = [:]
    @ObservationIgnored private var sentEpochs: [String: Int] = [:]
    @ObservationIgnored private var knownEpochs: [String: Int] = [:]

    func beginRead() -> Int {
        epochCounter += 1
        return epochCounter
    }

    func noteRoom(_ messages: [PersonalAgentMessage], epoch: Int) {
        for message in messages { roomEpochs[message.id] = epoch }
    }

    func noteSent(_ message: PersonalAgentMessage, epoch: Int) { sentEpochs[message.id] = epoch }

    func message(_ id: String) -> PersonalAgentMessage? { known[canonical(id)] }

    func quote(for reply: PersonalAgentMessage) -> PersonalAgentReplyQuote? {
        guard let parentID = reply.replyToMessageID else { return nil }
        if let parent = message(parentID) {
            if parent.isDeleted { return .deleted }
            return parent.text.isEmpty ? (parent.attachments.isEmpty ? nil : .attachment)
                : .text(String(parent.text.prefix(PersonalAgentReplyPreview.characterLimit)))
        }
        guard let preview = reply.replyPreview else { return nil }
        if preview.isDeleted { return .deleted }
        return preview.text.isEmpty ? (preview.hasAttachments ? .attachment : nil) : .text(preview.text)
    }

    func rootOf(_ messageID: String) -> String {
        var current = canonical(messageID)
        var seen: [String] = []
        var cycle = false
        while true {
            if let memo = roots[current] { current = memo; break }
            seen.append(current)
            guard let relation = relations[current], let next = relation.rootID ?? relation.parentID else { break }
            let step = canonical(next)
            if seen.contains(step) { cycle = true; break }
            current = step
        }
        if !cycle { for id in seen { roots[id] = current } }
        return current
    }

    func canonical(_ id: String) -> String {
        var current = id
        var seen: Set<String> = []
        while let next = aliases[current], seen.insert(current).inserted { current = next }
        return current
    }

    @discardableResult
    func open(_ messageID: String, target targetID: String? = nil) -> PersonalAgentReplyThread {
        let root = rootOf(messageID)
        let thread = thread(root)
        focus = .init(rootID: root, targetID: canonical(targetID ?? messageID))
        return thread
    }

    func thread(_ root: String) -> PersonalAgentReplyThread {
        if let thread = threads[root] { return thread }
        let thread = PersonalAgentReplyThread(rootID: root)
        threads[root] = thread
        thread.show(snapshot(root))
        return thread
    }

    func reconcile(room: [PersonalAgentMessage], sent: [PersonalAgentMessage], completeTail: Bool,
                   uncertain: [String]) {
        known = [:]
        order = [:]
        aliases = [:]
        relations = [:]
        roots = [:]
        var sequence = 0
        knownEpochs = [:]
        func take(_ message: PersonalAgentMessage, epoch: Int) {
            if let request = message.requestID, request != message.id { aliases[request] = message.id }
            sequence += 1
            if order[message.id] == nil { order[message.id] = sequence }
            if let existing = known[message.id],
               !message.supersedes(existing, epoch: epoch, otherEpoch: knownEpochs[message.id] ?? 0) { return }
            known[message.id] = message
            knownEpochs[message.id] = epoch
        }
        for message in room { take(message, epoch: roomEpochs[message.id] ?? 0) }
        for message in sent { take(message, epoch: sentEpochs[message.id] ?? 0) }
        for thread in threads.values {
            for id in thread.readOrder { if let copy = thread.read[id] { take(copy.message, epoch: copy.epoch) } }
        }
        roomIDs = Set(room.map(\.id))
        for message in known.values where message.replyToMessageID != nil || message.replyRootMessageID != nil {
            relations[message.id] = .init(parentID: message.replyToMessageID.map(canonical),
                                         rootID: message.replyRootMessageID.map(canonical))
        }

        var counts: [String: Int] = [:]
        members = [:]
        for id in relations.keys {
            let root = rootOf(id)
            guard root != id, let message = known[id] else { continue }
            counts[root, default: 0] += message.isDeleted ? 0 : 1
            members[root, default: []].append(id)
        }
        let doubtful = Set(uncertain.map(rootOf))
        let visible = room + sent.filter { !roomIDs.contains($0.id) }
        var shown: [String: Int?] = [:]
        var quotes: Set<String> = []
        var below: String?
        var run = 0
        for message in visible.reversed() {
            let root = rootOf(message.id)
            if root != below { run = 0 }
            if root == message.id, let count = counts[root] {
                let value: Int? = completeTail && roomIDs.contains(root) && !doubtful.contains(root) ? count : nil
                if value != run { shown[message.id] = value }
            }
            below = root
            run += 1
        }
        for (index, message) in visible.enumerated() where message.replyToMessageID != nil {
            if index == 0 || rootOf(visible[index - 1].id) != rootOf(message.id) { quotes.insert(message.id) }
        }
        if shown != indicators { indicators = shown }
        if quotes != quoted { quoted = quotes }
        for thread in threads.values { thread.show(snapshot(thread.rootID)) }
        if let focus {
            let root = rootOf(focus.rootID)
            let target = canonical(focus.targetID)
            if root != focus.rootID || target != focus.targetID {
                _ = thread(root)
                self.focus = .init(rootID: root, targetID: target)
            }
        }
    }

    func standing(_ messages: [PersonalAgentMessage], room: Bool) -> [PersonalAgentMessage]? {
        var result = messages
        var changed = false
        for (index, message) in messages.enumerated() {
            guard let winner = known[message.id], winner != message else { continue }
            result[index] = winner
            changed = true
            if room { roomEpochs[message.id] = knownEpochs[message.id] } else { sentEpochs[message.id] = knownEpochs[message.id] }
        }
        return changed ? result : nil
    }

    private func snapshot(_ root: String) -> [PersonalAgentMessage] {
        let replies = (members[root] ?? []).compactMap { known[$0] }.sorted { a, b in
            if let x = a.createdAt, let y = b.createdAt, x != y { return x < y }
            return (order[a.id] ?? 0) < (order[b.id] ?? 0)
        }
        return (known[root].map { [$0] } ?? []) + replies
    }
}

extension PersonalAgentReplies {
    var threadOnlyMessages: [PersonalAgentMessage] {
        threads.values.flatMap(\.readOrder).compactMap { id in roomIDs.contains(id) ? nil : message(id) }
    }

    func optionAnswers(to questionID: String) -> [PersonalAgentMessage] {
        let question = canonical(questionID)
        return (members[rootOf(question)] ?? []).compactMap { known[$0] }.filter {
            !$0.isDeleted && $0.replyToMessageID.map(canonical) == question && DotsOptionPicker.selection($0.metadata) != nil
        }
    }

    func hasReplies(_ root: String) -> Bool { members[canonical(root)]?.isEmpty == false }

    func hasSent(requestID: String) -> Bool {
        known.values.contains { $0.author == .person && $0.requestID == requestID }
    }
}

extension PersonalAgentCenter {
    func reconcileReplies(_ state: PersonalAgentConversation) {
        var uncertain: [String] = []
        if let target = state.draft.pending?.replyTarget { uncertain.append(target.messageID) }
        if let question = state.optionReply.pending?.replyToMessageID { uncertain.append(question) }
        state.replies.reconcile(room: state.messages, sent: state.sentMessages,
                                completeTail: state.loaded && state.hasCompleteTail, uncertain: uncertain)
        if let room = state.replies.standing(state.messages, room: true) { state.messages = room }
        if let sent = state.replies.standing(state.sentMessages, room: false) { state.sentMessages = sent }
        if let pending = state.draft.pending, !state.draft.isSending, state.replies.hasSent(requestID: pending.requestID) {
            state.draft.accepted(pending.requestID)
            state.replies.reconcile(room: state.messages, sent: state.sentMessages,
                                    completeTail: state.loaded && state.hasCompleteTail,
                                    uncertain: state.optionReply.pending?.replyToMessageID.map { [$0] } ?? [])
        }
        if let root = state.replies.focus?.rootID, let thread = state.replies.threads[root], !thread.hasRead,
           !thread.isLoadingOlder, thread.olderFailure == nil, state === conversation {
            Task { await loadOlderReplies() }
        }
    }

    func openReplies(to messageID: String, target: String? = nil) {
        guard let state = conversation else { return }
        let thread = state.replies.open(messageID, target: target)
        if !thread.hasRead, !thread.isLoadingOlder { Task { await loadOlderReplies() } }
    }

    func closeReplies() {
        conversation?.replies.focus = nil
    }

    private func isCurrent(_ state: PersonalAgentConversation, _ thread: PersonalAgentReplyThread,
                           agent: PersonalAgent, generation started: Int) -> Bool {
        started == generation && selectedID == agent.id && conversation === state
            && state.replies.threads[thread.rootID] === thread && !Task.isCancelled
    }

    private func endLoginIfNeeded(_ error: Error, generation started: Int, provider: PersonalAgentProviderID) {
        let failure = error as? PersonalAgentFailure
        guard started == generation, failure == .accountChanged || failure == .signInRequired else { return }
        accept(failure!, provider: provider)
    }

    func loadOlderReplies() async {
        guard let agent = selected, let reader = client, let state = conversation,
              let root = state.replies.focus?.rootID else { return }
        let thread = state.replies.thread(root)
        guard !thread.isLoadingOlder, thread.cursor != .end else { return }
        let before: String? = if case let .before(cursor) = thread.cursor { cursor } else { nil }
        let current = generation
        let load = UUID()
        thread.olderLoad = load
        thread.isLoadingOlder = true
        thread.olderFailure = nil
        defer {
            if thread.olderLoad == load {
                thread.isLoadingOlder = false
                thread.olderLoad = nil
            }
        }
        let epoch = state.replies.beginRead()
        do {
            let page = try await reader.replies(to: root, for: agent, before: before)
            guard isCurrent(state, thread, agent: agent, generation: current), thread.olderLoad == load else { return }
            thread.ingest(page.messages, epoch: epoch)
            if let oldest = page.messages.first(where: { $0.id != root }) { thread.oldestRead = oldest.id }
            thread.cursor = page.before.flatMap { $0 == before ? nil : .before($0) } ?? .end
            thread.isLoadingOlder = false
            thread.olderLoad = nil
            reconcileReplies(state)
            syncInputRequests(state, agent: agent)
        } catch {
            endLoginIfNeeded(error, generation: current, provider: agent.provider)
            guard isCurrent(state, thread, agent: agent, generation: current), thread.olderLoad == load else { return }
            thread.olderFailure = error as? PersonalAgentFailure ?? .network
        }
    }

    func refreshFocusedReplies() async {
        guard let agent = selected, let reader = client, let state = conversation,
              let root = state.replies.focus?.rootID, let thread = state.replies.threads[root], thread.hasRead else { return }
        guard thread.latestLoad == nil else { thread.wantsLatest = true; return }
        let current = generation
        let load = UUID()
        thread.latestLoad = load
        defer { if thread.latestLoad == load { thread.latestLoad = nil } }
        let epoch = state.replies.beginRead()
        let boundary = thread.oldestRead.flatMap { thread.read[$0]?.message }
        var read: [PersonalAgentMessage] = []
        var failure: PersonalAgentFailure? = .invalidResponse
        var before: String?
        var visited: Set<String> = []
        for _ in 0..<50 {
            let page: PersonalAgentPage
            do { page = try await reader.replies(to: root, for: agent, before: before) } catch {
                endLoginIfNeeded(error, generation: current, provider: agent.provider)
                failure = error as? PersonalAgentFailure ?? .network
                break
            }
            guard isCurrent(state, thread, agent: agent, generation: current), thread.latestLoad == load else { return }
            read = page.messages + read
            func reachesBoundary() -> Bool {
                guard let boundary else { return true }
                if page.messages.contains(where: { $0.id == boundary.id }) { return true }
                if let target = boundary.createdAt, let start = page.messages.first(where: { $0.id != root })?.createdAt {
                    return start <= target
                }
                return false
            }
            guard !page.messages.isEmpty, !reachesBoundary(), let next = page.before else { failure = nil; break }
            guard visited.insert(next).inserted else { break }
            before = next
        }
        guard isCurrent(state, thread, agent: agent, generation: current), thread.latestLoad == load else { return }
        thread.ingest(read, epoch: epoch)
        thread.latestFailure = failure
        if !read.isEmpty {
            reconcileReplies(state)
            syncInputRequests(state, agent: agent)
        }
        thread.latestLoad = nil
        if thread.wantsLatest {
            thread.wantsLatest = false
            await refreshFocusedReplies()
        }
    }

    func readThread(_ root: String, until messageID: String) async -> [PersonalAgentMessage]? {
        guard let agent = selected, let reader = client, let state = conversation else { return nil }
        let thread = state.replies.thread(root)
        let current = generation
        let epoch = state.replies.beginRead()
        var before: String?
        var visited: Set<String> = []
        var read: [PersonalAgentMessage] = []
        for _ in 0..<10 {
            let page: PersonalAgentPage
            do { page = try await reader.replies(to: root, for: agent, before: before) } catch {
                endLoginIfNeeded(error, generation: current, provider: agent.provider)
                return nil
            }
            guard isCurrent(state, thread, agent: agent, generation: current) else { return nil }
            read = page.messages + read
            let found = messageID == root ? page.before == nil : page.messages.contains { $0.id == messageID }
            if found {
                thread.ingest(read, epoch: epoch)
                reconcileReplies(state)
                syncInputRequests(state, agent: agent)
                return read
            }
            guard let next = page.before, visited.insert(next).inserted else { return nil }
            before = next
        }
        return nil
    }
}
