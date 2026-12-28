import SwiftUI

struct NewTaskModelPicker: View {
    @Bindable var draft: NewTaskDraft
    let harnesses: [HarnessKind]
    let options: ComposerSessionOptions?
    let runtimeSelections: RuntimeSelectionStore
    var connections: ProviderConnectionStore?
    var models: NewTaskModelSource?
    var accounts: ModelPickerNewTaskAccounts?
    let onChoose: (ComposerSessionChoice, HarnessKind) -> Void
    let onShowHarnesses: () -> Void

    var body: some View {
        if let harness = draft.harness {
            let slot = options?.model
            ComposerModelControl(
                menu: slot?.menu ?? ComposerModelMenu(canChoose: false),
                onPrepare: { await prepare(harness) },
                onSetOption: { id, value in
                    if let choice = (slot?.apply ?? .providerOption).choice(id: id, value: value) { onChoose(choice, harness) }
                },
                isDisabled: draft.isCreating, design: source(harness))
        }
    }

    private func source(_ harness: HarnessKind) -> ModelPickerSource {
        ModelPickerSource(
            harness: harness, isNewTask: true, harnesses: harnesses,
            usage: { [connections] kind in
                guard let connections else { return [] }
                return connections.choice(for: kind, connection: connections.selected(for: kind)).quotas
            },
            modelName: { [models, connections] kind, value in
                guard let catalogs = models?.catalogs else { return nil }
                if kind == .antigravityCLI { return catalogs.antigravity.first { $0.value == value }?.name }
                let connection = connections?.selected(for: kind)
                return HarnessModelNames(harness: kind, claude: catalogs.claudeModels(for: connection),
                                         codex: catalogs.codexModels(for: connection)).modelName(value)
            },
            chooseHarness: { kind in
                guard kind != draft.harness else { return }
                draft.harness = kind
                Task { await prepare(kind) }
            },
            applyRecent: { combination in
                var chosen = draft.modelChoices[combination.harness] ?? NewTaskModelChoice(model: nil)
                chosen.model = combination.model
                chosen.effort = combination.effort
                draft.modelChoices[combination.harness] = chosen
                draft.notice = nil
                if draft.harness != combination.harness {
                    draft.harness = combination.harness
                    Task { await prepare(combination.harness) }
                }
            },
            manageHarnesses: onShowHarnesses,
            newTaskAccounts: accounts)
    }

    private func prepare(_ harness: HarnessKind) async {
        guard let models, let runtimeURL = runtimeSelections.selectedURL(for: harness) else { return }
        await models.load(harness, runtimeURL, connections?.selected(for: harness), draft.workspaceURL)
    }
}
