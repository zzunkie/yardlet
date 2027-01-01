import AppKit
import SwiftUI

struct PiConnectionProviderPicker: View {
    @Binding var selection: String
    var body: some View {
        Picker(L10n.string("Model provider"), selection: $selection) {
            Text(L10n.string("Choose provider")).tag("")
            ForEach(AccountAddition.piProviders, id: \.id) { Text($0.title).tag($0.id) }
            if !selection.isEmpty && !AccountAddition.piProviders.contains(where: { $0.id == selection }) {
                Text(selection).tag(selection)
            }
        }
    }
}

struct TaskAccountSelectionView: View {
    @Environment(\.dismiss) private var dismiss
    let session: SessionRecord
    @Bindable var store: ProviderConnectionStore
    let runtimeSelections: RuntimeSelectionStore
    let onSelect: (ProviderConnection) -> Void

    var body: some View {
        AccountList(mode: .switchTask(session), store: store, runtimeSelections: runtimeSelections,
            onChoose: { choice in if let connection = choice.switchTarget { onSelect(connection) } },
            onDone: { dismiss() }, maxListHeight: 360)
            .padding(ParitySpace.s20).frame(width: 660)
    }
}

struct ProviderConnectionPicker: View {
    @Bindable var store: ProviderConnectionStore
    let harness: HarnessKind
    let runtimeSelections: RuntimeSelectionStore
    let onManage: () -> Void
    let onAdd: () -> Void
    let onConnect: (AccountChoice) -> Void
    var isCapsule = false
    @State private var isPresented = false

    private var selectedChoice: AccountChoice? {
        store.choices(for: [harness]).first { $0.connection?.id == store.selection[harness] }
    }
    private var display: ProviderConnectionDisplay {
        ProviderConnectionDisplay(choice: selectedChoice, automatic: store.startsNewTasksAutomatically(for: harness))
    }
    private var capsuleTitle: String {
        guard let selectedChoice, !store.startsNewTasksAutomatically(for: harness),
              display.title == selectedChoice.title else { return display.title }
        return SessionRailAccountLabel.label(selectedChoice, among: store.choices(for: [harness]))
    }

    var body: some View {
        Group {
            if isCapsule {
                Button { isPresented.toggle() } label: { ModelPickerCapsule(title: capsuleTitle) }
                    .buttonStyle(.plain).parityPointer()
                    .help(display.accessibilityTitle)
                    .accessibilityLabel(L10n.string("Choose account"))
                    .accessibilityValue(display.accessibilityTitle)
            } else {
                ProviderConnectionControl(title: display.title, accessibilityTitle: display.accessibilityTitle) { isPresented.toggle() }
            }
        }
        .popover(isPresented: $isPresented) {
            AccountList(mode: .newTask(harness), store: store, runtimeSelections: runtimeSelections,
                onChoose: { store.choose($0); isPresented = false },
                onChooseAutomatic: { store.chooseAutomaticNewTaskAccount(for: harness); isPresented = false },
                onConnect: { isPresented = false; onConnect($0) },
                onAdd: { _ in isPresented = false; onAdd() },
                onManage: { isPresented = false; onManage() },
                maxListHeight: 330)
                .padding(ParitySpace.s16).frame(width: 610)
        }
        .task(id: [harness.rawValue, runtimeSelections.knownURL(for: harness)?.path(percentEncoded: false) ?? ""]) {
            await store.checkNewTaskAccounts(for: harness, runtimeSelections: runtimeSelections)
        }
    }
}

struct ProviderConnectionControl: View {
    let title: String
    let accessibilityTitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ParityComposerControl(title: title, systemName: "person.crop.circle", showsChevron: true)
        }
        .buttonStyle(.plain).parityPointer()
        .frame(maxWidth: 190, alignment: .leading)
        .help(accessibilityTitle)
        .accessibilityLabel(L10n.string("Choose account"))
        .accessibilityValue(accessibilityTitle)
    }
}

struct AccountHarnessButton<Selection: Equatable>: View {
    let title: String
    let harnessIcon: HarnessKind?
    var showsHarnessName = true
    let option: Selection
    @Binding var selection: Selection
    @State private var isHovering = false

    @ViewBuilder var body: some View {
        if NewDesign.isOn {
            designBody
        } else {
            legacyBody
        }
    }

    private var designBody: some View {
        let isSelected = option == selection
        let showsTitle = harnessIcon == nil || showsHarnessName
        return Button { selection = option } label: {
            HStack(spacing: ParitySpace.s4) {
                if let harnessIcon { HarnessIdentityIcon(harness: harnessIcon) }
                if showsTitle { Text(title) }
            }
            .frame(minWidth: showsTitle ? nil : 14)
        }
        .designButton(isSelected ? .secondary : .quiet, height: DesignMetrics.small)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? L10n.string("Selected") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var legacyBody: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control)
        let isSelected = option == selection
        let showsTitle = harnessIcon == nil || showsHarnessName
        return Button { selection = option } label: {
            HStack(spacing: ParitySpace.s4) {
                if let harnessIcon { HarnessIdentityIcon(harness: harnessIcon) }
                if showsTitle { Text(title).font(.callout) }
            }
            .padding(.horizontal, showsTitle ? ParitySpace.s8 : ParitySpace.s4)
            .frame(minWidth: 28, minHeight: 28)
            .background(isSelected ? ParityTheme.selectedFill : (isHovering ? ParityTheme.hoverFill : ParityTheme.subtleFill),
                        in: shape)
            .overlay {
                if isSelected {
                    shape.strokeBorder(ParityTheme.strongSeparator, lineWidth: 1).allowsHitTesting(false)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .parityPointer()
        .help(title)
        .accessibilityLabel(title)
        .accessibilityValue(isSelected ? L10n.string("Selected") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct AddProviderConnectionView: View {
    let store: ProviderConnectionStore
    let runtimeSelections: RuntimeSelectionStore
    let initialHarness: HarnessKind?
    var existingChoice: AccountChoice? = nil
    @Binding var showsAdvanced: Bool
    let closesOnCancel: Bool
    let onCancel: () -> Void
    let onLogin: (HarnessKind, ProviderConnection?) -> Void
    @State private var harness: HarnessKind
    @State private var name = ""
    @State private var provider = ""
    @State private var home: URL?
    @State private var error: String?
    @State private var isAdding = false

    init(store: ProviderConnectionStore, runtimeSelections: RuntimeSelectionStore, initialHarness: HarnessKind?,
         existingChoice: AccountChoice? = nil, showsAdvanced: Binding<Bool>, closesOnCancel: Bool,
         onCancel: @escaping () -> Void,
         onLogin: @escaping (HarnessKind, ProviderConnection?) -> Void) {
        self.store = store; self.runtimeSelections = runtimeSelections; self.initialHarness = initialHarness
        self.existingChoice = existingChoice; self.onCancel = onCancel; self.onLogin = onLogin
        self._showsAdvanced = showsAdvanced; self.closesOnCancel = closesOnCancel
        _provider = State(initialValue: existingChoice?.connection?.providerID ?? existingChoice?.snapshot?.providerID ?? "")
        _harness = State(initialValue: existingChoice?.harness ?? initialHarness
            ?? HarnessCatalog.builtIns.first { HarnessConnectionCapabilities.capabilities(for: $0.id).supportsSeparateHome && runtimeSelections.selectedURL(for: $0.id) != nil }?.id ?? .codex)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Button(action: onCancel) {
                Label(L10n.string(closesOnCancel ? "Cancel" : "Back"), systemImage: closesOnCancel ? "xmark" : "chevron.left")
            }.buttonStyle(.plain)
            Text(L10n.string(existingChoice == nil ? "Add another account" : "Connect account"))
                .font(.system(size: 20, weight: .semibold))
            if initialHarness == nil && existingChoice == nil {
                harnessChoices
            } else { HarnessIdentityLabel(harness: harness) }
            if harness == .pi { PiConnectionProviderPicker(selection: $provider) }
            if existingChoice == nil {
                DisclosureGroup(L10n.string("Advanced"), isExpanded: $showsAdvanced) {
                    VStack(alignment: .leading, spacing: 14) {
                        TextField(designPrompt: L10n.string("Account name (optional)"), text: $name)
                        Button(L10n.string("Choose existing account folder…")) {
                            let panel = NSOpenPanel(); panel.canChooseDirectories = true; panel.canChooseFiles = false
                            panel.canCreateDirectories = false
                            if panel.runModal() == .OK { home = panel.url }
                        }
                        if let home {
                            Text(home.path).font(.caption).foregroundStyle(.secondaryText).textSelection(.enabled)
                            Button(L10n.string("Use a new account")) { self.home = nil }
                        }
                    }.padding(.top, ParitySpace.s12)
                }.font(.callout)
            }
            if let error { Text(error).font(.callout).foregroundStyle(.badTint) }
            HStack {
                Spacer()
                Button(L10n.string(home == nil ? "Continue to sign in" : "Use this account")) { add() }
                    .parityProminentButton()
                    .disabled(isAdding || !addition.canAdd(runtimeSelections: runtimeSelections))
                    .keyboardShortcut(MacShortcut.confirmDialog.binding)
            }
            Spacer(minLength: 0)
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onChange(of: harness) { _, _ in home = nil; provider = "" }
    }

    private var addition: AccountAddition {
        AccountAddition(harness: harness, name: name, providerID: provider, home: home)
    }

    private var harnessChoices: some View {
        ControlRowLayout(spacing: ParitySpace.s4, rowSpacing: ParitySpace.s8) {
            ForEach(AccountAddition.harnesses(runtimeSelections: runtimeSelections), id: \.self) { option in
                AccountHarnessButton(title: option.displayName, harnessIcon: option,
                                     option: option, selection: $harness)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Harness"))
    }

    private func add() {
        guard !isAdding else { return }
        do {
            if let existingChoice {
                onLogin(harness, AccountAddition.connection(signingInTo: provider, for: harness, existingChoice.connection))
                return
            }
            let isNew = home == nil
            let connection = try addition.save(to: store)
            if isNew { onLogin(harness, connection) } else {
                isAdding = true
                let harness = connection.harness
                Task {
                    defer { isAdding = false }
                    guard await AccountAddition.select(connection, in: store, runtimeSelections: runtimeSelections) else { return }
                    onCancel()
                    await store.check(defaultsOf: [], savedOf: [harness], connectionIDs: [connection.id],
                                      runtimeSelections: runtimeSelections)
                }
            }
        } catch { self.error = error.localizedDescription }
    }
}
