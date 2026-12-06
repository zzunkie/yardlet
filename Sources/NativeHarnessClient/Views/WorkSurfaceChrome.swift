import SwiftUI

private struct WorkSurfaceExpansionKey: EnvironmentKey {
    static let defaultValue: Binding<Bool>? = nil
}

private struct WorkSurfaceBelowAreaHeaderKey: EnvironmentKey {
    static let defaultValue = false
}

struct WorkSurfaceTab: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let systemName: String
    /// A choice the task cannot open stays in the menu, dimmed, so every harness shows the same menu.
    var isAvailable = true
    var isClosable = true
    /// Another task's conversation shows its harness's mark in place of the symbol.
    var harness: HarnessKind? = nil
    /// The key that opens it, which the launcher shows beside it as the Codex app's does.
    var shortcut: String? = nil
    /// Under the title in the launcher: another task's project.
    var detail: String? = nil
    /// A browser tab's page icon (PNG), shown in place of the symbol.
    var favicon: Data? = nil
    /// A browser tab whose page is loading.
    var isLoading = false
    /// What a browser tab waits on from the person, in words (`BrowserPersonWaitText`); its mark says so.
    var waitNote: String? = nil
    /// The agent works in this browser tab (it used it last in its turn).
    var isAgentUsing = false
    /// A browser tab the memory saver discarded.
    var isDiscarded = false
}

/// A task's side-panel tabs and + menu. They are the same for every harness.
enum TaskSidePanelTabs {
    /// The tab another task's conversation shows as.
    static func taskTab(_ session: SessionRecord, project: String? = nil) -> WorkSurfaceTab {
        WorkSurfaceTab(id: TaskSurfaceNavigationProjection.taskTabID(session.id), title: session.title,
                       systemName: "text.bubble", harness: session.harness, detail: project)
    }

    /// One of the task's browser tabs: its page's title and icon, as the Codex app's side panel shows a
    /// browser tab.
    @MainActor
    static func browserTab(_ key: UUID, in tabs: TaskBrowserTabs) -> WorkSurfaceTab {
        let tab = tabs.tab(key)
        return WorkSurfaceTab(id: TaskSurfaceNavigationProjection.browserTabID(key),
                              title: BrowserTabTitle.make(pageTitle: tab?.title ?? "", address: tab?.address),
                              systemName: "globe", favicon: tab?.favicon, isLoading: tab?.isLoading ?? false,
                              waitNote: tab?.wait.map { BrowserPersonWaitText.describe($0, site: tab?.site) },
                              isAgentUsing: tab?.isAgentUsing ?? false, isDiscarded: tab?.isDiscarded ?? false)
    }

    /// The pages the task's browser tabs showed that the launcher and a new tab's start page offer again
    /// (`TaskBrowserTabs.suggestedPages`), each by its address, with its title, its site and the site's icon when a
    /// tab showed it since Yardlet started.
    @MainActor
    static func visitedPageTabs(_ tabs: TaskBrowserTabs, icons: BrowserAddressHistory?, limit: Int) -> [WorkSurfaceTab] {
        tabs.suggestedPages(limit: limit).map { page in
            WorkSurfaceTab(id: page.address, title: BrowserTabTitle.make(pageTitle: page.title, address: page.address),
                           systemName: "globe", detail: BrowserAddressHistory.site(of: page.address) ?? page.address,
                           favicon: icons?.icon(of: page.address))
        }
    }

    /// - Parameter simulator: a Simulator tab by its key, while the panel offers them; without it they are left out.
    @MainActor
    static func tab(_ id: String, filePaths: [String] = [], browserTabs: TaskBrowserTabs? = nil,
                    simulator: ((UUID) -> WorkSurfaceTab)? = nil) -> WorkSurfaceTab? {
        if let path = TaskSurfaceNavigationProjection.filePath(inTab: id) {
            let url = URL(filePath: path)
            func components(_ path: String) -> [Substring] {
                var parts = path.split(separator: "/", omittingEmptySubsequences: false)
                while parts.count > 1 && parts.last?.isEmpty == true { parts.removeLast() }
                return parts
            }
            let parts = components(path)
            let peers = filePaths.map(components).filter { $0 != parts }
            var length = 1
            while length < parts.count && peers.contains(where: { $0.suffix(length).elementsEqual(parts.suffix(length)) }) {
                length += 1
            }
            let title = parts.suffix(length).joined(separator: "/")
            return WorkSurfaceTab(id: id, title: title.isEmpty ? url.lastPathComponent : title,
                                  systemName: SessionRailOutputsCard.symbol(url))
        }
        if let key = TaskSurfaceNavigationProjection.browserKey(inTab: id) {
            return browserTabs.map { browserTab(key, in: $0) }
        }
        if let key = TaskSurfaceNavigationProjection.simulatorKey(inTab: id) {
            return simulator?(key)
        }
        return switch id {
        case "diff":
            WorkSurfaceTab(id: id, title: L10n.string("Review"), systemName: "plus.rectangle")
        case "files":
            WorkSurfaceTab(id: id, title: L10n.string("Files"), systemName: "folder")
        case "sideChat":
            WorkSurfaceTab(id: id, title: L10n.string("Side chat"), systemName: "bubble.left.and.bubble.right")
        case TaskSurfaceNavigationProjection.terminalID:
            WorkSurfaceTab(id: id, title: L10n.string("Terminal"), systemName: "terminal")
        default:
            nil
        }
    }

    /// The launcher's and the + menu's choices, in the Codex app's order (`Wjl`): in a repository
    /// Review, Terminal, Browser, Files, then Side chat; elsewhere, where the Codex app offers no
    /// Changes, Files, Side chat, Browser and Terminal. Terminal opens below the conversation.
    /// Simulator stands after Browser while Settings › General › Simulator is on.
    /// - Parameter offersReview: false when no repository holds the task's folders and no turn
    ///   reported its changes; nil while that is not known yet, which offers it.
    static func choices(canOpenSideChat: Bool, offersReview: Bool? = nil,
                        offersSimulator: Bool = false) -> [WorkSurfaceTab] {
        let review = WorkSurfaceTab(id: "diff", title: L10n.string("Review"), systemName: "plus.rectangle",
                                    shortcut: MacShortcut.surfaceReview.binding?.displayText)
        // The View menu's key for the terminal, which the title bar's button names too (⌘3 also opens it).
        let terminal = WorkSurfaceTab(id: "terminal", title: L10n.string("Terminal"), systemName: "terminal",
                                      shortcut: MacShortcut.toggleTerminal.binding?.displayText)
        let browser = WorkSurfaceTab(id: "browser", title: L10n.string("Browser"), systemName: "globe",
                                     shortcut: MacShortcut.surfaceBrowser.binding?.displayText)
        let files = WorkSurfaceTab(id: "files", title: L10n.string("Files"), systemName: "folder")
        let sideChat = WorkSurfaceTab(id: "sideChat", title: L10n.string("Side chat"),
                                      systemName: "bubble.left.and.bubble.right", isAvailable: canOpenSideChat)
        let simulator = offersSimulator ? [simulatorChoice] : []
        return offersReview == false
            ? [files, sideChat, browser] + simulator + [terminal]
            : [review, terminal, browser] + simulator + [files, sideChat]
    }

    /// The launcher's and the + menu's Simulator, which opens a new Simulator tab.
    static var simulatorChoice: WorkSurfaceTab {
        WorkSurfaceTab(id: TaskSurfaceNavigationProjection.simulatorChoiceID, title: L10n.string("Simulator"),
                       systemName: SimulatorTabSymbol.name(for: nil))
    }

    /// A Simulator tab: the name of the device attached in it and its platform's symbol, or Simulator while none is.
    static func simulatorTab(_ key: UUID, device: SimulatorDevice?) -> WorkSurfaceTab {
        WorkSurfaceTab(id: TaskSurfaceNavigationProjection.simulatorTabID(key),
                       title: device?.name ?? L10n.string("Simulator"),
                       systemName: SimulatorTabSymbol.name(for: device?.platform))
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
    /// The new-task screen's choices, in the order the Claude app's New session header has them:
    /// Terminal, Browser, Files. Review and Side chat need a task.
    static var draftChoices: [WorkSurfaceTab] {
        let all = choices(canOpenSideChat: false)
        return ["terminal", "browser", "files"].compactMap { id in all.first { $0.id == id } }
    }
}

/// The side panel's tab strip, as in the Codex app: its open tabs, a + menu that opens another
/// panel, and closing the panel. The shown pane supplies its own tab's title and close action.
struct WorkSurfaceNavigation: Sendable {
    var tabs: [WorkSurfaceTab]
    var activeID: String?
    var choices: [WorkSurfaceTab]
    /// Recent tasks whose conversations the + menu's Tasks submenu opens as tabs; its "All Tasks…"
    /// opens the launcher (`open(launcherID)`). Read by the menu itself, so the task list it reads
    /// redraws the menu alone.
    var taskChoices: @MainActor @Sendable () -> [WorkSurfaceTab] = { [] }
    /// Shows an open tab.
    var select: @MainActor @Sendable (String) -> Void
    /// Opens a + menu choice.
    var open: @MainActor @Sendable (String) -> Void
    var closeTab: @MainActor @Sendable (String) -> Void
    /// Closes several tabs at once: a tab menu's Close Other Tabs and Close Tabs to the Right.
    var closeTabs: @MainActor @Sendable ([String]) -> Void = { _ in }
    var closePanel: @MainActor @Sendable () -> Void
    /// What `closePanel` hides, which the panel's close button names.
    var kind: WorkSurfacePanelKind = .taskSidePanel
    /// A browser tab's own items in its tab menu; nil leaves them out.
    var browserMenu: BrowserTabMenuActions? = nil
    /// A + that opens another tab of the same kind at once, in place of the menu of `choices`: the
    /// terminal's.
    var newTab: WorkSurfaceNewTab? = nil
    /// A terminal tab's own items in its tab menu; nil leaves them out.
    var terminalMenu: TerminalTabMenuActions? = nil
    /// Whose panel it is (a task, or the new-task screen's `TaskWorkspaceStore.draftID`): its tabs drag
    /// along the strip, and another task's conversation drags out to a pane or the window's tabs
    /// (`WindowDragState`). Nil where the tabs do not drag.
    var owner: UUID? = nil
}

/// The panel a header's close button hides, named as the View menu and the title bar's toggle for that
/// panel name it, with the same key.
enum WorkSurfacePanelKind: Sendable {
    /// A task's or the new-task screen's side panel: View › Hide side panel (⌥⌘B).
    case taskSidePanel
    /// The terminal below the conversation: View › Hide terminal (⌘J).
    case terminal
    /// A side panel no View menu item hides, as Mail's.
    case sidePanel

    var title: String {
        self == .terminal ? TaskCommandTitle.terminal(isShown: true) : TaskCommandTitle.sidePanel(isShown: true)
    }

    /// The title bar's toggle for the same panel, so the button does not read as the shown tab's ✕ beside it.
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

    /// The close button's tooltip.
    var help: String { ShortcutHelp.text(title, shortcut) }
}

/// The strip's + for another tab of its kind, and what it says.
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
    /// The side panel sits below the task area's header, which then runs over it with the panel's own
    /// toggle (`TaskWorkspaceLayout`): floating over the conversation's edge, as a sheet, or in its place.
    var workSurfaceBelowAreaHeader: Bool {
        get { self[WorkSurfaceBelowAreaHeaderKey.self] }
        set { self[WorkSurfaceBelowAreaHeaderKey.self] = newValue }
    }
}

struct WorkSurfacePanelControls: View {
    @Environment(\.workSurfaceExpansion) private var expansion
    @Environment(\.workSurfaceBelowAreaHeader) private var isBelowAreaHeader
    /// The panel the close button hides; nil where the header has no panel around it and closes its own view.
    let kind: WorkSurfacePanelKind?
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            if let expansion {
                ParityHeaderButton(
                    systemName: expansion.wrappedValue ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                    help: L10n.string(expansion.wrappedValue ? "Restore split view" : "Expand panel")
                ) { expansion.wrappedValue.toggle() }
            }
            // Below the area's header, the header's own toggle for the task's side panel sits right above
            // this one; the panel does not draw it a second time.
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

struct WorkSurfaceHeader<Trailing: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.workSurfaceNavigation) private var navigation
    /// The panel's tab strip shares the task area's header row (`TaskWorkspaceLayout`).
    @Environment(\.workSurfaceHeaderRow) private var sharedRow
    @Environment(\.windowDrag) private var drag
    /// The tabs' frames in the window, and the strip's, for dragging a tab along it.
    @State private var tabFrames: [String: CGRect] = [:]
    @State private var stripFrame: CGRect = .zero
    /// This strip's registration, which a strip that replaced it keeps.
    @State private var token = UUID()
    let title: String
    let systemName: String
    /// Another task's conversation shows its harness's mark in place of the symbol.
    var harness: HarnessKind? = nil
    /// A browser tab shows its page's icon in place of the symbol, and a spinner while it loads.
    var favicon: Data? = nil
    var isLoading = false
    let workspaceURL: URL?
    let status: String?
    let statusTint: Color
    let onClose: () -> Void
    /// Off for a strip inside a panel whose own header has them (the terminal's tabs in the side panel).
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
        statusTint: Color = .secondary,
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
                // Offered the row first, the tabs keep their titles while they fit; the empty part after them
                // takes what they leave rather than half the row.
                Group {
                    if navigation.tabs.contains(where: { TaskSurfaceNavigationProjection.filePath(inTab: $0.id) != nil }) {
                        fittingTabStrip(navigation)
                    } else {
                        tabStrip(navigation)
                    }
                }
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
            // The empty part takes only the room the tabs and the status leave (a flexible view in its place
            // shared the room with the tabs); in the window's title bar it moves the window as the rest of the
            // bar does, over the row's height, since a spacer has none.
            Spacer(minLength: 0)
                .overlay { if let row, row.isTitleBar { WindowDragRegion().frame(height: row.height) } }
            if let status {
                // The tabs keep their room; a long status shortens first.
                Text(status).font(.yardlet(.caption, scale: interfaceScale)).foregroundStyle(statusTint)
                    .lineLimit(1).truncationMode(.middle).help(status)
                    .layoutPriority(-1)
            }
            trailing().fixedSize(horizontal: true, vertical: false)
            if showsPanelControls {
                WorkSurfacePanelControls(kind: navigation?.kind, onClose: navigation?.closePanel ?? onClose)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: row?.height ?? 42)
        // The panel's own buttons draw as the title bar's beside them.
        .environment(\.parityHeaderControls, true)
        .background(ParityTheme.canvas)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { stripFrame = $0 }
        .onChange(of: stripFrame, initial: true) { registerStrip() }
        .onChange(of: tabFrames, initial: true) { registerStrip() }
        .onChange(of: navigation?.tabs.map(\.id)) { registerStrip() }
        .onDisappear {
            if let owner = navigation?.owner { drag?.removePanelStrip(owner: owner, token: token) }
        }
    }

    private func registerStrip() {
        guard let navigation, let owner = navigation.owner else { return }
        let ids = navigation.tabs.map(\.id)
        let frames = ids.compactMap { tabFrames[$0] }
        guard frames.count == ids.count else { return }
        drag?.setPanelStrip(WindowDropGeometry.Strip(frame: stripFrame, tabs: frames, ids: ids.map(AnyHashable.init)),
                            owner: owner, token: token)
    }

    /// The tab of this strip being dragged along it, and the gap it would take.
    private func slide(_ index: Int, _ navigation: WorkSurfaceNavigation) -> CGFloat {
        guard let drag, let owner = navigation.owner, case let .panelTab(from, tabID)? = drag.subject, from == owner,
              let dragged = navigation.tabs.firstIndex(where: { $0.id == tabID }) else { return 0 }
        var gap: Int?
        if case let .panelTabs(target, index)? = drag.target, target == owner { gap = index }
        let width = (tabFrames[tabID]?.width ?? 0) + 4
        return drag.slide(index: index, dragged: dragged, gap: gap, width: width,
                          tabs: navigation.tabs.compactMap { tabFrames[$0.id] })
    }

    private func dragPreview(_ tab: WorkSurfaceTab) -> WindowDragPreview {
        WindowDragPreview(title: tab.title, systemName: tab.systemName, harness: tab.harness)
    }

    /// The shared row applies to the panel's own strip, the header that shows its tabs; a header drawn
    /// lower in a tab's content keeps its own height.
    private var row: WorkSurfaceHeaderRow? { navigation == nil ? nil : sharedRow }

    /// Below the combined icon widths the strip scrolls, leaving the + and panel controls in place.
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

    /// Every tab keeps its title while the strip has room, shortened evenly once it has not (`PanelTabStripLayout`).
    private func tabStrip(_ navigation: WorkSurfaceNavigation) -> some View {
        PanelTabStripLayout(shown: navigation.tabs.firstIndex { $0.id == navigation.activeID } ?? navigation.tabs.count) {
            ForEach(Array(navigation.tabs.enumerated()), id: \.element.id) { index, tab in
                Group {
                    if tab.id == navigation.activeID {
                        activeTab(fillsRoom: true)
                            .contextMenu { WorkSurfaceTabMenu(tabID: tab.id, navigation: navigation) }
                    } else {
                        WorkSurfaceTabButton(tab: tab, onSelect: { navigation.select(tab.id) },
                                             onClose: { navigation.closeTab(tab.id) }) {
                            WorkSurfaceTabMenu(tabID: tab.id, navigation: navigation)
                        }
                    }
                }
                .id(tab.id)
                .modifier(PanelTabDrag(owner: navigation.owner, tab: tab.id, preview: dragPreview(tab)))
                .offset(x: slide(index, navigation))
                .zIndex(drag?.subject == navigation.owner.map { .panelTab(owner: $0, tab: tab.id) } ? 1 : 0)
                // Read outside the offset: where the tab is laid out, not where it slid.
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { tabFrames[tab.id] = $0 }
            }
            // A Claude subtask shows in the panel without becoming one of its tabs.
            if !navigation.tabs.contains(where: { $0.id == navigation.activeID }) { activeTab(fillsRoom: true) }
        }
        .animation(.easeOut(duration: 0.15), value: drag?.target)
    }

    /// The shown tab; in the strip, the whole room the strip gives it. It drags by all of it but its close button
    /// (`TabDragHandle`).
    private func activeTab(fillsRoom: Bool) -> some View {
        PanelTabRoom(fills: fillsRoom) {
            HStack(spacing: 8) {
                WorkSurfaceTabIcon(systemName: systemName, harness: harness, favicon: favicon, isLoading: isLoading)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
                Text(title)
                    .font(.parity(.control, weight: .medium, scale: interfaceScale))
                    .lineLimit(1).truncationMode(.middle)
                    .allowsHitTesting(false)
                    .accessibilityValue(workspaceURL.map { $0.isFileURL ? $0.lastPathComponent : "" } ?? "")
                ParityTabCloseButton(help: L10n.string("Close tab"),
                                     accessibilityLabel: L10n.format("Close tab %@", title), action: onClose)
                    .disabled(navigation?.tabs.first(where: { $0.id == navigation?.activeID })?.isClosable == false)
            }
            .padding(.leading, 9).padding(.trailing, 3)
            .frame(height: ParityHeader.controlSize)
        }
        .background { TabDragHandle().help(workspaceURL.map { $0.isFileURL ? $0.path(percentEncoded: false) : "" } ?? "") }
        .background { ParityTabBackground(isSelected: true) }
        .layoutPriority(1)
    }
}

/// A side panel's tab drags along its strip, or another task's conversation out to a pane or the window's
/// tabs, where the panel has an owner.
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

/// The side panel's tab sizes. The tabs share the strip as Chrome's and the Claude app's do: each takes its
/// title's width up to `maxWidth`, and a strip too short for them shortens the widest first until they are even.
/// The shown tab keeps room for part of its title and its close button while the others can give way; the
/// others lose their titles before their icons.
enum PanelTabMetrics {
    static let spacing: CGFloat = 4
    static let maxWidth: CGFloat = 200
    /// The shown tab while the others can give way.
    static let shownMinWidth: CGFloat = 120
    /// The narrowest the shown tab gets once the others are down to their icons: its icon, a letter and its
    /// close button.
    static let shownFloor: CGFloat = 72
    /// Another tab at its narrowest: its icon.
    static let markWidth: CGFloat = 32
    /// The narrowest another tab shows its title in (its icon and a few letters); narrower, its icon alone.
    static let titledWidth: CGFloat = 68

    /// Each tab's width, `natural` being each one's whole title and `room` the strip's width without the spacing.
    static func widths(natural: [CGFloat], shown: Int, room: CGFloat) -> [CGFloat] {
        let natural = natural.map { min(maxWidth, $0) }
        let even = shared(natural, room: room)
        guard natural.indices.contains(shown), even[shown] < min(natural[shown], shownMinWidth) else { return even }
        let others = natural.indices.filter { $0 != shown }
        var widths = natural
        widths[shown] = min(natural[shown], shownMinWidth)
        let rest = shared(others.map { natural[$0] }, room: room - widths[shown], floor: markWidth)
        for (index, width) in zip(others, rest) { widths[index] = width }
        // The others at their icons and still short: the shown tab gives way down to its floor.
        widths[shown] = max(min(natural[shown], shownFloor), min(widths[shown], room - rest.reduce(0, +)))
        return widths
    }

    /// The widths under the one cap whose total is `room`, each at most its natural width and none below
    /// `floor` (a strip short even of the floors overflows).
    static func shared(_ natural: [CGFloat], room: CGFloat, floor: CGFloat = 0) -> [CGFloat] {
        guard natural.reduce(0, +) > room else { return natural }
        var remaining = room, left = CGFloat(natural.count)
        for width in natural.sorted() {
            guard width <= remaining / left else { break }
            remaining -= width
            left -= 1
        }
        let cap = max(floor, remaining / max(left, 1))
        return natural.map { min($0, cap) }
    }
}

/// Lays the side panel's tabs in a row at `PanelTabMetrics.widths`: as wide as their titles while they fit,
/// so the strip takes the room the panel's header has after its buttons.
private struct PanelTabStripLayout: Layout {
    /// The shown tab's place.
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
        // Each tab with all the room it could take: its whole title.
        let natural = subviews.map { $0.sizeThatFits(ProposedViewSize(width: .infinity, height: nil)).width }
        return PanelTabMetrics.widths(natural: natural, shown: shown, room: (available ?? .infinity) - spacing(subviews))
    }
}

/// A tab in the room the strip gives it (`fills`): exactly that room, so a tab squeezed to its icon takes no more
/// than its slot. A title cut to fit ends a few points short of the room at a letter, and the tab's background
/// still fills it; what holds more than the room is clipped by the tab. Offered unlimited room, as the strip asks
/// each tab for its whole title, it is as wide as what it holds.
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

/// The widths a side panel tab compares to decide whether its title shows (`WorkSurfaceTabButton`).
private final class MeasuredTabWidths {
    var room: CGFloat = .infinity
    var titled: CGFloat = 0
}

/// A tab that is open in the side panel but not shown. Hovering a titled tab shows its close
/// button over the end of the title, so the strip does not shift; every tab closes from its menu.
private struct WorkSurfaceTabButton<Menu: View>: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let tab: WorkSurfaceTab
    let onSelect: () -> Void
    let onClose: () -> Void
    @ViewBuilder let menu: () -> Menu
    @State private var isHovering = false
    /// Its title while the whole of it or a few letters fit in the room the strip gives the tab, else its icon
    /// alone. The tab is always measured with its title, so the strip offers it its title's width again once there
    /// is room. Set only when it changes, so a panel being resized does not draw the tab again at each step.
    @State private var showsTitle = true
    /// The room the strip gives the tab and the tab's width with its whole title, which decide `showsTitle`. Held by
    /// reference, as no view draws them.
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
            .foregroundStyle(.secondary)
            .frame(height: ParityHeader.controlSize)
            // An icon alone stays in the middle of its tab's room.
            .overlay { if !showsTitle { icon.foregroundStyle(.secondary) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .parityPointer()
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAction(named: Text(L10n.string("Close tab"))) { if tab.isClosable { onClose() } }
        .overlay(alignment: .trailing) {
            if isHovering && showsTitle {
                // Over the end of the title, on the tab's own ground so the letters under it do not show.
                ParityTabCloseButton(help: L10n.string("Close tab"),
                                     accessibilityLabel: L10n.format("Close tab %@", tab.title), action: onClose)
                    .disabled(!tab.isClosable)
                    .background {
                        Circle().fill(ParityTheme.canvas).overlay(Circle().fill(ParityTheme.hoverFill))
                            .frame(width: 18, height: 18)
                    }
                    .padding(.trailing, 3)
            }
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

    /// The icon and the whole title. Where it is not seen (measured, or hidden behind the icon alone), a loading
    /// tab's spinner is a space of its size, so the tab runs one spinner.
    private func titled(iconPlaceholder: Bool) -> some View {
        HStack(spacing: 8) {
            if iconPlaceholder && tab.isLoading {
                Color.clear.frame(width: 16, height: 16)
            } else {
                icon
            }
            Text(tab.title).font(.parity(.control, scale: interfaceScale)).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 9)
    }

    private var icon: some View {
        WorkSurfaceTabIcon(systemName: tab.systemName, harness: tab.harness, favicon: tab.favicon,
                           isLoading: tab.isLoading, isDiscarded: tab.isDiscarded)
            .modifier(BrowserTabMarks(waits: tab.waitNote != nil, agent: tab.isAgentUsing))
    }

    /// The title, and what a browser tab waits on from the person or that the agent works in it.
    private var help: String {
        [tab.title, tab.waitNote, tab.isAgentUsing ? L10n.string("The agent is using this tab") : nil]
            .compactMap { $0 }.joined(separator: "\n")
    }
}

/// A browser tab the panel does not show marks what is going on in it: an orange dot while it waits on the person
/// (its dialog, passkey or question shows once the panel shows the tab), the agent's sparkles while the agent works
/// in it.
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

/// A tab's symbol, for another task's conversation its harness's mark, and for a browser tab its
/// page's icon, or a spinner while the page loads (the Codex app's browser tab icon, `YXa`). A browser tab
/// the memory saver discarded shows its icon smaller and fainter in a dashed ring, as Chrome marks an inactive tab.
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

/// The + menu that opens another panel in the side panel, or the terminal below, and under Tasks
/// another task's conversation.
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

/// What a panel shows when it has nothing to show. A state that is no failure, such as no changes
/// or no repository, has no symbol and says so in secondary text, as the Claude app's Changes pane
/// does; a failure keeps its symbol. `actions` go under the message.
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
                    .foregroundStyle(.tertiary)
            }
            Text(title)
                .font(.yardlet(.callout, scale: interfaceScale).weight(systemName == nil ? .regular : .semibold))
                .foregroundStyle(systemName == nil ? .secondary : .primary)
                .multilineTextAlignment(.center)
            if let message {
                Text(message)
                    .font(.yardlet(.caption, scale: interfaceScale))
                    .foregroundStyle(.secondary)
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
