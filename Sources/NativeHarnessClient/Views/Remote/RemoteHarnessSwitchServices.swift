import SwiftUI
import YardletRemote

extension EnvironmentValues {
    @Entry var harnessesOnThisComputer: Set<HarnessKind> = []
}

extension HarnessSwitchServices {
    static func remoteMarks(model: RemoteHostModel, conversation: RemoteConversationModel) -> HarnessSwitchServices? {
        guard model.showsHarnessSwitch, !conversation.switchMarks.isEmpty else { return nil }
        let taskID = conversation.taskID
        return HarnessSwitchServices(
            state: HarnessHandoffState(origin: conversation.harness, target: conversation.harness), choices: [], marks: [],
            placed: conversation.switchMarks,
            reading: { mark in
                guard let mark else { return nil }
                return HandoffReading(key: mark.id) {
                    await model.readHandoff(taskID, markID: mark.id).map(HandoffReading.Words.init)
                }
            })
    }

    static func remote(model: RemoteHostModel, taskID: String, draft: TaskComposerDraft,
                       here: Set<HarnessKind>) -> HarnessSwitchServices? {
        guard let state = model.harnessSwitchState(taskID) else { return nil }
        let switchID = state.id ?? ""
        return HarnessSwitchServices(
            state: HarnessHandoffState(state),
            choices: HarnessSwitchChoice.remote(state.choices, host: model.name, here: here), marks: [],
            choose: { harness in await model.switchHarness(taskID, .choose(harness: harness.rawValue)) },
            fix: nil,
            setMode: { mode in
                Task {
                    guard let wanted = RemoteHarnessSwitchMode(rawValue: mode.rawValue) else { return }
                    await model.switchHarness(taskID, .setMode(wanted, switchID: switchID))
                }
            },
            keep: { await model.switchHarness(taskID, .resolve(.keep, switchID: switchID)) },
            undo: { await model.undoHarnessSwitch(taskID, switchID, into: draft) },
            cancelPlan: { Task { await model.switchHarness(taskID, .cancel(switchID: switchID)) } },
            reading: { mark in
                guard mark == nil, state.id != nil else { return nil }
                let mode = state.carry?.mode
                return HandoffReading(key: "\(switchID) \(mode ?? "")") {
                    await model.readHandoff(taskID, switchID: switchID, mode: mode).map(HandoffReading.Words.init)
                }
            })
    }
}

private extension HandoffReading.Words {
    init(_ preview: RemoteHarnessSwitchPreview) {
        self.init(text: preview.text, isCut: preview.truncated == true)
    }
}
