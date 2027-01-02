import Foundation
import WinUI
import YardletRemote

@MainActor
final class RemoteHarnessSwitch {
    struct State: Equatable {
        var handoff: HarnessHandoffState
        var choices: [HarnessSwitchChoice]
        var switchID: String?
        var wireMode: String?

        var key: String { "\(switchID ?? "") \(wireMode ?? "")" }
    }

    typealias Act = @MainActor (RemoteHostModel, String, RemoteHarnessSwitchState?) async -> Bool

    struct Wish {
        let word: String
        let act: Act
    }

    struct Wishes {
        private var asking: [String: String] = [:]
        private var waiting: [String: Wish] = [:]

        mutating func takes(_ wish: Wish, of id: String) -> Bool {
            guard let now = asking[id] else {
                asking[id] = wish.word
                return true
            }
            waiting[id] = now == wish.word ? nil : wish
            return false
        }

        mutating func next(after id: String) -> Wish? {
            asking[id] = nil
            return waiting.removeValue(forKey: id)
        }
    }

    let header = DesignSwitchHeader()
    var say: @MainActor (String) -> Void = { _ in }
    private let model: RemoteHostModel
    private let drafts: RemoteComposerDrafts
    private let harnessesHere: @MainActor () -> Set<HarnessKind>
    private let log: QAEventLog
    private var taskID: String?
    private var state: State?
    private var wishes = Wishes()

    init(model: RemoteHostModel, drafts: RemoteComposerDrafts, harnessesHere: @escaping @MainActor () -> Set<HarnessKind>,
         log: QAEventLog) {
        self.model = model
        self.drafts = drafts
        self.harnessesHere = harnessesHere
        self.log = log
        header.cancel = { [weak self] in self?.cancel() }
        header.preview = { [weak self] in self?.showPreview() }
        header.keep = { [weak self] in
            await self?.answer("kept") { await $0.switchHarness($1, .resolve(.keep, switchID: $2)) }
        }
        header.undo = { [weak self] in
            await self?.answer("undone") { [drafts] in await $0.undoHarnessSwitch($1, $2, into: drafts.draft(for: $1)) }
        }
    }

    func read(_ taskID: String) -> State? {
        guard NewDesign.shows(.harnessSwitch), let state = model.harnessSwitchState(taskID) else { return nil }
        return State(handoff: HarnessHandoffState(state),
                     choices: HarnessSwitchChoice.remote(state.choices, host: model.name, here: harnessesHere()),
                     switchID: state.id, wireMode: state.carry?.mode)
    }

    func show(_ next: State?, of id: String?) {
        let before = id == taskID ? state : nil
        taskID = id
        state = next
        header.show(next?.handoff)
        guard let next, let before else { return }
        let news = DesignSwitchHeader.news(next.handoff, after: before.handoff)
        if let line = news.line { log.write("remote \(line)") }
        if let words = news.words { say(words) }
    }

    var picker: DesignPickerSwitch? {
        guard let taskID, let state = read(taskID) else { return nil }
        var picker = DesignPickerSwitch(choices: state.choices, handoff: state.handoff)
        picker.choose = { [weak self] in self?.choose($0) }
        return picker
    }

    private func choose(_ harness: HarnessKind) {
        ask("chosen \(harness.rawValue)") { model, id, state in
            guard state?.isAlready(on: harness) != true else { return false }
            return await model.switchHarness(id, .choose(harness: harness.rawValue)).ok
        }
    }

    private func cancel() {
        ask("cancelled") { model, id, state in
            guard let switchID = state?.id else { return false }
            return await model.switchHarness(id, .cancel(switchID: switchID)).ok
        }
    }

    private func ask(_ word: String, _ act: @escaping Act) {
        guard let id = taskID else { return }
        ask(Wish(word: word, act: act), of: id)
    }

    private func ask(_ wish: Wish, of id: String) {
        guard wishes.takes(wish, of: id) else { return }
        Task {
            if await wish.act(model, id, model.harnessSwitchState(id)) { log.write("remote harness switch: \(wish.word)") }
            if let next = wishes.next(after: id) { ask(next, of: id) }
        }
    }

    private func answer(_ word: String, _ act: @MainActor (RemoteHostModel, String, String) async -> Void) async {
        guard let id = taskID, let switchID = state?.switchID else { return }
        await act(model, id, switchID)
        log.write("remote harness switch: \(word)")
    }

    private func showPreview() {
        guard let id = taskID, let state, state.handoff.stage == .prepared, let switchID = state.switchID else { return }
        let model = model, log = log
        let content: @MainActor () -> DesignHandoffDialog.Content? = { [weak self] in
            guard let now = self?.read(id), now.switchID == switchID, now.handoff.stage == .prepared else { return nil }
            let reading = HandoffReading(key: now.key) {
                await model.readHandoff(id, switchID: switchID, mode: now.wireMode).map(HandoffReading.Words.init)
            }
            return .init(notes: now.handoff.notes, mode: now.handoff.carry == nil ? nil : now.handoff.mode, reading: reading)
        }
        log.write("remote harness switch: preview shown")
        DesignHandoffDialog(title: L10n.format("What %@ receives", state.handoff.target.displayName), content: content) { mode in
            guard let wanted = RemoteHarnessSwitchMode(rawValue: mode.rawValue) else { return }
            guard await model.switchHarness(id, .setMode(wanted, switchID: switchID)).ok else { return }
            log.write("remote harness switch: mode \(mode.rawValue)")
        }.show(over: header.view)
    }
}

extension DesignHandoffDialog {
    convenience init(of mark: HarnessSwitchMark, in taskID: String, on model: RemoteHostModel) {
        let reading = HandoffReading(key: mark.id) {
            await model.readHandoff(taskID, markID: mark.id).map(HandoffReading.Words.init)
        }
        self.init(of: mark) { .init(reading: reading) }
    }
}

extension RemoteHarnessSwitchState {
    func isAlready(on harness: HarnessKind) -> Bool {
        stage != RemoteHarnessSwitchStage.planned && choice(of: harness)?.current == true
    }
}

private extension HandoffReading.Words {
    init(_ preview: RemoteHarnessSwitchPreview) {
        self.init(text: preview.text, isCut: preview.truncated == true)
    }
}
