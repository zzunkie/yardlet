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
