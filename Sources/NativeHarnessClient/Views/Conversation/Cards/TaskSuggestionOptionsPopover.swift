import SwiftUI

struct TaskSuggestionOptionsPopover: View {
    let context: any TaskSuggestionOptionsSource
    let dismiss: () -> Void

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var confirming: Confirming?

    private struct Confirming {
        let confirmation: ComposerPermissionSlot.Confirmation
        let pick: ComposerSessionChoice?
    }

    var body: some View {
        let menus = context.menus()
        let options = menus.options
        VStack(alignment: .leading, spacing: 10) {
            if let parentLabel = menus.parentLabel {
                Text(parentLabel)
                    .font(.system(size: 12 * interfaceScale))
                    .foregroundStyle(.secondaryText)
            }
            row(L10n.string("Harness")) { harnessMenu(menus) }
            if let account = menus.account {
                row(L10n.string("Account")) { accountMenu(account, menus: menus) }
            }
            row(L10n.string("taskSuggestion.where")) { placeMenu(menus) }
            runRow(menus)
            if let model = options.model {
                ForEach([model.menu.model, model.menu.effort, model.menu.speed].compactMap { $0 }) { selector in
                    row(selector.name) {
                        selectorMenu(selector, isEnabled: model.menu.canChoose) { value in
                            guard let picked = model.apply.choice(id: selector.id, value: value) else { return }
                            menus.pick(picked)
                        }
                    }
                }
            }
            if let permission = options.permission {
                row(L10n.string("Permissions")) { permissionMenu(permission, menus: menus) }
            }
            HStack {
                Spacer(minLength: 0)
                Button(L10n.string("Start")) {
                    let menus = context.menus()
                    if let confirmation = menus.startConfirmation {
                        confirming = Confirming(confirmation: confirmation, pick: nil)
                    } else {
                        menus.start(false)
                        dismiss()
                    }
                }
                .parityProminentButton()
                .controlSize(.small)
                .parityPointer()
                .disabled(!menus.canStart)
                .keyboardShortcut(MacShortcut.confirmDialog.binding)
            }
        }
        .font(.system(size: 13 * interfaceScale))
        .padding(14)
        .frame(width: 400)
        .task(id: menus.loadModels?.id) { await menus.loadModels?.run() }
        .task(id: menus.checkAccounts?.id) { await menus.checkAccounts?.run() }
        .alert(confirming?.confirmation.title ?? "", isPresented: Binding(
            get: { confirming != nil },
            set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { request in
            Button(L10n.string("Cancel"), role: .cancel) {}
            Button(request.confirmation.confirm, role: .destructive) {
                let menus = context.menus()
                if let pick = request.pick {
                    menus.pick(pick)
                } else {
                    menus.start(true)
                    dismiss()
                }
            }
        } message: { request in
            Text(request.confirmation.message)
        }
    }

    private func row<Control: View>(_ name: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: 12) {
            Text(name)
                .foregroundStyle(.secondaryText)
                .frame(width: 92, alignment: .leading)
            HStack(spacing: 6) { control() }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 28 * interfaceScale)
    }

    @ViewBuilder
    private func item(_ title: String, isChosen: Bool) -> some View {
        if isChosen {
            Label(title, systemImage: "checkmark")
        } else {
            Text(title)
        }
    }

    private func harnessMenu(_ menus: TaskSuggestionOptionsMenus) -> some View {
        Menu {
            ForEach(menus.harnesses, id: \.self) { harness in
                Button {
                    menus.chooseHarness(harness)
                } label: {
                    HarnessIdentityLabel(harness: harness)
                }
            }
        } label: {
            HarnessIdentityLabel(harness: menus.harness)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .parityPointer()
        .accessibilityLabel(L10n.string("Harness"))
        .accessibilityValue(menus.harness.displayName)
    }

    private func accountMenu(_ account: TaskSuggestionOptionsMenus.Account, menus: TaskSuggestionOptionsMenus) -> some View {
        Menu {
            ForEach(account.items) { choice in
                Button {
                    menus.chooseAccount(choice.id)
                } label: {
                    item(choice.title, isChosen: choice.isChosen)
                }
                .disabled(!choice.isEnabled)
            }
        } label: {
            ParityComposerControl(title: account.title, systemName: "person.crop.circle", showsChevron: true)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .parityPointer()
        .accessibilityLabel(L10n.string("Account"))
        .accessibilityValue(account.title)
    }

    private func placeMenu(_ menus: TaskSuggestionOptionsMenus) -> some View {
        let place = menus.place
        return Menu {
            if let chooseFolder = menus.chooseFolder {
                Button(L10n.string("Choose folder…")) { chooseFolder {} }
            }
            Button {
                menus.choosePlace(nil)
            } label: {
                item(L10n.string("Chat (no project)"), isChosen: place.startsAsChat)
            }
            if !place.projects.isEmpty {
                Divider()
                ForEach(place.projects) { project in
                    Button {
                        menus.choosePlace(project.id)
                    } label: {
                        item(project.title, isChosen: project.isChosen)
                    }
                }
            }
        } label: {
            ParityComposerControl(title: place.title, systemName: place.startsAsChat ? "bubble.left" : "folder", showsChevron: true)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .parityPointer()
        .accessibilityLabel(L10n.string("taskSuggestion.where"))
        .accessibilityValue(place.title)
    }

    @ViewBuilder
    private func runRow(_ menus: TaskSuggestionOptionsMenus) -> some View {
        switch menus.run {
        case let .choosable(inWorktree)?:
            let title = L10n.string(inWorktree ? "New worktree" : "Local")
            row(L10n.string("Where to run")) {
                Menu {
                    Button {
                        menus.chooseWorktree(false)
                    } label: {
                        item(L10n.string("Work locally"), isChosen: !inWorktree)
                    }
                    Button {
                        menus.chooseWorktree(true)
                    } label: {
                        item(L10n.string("New worktree"), isChosen: inWorktree)
                    }
                } label: {
                    ParityComposerControl(title: title, systemName: inWorktree ? "arrow.triangle.branch" : "laptopcomputer",
                                          showsChevron: true)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .parityPointer()
                .accessibilityLabel(L10n.string("Where to run"))
                .accessibilityValue(title)
            }
        case .localOnly?:
            let reason = L10n.string("The folder isn't in a Git repository, so it can't have a worktree.")
            row(L10n.string("Where to run")) {
                ParityComposerControl(title: L10n.string("Local"), systemName: "laptopcomputer", isInteractive: false)
                    .fixedSize()
                    .help(reason)
                    .accessibilityHint(reason)
            }
        case nil:
            EmptyView()
        }
    }

    private func selectorMenu(_ selector: ProviderCapabilitySelector, isEnabled: Bool,
                              onPick: @escaping (String) -> Void) -> some View {
        let title = ProviderCapabilityAccessibility.selectedChoiceName(for: selector)
        return Menu {
            ForEach(selector.choices) { choice in
                Button { onPick(choice.value) } label: {
                    item(choice.name, isChosen: choice.value == selector.currentValue)
                }
            }
        } label: {
            ParityComposerControl(title: title)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .parityPointer()
        .disabled(!isEnabled)
        .accessibilityLabel(selector.name)
        .accessibilityValue(title)
    }

    private func permissionMenu(_ slot: ComposerPermissionSlot, menus: TaskSuggestionOptionsMenus) -> some View {
        Menu {
            if let selector = slot.selector {
                ForEach(selector.choices) { option in
                    Button {
                        guard option.value != selector.currentValue,
                              let picked = slot.apply.choice(id: selector.id, value: option.value) else { return }
                        if let confirmation = slot.confirmations[option.value] {
                            confirming = Confirming(confirmation: confirmation, pick: picked)
                        } else {
                            menus.pick(picked)
                        }
                    } label: {
                        item(option.name, isChosen: option.value == selector.currentValue)
                    }
                }
            }
        } label: {
            ParityComposerControl(title: slot.title, systemName: "checkmark.shield", showsChevron: true,
                                  tint: slot.isElevated ? .warningTint : ParityTheme.text2)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .parityPointer()
        .disabled(!slot.canChoose || !slot.showsChoices)
        .accessibilityLabel(L10n.string("Permissions"))
        .accessibilityValue(slot.title)
    }
}
