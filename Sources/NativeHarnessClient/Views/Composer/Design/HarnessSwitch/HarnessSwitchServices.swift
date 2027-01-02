import SwiftUI

@MainActor
struct HarnessSwitchServices {
    let state: HarnessHandoffState
    let choices: [HarnessSwitchChoice]
    let marks: [HarnessSwitchMark]
    var placed: [String: HarnessSwitchMark]?
    var choose: @MainActor (HarnessKind) async -> Void = { _ in }
    var fix: (@MainActor (HarnessKind) -> Void)?
    var manage: (@MainActor () -> Void)?
    var setMode: @MainActor (HarnessSwitchContextMode) -> Task<Void, Never> = { _ in Task {} }
    var keep: @MainActor () async -> Void = {}
    var undo: @MainActor () async -> Void = {}
    var cancelPlan: @MainActor () -> Void = {}
    var reading: @MainActor (HarnessSwitchMark?) -> HandoffReading? = { _ in nil }

    static func readOnly(_ record: SessionRecord) -> HarnessSwitchServices {
        HarnessSwitchServices(state: .make(record: record, planned: nil), choices: [],
                              marks: HarnessSwitchMark.marks(in: record.sessionChain))
    }

    static func make(model: AppModel, session: SessionRecord, openAccounts: @escaping @MainActor (HarnessKind) -> Void,
                     manage: (@MainActor () -> Void)?) -> HarnessSwitchServices {
        let id = session.id
        let record = model.store.session(id) ?? session
        let draft = model.composerDrafts.tasks.draft(for: id)
        let state = HarnessHandoffState.make(
            record: record, planned: draft.plannedSwitch,
            negotiatedImageInput: model.providerCapabilitiesBySessionID[id]?.acceptsImageInput)
        let choices = model.harnessSwitchChoices(for: record, state: state)
        let report: @MainActor (any Error) -> Void = { error in draft.notice = error.localizedDescription }
        return HarnessSwitchServices(
            state: state, choices: choices, marks: HarnessSwitchMark.marks(in: record.sessionChain),
            choose: { harness in
                do { try await model.chooseHarnessForNextMessage(harness, in: id) } catch { report(error) }
            },
            fix: openAccounts, manage: manage,
            setMode: { mode in
                let change = model.chooseHarnessSwitchMode(mode, for: id)
                return Task { do { try await change.value } catch { report(error) } }
            },
            keep: { await model.keepHarnessSwitch(id) },
            undo: { await model.undoHarnessSwitch(id) },
            cancelPlan: { model.endPlannedHarnessSwitch(id) })
    }
}

extension EnvironmentValues {
    @Entry var harnessSwitch: HarnessSwitchServices?
}
