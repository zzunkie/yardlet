import WinUI

@MainActor
struct DesignModelPickerAccount {
    var key: String
    var title: String
    var name: String
    var press: (@MainActor () -> Void)?
    var attach: (@MainActor (Button) -> AnyObject?)?

    var isInteractive: Bool { press != nil || attach != nil }
}

@MainActor
struct DesignPickerSwitch {
    struct Note: Equatable {
        let harness: HarnessKind
        let text: String
    }

    var choices: [HarnessSwitchChoice]
    var note: Note?
    var choose: @MainActor (HarnessKind) -> Void = { _ in }
    var fix: (@MainActor (HarnessKind) -> Void)?

    init(choices: [HarnessSwitchChoice], handoff: HarnessHandoffState) {
        self.choices = choices
        note = handoff.pickerNote.map { Note(harness: handoff.target, text: $0) }
    }
}

@MainActor
struct DesignModelPickerSource {
    var isNewTask = false
    var harnesses: @MainActor () -> [HarnessKind] = { [] }
    var usage: @MainActor (HarnessKind) -> [AccountUsageMetric] = { _ in [] }
    var modelName: @MainActor (HarnessKind, String) -> String? = { _, _ in nil }
    var recents: @MainActor () -> [ModelPickerCombination] = { [] }
    var chooseHarness: @MainActor (HarnessKind) -> Bool = { _ in false }
    var switching: @MainActor () -> DesignPickerSwitch? = { nil }
    var applyRecent: @MainActor (ModelPickerCombination, ComposerModelSlot) -> Bool = { _, _ in false }
    var manageHarnesses: (@MainActor () -> Void)?
    var account: @MainActor (_ leave: @escaping @MainActor () -> Void) -> DesignModelPickerAccount? = { _ in nil }

    func isSwitched(from before: HarnessKind, to next: HarnessKind) -> Bool { !isNewTask && before != next }

    func layout(of slot: ComposerModelSlot, harness: HarnessKind, isLoading: Bool,
                recents: [ModelPickerCombination]) -> ModelPickerLayout {
        let harnesses = isNewTask ? harnesses() : []
        var usage: [HarnessKind: [AccountUsageMetric]] = [:]
        for harness in harnesses { usage[harness] = self.usage(harness) }
        let switching = isNewTask ? nil : switching()
        return ModelPickerLayout.make(harness: harness, isNewTask: isNewTask, menu: slot.menu, isLoading: isLoading,
                                      harnesses: harnesses, usage: usage, recents: recents, modelName: modelName,
                                      switching: switching?.choices, canFix: switching?.fix != nil)
    }
}
