import Foundation
import YardletRemote

extension RemoteHostModel {
    var showsHarnessSwitch: Bool { NewDesign.isOn && offersHarnessSwitch }

    func harnessSwitchState(_ taskID: String) -> RemoteHarnessSwitchState? {
        showsHarnessSwitch ? composerStates[taskID]?.harnessSwitch : nil
    }

    func holdsHarnessSwitch(_ taskID: String) -> Bool {
        composerStates[taskID]?.harnessSwitch.map { $0.stage != RemoteHarnessSwitchStage.none } ?? false
    }

    func goesToSameHarness(_ request: RemoteRequest) async -> Bool {
        guard case let .sendMessage(taskID, _, _, _, _, _) = request, offersHarnessSwitch else { return true }
        guard await readComposerState(taskID) != nil else { return false }
        return !holdsHarnessSwitch(taskID)
    }

    func letGoOfHarnessSwitches(isOver: Bool) {
        for taskID in composerStates.keys where composerStates[taskID]?.harnessSwitch != nil {
            composerStates[taskID]?.harnessSwitch = nil
        }
        if isOver { stopOfferingHarnessSwitch() }
    }

    @discardableResult
    func switchHarness(_ taskID: String, _ action: RemoteHarnessSwitchAction) async -> RemoteResponse {
        let request = RemoteRequest.harnessSwitch(taskID: taskID, action)
        let reply = await response(to: request)
        guard reply.ok else {
            refuse(request, reply.error)
            if isConnected { _ = await readComposerState(taskID) }
            return reply
        }
        commandError = nil
        if let state = reply.composerState, conversations[taskID] != nil { composerStates[taskID] = state }
        return reply
    }

    func undoHarnessSwitch(_ taskID: String, _ switchID: String, into draft: TaskComposerDraft) async {
        let reply = await switchHarness(taskID, .resolve(.undo, switchID: switchID))
        guard let message = reply.returnedMessage, !message.isEmpty else { return }
        let hasWords = !draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard !hasWords || (draft.editState == nil && !draft.isBashMode) else { return }
        draft.text = hasWords ? "\(message)\n\n\(draft.text)" : message
    }

    func readHandoff(_ taskID: String, switchID: String, mode: String?) async -> RemoteHarnessSwitchPreview? {
        await readHandoff(taskID, .readPreview(switchID: switchID)) { $0.id == switchID && $0.mode == mode }
    }

    func readHandoff(_ taskID: String, markID: String) async -> RemoteHarnessSwitchPreview? {
        await readHandoff(taskID, .readMark(markID: markID)) { $0.id == markID }
    }

    private func readHandoff(_ taskID: String, _ action: RemoteHarnessSwitchAction,
                             answers: (RemoteHarnessSwitchPreview) -> Bool) async -> RemoteHarnessSwitchPreview? {
        guard isConnected else { return nil }
        let reply = await response(to: .harnessSwitch(taskID: taskID, action))
        guard reply.ok, let preview = reply.switchPreview, answers(preview) else { return nil }
        return preview
    }
}
