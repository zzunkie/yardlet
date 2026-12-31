import Foundation

extension AppModel {
    var fileRewind: FileRewindCenter? {
        transcriptSnapshots.fileRewind
    }

    func fileRewindTurnStarted(_ id: UUID, replacesStaleTurn: Bool) {
        guard NewDesign.isOn, let rewind = fileRewind, let session = store.sessions.first(where: { $0.id == id }) else { return }
        if replacesStaleTurn { rewind.cancelTurn(taskID: id) }
        let finished = codexPresentationBySessionID[id]?.thread?.turns.last(where: { $0.status.isTerminal })?.id
        rewind.turnStarted(taskID: id, workspace: session.workspaceURL, after: finished)
    }

    func fileRewindTurnDidNotStart(_ id: UUID) {
        fileRewind?.cancelTurn(taskID: id)
    }

    func noteFileActivity(_ payload: HarnessEventPayload, in id: UUID) {
        switch payload {
        case .activityStarted, .activityUpdated, .activityCompleted:
            if fileRewind?.wantsFileActivity(of: id) == true { fileRewind?.fileActivity(taskID: id) }
        default: break
        }
    }

    func noteFileActivity(_ state: CodexTaskState, in id: UUID) {
        guard let rewind = fileRewind, rewind.wantsFileActivity(of: id), let turns = state.thread?.turns else { return }
        let before = rewind.harnessTurnBefore(id)
        let firstNew = before.map { before in turns.lastIndex { $0.id == before }.map { $0 + 1 } ?? turns.endIndex } ?? 0
        let touches = turns.indices.contains { index in
            guard index >= firstNew || turns[index].status == .inProgress else { return false }
            return turns[index].items.contains { item in
                guard item.lifecycle != .historical else { return false }
                switch item.content {
                case .commandExecution, .fileChange, .mcpToolCall, .dynamicToolCall: return true
                default: return false
                }
            }
        }
        if touches { rewind.fileActivity(taskID: id) }
    }
}

extension AppModel {
    func fileRewindRoute(for session: SessionRecord) -> FileRewindRoute {
        FileRewindCenter.route(harnessRewindsFiles: session.harness == .claudeCode && session.providerSessionID != nil)
    }

    func taskFileRewindActions(for session: SessionRecord) -> TaskFileRewindActions? {
        guard NewDesign.isOn, let rewind = fileRewind else { return nil }
        return TaskFileRewindActions(
            taskID: session.id, center: rewind,
            isIdle: session.status != .running && session.status != .waitingForApproval,
            review: { try await self.reviewFileRewind(in: session) },
            reviewReapply: { try await self.reviewFileReapply($0, in: session) },
            apply: { try await self.applyFileRewind($0, selecting: $1) })
    }

    func reviewFileRewind(in source: SessionRecord) async throws -> FileRewindReview {
        guard let rewind = fileRewind, let session = idleSession(source) else { throw FileRewindError.unavailable }
        await rewind.refresh(session.id)
        guard let turn = rewind.state(of: session.id).turn, !turn.changes.isEmpty else { throw FileRewindError.unavailable }
        switch fileRewindRoute(for: session) {
        case .snapshot:
            return FileRewindReview(try await rewind.previewRewind(taskID: session.id, from: turn.id))
        case .harness:
            guard let point = try await loadClaudeFilePoints(in: session).last else { throw FileRewindError.unavailable }
            let preview = try await previewClaudeFiles(pointID: point.id, in: session)
            guard preview.result.canRewind else {
                throw HarnessAdapterError.capabilityUnavailable(preview.result.error ?? L10n.string("File restore is unavailable."))
            }
            return FileRewindReview(harness: preview, taskID: session.id, turn: turn, workspace: session.workspaceURL)
        }
    }

    func reviewFileReapply(_ recordID: UUID, in source: SessionRecord) async throws -> FileRewindReview {
        guard let rewind = fileRewind, let session = idleSession(source) else { throw FileRewindError.unavailable }
        return FileRewindReview(try await rewind.previewReapply(taskID: session.id, recordID: recordID))
    }

    func applyFileRewind(_ review: FileRewindReview, selecting selection: Set<String>) async throws -> FileRewindOutcome {
        guard let rewind = fileRewind else { throw FileRewindError.unavailable }
        switch review.source {
        case let .snapshot(preview):
            return try await rewind.apply(preview, selecting: selection)
        case let .harness(preview, turnIDs, root, paths):
            let before = try await rewind.currentStates(of: paths, root: root)
            let result = try await restoreClaudeFiles(preview)
            guard result.canRewind else {
                throw HarnessAdapterError.capabilityUnavailable(result.error ?? L10n.string("File restore is unavailable."))
            }
            return try await rewind.recordHarnessRewind(taskID: review.taskID, turnIDs: turnIDs, root: root, before: before)
        }
    }

    private func idleSession(_ source: SessionRecord) -> SessionRecord? {
        guard let session = store.sessions.first(where: { $0.id == source.id }),
              session.status != .running, session.status != .waitingForApproval else { return nil }
        return session
    }
}
