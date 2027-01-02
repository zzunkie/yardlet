import SwiftUI

struct ModelPickerHistory {
    let sessions: @MainActor () -> [SessionRecord]
}

extension EnvironmentValues {
    @Entry var modelPickerHistory: ModelPickerHistory?
}

struct ModelPickerNewTaskAccounts {
    let store: ProviderConnectionStore
    let runtimeSelections: RuntimeSelectionStore
    let onManage: () -> Void
    let onAdd: () -> Void
    let onConnect: (AccountChoice) -> Void
}

struct ModelPickerSource {
    let harness: HarnessKind
    var isNewTask = false
    var harnesses: [HarnessKind] = []
    var usage: @MainActor (HarnessKind) -> [AccountUsageMetric] = { _ in [] }
    var modelName: @MainActor (HarnessKind, String) -> String? = { _, _ in nil }
    var chooseHarness: ((HarnessKind) -> Void)?
    var applyRecent: (ModelPickerCombination) -> Void
    var manageHarnesses: (() -> Void)?
    var newTaskAccounts: ModelPickerNewTaskAccounts?

    static func task(harness: HarnessKind, slot: ComposerModelSlot,
                     onChoose: @escaping (ComposerSessionChoice) -> Void) -> ModelPickerSource {
        ModelPickerSource(harness: harness, applyRecent: { combination in
            ModelPickerLayout.choices(applying: combination, menu: slot.menu, apply: slot.apply).forEach(onChoose)
        })
    }

    @MainActor
    func layout(menu: ComposerModelMenu?, isLoading: Bool, recents: [ModelPickerCombination],
                switching: [HarnessSwitchChoice]? = nil, canFix: Bool = true) -> ModelPickerLayout {
        var usage: [HarnessKind: [AccountUsageMetric]] = [:]
        if isNewTask { for harness in harnesses { usage[harness] = self.usage(harness) } }
        return ModelPickerLayout.make(harness: harness, isNewTask: isNewTask, menu: menu, isLoading: isLoading,
                                      harnesses: harnesses, usage: usage, recents: recents, modelName: modelName,
                                      switching: switching, canFix: canFix)
    }
}
