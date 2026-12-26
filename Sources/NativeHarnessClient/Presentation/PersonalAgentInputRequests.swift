import Foundation
import Observation

@MainActor @Observable
final class PersonalAgentInputRequest {
    enum History: Equatable { case unknown, none, claimed, acknowledged(DotsResponseAcknowledgement), unreadable }

    enum Phase: Equatable {
        case loading, answerable, unavailable, sending, unconfirmed
        case closed(Closure)
    }

    enum Closure: Equatable { case allowed, denied, answered, resolved, expired, lapsed }

    enum Attempt: Equatable { case notSent(PersonalAgentFailure), storage, uncertain }

    let messageID: String
    let request: DotsInputRequest
    let key: DotsResponseKey
    var formInput: [String: CodexMCPElicitationFieldValue] = [:]
    var inspection: DotsRequestInspection?
    var inspectionFailed = false
    var history: History = .unknown
    var isSending = false
    var isChecking = false
    var attempt: Attempt?
    var applied: DotsInputResult.Action?
    let deadline: Date?
    let deadlineIsProviders: Bool
    let scope: PersonalAgentApprovalPolicy.Scope?
    private(set) var lapsed = false
    var precedents: [PersonalAgentInputRequest] = []
    @ObservationIgnored var inspectID: UUID?
    @ObservationIgnored var needsInspect = false
    @ObservationIgnored var lapseTimer: Task<Void, Never>?
    @ObservationIgnored private var historySteps = 0
    @ObservationIgnored private var settledStep = 0

    init(messageID: String, request: DotsInputRequest, key: DotsResponseKey, seenAt: Date = Date()) {
        self.messageID = messageID
        self.request = request
        self.key = key
        let window = PersonalAgentApprovalPolicy.deadline(seenAt: seenAt, offered: request.expiresAt)
        switch request.kind {
        case let .approval(approval):
            deadline = window
            scope = PersonalAgentApprovalPolicy.scope(of: approval)
        case .form:
            deadline = window
            scope = nil
        case .unsupported:
            deadline = nil
            scope = nil
        }
        deadlineIsProviders = deadline != nil && window < seenAt.addingTimeInterval(PersonalAgentApprovalPolicy.answerWindow)
    }

    func inherit(from earlier: PersonalAgentInputRequest) {
        applied = earlier.applied
        if let inspection = earlier.inspection, inspection.matches(request) { self.inspection = inspection }
        lapsed = earlier.lapsed
    }

    func beginReadingHistory() -> Int {
        historySteps += 1
        return historySteps
    }

    func take(_ read: History, readAt step: Int) {
        guard step > settledStep else { return }
        settledStep = step
        if history != read { history = read }
    }

    func settle(_ known: History) {
        take(known, readAt: beginReadingHistory())
    }

    func close() {
        lapseTimer?.cancel()
        lapseTimer = nil
        if isSecureForm { clearInput() }
    }

    var approval: DotsApproval? {
        if case let .approval(approval) = request.kind { return approval }
        return nil
    }

    var isSensitiveWrite: Bool { approval.map(PersonalAgentApprovalPolicy.isSensitiveWrite) ?? false }

    var changes: [PersonalAgentApprovalPolicy.Change] {
        guard let scope, let allowed = precedents.last(where: { $0.phase == .closed(.allowed) })?.scope else { return [] }
        return PersonalAgentApprovalPolicy.changes(from: allowed, to: scope)
    }

    var offeredPersist: [DotsApproval.Persist] {
        guard let approval, changes.isEmpty else { return [] }
        return PersonalAgentApprovalPolicy.offeredPersist(approval)
    }

    var isSecureForm: Bool {
        if case let .form(form, _) = request.kind { return form.fields.contains(where: \.isSecret) }
        return false
    }

    func clearInput() {
        if !formInput.isEmpty { formInput = [:] }
    }

    @discardableResult
    func lapseIfDue(at now: Date) -> Bool {
        guard !lapsed else { return true }
        guard let deadline, now >= deadline, [.answerable, .loading, .unavailable].contains(phase) else { return false }
        lapsed = true
        lapseTimer?.cancel()
        lapseTimer = nil
        clearInput()
        return true
    }

    private var current: DotsRequestInspection? {
        inspection.flatMap { $0.matches(request) ? $0 : nil }
    }

    private var matchingAcknowledgement: DotsResponseAcknowledgement? {
        guard case let .acknowledged(ack) = history, let fingerprint = current?.fingerprint, ack.fingerprint == fingerprint
        else { return nil }
        return ack
    }

    var phase: Phase {
        if let applied { return .closed(Self.closure(applied.rawValue)) }
        if let ack = matchingAcknowledgement { return .closed(Self.closure(ack.action)) }
        if request.status == "expired" || current?.runtimeStatus == "expired" { return .closed(.expired) }
        if request.status == "resolved" || current?.runtimeStatus == "resolved" { return .closed(.resolved) }
        if isSending { return .sending }
        if lapsed, history == .none || history == .unknown { return .closed(.lapsed) }
        if attempt == .uncertain || inspectionFailed || history == .unreadable || history == .claimed { return .unconfirmed }
        if case .acknowledged = history { return .unconfirmed }
        if inspection != nil, current == nil || current?.runtimeStatus == nil { return .unconfirmed }
        guard history == .none, let current else { return .loading }
        return current.isAnswerable ? .answerable : .unavailable
    }

    private static func closure(_ action: String) -> Closure {
        switch action {
        case "accept": .allowed
        case "decline", "cancel": .denied
        default: .resolved
        }
    }

    func offers(_ result: DotsInputResult) -> Bool {
        switch request.kind {
        case let .approval(approval):
            let allows = ([nil] + offeredPersist.map(Optional.some)).compactMap { approval.allow($0) }
            return allows.contains(result) || result == approval.deny || result == approval.cancel
        case let .form(form, _):
            return result == .decline || result == .cancel || result == DotsInputResult.submit(form, formInput)
        case .unsupported:
            return false
        }
    }
}

@MainActor @Observable
final class PersonalAgentOptionReply {
    enum Problem: Equatable {
        case failure(PersonalAgentFailure)
        case unchecked
        case changed
    }

    private(set) var pending: PersonalAgentSubmission?
    private(set) var threadRootID: String?
    private(set) var storageFailed = false
    var isSending = false
    var problem: Problem?
    var question: String?
    @ObservationIgnored private let file: URL?
    @ObservationIgnored private var unreadable = false

    private struct Record: Codable {
        var version = 1
        let pending: PersonalAgentSubmission?
        var threadRootID: String? = nil
    }

    init(file: URL? = nil) {
        self.file = file
        guard let file else { return }
        do {
            guard let data = try StateFile.data(file) else { return }
            let record = try JSONDecoder().decode(Record.self, from: data)
            guard record.version == 1 || record.version == 2 && record.threadRootID != nil else {
                throw CocoaError(.coderReadCorrupt)
            }
            pending = record.pending
            threadRootID = record.pending == nil ? nil : record.threadRootID
            if pending != nil { problem = .failure(.deliveryUnknown) }
        } catch { unreadable = true; storageFailed = true }
    }

    func prepare(_ submission: PersonalAgentSubmission, threadRootID: String? = nil) -> Bool {
        guard pending == nil, !unreadable else { return false }
        pending = submission
        self.threadRootID = threadRootID
        guard save() else { pending = nil; self.threadRootID = nil; return false }
        return true
    }

    func accepted(_ requestID: String) {
        guard pending?.requestID == requestID else { return }
        pending = nil
        threadRootID = nil
        problem = nil
        _ = save()
    }

    func failed(_ failure: PersonalAgentFailure, retry: Bool) {
        problem = .failure(failure)
        if !retry, failure == .sendRejected || failure == .verificationRequired { pending = nil; threadRootID = nil }
        _ = save()
    }

    func discard(requestID: String) {
        guard !isSending, pending?.requestID == requestID else { return }
        let previous = (pending, threadRootID)
        pending = nil
        threadRootID = nil
        guard save() else { (pending, threadRootID) = previous; return }
        problem = nil
    }

    var needsRecovery: Bool { unreadable }

    @discardableResult
    func retrySave() -> Bool {
        guard !isSending else { return false }
        return save()
    }

    @discardableResult
    func recoverStorage() -> Bool {
        guard !isSending, unreadable, let file else { return false }
        do {
            let backup = file.appendingPathExtension("backup-" + UUID().uuidString)
            try FileManager.default.copyItem(at: file, to: backup)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backup.path)
        } catch { storageFailed = true; return false }
        unreadable = false
        guard save() else { unreadable = true; return false }
        problem = nil
        return true
    }

    @discardableResult
    private func save() -> Bool {
        guard !unreadable else { storageFailed = true; return false }
        guard let file else { storageFailed = false; return true }
        do {
            let manager = FileManager.default
            let directory = file.deletingLastPathComponent()
            try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if let pending {
                let record = Record(version: threadRootID == nil ? 1 : 2, pending: pending, threadRootID: threadRootID)
                try StateFile.write(JSONEncoder().encode(record), to: file, isPrivate: true)
            } else {
                try StateFile.remove(file)
            }
            storageFailed = false
            return true
        } catch { storageFailed = true; return false }
    }
}

extension PersonalAgentCenter {
    func syncInputRequests(_ state: PersonalAgentConversation, agent: PersonalAgent) {
        var next: [String: PersonalAgentInputRequest] = [:]
        var earlier: [String: [PersonalAgentInputRequest]] = [:]
        let now = now()
        for message in state.messages + state.replies.threadOnlyMessages where message.author == .agent && !message.isDeleted {
            guard let value = message.inputRequest, let request = DotsInputRequest(value) else { continue }
            let item: PersonalAgentInputRequest
            let key = request.key(accountID: agent.id.accountID, userID: agent.id.userID, roomID: agent.id.roomKey)
            if let existing = state.requests[message.id], existing.request == request {
                item = existing
            } else {
                item = PersonalAgentInputRequest(messageID: message.id, request: request, key: key,
                                                 seenAt: min(message.createdAt ?? now, now))
                if let existing = state.requests[message.id], existing.key == key, existing.request.params == request.params {
                    item.inherit(from: existing)
                }
            }
            next[message.id] = item
            if let action = item.scope?.action {
                let precedents = earlier[action] ?? []
                if item.precedents.map(ObjectIdentifier.init) != precedents.map(ObjectIdentifier.init) { item.precedents = precedents }
                earlier[action, default: []].append(item)
            }
        }
        for (id, item) in state.requests where next[id] !== item {
            item.close()
            item.clearInput()
        }
        state.requests = next
        if let reply = state.optionReply.pending,
           state.messages.contains(where: { $0.author == .person && $0.requestID == reply.requestID })
            || state.replies.hasSent(requestID: reply.requestID) {
            state.optionReply.accepted(reply.requestID)
        }
        for item in next.values {
            guard case .unsupported = item.request.kind else {
                if !item.lapseIfDue(at: now) { watchDeadline(item) }
                Task {
                    await readHistory(item)
                    if item.request.isClosedByMessage { return }
                    if case .closed = item.phase { return }
                    await inspectInputRequest(item)
                }
                continue
            }
            Task { await readHistory(item) }
        }
    }

    private func watchDeadline(_ item: PersonalAgentInputRequest) {
        guard let deadline = item.deadline, item.lapseTimer == nil else { return }
        let delay = min(max(0, deadline.timeIntervalSince(now())), 1_000_000_000)
        item.lapseTimer = Task { [weak self, weak item] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, let item else { return }
            item.lapseTimer = nil
            item.lapseIfDue(at: max(self.now(), deadline))
        }
    }

    func lapseInputRequests() {
        let now = now()
        for item in conversation?.requests.values.map({ $0 }) ?? [] where item.isSecureForm && item.phase != .answerable {
            item.clearInput()
        }
        for item in conversation?.requests.values.map({ $0 }) ?? [] { item.lapseIfDue(at: now) }
    }

    private static let journalQueue = DispatchQueue(label: "Yardlet.AgentResponses", qos: .userInitiated)

    private func inJournal<Value: Sendable>(
        _ work: @escaping @Sendable (any DotsResponseJournal) throws -> Value
    ) async throws -> Value {
        let responses = responses
        return try await withCheckedThrowingContinuation { done in
            Self.journalQueue.async { done.resume(with: Result { try work(responses) }) }
        }
    }

    private func readHistory(_ item: PersonalAgentInputRequest) async {
        let step = item.beginReadingHistory(), key = item.key
        let history: PersonalAgentInputRequest.History
        do {
            history = switch try await inJournal({ try $0.record(for: key) }) {
            case nil: .none
            case .claimed: .claimed
            case let .acknowledged(ack): .acknowledged(ack)
            }
        } catch { history = .unreadable }
        item.take(history, readAt: step)
    }

    func checkInputRequest(_ item: PersonalAgentInputRequest) async {
        item.attempt = nil
        await readHistory(item)
        await inspectInputRequest(item)
    }

    private func isShown(_ item: PersonalAgentInputRequest, agent: PersonalAgent, generation current: Int) -> Bool {
        current == generation && selectedID == agent.id && conversation?.requests[item.messageID] === item
    }

    func inspectInputRequest(_ item: PersonalAgentInputRequest) async {
        guard let agent = selected, let reader = client, isShown(item, agent: agent, generation: generation) else { return }
        guard item.inspectID == nil else { item.needsInspect = true; return }
        let current = generation
        let id = UUID()
        item.inspectID = id
        item.isChecking = true
        let result: Result<DotsRequestInspection, Error>
        do { result = .success(try await reader.inspectRequest(in: item.messageID, for: agent)) }
        catch { result = .failure(error) }
        guard item.inspectID == id else { return }
        item.inspectID = nil
        item.isChecking = false
        let again = item.needsInspect
        item.needsInspect = false
        if case let .failure(error) = result { endsLogin(error, generation: current, provider: agent.provider) }
        guard isShown(item, agent: agent, generation: current) else { return }
        switch result {
        case let .success(value):
            item.inspection = value
            item.inspectionFailed = false
        case .failure:
            item.inspectionFailed = true
        }
        if item.isSecureForm, item.phase != .answerable { item.clearInput() }
        item.lapseIfDue(at: now())
        if again { await inspectInputRequest(item) }
    }

    func respond(to item: PersonalAgentInputRequest, with result: DotsInputResult) async {
        guard let agent = selected, let reader = client, isShown(item, agent: agent, generation: generation),
              !item.lapseIfDue(at: now()), item.phase == .answerable, item.offers(result) else { return }
        if item.isSecureForm, result.action != .accept { item.clearInput() }
        let current = generation, key = item.key
        item.isSending = true
        item.attempt = nil
        defer {
            item.isSending = false
            if item.isSecureForm, item.phase != .answerable { item.clearInput() }
            item.lapseIfDue(at: now())
        }
        do {
            if try await inJournal({ try $0.record(for: key) }) != nil { await readHistory(item); return }
        } catch { item.settle(.unreadable); item.attempt = .storage; return }
        let inspection: DotsRequestInspection
        do { inspection = try await reader.inspectRequest(in: item.messageID, for: agent) }
        catch {
            endsLogin(error, generation: current, provider: agent.provider)
            guard isShown(item, agent: agent, generation: current) else { return }
            item.attempt = .notSent(error as? PersonalAgentFailure ?? .network)
            return
        }
        guard isShown(item, agent: agent, generation: current) else { return }
        item.inspection = inspection
        guard inspection.matches(item.request), inspection.isAnswerable, let fingerprint = inspection.fingerprint else { return }
        guard item.offers(result) else { return }
        if let deadline = item.deadline, now() >= deadline {
            item.isSending = false
            item.lapseIfDue(at: now())
            return
        }
        do {
            guard try await inJournal({ try $0.claim(key) }) else { await readHistory(item); return }
        } catch { item.attempt = .storage; return }
        item.settle(.claimed)
        guard isShown(item, agent: agent, generation: current), !Task.isCancelled else {
            if (try? await inJournal({ try $0.release(key) })) != nil { item.settle(.none) }
            return
        }
        do {
            let outcome = try await reader.respond(result, fingerprint: fingerprint, in: item.messageID, for: agent)
            guard outcome == .applied else {
                if isShown(item, agent: agent, generation: current) {
                    item.attempt = .uncertain
                    item.isSending = false
                    await inspectInputRequest(item)
                }
                return
            }
            let ack = DotsResponseAcknowledgement(fingerprint: fingerprint, action: result.action.rawValue,
                                                  persist: result.persist?.rawValue)
            if isShown(item, agent: agent, generation: current) { item.applied = result.action }
            if (try? await inJournal({ try $0.acknowledge(key, ack) })) != nil, isShown(item, agent: agent, generation: current) {
                item.settle(.acknowledged(ack))
            }
            item.clearInput()
        } catch let DotsResponseFailure.notDispatched(failure) {
            if (try? await inJournal({ try $0.release(key) })) != nil, isShown(item, agent: agent, generation: current) {
                item.settle(.none)
            }
            if isShown(item, agent: agent, generation: current) { item.attempt = .notSent(failure) }
            endsLogin(failure, generation: current, provider: agent.provider)
        } catch {
            if isShown(item, agent: agent, generation: current) { item.attempt = .uncertain }
            if case let DotsResponseFailure.uncertain(failure) = error { endsLogin(failure, generation: current, provider: agent.provider) }
        }
    }

    func isAnswered(_ question: PersonalAgentMessage, in state: PersonalAgentConversation) -> Bool {
        if DotsOptionPicker(metadata: question.metadata)?.selected != nil { return true }
        if state.optionReply.pending?.replyToMessageID == question.id { return true }
        return state.visibleMessages.contains {
            !$0.isDeleted && $0.replyToMessageID == question.id && DotsOptionPicker.selection($0.metadata) != nil
        } || !state.replies.optionAnswers(to: question.id).isEmpty
    }

    func chooseOption(_ index: Int, in messageID: String) async {
        guard let agent = selected, let state = conversation, state.optionReply.pending == nil,
              !state.optionReply.isSending, !state.optionReply.storageFailed,
              let shown = state.messages.first(where: { $0.id == messageID }) ?? state.replies.message(messageID),
              let shownPicker = DotsOptionPicker(metadata: shown.metadata), shownPicker.options.indices.contains(index)
        else { return }
        let reply = state.optionReply
        let current = generation
        reply.isSending = true
        reply.problem = nil
        reply.question = messageID
        defer { reply.isSending = false }
        let thread = threadScope(of: messageID, in: state)
        guard let read = await readQuestion(messageID, thread: thread, in: state, agent: agent) else {
            if current == generation { reply.problem = .unchecked }
            return
        }
        guard let picker = openQuestion(read.question, index: index, text: shownPicker.options[index], among: read.related) else {
            reply.problem = .changed
            return
        }
        var submission = PersonalAgentSubmission(text: picker.options[index])
        submission.replyToMessageID = messageID
        submission.optionSelection = index
        guard reply.prepare(submission, threadRootID: thread) else { reply.problem = .failure(.draftStorage); return }
        reconcileReplies(state)
        await deliverOptionReply(submission, retry: false, agent: agent, state: state)
    }

    private func threadScope(of messageID: String, in state: PersonalAgentConversation) -> String? {
        let root = state.replies.rootOf(messageID)
        if root != state.replies.canonical(messageID) { return root }
        return state.replies.hasReplies(root) ? root : nil
    }

    private func readQuestion(_ messageID: String, thread: String?, in state: PersonalAgentConversation,
                              agent: PersonalAgent) async -> (question: PersonalAgentMessage?, related: [PersonalAgentMessage])? {
        let current = generation
        var question: PersonalAgentMessage?
        var related = state.sentMessages
        if thread == nil || state.messages.contains(where: { $0.id == messageID }) {
            guard await refreshDisplayedRange(), current == generation, selectedID == agent.id, conversation === state else { return nil }
            question = state.messages.first { $0.id == messageID }
            related = state.visibleMessages
        }
        if let thread {
            guard let read = await readThread(thread, until: messageID), current == generation,
                  selectedID == agent.id, conversation === state else { return nil }
            question = question ?? read.first { $0.id == messageID }
            related += read
        }
        return (question, related)
    }

    func retryOptionReply() async {
        guard let agent = selected, let state = conversation, let submission = state.optionReply.pending,
              let messageID = submission.replyToMessageID, let index = submission.optionSelection,
              !state.optionReply.isSending else { return }
        let reply = state.optionReply
        let current = generation
        reply.isSending = true
        defer { reply.isSending = false }
        let thread = reply.threadRootID ?? threadScope(of: messageID, in: state)
        guard let read = await readQuestion(messageID, thread: thread, in: state, agent: agent) else {
            if current == generation { reply.problem = .unchecked }
            return
        }
        guard reply.pending == submission else { return }
        guard openQuestion(read.question, index: index, text: submission.text, among: read.related) != nil else {
            reply.problem = .changed
            return
        }
        await deliverOptionReply(submission, retry: true, agent: agent, state: state)
    }

    private func openQuestion(_ question: PersonalAgentMessage?, index: Int, text: String,
                              among related: [PersonalAgentMessage]) -> DotsOptionPicker? {
        guard let question, !question.isDeleted,
              question.author == .agent, let picker = DotsOptionPicker(metadata: question.metadata),
              picker.selected == nil, picker.options.indices.contains(index), picker.options[index] == text,
              !related.contains(where: {
                  !$0.isDeleted && $0.replyToMessageID == question.id && DotsOptionPicker.selection($0.metadata) != nil
              }) else { return nil }
        return picker
    }

    private func deliverOptionReply(_ submission: PersonalAgentSubmission, retry: Bool, agent: PersonalAgent,
                                    state: PersonalAgentConversation) async {
        guard let reader = client else { return }
        let current = generation
        let epoch = state.replies.beginRead()
        do {
            let message = try await reader.send(submission, to: agent)
            state.optionReply.accepted(submission.requestID)
            if current == generation {
                state.sentMessages = DotsProjection.merge(state.sentMessages, with: [message], older: false)
                state.replies.noteSent(message, epoch: epoch)
                reconcileReplies(state)
                if selectedID == agent.id { await refreshConversation() }
            }
        } catch {
            let failure = error as? PersonalAgentFailure ?? .deliveryUnknown
            if state.optionReply.pending?.requestID == submission.requestID { state.optionReply.failed(failure, retry: retry) }
            endsLogin(failure, generation: current, provider: agent.provider)
        }
    }

    private func refreshDisplayedRange() async -> Bool {
        for _ in 0..<100 {
            guard conversation?.isLoading == true else { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await refreshConversation()
    }

    private func endsLogin(_ error: Error, generation started: Int, provider: PersonalAgentProviderID) {
        let failure = error as? PersonalAgentFailure
        guard started == generation, failure == .accountChanged || failure == .signInRequired else { return }
        accept(failure!, provider: provider)
    }
}
