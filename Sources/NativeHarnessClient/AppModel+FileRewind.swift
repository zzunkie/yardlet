import Foundation

extension AppModel {
    var fileRewind: FileRewindCenter? {
        transcriptSnapshots.fileRewind
    }

    func fileRewindTurnStarted(_ id: UUID, replacesStaleTurn: Bool) {
        guard NewDesign.shows(.fileRewind), let rewind = fileRewind, let session = store.sessions.first(where: { $0.id == id }) else { return }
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
    func fileRewindRoute(for session: SessionRecord, turnStartedAt: Date? = nil) -> FileRewindRoute {
        let ranInThisSession = switch (session.sessionChain, turnStartedAt) {
        case let (chain?, date?):
            chain.entry(atTurnStartedAt: date).map {
                $0.harness == session.harness && $0.providerSessionID == session.providerSessionID
            } ?? false
        default: true
        }
        return FileRewindCenter.route(harnessRewindsFiles: session.harness == .claudeCode && session.providerSessionID != nil
            && ranInThisSession)
    }

    func taskFileRewindActions(for session: SessionRecord) -> TaskFileRewindActions? {
        guard NewDesign.shows(.fileRewind), let rewind = fileRewind else { return nil }
        return TaskFileRewindActions(
            taskID: session.id, center: rewind,
            isIdle: idleSession(session.id) != nil,
            review: { try await self.reviewFileRewind(in: session) },
            reviewReapply: { try await self.reviewFileReapply($0, in: session) },
            apply: { try await self.applyFileRewind($0, selecting: $1) })
    }

    func reviewFileRewind(in source: SessionRecord) async throws -> FileRewindReview {
        guard let rewind = fileRewind, let session = idleSession(source.id) else { throw FileRewindError.unavailable }
        await rewind.refresh(session.id)
        guard let turn = rewind.state(of: session.id).turn, !turn.changes.isEmpty else { throw FileRewindError.unavailable }
        switch fileRewindRoute(for: session, turnStartedAt: turn.startedAt) {
        case .snapshot:
            return FileRewindReview(try await rewind.previewRewind(taskID: session.id, from: turn.id))
        case .harness:
            guard let point = try await loadClaudeFilePoints(in: session).last else { throw FileRewindError.unavailable }
            let preview = try await previewClaudeFiles(pointID: point.id, in: session)
            guard preview.result.canRewind else {
                throw HarnessAdapterError.capabilityUnavailable(HarnessFileRewindResult.refusal(preview.result.error))
            }
            return FileRewindReview(harness: preview, taskID: session.id, turn: turn, workspace: session.workspaceURL)
        }
    }

    func reviewFileReapply(_ recordID: UUID, in source: SessionRecord) async throws -> FileRewindReview {
        guard let rewind = fileRewind, let session = idleSession(source.id) else { throw FileRewindError.unavailable }
        return FileRewindReview(try await rewind.previewReapply(taskID: session.id, recordID: recordID))
    }

    func applyFileRewind(_ review: FileRewindReview, selecting selection: Set<String>) async throws -> FileRewindOutcome {
        guard let rewind = fileRewind, let session = idleSession(review.taskID) else { throw FileRewindError.unavailable }
        switch review.source {
        case let .snapshot(preview):
            guard beginConversationChange(of: session.id) else { throw FileRewindError.unavailable }
            defer { endConversationChange(of: session.id) }
            return try await rewind.apply(preview, selecting: selection)
        case let .harness(preview, turnIDs, root, paths):
            try await requireUnchangedClaudeFiles(preview, in: session, root: root)
            let before = try await rewind.currentStates(of: paths, root: root)
            let result: HarnessFileRewindResult
            do {
                result = try await restoreClaudeFiles(preview)
            } catch HarnessAdapterError.requestRefused(let reason) {
                throw HarnessAdapterError.capabilityUnavailable(HarnessFileRewindResult.refusal(reason))
            }
            guard result.canRewind else {
                throw HarnessAdapterError.capabilityUnavailable(HarnessFileRewindResult.refusal(result.error))
            }
            return try await rewind.recordHarnessRewind(taskID: review.taskID, turnIDs: turnIDs, root: root, before: before)
        }
    }

    private func requireUnchangedClaudeFiles(_ preview: FileRewindPreview, in session: SessionRecord, root: String) async throws {
        let files = preview.result.filesChanged ?? []
        let current = try await Task.detached(priority: .userInitiated) {
            try ClaudeSubagentTranscriptReader.fileFingerprints(files, in: session)
        }.value
        let changed = files.filter { current[$0] != preview.fileFingerprints[$0] }
        guard !changed.isEmpty else { return }
        forgetFileRewindReview(preview.id)
        let rootURL = URL(filePath: root, directoryHint: .isDirectory)
        throw FileRewindError.changedSincePreview(changed.map {
            FileRewindCenter.relativePath(of: $0, workspace: session.workspaceURL, root: rootURL) ?? $0
        })
    }

    private func idleSession(_ id: UUID) -> SessionRecord? {
        guard let session = store.sessions.first(where: { $0.id == id }),
              session.status != .running, session.status != .waitingForApproval,
              fileRewind?.isRunningTurn(of: id) != true,
              !isHeld(session, by: TaskBlocker.holdingOffConversationUse) else { return nil }
        return session
    }
}
