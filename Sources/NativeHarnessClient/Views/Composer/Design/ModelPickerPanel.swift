import SwiftUI

struct ModelPickerPanel: View {
    let source: ModelPickerSource
    let menu: ComposerModelMenu?
    var isLoading = false
    let onSetOption: (String, String) -> Void
    var onRetry: (() -> Void)?
    var shownRecents: [ModelPickerCombination]?

    @Environment(\.modelPickerHistory) private var history
    @Environment(\.harnessSwitch) private var harnessSwitch
    @Environment(\.sessionRail) private var rail
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var recents: [ModelPickerCombination] = []
    @State private var search = ""
    @State private var highlighted: String?
    @FocusState private var isFocused: Bool
    @FocusState private var isSearching: Bool

    private static let harnessWidth: CGFloat = DesignPickerMetrics.harnessWidth
    private static let maxMiddleHeight: CGFloat = DesignPickerMetrics.middleMaximumHeight

    var body: some View {
        let layout = source.layout(menu: menu, isLoading: isLoading, recents: shownRecents ?? recents,
                                   switching: switching?.choices, canFix: switching?.fix != nil)
        VStack(alignment: .leading, spacing: 0) {
            if !layout.recents.isEmpty {
                HStack(spacing: 8) {
                    ForEach(layout.recents) { recent in
                        ModelPickerRecentButton(recent: recent) { source.applyRecent(recent.combination) }
                            .keyboardShortcut(KeyEquivalent(Character("\(recent.index + 1)")), modifiers: .option)
                    }
                }
                .padding(12)
                DesignRule()
            }
            HStack(alignment: .top, spacing: 0) {
                if layout.showsHarnesses {
                    harnessColumn(layout).frame(width: Self.harnessWidth * interfaceScale)
                    DesignRule(isVertical: true)
                }
                ModelPickerModelColumn(layout: layout, search: $search, highlighted: highlighted, searchFocus: $isSearching,
                                       onChoose: chooseModel, onRetry: onRetry)
            }
            .frame(height: layout.middleHeight(matching: search, managesHarnesses: source.manageHarnesses != nil || switching?.manage != nil,
                                               maximum: Self.maxMiddleHeight, scale: interfaceScale))
            if layout.showsBottom || hasAccount {
                DesignRule()
                bottomRow(layout)
            }
            if let switching, let note = switching.state.pickerNote {
                DesignRule()
                HarnessSwitchPickerNote(harness: switching.state.target, text: note)
            }
        }
        .frame(width: DesignPickerMetrics.width * interfaceScale)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(keys: [.upArrow, .downArrow, .leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            guard !MacShortcut.isComposingText else { return .ignored }
            return move(press.key, in: layout) ? .handled : .ignored
        }
        .onMacKeyPress(.chooseItem) {
            guard let highlighted else { return .ignored }
            chooseModel(highlighted)
            return .handled
        }
        .onChange(of: search) { _, _ in highlighted = nil }
        .onAppear {
            loadRecents()
            isFocused = true
        }
        .onChange(of: source.harness) { _, _ in loadRecents() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Select model"))
    }

    private func loadRecents() {
        guard shownRecents == nil, let history else { return }
        recents = ModelPickerCombination.recent(from: history.sessions(), harness: source.isNewTask ? nil : source.harness)
    }

    private var switching: HarnessSwitchServices? { source.isNewTask ? nil : harnessSwitch }

    private func chooseHarness(_ harness: HarnessKind) {
        search = ""
        guard let switching else {
            source.chooseHarness?(harness)
            return
        }
        if switching.choices.blocks(harness) {
            switching.fix?(harness)
        } else {
            Task { await switching.choose(harness) }
        }
    }

    private var hasAccount: Bool {
        source.isNewTask ? source.newTaskAccounts != nil : rail?.account() != nil
    }

    private func harnessColumn(_ layout: ModelPickerLayout) -> some View {
        ScrollView(.vertical) {
            VStack(spacing: 2) {
                ForEach(layout.harnesses) { row in
                    ModelPickerHarnessButton(row: row) { chooseHarness(row.harness) }
                }
                if let manage = source.manageHarnesses ?? switching?.manage { ModelPickerManageRow(action: manage) }
            }
            .padding(8)
        }
        .scrollIndicators(.automatic)
    }

    private func bottomRow(_ layout: ModelPickerLayout) -> some View {
        HStack(spacing: 14) {
            if let effort = layout.effort {
                let selection = Binding(get: { effort.current ?? "" }, set: { onSetOption(effort.selectorID, $0) })
                let title = { (value: String) in effort.rows.first { $0.value == value }?.name ?? value }
                let label = L10n.string("Reasoning effort")
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 9) {
                        effortLabel(label)
                        DesignSegments(label: label, options: effort.rows.map(\.value), selection: selection, title: title)
                    }
                    DesignSegments(label: label, options: effort.rows.map(\.value), selection: selection, title: title)
                    HStack(spacing: 9) {
                        effortLabel(label)
                        DesignChoice(label: label, options: effort.rows.map(\.value), selection: selection, title: title)
                    }
                }
                .layoutPriority(1)
            }
            if let speed = layout.speed { speedControl(speed, isSwitch: layout.speedSwitch) }
            Spacer(minLength: 0)
            account
        }
        .padding(.horizontal, 14)
        .frame(height: DesignPickerMetrics.foot * interfaceScale)
    }

    private func effortLabel(_ label: String) -> some View {
        Text(label)
            .font(.parity(.caption, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text2)
            .fixedSize()
    }

    @ViewBuilder private func speedControl(_ speed: ModelPickerLayout.Choices, isSwitch: Bool) -> some View {
        if isSwitch {
            Toggle(isOn: Binding(get: { speed.current == "on" }, set: { onSetOption(speed.selectorID, $0 ? "on" : "off") })) {
                Text(speed.name).font(.parity(.control, scale: interfaceScale)).foregroundStyle(ParityTheme.text)
            }
            .toggleStyle(.designSwitch)
            .controlSize(.small)
            .fixedSize()
        } else {
            DesignChoice(label: speed.name, options: speed.rows.map(\.value),
                         selection: Binding(get: { speed.current ?? "" }, set: { onSetOption(speed.selectorID, $0) }),
                         title: { value in speed.rows.first { $0.value == value }?.name ?? value })
        }
    }

    @ViewBuilder private var account: some View {
        if source.isNewTask {
            if let accounts = source.newTaskAccounts {
                ProviderConnectionPicker(store: accounts.store, harness: source.harness,
                                         runtimeSelections: accounts.runtimeSelections, onManage: accounts.onManage,
                                         onAdd: accounts.onAdd, onConnect: accounts.onConnect, isCapsule: true)
            }
        } else if let current = rail?.account() {
            let name = current.name
            if let menu = rail?.accountMenu {
                Menu { SessionRailAccountMenuItems(menu: menu, currentName: name) } label: { ModelPickerCapsule(title: current.label) }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .parityPointer()
                    .accessibilityLabel(L10n.string("Account"))
                    .accessibilityValue(name)
            } else {
                ModelPickerCapsule(title: current.label, isInteractive: false)
                    .accessibilityLabel(L10n.string("Account"))
                    .accessibilityValue(name)
            }
        }
    }

    private func chooseModel(_ value: String) {
        highlighted = nil
        guard let models = source.layout(menu: menu, isLoading: isLoading, recents: []).models,
              value != models.current else { return }
        onSetOption(models.selectorID, value)
    }

    private func move(_ key: KeyEquivalent, in layout: ModelPickerLayout) -> Bool {
        switch key {
        case .upArrow, .downArrow:
            let rows = layout.models(matching: search)
            guard let value = ModelPickerLayout.step(layout.models, among: rows, from: highlighted,
                                                     by: key == .upArrow ? -1 : 1) else { return false }
            highlighted = value
            return true
        default:
            guard !isSearching, let effort = layout.effort,
                  let value = ModelPickerLayout.step(effort, by: key == .leftArrow ? -1 : 1) else { return false }
            onSetOption(effort.selectorID, value)
            return true
        }
    }
}
