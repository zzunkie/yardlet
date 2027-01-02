import SwiftUI

extension EnvironmentValues {
    @Entry var composerOpensDown = false
}

struct ComposerModelControl: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let menu: ComposerModelMenu
    let onPrepare: () async -> Void
    var prepareModels: ((_ hasChoices: Bool) async -> Void)?
    let onSetOption: (String, String) -> Void
    var openRequest: CodexModelPickerRequest? = nil
    var isDisabled = false
    var registersTaskFocus = true
    var design: ModelPickerSource? = nil

    @Environment(\.taskKeyboardFocus) private var taskFocus
    @Environment(\.composerOpensDown) private var opensDown
    @State private var isPresented = false
    @State private var isLoading = false
    @State private var opensModelList = false
    @FocusState private var isTriggerFocused: Bool

    var body: some View {
        Button { open(atModels: false) } label: {
            if NewDesign.isOn, let design {
                ModelPickerChip(harness: design.harness, model: menu.model.map(ProviderCapabilityAccessibility.selectedChoiceName(for:))
                                    ?? (design.isNewTask ? L10n.string("Default model") : nil),
                                effort: menu.effort.map(ProviderCapabilityAccessibility.selectedChoiceName(for:)), isActive: isPresented)
            } else {
                ParityComposerControl(title: menu.triggerTitle, detail: menu.triggerDetail, showsChevron: true, isActive: isPresented)
            }
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .disabled(isDisabled)
        .focused($isTriggerFocused)
        .taskFocus(.intelligence, isFocused: $isTriggerFocused, enabled: registersTaskFocus)
        .accessibilityLabel(L10n.string("Model"))
        .accessibilityValue(menu.accessibilityValue)
        .help(ShortcutHelp.text(L10n.string("Select model"),
                                registersTaskFocus ? MacShortcut.openModelMenu.binding : nil))
        .popover(isPresented: $isPresented, arrowEdge: opensDown ? .bottom : .top) {
            if NewDesign.isOn, let design {
                ModelPickerPanel(source: design, menu: menu, isLoading: isLoading, onSetOption: onSetOption,
                                 onRetry: { Task { await load() } })
                    .onMacShortcutExit { isPresented = false }
            } else {
                legacyPanel
            }
        }
        .onChange(of: isPresented) { _, shown in
            guard !shown, ParityInteraction.currentEventIsKeyboard else { return }
            DispatchQueue.main.async { if !isPresented { isTriggerFocused = true } }
        }
        .onChange(of: design?.harness) { _, _ in
            guard NewDesign.isOn, isPresented, design?.isNewTask == false, !menu.canChoose || menu.isEmpty else { return }
            Task { await load() }
        }
        .onChange(of: openRequest) { _, request in
            guard let request else { return }
            open(atModels: request.list == .models)
        }
        .task(id: taskFocus?.request) {
            guard registersTaskFocus, !isDisabled, let request = taskFocus?.request, request.target == .modelMenu else { return }
            await Task.yield()
            guard !Task.isCancelled, taskFocus?.consume(request) == true else { return }
            open(atModels: false)
        }
    }

    private var legacyPanel: some View {
        Group {
            if menu.canChoose, !menu.isEmpty {
                HarnessIntelligencePicker(
                    modelSelector: menu.model, reasoningSelector: menu.effort, isAttached: true,
                    onSetOption: onSetOption, onDismiss: { isPresented = false },
                    speedSelector: menu.speed, opensModelList: opensModelList
                )
            } else if isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(16)
            } else {
                VStack(spacing: 8) {
                    Text(L10n.string("Models unavailable")).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(.secondaryText)
                    Button(L10n.string("Retry")) { Task { await load() } }.parityPointer()
                }
                .frame(maxWidth: .infinity).padding(12)
            }
        }
        .frame(width: 284)
        .onMacShortcutExit { isPresented = false }
    }

    private func open(atModels: Bool) {
        opensModelList = atModels
        isPresented = true
        if !menu.canChoose || menu.isEmpty {
            Task { await load() }
        } else {
            Task { await prepare(hasChoices: true) }
        }
    }

    private func prepare(hasChoices: Bool) async {
        if let prepareModels { await prepareModels(hasChoices) } else { await onPrepare() }
    }

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        await prepare(hasChoices: false)
        isLoading = false
    }
}

struct CodexModelPickerRequest: Equatable {
    enum List: Equatable { case effort, models }
    let id = UUID()
    let list: List
}
