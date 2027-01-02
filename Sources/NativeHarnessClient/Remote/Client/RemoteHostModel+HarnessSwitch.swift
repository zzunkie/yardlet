import Foundation
import YardletRemote

extension RemoteHostModel {
    var showsHarnessSwitch: Bool { NewDesign.isOn && offersHarnessSwitch }

    func harnessSwitchState(_ taskID: String) -> RemoteHarnessSwitchState? {
        showsHarnessSwitch ? composerStates[taskID]?.harnessSwitch : nil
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
        guard let message = reply.returnedMessage, !message.isEmpty,
              draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        draft.text = message
    }

    func readHandoff(_ taskID: String, _ action: RemoteHarnessSwitchAction) async -> RemoteHarnessSwitchPreview? {
        guard isConnected else { return nil }
        let reply = await response(to: .harnessSwitch(taskID: taskID, action))
        return reply.ok ? reply.switchPreview : nil
    }
}
