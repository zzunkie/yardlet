import SwiftUI

private struct WorkSurfaceExpansionKey: EnvironmentKey {
    static let defaultValue: Binding<Bool>? = nil
}

private struct WorkSurfaceBelowAreaHeaderKey: EnvironmentKey {
    static let defaultValue = false
}

extension TaskSidePanelTabs {
    @MainActor
    static func tab(_ id: String, filePaths: [String] = [], browserTabs: TaskBrowserTabs? = nil,
                    simulator: ((UUID) -> WorkSurfaceTab)? = nil) -> WorkSurfaceTab? {
        tab(id, filePaths: filePaths, browserTabs: browserTabs, simulator: simulator,
            fileSymbol: SessionRailOutputsCard.symbol)
    }

    static func choices(canOpenSideChat: Bool, offersReview: Bool? = nil,
                        offersSimulator: Bool = false) -> [WorkSurfaceTab] {
        choices(canOpenSideChat: canOpenSideChat, offersReview: offersReview, offersSimulator: offersSimulator) { id in
            switch id {
            case "diff": MacShortcut.surfaceReview.binding?.displayText
            case "terminal": MacShortcut.toggleTerminal.binding?.displayText
            case "browser": MacShortcut.surfaceBrowser.binding?.displayText
            default: nil
            }
        }
    }
}

extension TaskWorkspaceState {
    var shownFileTab: WorkSurfaceTab? {
        guard let id = panels.trailingSurfaceID,
              id == "files" || TaskSurfaceNavigationProjection.filePath(inTab: id) != nil else { return nil }
        return TaskSidePanelTabs.tab(id, filePaths: openFilePaths)
    }
}

extension TaskSidePanelTabs {
    static var draftChoices: [WorkSurfaceTab] {
        let all = choices(canOpenSideChat: false)
        return ["terminal", "browser", "files"].compactMap { id in all.first { $0.id == id } }
    }
}

struct WorkSurfaceNavigation: Sendable {
    var tabs: [WorkSurfaceTab]
    var activeID: String?
    var choices: [WorkSurfaceTab]
    var taskChoices: @MainActor @Sendable () -> [WorkSurfaceTab] = { [] }
    var select: @MainActor @Sendable (String) -> Void
    var open: @MainActor @Sendable (String) -> Void
    var closeTab: @MainActor @Sendable (String) -> Void
    var closeTabs: @MainActor @Sendable ([String]) -> Void = { _ in }
    var closePanel: @MainActor @Sendable () -> Void
    var openInWindowTab: (@MainActor @Sendable () -> Void)? = nil
    var kind: WorkSurfacePanelKind = .taskSidePanel
    var browserMenu: BrowserTabMenuActions? = nil
    var newTab: WorkSurfaceNewTab? = nil
    var terminalMenu: TerminalTabMenuActions? = nil
    var owner: UUID? = nil
}

enum WorkSurfacePanelKind: Sendable {
    case taskSidePanel
    case terminal
    case sidePanel

    var title: String {
        self == .terminal ? TaskCommandTitle.terminal(isShown: true) : TaskCommandTitle.sidePanel(isShown: true)
    }

    var symbol: String {
        self == .terminal ? TaskPanelSymbol.terminal : TaskPanelSymbol.sidePanel
    }

    var shortcut: KeyboardShortcut? {
        switch self {
        case .taskSidePanel: MacShortcut.toggleSidePanel.binding
        case .terminal: MacShortcut.toggleTerminal.binding
        case .sidePanel: nil
        }
    }

    var help: String { ShortcutHelp.text(title, shortcut) }
}

struct WorkSurfaceNewTab: Sendable {
    let help: String
    let action: @MainActor @Sendable () -> Void
}

private struct WorkSurfaceNavigationKey: EnvironmentKey {
    static let defaultValue: WorkSurfaceNavigation? = nil
}

extension EnvironmentValues {
    var workSurfaceExpansion: Binding<Bool>? {
        get { self[WorkSurfaceExpansionKey.self] }
        set { self[WorkSurfaceExpansionKey.self] = newValue }
    }
    var workSurfaceNavigation: WorkSurfaceNavigation? {
        get { self[WorkSurfaceNavigationKey.self] }
        set { self[WorkSurfaceNavigationKey.self] = newValue }
    }
    var workSurfaceBelowAreaHeader: Bool {
        get { self[WorkSurfaceBelowAreaHeaderKey.self] }
        set { self[WorkSurfaceBelowAreaHeaderKey.self] = newValue }
    }
}

struct WorkSurfacePanelControls: View {
    @Environment(\.workSurfaceExpansion) private var expansion
    @Environment(\.workSurfaceBelowAreaHeader) private var isBelowAreaHeader
    let kind: WorkSurfacePanelKind?
    var openInWindowTab: (@MainActor @Sendable () -> Void)? = nil
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if NewDesign.isOn {
                if let openInWindowTab {
                    ParityHeaderButton(
                        systemName: "arrow.up.forward.square",
                        help: L10n.string("Open in Window Tab"),
                        action: openInWindowTab
                    )
                } else if let expansion {
                    ParityHeaderButton(
                        systemName: expansion.wrappedValue ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                        help: L10n.string(expansion.wrappedValue ? "Restore split view" : "Expand panel")
                    ) { expansion.wrappedValue.toggle() }
                }
                ParityHeaderButton(systemName: "xmark", help: L10n.string("Close"), action: onClose)
            } else {
                if let expansion {
                    ParityHeaderButton(
                        systemName: expansion.wrappedValue ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                        help: L10n.string(expansion.wrappedValue ? "Restore split view" : "Expand panel")
                    ) { expansion.wrappedValue.toggle() }
                }
                if kind == .taskSidePanel && isBelowAreaHeader {
                    EmptyView()
                } else if let kind {
                    ParityHeaderButton(systemName: kind.symbol, help: kind.title, shortcut: kind.shortcut, action: onClose)
                } else {
                    ParityHeaderButton(systemName: "xmark", help: L10n.string("Close panel"), action: onClose)
                }
            }
        }
    }
}

struct WorkSurfaceHeader<Trailing: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.workSurfaceNavigation) private var navigation
    @Environment(\.workSurfaceHeaderRow) private var sharedRow
    @Environment(\.windowDrag) private var drag
    @State private var frames = WindowStripFrames<String>()
    @State private var token = UUID()
    let title: String
    let systemName: String
    var harness: HarnessKind? = nil
    var favicon: Data? = nil
    var isLoading = false
    let workspaceURL: URL?
    let status: String?
    let statusTint: Color
    let onClose: () -> Void
    var showsPanelControls = true
    @ViewBuilder let trailing: () -> Trailing

    init(
        title: String,
        systemName: String,
        harness: HarnessKind? = nil,
        favicon: Data? = nil,
        isLoading: Bool = false,
        workspaceURL: URL? = nil,
        status: String? = nil,
        statusTint: Color = ParityTheme.text2,
        showsPanelControls: Bool = true,
        onClose: @escaping () -> Void,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.showsPanelControls = showsPanelControls
        self.title = title
        self.systemName = systemName
        self.harness = harness
        self.favicon = favicon
        self.isLoading = isLoading
        self.workspaceURL = workspaceURL
        self.status = status
        self.statusTint = statusTint
        self.onClose = onClose
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 4) {
            if let navigation {
                Group {
                    if navigation.tabs.contains(where: { TaskSurfaceNavigationProjection.filePath(inTab: $0.id) != nil }) {
                        fittingTabStrip(navigation)
                    } else {
                        tabStrip(navigation)
                    }
                }
                .workSurfaceTabTrack()
                .layoutPriority(1)
                if let newTab = navigation.newTab {
                    ParityHeaderButton(systemName: "plus", help: newTab.help, action: newTab.action)
                } else if !navigation.choices.isEmpty {
                    WorkSurfaceOpenMenu(choices: navigation.choices, taskChoices: navigation.taskChoices,
                                        onSelect: navigation.open)
                }
            } else {
                activeTab(fillsRoom: false)
            }
            Spacer(minLength: 0)
                .overlay { if let row, row.isTitleBar { WindowDragRegion().frame(height: row.height) } }
            if let status {
                if NewDesign.isOn {
                    ViewThatFits(in: .horizontal) {
                        statusText(status)
                        Color.clear.frame(width: 0, height: 0)
                    }
                    .layoutPriority(-1)
                } else {
                    statusText(status).layoutPriority(-1)
                }
            }
            trailing().fixedSize(horizontal: true, vertical: false)
            if showsPanelControls {
                WorkSurfacePanelControls(kind: navigation?.kind,
                                         openInWindowTab: navigation?.openInWindowTab,
                                         onClose: navigation?.closePanel ?? onClose)
            }
        }
        .padding(.horizontal, WorkSurfaceDesign.headerInset)
        .frame(height: row?.height ?? WorkSurfaceDesign.headerHeight)
        .environment(\.parityHeaderControls, true)
        .background(ParityTheme.canvas)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
            if frames.placeStrip(at: frame) { registerStrip() }
        }
        .onChange(of: navigation?.tabs.map(\.id), initial: true) { registerStrip() }
        .onDisappear {
            if let owner = navigation?.owner { drag?.removePanelStrip(owner: owner, token: token) }
        }
    }

    private func statusText(_ status: String) -> some View {
        Text(status).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(statusTint)
            .lineLimit(1).truncationMode(.middle).help(status)
    }

    private func registerStrip() {
        guard let navigation, let owner = navigation.owner,
              let strip = frames.dropStrip(listing: navigation.tabs.map(\.id)) else { return }
        drag?.setPanelStrip(strip, owner: owner, token: token)
    }

    private func slide(_ index: Int, _ navigation: WorkSurfaceNavigation) -> CGFloat {
        guard let drag, let owner = navigation.owner, case let .panelTab(from, tabID)? = drag.subject, from == owner,
              let dragged = navigation.tabs.firstIndex(where: { $0.id == tabID }) else { return 0 }
        var gap: Int?
        if case let .panelTabs(target, index)? = drag.target, target == owner { gap = index }
        let width = (frames.frame(of: tabID)?.width ?? 0) + 4
        return drag.slide(index: index, dragged: dragged, gap: gap, width: width,
                          tabs: frames.frames(of: navigation.tabs.map(\.id)))
    }

    private func dragPreview(_ tab: WorkSurfaceTab) -> WindowDragPreview {
        WindowDragPreview(title: tab.title, systemName: tab.systemName, harness: tab.harness)
    }

    private var row: WorkSurfaceHeaderRow? { navigation == nil ? nil : sharedRow }

    @ViewBuilder
    private func fittingTabStrip(_ navigation: WorkSurfaceNavigation) -> some View {
        let count = navigation.tabs.count + (navigation.tabs.contains { $0.id == navigation.activeID } ? 0 : 1)
        let minimum = PanelTabMetrics.shownMinWidth + CGFloat(max(0, count - 1)) * (PanelTabMetrics.markWidth + PanelTabMetrics.spacing)
        ViewThatFits(in: .horizontal) {
            tabStrip(navigation).frame(idealWidth: minimum)
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    tabStrip(navigation)
                }
                .scrollIndicators(.hidden)
                .onChange(of: navigation.activeID, initial: true) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func tabStrip(_ navigation: WorkSurfaceNavigation) -> some View {
        PanelTabStripLayout(shown: navigation.tabs.firstIndex { $0.id == navigation.activeID } ?? navigation.tabs.count) {
            ForEach(Array(navigation.tabs.enumerated()), id: \.element.id) { index, tab in
                Group {
                    if tab.id == navigation.activeID {
                        activeTab(fillsRoom: true)
                            .contextMenu { WorkSurfaceTabMenu(tabID: tab.id, navigation: navigation) }
                    } else {
                        WorkSurfaceTabButton(tab: tab, onSelect: { navigation.select(tab.id) },
                                             onClose: { navigation.closeTab(tab.id) },
                                             onMute: BrowserTabMuteButton.action(tab, navigation)) {
                            WorkSurfaceTabMenu(tabID: tab.id, navigation: navigation)
                        }
                    }
                }
                .id(tab.id)
                .modifier(PanelTabDrag(owner: navigation.owner, tab: tab.id, preview: dragPreview(tab)))
                .offset(x: slide(index, navigation))
                .zIndex(drag?.subject == navigation.owner.map { .panelTab(owner: $0, tab: tab.id) } ? 1 : 0)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    if frames.place(tab.id, at: frame) { registerStrip() }
                }
            }
            if !navigation.tabs.contains(where: { $0.id == navigation.activeID }) { activeTab(fillsRoom: true) }
        }
        .animation(.easeOut(duration: 0.15), value: drag?.target)
    }

    private func activeTab(fillsRoom: Bool) -> some View {
        PanelTabRoom(fills: fillsRoom) {
            HStack(spacing: WorkSurfaceDesign.tabIconGap) {
                WorkSurfaceTabIcon(systemName: systemName, harness: harness, favicon: favicon, isLoading: isLoading)
                    .foregroundStyle(.secondaryText)
                    .allowsHitTesting(false)
                Text(title)
                    .font(.parity(.control, weight: NewDesign.isOn ? .semibold : .medium, scale: interfaceScale))
                    .lineLimit(1).truncationMode(.middle)
                    .allowsHitTesting(false)
                    .accessibilityValue(workspaceURL.map { $0.isFileURL ? $0.lastPathComponent : "" } ?? "")
                if let navigation, let shown = navigation.tabs.first(where: { $0.id == navigation.activeID }),
                   let mute = BrowserTabMuteButton.action(shown, navigation) {
                    BrowserTabMuteButton(tab: shown, action: mute)
                }
                ParityTabCloseButton(help: L10n.string("Close tab"),
                                     accessibilityLabel: L10n.format("Close tab %@", title), action: onClose)
                    .disabled(navigation?.tabs.first(where: { $0.id == navigation?.activeID })?.isClosable == false)
            }
            .padding(.leading, 9).padding(.trailing, 3)
            .frame(height: WorkSurfaceDesign.tabHeight)
        }
        .background { TabDragHandle().help(workspaceURL.map { $0.isFileURL ? $0.path(percentEncoded: false) : "" } ?? "") }
        .background { ParityTabBackground(isSelected: true) }
        .layoutPriority(1)
    }
}

private struct PanelTabDrag: ViewModifier {
    let owner: UUID?
    let tab: String
    let preview: WindowDragPreview

    func body(content: Content) -> some View {
        if let owner {
            content.windowDraggable(.panelTab(owner: owner, tab: tab), preview: preview)
        } else {
            content
        }
    }
}

private struct PanelTabStripLayout: Layout {
    let shown: Int

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: widths(proposal.width, subviews).reduce(0, +) + spacing(subviews), height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(bounds.width, subviews)) {
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + PanelTabMetrics.spacing
        }
    }

    private func spacing(_ subviews: Subviews) -> CGFloat {
        PanelTabMetrics.spacing * CGFloat(max(0, subviews.count - 1))
    }

    private func widths(_ available: CGFloat?, _ subviews: Subviews) -> [CGFloat] {
        let natural = subviews.map { $0.sizeThatFits(ProposedViewSize(width: .infinity, height: nil)).width }
        if NewDesign.isOn, subviews.count > 1 {
            return PanelTabMetrics.designWidths(natural: natural, shown: shown, room: (available ?? .infinity) - spacing(subviews))
        }
        return PanelTabMetrics.widths(natural: natural, shown: shown, room: (available ?? .infinity) - spacing(subviews))
    }
}

private struct PanelTabRoom: Layout {
    var fills = true

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(proposal) ?? .zero
        guard fills, let width = proposal.width, width.isFinite else { return size }
        return CGSize(width: width, height: size.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading,
                              proposal: ProposedViewSize(width: bounds.width, height: bounds.height))
    }
}

private final class MeasuredTabWidths {
    var room: CGFloat = .infinity
    var titled: CGFloat = 0
}

private struct WorkSurfaceTabButton<Menu: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let tab: WorkSurfaceTab
    let onSelect: () -> Void
    let onClose: () -> Void
    var onMute: (() -> Void)? = nil
    @ViewBuilder let menu: () -> Menu
    @State private var isHovering = false
    @State private var showsTitle = true
    @State private var widths = MeasuredTabWidths()

    var body: some View {
        Button(action: onSelect) {
            PanelTabRoom {
                titled(iconPlaceholder: !showsTitle).opacity(showsTitle ? 1 : 0)
            }
            .clipped()
            .background {
                titled(iconPlaceholder: true).fixedSize().hidden()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured in
                        widths.titled = measured
                        updateShowsTitle()
                    }
            }
            .foregroundStyle(.secondaryText)
            .frame(height: WorkSurfaceDesign.tabHeight)
            .overlay { if !showsTitle { icon.foregroundStyle(.secondaryText) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAction(named: Text(L10n.string("Close tab"))) { if tab.isClosable { onClose() } }
        .overlay(alignment: .trailing) {
            HStack(spacing: 0) {
                if let onMute, showsTitle {
                    BrowserTabMuteButton(tab: tab, action: onMute)
                        .background {
                            Circle().fill(ParityTheme.canvas)
                                .overlay(Circle().fill(isHovering ? ParityTheme.hoverFill : .clear))
                                .frame(width: 18, height: 18)
                        }
                }
                if isHovering && showsTitle {
                    ParityTabCloseButton(help: L10n.string("Close tab"),
                                         accessibilityLabel: L10n.format("Close tab %@", tab.title), action: onClose)
                        .disabled(!tab.isClosable)
                        .background {
                            Circle().fill(ParityTheme.canvas).overlay(Circle().fill(ParityTheme.hoverFill))
                                .frame(width: 18, height: 18)
                        }
                }
            }
            .padding(.trailing, 3)
        }
        .contextMenu { menu() }
        .background { ParityTabBackground(isSelected: false, isHovering: isHovering) }
        .onHover { isHovering = $0 }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { measured in
            widths.room = measured
            updateShowsTitle()
        }
    }

    private func updateShowsTitle() {
        let shows = widths.room >= min(PanelTabMetrics.titledWidth, widths.titled) - 0.5
        if showsTitle != shows { showsTitle = shows }
    }

    private func titled(iconPlaceholder: Bool) -> some View {
        HStack(spacing: WorkSurfaceDesign.tabIconGap) {
            if iconPlaceholder && tab.isLoading {
                Color.clear.frame(width: 16, height: 16)
            } else {
                icon
            }
            Text(tab.title).font(.parity(.control, scale: interfaceScale)).lineLimit(1).truncationMode(.middle)
            if onMute != nil { Color.clear.frame(width: 14, height: 16) }
        }
        .padding(.horizontal, WorkSurfaceDesign.tabInset)
    }

    private var icon: some View {
        WorkSurfaceTabIcon(systemName: tab.systemName, harness: tab.harness, favicon: tab.favicon,
                           isLoading: tab.isLoading, isDiscarded: tab.isDiscarded)
            .modifier(BrowserTabMarks(waits: tab.waitNote != nil, agent: tab.isAgentUsing))
    }

    private var help: String {
        [tab.title, tab.waitNote, tab.isAgentUsing ? L10n.string("The agent is using this tab") : nil]
            .compactMap { $0 }.joined(separator: "\n")
    }
}

private struct BrowserTabMuteButton: View {
    let tab: WorkSurfaceTab
    let action: () -> Void

    static func action(_ tab: WorkSurfaceTab, _ navigation: WorkSurfaceNavigation) -> (() -> Void)? {
        guard let audio = tab.audio, let key = TaskSurfaceNavigationProjection.browserKey(inTab: tab.id),
              let menu = navigation.browserMenu, menu.canMute(key) else { return nil }
        return { menu.setMuted(key, audio != .muted) }
    }

    var body: some View {
        let muted = tab.audio == .muted
        ParityTabCloseButton(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                             help: muted ? L10n.string("Unmute Tab") : L10n.string("Mute Tab"),
                             accessibilityLabel: muted ? L10n.format("Unmute tab %@", tab.title) : L10n.format("Mute tab %@", tab.title),
                             action: action)
    }
}

private struct BrowserTabMarks: ViewModifier {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let waits: Bool
    let agent: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .topTrailing) {
                if waits {
                    Circle().fill(.orange)
                        .frame(width: 7, height: 7)
                        .overlay { Circle().stroke(ParityTheme.canvas, lineWidth: 1.5) }
                        .offset(x: 3, y: -3)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if agent {
                    Image(systemName: "sparkles")
                        .font(.system(size: 7 * interfaceScale, weight: .bold))
                        .foregroundStyle(.tint)
                        .padding(1.5)
                        .background(ParityTheme.canvas, in: Circle())
                        .offset(x: 4, y: 4)
                }
            }
    }
}

struct WorkSurfaceTabIcon: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let systemName: String
    var harness: HarnessKind? = nil
    var favicon: Data? = nil
    var isLoading = false
    var isDiscarded = false

    var body: some View {
        if isLoading {
            ProgressView().controlSize(.mini).frame(width: 16, height: 16)
        } else if let harness {
            HarnessIdentityIcon(harness: harness, size: 14)
        } else if isDiscarded {
            Group {
                if let favicon, let image = BrowserFaviconImage.image(favicon) {
                    Image(nsImage: image).resizable().interpolation(.high).frame(width: 10, height: 10)
                        .clipShape(RoundedRectangle(cornerRadius: 2))
                } else {
                    Image(systemName: systemName).font(.system(size: 8 * interfaceScale))
                }
            }
            .opacity(0.6)
            .frame(width: 16, height: 16)
            .overlay(Circle().strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [2, 1.5])))
        } else if let favicon, let image = BrowserFaviconImage.image(favicon) {
            Image(nsImage: image).resizable().interpolation(.high).frame(width: 16, height: 16)
                .clipShape(RoundedRectangle(cornerRadius: 3))
        } else {
            Image(systemName: systemName)
                .font(.system(size: 12 * interfaceScale))
                .frame(width: 16 * interfaceScale, height: 16 * interfaceScale)
        }
    }
}

private struct WorkSurfaceOpenMenu: View {
    let choices: [WorkSurfaceTab]
    var taskChoices: @MainActor @Sendable () -> [WorkSurfaceTab] = { [] }
    let onSelect: @MainActor @Sendable (String) -> Void

    var body: some View {
        let taskChoices = taskChoices()
        return ParityHeaderMenu(systemName: "plus", help: L10n.string("Open panel")) {
            ForEach(choices) { choice in
                Button { onSelect(choice.id) } label: { Label(choice.title, systemImage: choice.systemName) }
                    .disabled(!choice.isAvailable)
            }
            if !taskChoices.isEmpty {
                Divider()
                Menu(L10n.string("Tasks")) {
                    ForEach(taskChoices) { choice in
                        Button { onSelect(choice.id) } label: {
                            Label {
                                Text(choice.title)
                            } icon: {
                                if let harness = choice.harness,
                                   let image = HarnessLogoCatalog.icon(for: harness, size: 16) {
                                    Image(nsImage: image)
                                } else {
                                    Image(systemName: choice.systemName)
                                }
                            }
                        }
                    }
                    Divider()
                    Button(L10n.string("All Tasks…")) { onSelect(TaskSurfaceNavigationProjection.launcherID) }
                }
            }
        }
    }
}

struct WorkSurfaceEmptyState<Actions: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let title: String
    var message: String? = nil
    var systemName: String? = nil
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        VStack(spacing: 9) {
            if let systemName {
                Image(systemName: systemName)
                    .font(.system(size: 19 * interfaceScale, weight: .medium))
                    .foregroundStyle(.tertiaryText)
            }
            Text(title)
                .font(.yardlet(.callout, scale: interfaceScale).weight(systemName == nil ? .regular : .semibold))
                .foregroundStyle(systemName == nil ? .secondaryText : NewDesign.isOn ? AnyShapeStyle(ParityTheme.text) : AnyShapeStyle(.primary))
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 420)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if Actions.self != EmptyView.self { actions().padding(.top, 4) }
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension WorkSurfaceEmptyState where Actions == EmptyView {
    init(title: String, message: String? = nil, systemName: String? = nil) {
        self.init(title: title, message: message, systemName: systemName) { EmptyView() }
    }
}
