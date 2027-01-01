import SwiftUI

struct ModelPickerPanel: View {
    let source: ModelPickerSource
    let menu: ComposerModelMenu?
    var isLoading = false
    let onSetOption: (String, String) -> Void
    var onRetry: (() -> Void)?
    var shownRecents: [ModelPickerCombination]?

    @Environment(\.modelPickerHistory) private var history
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
        let layout = source.layout(menu: menu, isLoading: isLoading, recents: shownRecents ?? recents)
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
            .frame(height: middleHeight(layout))
            if layout.showsBottom || hasAccount {
                DesignRule()
                bottomRow(layout)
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
            if shownRecents == nil, let history {
                recents = ModelPickerCombination.recent(from: history.sessions(),
                                                        harness: source.isNewTask ? nil : source.harness)
            }
            isFocused = true
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Select model"))
    }

    private var hasAccount: Bool {
        source.isNewTask ? source.newTaskAccounts != nil : rail?.account() != nil
    }

    private func harnessColumn(_ layout: ModelPickerLayout) -> some View {
        ScrollView(.vertical) {
            VStack(spacing: 2) {
                ForEach(layout.harnesses) { row in
                    ModelPickerHarnessButton(row: row) {
                        search = ""
                        source.chooseHarness?(row.harness)
                    }
                }
                if let manage = source.manageHarnesses { ModelPickerManageRow(action: manage) }
            }
            .padding(8)
        }
        .scrollIndicators(.automatic)
    }

    private func middleHeight(_ layout: ModelPickerLayout) -> CGFloat {
        let harnesses: CGFloat = layout.harnesses.reduce(16) { $0 + $1.height + 2 }
            + (source.manageHarnesses == nil ? 0 : 36)
        let rows = layout.area == .rows ? layout.models(matching: search) : []
        let models: CGFloat = rows.reduce(16) { $0 + ($1.detail == nil ? 36 : 48) + 2 } + (layout.showsSearch ? 44 : 0)
        let natural = max(layout.showsHarnesses ? harnesses : 0, layout.area == .rows ? models : 92)
        return min(natural, Self.maxMiddleHeight) * interfaceScale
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
