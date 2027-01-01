import Foundation
import WinUI

@MainActor
final class TaskHarnessSwitch {
    struct State: Equatable {
        var handoff: HarnessHandoffState
        var choices: [HarnessSwitchChoice]
    }

    let header = DesignSwitchHeader()
    var openAccounts: @MainActor (HarnessKind) -> Void = { _ in }
    var say: @MainActor (String) -> Void = { _ in }
    private let model: AppModel
    private let log: QAEventLog
    private var taskID: SessionRecord.ID?
    private var state: State?
    private var choosingID: SessionRecord.ID?

    init(model: AppModel, log: QAEventLog) {
        self.model = model
        self.log = log
        header.cancel = { [weak self] in self?.cancelPlan() }
        header.preview = { [weak self] in self?.showPreview() }
        header.keep = { [weak self] in await self?.answer("kept") { await $0.keepHarnessSwitch($1) } }
        header.undo = { [weak self] in await self?.answer("undone") { await $0.undoHarnessSwitch($1) } }
    }

    static func part(_ model: AppModel, log: QAEventLog, in place: TaskComposer.Place) -> TaskHarnessSwitch? {
        place != .sideChat && NewDesign.shows(.harnessSwitch) ? TaskHarnessSwitch(model: model, log: log) : nil
    }

    func read(_ record: SessionRecord) -> State {
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        let handoff = Self.handoff(of: record, planned: draft.plannedSwitch, in: model)
        return State(handoff: handoff, choices: model.harnessSwitchChoices(for: record, state: handoff))
    }

    private static func handoff(of record: SessionRecord, planned: HarnessKind?, in model: AppModel) -> HarnessHandoffState {
        HarnessHandoffState.make(record: record, planned: planned,
                                 negotiatedImageInput: model.providerCapabilitiesBySessionID[record.id]?.acceptsImageInput)
    }

    func show(_ next: State?, of id: SessionRecord.ID?) {
        let before = id == taskID ? state : nil
        taskID = id
        state = next
        header.show(next?.handoff)
        if let next, let before { tell(next.handoff, after: before.handoff) }
    }

    private func isStarting(_ id: SessionRecord.ID) -> Bool {
        model.composerDrafts.tasks.existingDraft(for: id)?.startsPlannedSwitch == true
    }

    private func tell(_ next: HarnessHandoffState, after before: HarnessHandoffState) {
        guard next.stage != before.stage || next.target != before.target else { return }
        switch next.stage {
        case .planned:
            log.write("harness switch: planned \(next.target.rawValue)")
            say(next.pickerNote ?? "")
        case .prepared:
            log.write("harness switch: prepared \(next.target.rawValue)")
            say(next.pickerNote ?? "")
        case .uncertain: say(next.deliveryTitle)
        case .none, .sending, .deliveredWithoutReply: break
        }
    }

    var picker: DesignPickerSwitch? {
        guard let id = taskID, let record = model.store.session(id) else { return nil }
        let state = read(record)
        var picker = DesignPickerSwitch(choices: state.choices, handoff: state.handoff)
        picker.choose = { [weak self] in self?.choose($0) }
        picker.fix = { [weak self] in self?.openAccounts($0) }
        return picker
    }

    private func choose(_ harness: HarnessKind) {
        guard let id = taskID, choosingID != id, !isStarting(id) else { return }
        choosingID = id
        let model = model, before = state?.handoff.stage
        Task {
            do {
                try await model.chooseHarnessForNextMessage(harness, in: id)
                if before == .planned || before == .prepared, stage(of: id) == HarnessHandoffState.Stage.none {
                    log.write("harness switch: cancelled")
                }
            } catch {
                model.composerDrafts.tasks.draft(for: id).notice = error.localizedDescription
            }
            if choosingID == id { choosingID = nil }
        }
    }

    private func stage(of id: SessionRecord.ID) -> HarnessHandoffState.Stage? {
        model.store.session(id).map { read($0).handoff.stage }
    }

    private func cancelPlan() {
        guard let id = taskID, !isStarting(id) else { return }
        model.endPlannedHarnessSwitch(id)
        log.write("harness switch: cancelled")
    }

    private func answer(_ word: String, _ act: @MainActor (AppModel, SessionRecord.ID) async -> Void) async {
        guard let id = taskID else { return }
        await act(model, id)
        log.write("harness switch: \(word)")
    }

    private func showPreview() {
        guard let id = taskID, let state, state.handoff.stage == .prepared else { return }
        let model = model, log = log
        let content: @MainActor () -> DesignHandoffDialog.Content? = {
            guard let record = model.store.session(id) else { return nil }
            let handoff = Self.handoff(of: record, planned: nil, in: model)
            guard handoff.stage == .prepared else { return nil }
            return .init(text: handoff.context, notes: handoff.notes, mode: handoff.carry == nil ? nil : handoff.mode)
        }
        log.write("harness switch: preview shown")
        DesignHandoffDialog(title: L10n.format("What %@ receives", state.handoff.target.displayName), content: content) { mode in
            do {
                try await model.chooseHarnessSwitchMode(mode, for: id).value
                log.write("harness switch: mode \(mode.rawValue)")
            } catch {
                model.composerDrafts.tasks.draft(for: id).notice = error.localizedDescription
            }
        }.show(over: header.view)
    }
}
