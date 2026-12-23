import Foundation

extension AppModel {
    func railAgentRuns(hostedBy taskID: UUID) -> [SessionRailAgents.Run] {
        sessionTools.runs(hostedBy: taskID).map(SessionRailAgents.Run.init)
    }

    func railChildTasks(of taskID: UUID) -> [SessionRailAgents.Child] {
        store.sessions.filter { $0.parentTaskID == taskID }.map { child in
            SessionRailAgents.Child(child, wait: railChildWait(child), isQueued: sessionTools.isQueued(child.id))
        }
    }

    func railChildWait(_ child: SessionRecord) -> SessionRailAgents.Wait? {
        let attention = TaskAttentionProjection.waitingRequest(of: child, detail: taskAttentionDetails[child.id])
        let waitsOnRequest = attention != nil || sessionToolWaitsForPerson(in: child.id)
        var questions: [CodexAsyncQuestion] = []
        if child.harness == .codex, followUps.queue(for: child.id).isEmpty,
           let turn = codexPresentationBySessionID[child.id]?.thread?.turns.last {
            questions = CodexQuestionSkips.shared.unskipped(
                turn.status.isTerminal ? CodexConversationProjection.questionsToAnswer(in: turn)
                    : CodexConversationProjection.pendingQuestions(in: turn))
        }
        guard waitsOnRequest || !questions.isEmpty else { return nil }
        let pending = waitsOnRequest
            ? (sessionToolPresentation(of: child) { $0.indices.suffix(1) }.turns.last?.requests ?? []) : []
        return SessionRailAgents.Wait(requests: pending + heldRequests(in: child.id), questions: questions,
                                      attention: attention)
    }

    func keptAgentRun(_ id: UUID, hostTaskID: UUID) -> KeptAgentRun? {
        sessionTools.keptRun(id, hostTaskID: hostTaskID)
    }

    func readCodexChildThread(_ threadID: String, of session: SessionRecord) async throws -> CodexTaskState {
        guard session.harness == .codex, !threadID.isEmpty else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
        }
        let reader: (any CodexThreadReading)?
        if let attached = attachedRuntime(for: session.id)?.adapter as? any CodexThreadReading {
            reader = attached
        } else {
            reader = await detachedCodexThreadReader(for: session)
        }
        guard let reader else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
        }
        return try await reader.readThreadPresentation(threadID: threadID, newestTurns: CodexThreadPaging.newestTurns)
    }

    func antigravitySubagents(of session: SessionRecord) async -> [AntigravityConversationStore.Subagent] {
        guard session.harness == .antigravityCLI,
              let conversationID = session.providerSessionID,
              !AntigravityACPOptions.isPrintModePlaceholder(conversationID, localSessionID: session.id) else {
            return []
        }
        let root = ProviderSessionTitlePaths.live().forAccount(session.connection).antigravityRoot
        return await Task.detached(priority: .utility) {
            AntigravityConversationStore(root: root).subagents(of: conversationID)
        }.value
    }

    func readAntigravitySubagent(_ conversationID: String, of session: SessionRecord) async throws -> AntigravityTranscript {
        guard session.harness == .antigravityCLI,
              let parentID = session.providerSessionID,
              !AntigravityACPOptions.isPrintModePlaceholder(parentID, localSessionID: session.id) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
        }
        let root = ProviderSessionTitlePaths.live().forAccount(session.connection).antigravityRoot
        return try await Task.detached(priority: .utility) {
            let store = AntigravityConversationStore(root: root)
            guard store.hasSubagent(conversationID, of: parentID) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
            }
            return try store.readTranscript(conversationID: conversationID)
        }.value
    }

    func readClaudeTaskOutput(_ activity: HarnessActivity, of session: SessionRecord) async -> ClaudeTaskOutputReader.Output? {
        guard session.harness == .claudeCode, let taskID = activity.subtask?.taskID,
              let sessionID = session.providerSessionID else { return nil }
        return await Task.detached(priority: .utility) {
            ClaudeTaskOutputReader().read(taskID: taskID, sessionID: sessionID)
        }.value
    }

    func hasRailWorkToRead(_ session: SessionRecord) -> Bool {
        session.providerSessionID != nil && (session.harness == .codex || session.harness == .antigravityCLI)
    }

    func codexBackgroundTerminals(of session: SessionRecord) async -> [CodexBackgroundTerminal]? {
        guard session.harness == .codex, let runtime = attachedRuntime(for: session.id),
              let controller = runtime.adapter as? any CodexBackgroundTerminalControlling else { return nil }
        return try? await controller.backgroundTerminals(in: runtime.handle)
    }

    func hasNoCodexBackgroundTerminals(_ session: SessionRecord) async -> Bool {
        guard session.harness == .codex, isAttached(session.id) else { return true }
        return await codexBackgroundTerminals(of: session)?.isEmpty == true
    }

    func stopCodexBackgroundTerminal(_ processID: String, of session: SessionRecord) async throws {
        guard let runtime = attachedRuntime(for: session.id),
              let controller = runtime.adapter as? any CodexBackgroundTerminalControlling else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Task control is unavailable."))
        }
        try await controller.terminateBackgroundTerminal(processID: processID, in: runtime.handle)
    }

    func stopAllCodexBackgroundTerminals(of session: SessionRecord) async throws {
        guard let runtime = attachedRuntime(for: session.id),
              let controller = runtime.adapter as? any CodexBackgroundTerminalControlling else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Task control is unavailable."))
        }
        try await controller.cleanBackgroundTerminals(in: runtime.handle)
    }
}
