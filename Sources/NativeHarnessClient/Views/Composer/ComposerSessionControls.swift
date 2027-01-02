import SwiftUI

struct ComposerSessionControls: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.harnessSwitch) private var harnessSwitch
    enum Placement {
        case leading
        case trailing
    }

    let options: ComposerSessionOptions
    let placement: Placement
    var isDisabled = false
    var modelOpenRequest: CodexModelPickerRequest? = nil
    var registersTaskFocus = true
    let onChoose: (ComposerSessionChoice) -> Void
    var prepareModels: ((_ hasChoices: Bool) async -> Void)?
    let onPrepare: () async -> Void
    var onTurnOffPlanMode: (() -> Void)? = nil
    var onInsertSkill: (CodexSkillSummary) -> Void = { _ in }
    var onManageSkills: (() -> Void)? = nil
    var compact: ComposerContextUsageDetails.Compact? = nil
    var shortensModelToFit = false

    @State private var isPreparing = false

    var body: some View {
        switch placement {
        case .leading: leading
        case .trailing: trailing
        }
    }

    @ViewBuilder private var leading: some View {
        switch options.mode {
        case .planIndicator?:
            if let onTurnOffPlanMode { ComposerPlanIndicator(onTurnOff: onTurnOffPlanMode) }
        case let .selector(selector, canChoose, apply)?:
            ComposerModeControl(selector: selector, canChoose: canChoose, isPreparing: $isPreparing,
                                isDisabled: isDisabled, onPrepare: onPrepare) { id, value in
                if let choice = apply.choice(id: id, value: value) { onChoose(choice) }
            }
        case nil:
            EmptyView()
        }
        if let permission = options.permission {
            ComposerPermissionControl(slot: permission, isPreparing: $isPreparing, isDisabled: isDisabled,
                                      onChoose: onChoose, onPrepare: onPrepare)
                .fixedSize()
        }
        if let skills = options.skills {
            ComposerSkillsControl(skills: skills.skills, onInsert: onInsertSkill, onManage: onManageSkills)
        }
        if options.isLoadingSettings || isPreparing {
            ProgressView()
                .controlSize(.small)
                .frame(width: 28, height: 28)
                .accessibilityLabel(L10n.string("Loading"))
        }
        if let error = options.settingsError {
            Image(systemName: "exclamationmark.triangle")
                .font(.yardlet(.caption, scale: interfaceScale))
                .foregroundStyle(.warningTint)
                .help(error)
                .accessibilityLabel(error)
        }
    }

    @ViewBuilder private var trailing: some View {
        if let summary = ComposerContextSummary.make(usage: options.contextUsage,
                                                     reportsContextWindow: options.reportsContextWindow) {
            ComposerContextUsageIndicator(summary: summary, usage: options.contextUsage,
                                          breakdowns: options.usageBreakdowns, compact: compact,
                                          limit: .make(options.contextLimit, onChoose: onChoose))
        }
        if let model = options.model {
            modelControl(model)
        } else if NewDesign.isOn, harnessSwitch != nil {
            modelControl(ComposerModelSlot(menu: ComposerModelMenu(), apply: .providerOption))
        }
    }

    private func modelControl(_ model: ComposerModelSlot) -> some View {
        ComposerModelControl(menu: model.menu, onPrepare: onPrepare, prepareModels: prepareModels, onSetOption: { id, value in
            if let choice = model.apply.choice(id: id, value: value) { onChoose(choice) }
        }, openRequest: modelOpenRequest, isDisabled: isDisabled, registersTaskFocus: registersTaskFocus,
           design: NewDesign.isOn ? .task(harness: options.input.harness, slot: model, onChoose: onChoose) : nil)
        .fixedSize(horizontal: !shortensModelToFit, vertical: true)
    }
}

private struct ComposerPlanIndicator: View {
    let onTurnOff: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: onTurnOff) {
            ParityComposerControl(title: L10n.string("Plan mode indicator"),
                                  systemName: isHovered ? "xmark" : "list.bullet.clipboard")
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .onHover { isHovered = $0 }
        .help(L10n.string("Turn plan mode off"))
        .accessibilityLabel(L10n.string("Plan mode indicator"))
        .accessibilityHint(L10n.string("Turn plan mode off"))
    }
}

struct ComposerModeControl: View {
    let selector: ProviderCapabilitySelector
    let canChoose: Bool
    @Binding var isPreparing: Bool
    let isDisabled: Bool
    let onPrepare: () async -> Void
    let onSelect: (String, String) -> Void

    @State private var isPresented = false
    @FocusState private var isTriggerFocused: Bool

    private var title: String { ProviderCapabilityAccessibility.selectedChoiceName(for: selector) }

    var body: some View {
        Button {
            guard canChoose else {
                isPreparing = true
                Task { @MainActor in
                    await onPrepare()
                    isPreparing = false
                    isPresented = true
                }
                return
            }
            isPresented = true
        } label: {
            ParityComposerControl(title: title, systemName: nil, showsChevron: true, isActive: isPresented)
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .disabled(isPreparing || isDisabled)
        .focused($isTriggerFocused)
        .accessibilityLabel(selector.name)
        .accessibilityValue(title)
        .help(selector.name)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ComposerProviderOptionMenu(selector: selector, isEnabled: canChoose, onSelect: onSelect,
                                       onDismiss: { isPresented = false })
                .frame(width: 264)
                .onMacShortcutExit { isPresented = false }
        }
        .onChange(of: isPresented) { _, shown in
            guard !shown, ParityInteraction.currentEventIsKeyboard else { return }
            DispatchQueue.main.async { if !isPresented { isTriggerFocused = true } }
        }
    }
}

struct ComposerPermissionControl: View {
    let slot: ComposerPermissionSlot
    @Binding var isPreparing: Bool
    let isDisabled: Bool
    let onChoose: (ComposerSessionChoice) -> Void
    let onPrepare: () async -> Void
    var registersTaskFocus = true

    @State private var isPresented = false
    @State private var opensFromKeyboard = false
    @State private var returnsFocus = false
    @State private var confirming: ConfirmationRequest?
    @FocusState private var isTriggerFocused: Bool
    @FocusState private var focusedChoice: String?

    private struct ConfirmationRequest: Equatable {
        let choice: ComposerSessionChoice
        let confirmation: ComposerPermissionSlot.Confirmation
    }

    var body: some View {
        Button(action: present) {
            ParityComposerControl(
                title: slot.title,
                systemName: "checkmark.shield",
                showsChevron: true,
                tint: slot.isElevated ? .warningTint : ParityTheme.text2,
                isActive: isPresented
            )
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .disabled(isPreparing || isDisabled)
        .focused($isTriggerFocused)
        .taskFocus(.permissions, isFocused: $isTriggerFocused, enabled: registersTaskFocus)
        .accessibilityLabel(L10n.string("Permissions"))
        .accessibilityValue(slot.title)
        .accessibilityHint(slot.accessibilityHint)
        .help(slot.help ?? slot.accessibilityHint)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) { menu }
        .onChange(of: isPresented) { _, shown in
            guard !shown else { return }
            let returning = returnsFocus || ParityInteraction.currentEventIsKeyboard
            returnsFocus = false
            guard returning else { return }
            isTriggerFocused = false
            DispatchQueue.main.async {
                if !isPresented, confirming == nil { isTriggerFocused = true }
            }
        }
        .alert(confirming?.confirmation.title ?? "", isPresented: Binding(
            get: { confirming != nil },
            set: { if !$0 { confirming = nil } }
        ), presenting: confirming) { request in
            Button(L10n.string("Cancel"), role: .cancel) {}
            Button(request.confirmation.confirm, role: .destructive) { onChoose(request.choice) }
        } message: { request in
            Text(request.confirmation.message)
        }
    }

    private var menu: some View {
        ComposerPermissionMenu(slot: slot, focusedChoice: $focusedChoice) { choice, selector, isSelected in
            choose(choice, in: selector, isSelected: isSelected)
        }
        .onAppear {
            if opensFromKeyboard { focusedChoice = slot.selector?.choices.first?.value }
        }
        .onMacShortcutExit { dismiss() }
    }

    private func present() {
        guard !isPreparing else { return }
        opensFromKeyboard = ParityInteraction.currentEventIsKeyboard
        guard slot.preparesBeforeOpening else {
            isPresented = true
            return
        }
        isPreparing = true
        Task { @MainActor in
            await onPrepare()
            isPreparing = false
            isPresented = true
        }
    }

    private func dismiss() {
        returnsFocus = true
        isPresented = false
    }

    private func choose(_ choice: ProviderCapabilityChoice, in selector: ProviderCapabilitySelector, isSelected: Bool) {
        dismiss()
        guard slot.canChoose, !isSelected,
              let applied = slot.apply.choice(id: selector.id, value: choice.value) else { return }
        if let confirmation = slot.confirmations[choice.value] {
            confirming = ConfirmationRequest(choice: applied, confirmation: confirmation)
        } else {
            onChoose(applied)
        }
    }
}

struct ComposerPermissionMenu: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let slot: ComposerPermissionSlot
    var focusedChoice: FocusState<String?>.Binding
    let onChoose: (ProviderCapabilityChoice, ProviderCapabilitySelector, _ isSelected: Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ComposerPermissionHeader(value: slot.title)
            Divider()
            if slot.showsChoices, let selector = slot.selector {
                if let description = selector.description, !description.isEmpty {
                    Text(description)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                ForEach(selector.choices) { choice in
                    let isSelected = choice.value == selector.currentValue
                    IntelligencePickerRow(isEnabled: slot.canChoose || isSelected) {
                        onChoose(choice, selector, isSelected)
                    } content: {
                        ComposerOptionChoiceLabel(choice: choice, isSelected: isSelected)
                    }
                    .focused(focusedChoice, equals: choice.value)
                }
                if !slot.canChoose { ComposerDetachedNotice() }
                if NewDesign.isOn, slot.appliesNextTurn, slot.canChoose {
                    Text(L10n.string("Changes apply from the next turn"))
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
            } else if let explanation = slot.explanation {
                Label {
                    Text(explanation.text)
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: explanation.icon)
                        .font(.system(size: 11 * interfaceScale, weight: .medium))
                        .foregroundStyle(.secondaryText)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .padding(.vertical, 6)
        .background(ParityTheme.elevated)
        .frame(width: 264, alignment: .leading)
    }
}

private struct ComposerSkillsControl: View {
    let skills: [CodexSkillSummary]
    let onInsert: (CodexSkillSummary) -> Void
    var onManage: (() -> Void)? = nil

    @State private var isPresented = false
    @State private var opensFromKeyboard = false
    @State private var returnsFocus = false
    @FocusState private var isTriggerFocused: Bool
    @FocusState private var focusedSkill: String?

    var body: some View {
        Button {
            opensFromKeyboard = ParityInteraction.currentEventIsKeyboard
            isPresented = true
        } label: {
            ParityComposerControl(title: L10n.string("Skills"), systemName: "wand.and.stars", showsChevron: true)
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .focused($isTriggerFocused)
        .accessibilityLabel(L10n.string("Skills"))
        .help(L10n.string("Insert skill"))
        .popover(isPresented: $isPresented) {
            ComposerSkillsList(skills: skills, focusedSkill: $focusedSkill, onInsert: { skill in
                dismiss()
                onInsert(skill)
            }, onManage: onManage.map { manage in {
                dismiss()
                DispatchQueue.main.async { manage() }
            } })
            .onAppear { if opensFromKeyboard { focusedSkill = skills.first?.id } }
            .onMacShortcutExit { dismiss() }
        }
        .onChange(of: isPresented) { _, shown in
            guard !shown else { return }
            let returning = returnsFocus || ParityInteraction.currentEventIsKeyboard
            returnsFocus = false
            guard returning else { return }
            isTriggerFocused = false
            DispatchQueue.main.async { if !isPresented { isTriggerFocused = true } }
        }
    }

    private func dismiss() {
        returnsFocus = true
        isPresented = false
    }
}

struct ComposerSkillsList: View {
    static let manageRowID = "manage-skills"

    let skills: [CodexSkillSummary]
    var focusedSkill: FocusState<String?>.Binding
    let onInsert: (CodexSkillSummary) -> Void
    var onManage: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(skills) { skill in
                Button(skill.displayName) { onInsert(skill) }
                    .parityPointer()
                    .focused(focusedSkill, equals: skill.id)
            }
            if let onManage {
                if !skills.isEmpty { Divider().padding(.vertical, 2) }
                Button(L10n.string("Manage skills…"), action: onManage)
                    .parityPointer()
                    .focused(focusedSkill, equals: Self.manageRowID)
            }
        }
        .padding(8)
        .frame(minWidth: 170, alignment: .leading)
    }
}

