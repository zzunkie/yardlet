import Foundation

@MainActor
protocol BotCallTasks: AnyObject {
    func botCallTaskParties() -> [BotParty]
    func botCallTaskParty(_ reference: String) -> BotParty?
    func botCallContext(ofTask id: String) -> [BotCallLine]
    func botCallDeliver(_ text: String, from sender: BotParty, toTask id: String) async -> String?
    func botCallReply(ofTask id: String) async -> String?
    func botCallLastPersonMessage(ofTask id: String) -> Date?
    func botCallTaskProjects(ofTask id: String) -> [String?]
    func botCallTaskRunsUnasked(_ id: String) -> Bool
    func botCallOtherAIs() -> [BotOtherAI]
    func botCallFolder(ofTask id: String) -> URL?
    func botCallHarness(ofTask id: String) -> String?
}

extension AppModel: BotCallTasks {
    static let botCallTaskLimit = 12
    static let botCallContextTurns = 6

    func botCallTaskParties() -> [BotParty] {
        store.sessions.sorted { $0.updatedAt > $1.updatedAt }.prefix(Self.botCallTaskLimit)
            .map { BotParty.task($0.id.uuidString, name: $0.title.isEmpty ? L10n.string("New task") : $0.title) }
    }

    func botCallTaskProjects(ofTask id: String) -> [String?] {
        guard let session = botCallSession(id) else { return [] }
        guard let project = project(for: session) else { return [session.workspaceURL.nativePath] }
        return [project.name, project.id.uuidString] + project.roots.map(\.nativePath)
    }

    func botCallOtherAIs() -> [BotOtherAI] {
        runtimeSelections.newTaskDescriptors.map { descriptor in
            let model = store.sessions.filter { $0.harness == descriptor.id }.sorted { $0.updatedAt > $1.updatedAt }
                .lazy.compactMap { Self.modelOption($0.providerOptions, harness: descriptor.id) }.first
            return BotOtherAI(harnessID: descriptor.id.rawValue, name: descriptor.shortName,
                              model: model.map { HarnessModelCatalogStore.modelName($0, harness: descriptor.id) })
        }
    }

    func botCallFolder(ofTask id: String) -> URL? {
        botCallSession(id)?.workspaceURL
    }

    func botCallHarness(ofTask id: String) -> String? {
        botCallSession(id)?.harness.rawValue
    }

    func botCallTaskRunsUnasked(_ id: String) -> Bool {
        guard let session = botCallSession(id) else { return true }
        return sessionToolPermission(of: session) == .elevated
    }

    func botCallTaskParty(_ reference: String) -> BotParty? {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        let found = UUID(uuidString: reference).flatMap { id in store.sessions.first { $0.id == id } }
            ?? store.sessions.first { $0.title.caseInsensitiveCompare(reference) == .orderedSame }
        return found.map { BotParty.task($0.id.uuidString, name: $0.title) }
    }

    func botCallContext(ofTask id: String) -> [BotCallLine] {
        guard let session = botCallSession(id) else { return [] }
        let presentation = sessionToolPresentation(of: session) { ids in
            max(0, ids.count - Self.botCallContextTurns)..<ids.count
        }
        let name = session.title.isEmpty ? session.harness.rawValue : session.title
        return presentation.turns.suffix(Self.botCallContextTurns).flatMap { turn -> [BotCallLine] in
            var lines: [BotCallLine] = []
            for item in turn.prompt where item.isPersonMessage {
                if case let .userMessage(text, _) = item.kind, !text.isEmpty {
                    lines.append(BotCallLine(speaker: "The person", text: text))
                }
            }
            if let answer = ConversationTurnLayout.answerText(turn.work + turn.answers), !answer.isEmpty {
                lines.append(BotCallLine(speaker: name, text: answer))
            }
            return lines
        }
    }

    func botCallDeliver(_ text: String, from sender: BotParty, toTask id: String) async -> String? {
        guard let target = botCallSession(id) else { return "that task no longer exists." }
        let message = TaskMessage(senderID: sender.id, senderName: sender.name, body: text)
        switch await deliverTaskMessage(message, to: target) {
        case let .undelivered(reason): return reason
        case .delivered, .steered, .queued, .afterStart, .afterReset, .afterAccountMove: return nil
        }
    }

    func botCallReply(ofTask id: String) async -> String? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        let clock = ContinuousClock()
        let started = clock.now
        while let session = botCallSession(id), !Self.isWorking(session), clock.now - started < .seconds(5) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard await waitForTurnToEnd(uuid, timeout: .seconds(30 * 60)), let session = botCallSession(id) else { return nil }
        let presentation = sessionToolPresentation(of: session) { ids in max(0, ids.count - 1)..<ids.count }
        return Self.latestReply(in: presentation)
    }

    func botCallLastPersonMessage(ofTask id: String) -> Date? {
        guard let session = botCallSession(id) else { return nil }
        let presentation = sessionToolPresentation(of: session) { ids in max(0, ids.count - 1)..<ids.count }
        guard let turn = presentation.turns.last, turn.prompt.contains(where: \.isPersonMessage) else { return nil }
        return turn.timing.startedAt
    }

    func sessionToolSender(_ callerID: UUID) -> (taskID: String, title: String)? {
        guard let caller = sessionToolCaller(callerID), caller.externalClient == nil else { return nil }
        return (caller.hostTaskID.uuidString, caller.title)
    }

    func unreadCalls(for sessionID: UUID, before text: String) -> TaskCallContext? {
        guard !QueuedFollowUp.isNotFromPerson(text) else { return nil }
        let calls = agentTools?.unreadCallContext(for: sessionID)
        guard let rewind = fileRewind?.nextTurnContext(for: sessionID) else { return calls }
        var context = calls ?? TaskCallContext(taskID: sessionID.uuidString, envelope: rewind.envelope, ids: [])
        if calls != nil { context.envelope.sections += rewind.envelope.sections }
        context.fileRewindNotices = rewind.count
        return context
    }

    func callsWereRead(_ calls: TaskCallContext?) {
        guard let calls else { return }
        if !calls.ids.isEmpty || calls.fileRewindNotices == 0 { agentTools?.callsWereRead(calls) }
        if let taskID = UUID(uuidString: calls.taskID) {
            fileRewind?.noteNextTurnContextDelivered(calls.fileRewindNotices, for: taskID)
        }
    }

    private func botCallSession(_ id: String) -> SessionRecord? {
        UUID(uuidString: id).flatMap { uuid in store.sessions.first { $0.id == uuid } }
    }
}

struct TaskCallContext: Equatable, Sendable {
    var taskID: String
    var envelope: YardletContextEnvelope
    var ids: [String]
    var fileRewindNotices = 0

    func attached(to draft: CodexComposerDraft) -> CodexComposerDraft {
        CodexComposerDraft(inputs: [.text(envelope.text)] + draft.inputs)
    }
}

extension QueuedFollowUp {
    func withCalls(_ calls: TaskCallContext?) -> QueuedFollowUp {
        guard let calls else { return self }
        var item = self
        item.draft = calls.attached(to: draft)
        return item
    }
}
