import Foundation
import UWP
import WinUI

@MainActor
final class TaskHeader {
    let view = Grid()
    private let line = Grid()
    private let panelButtons = HeaderPanelButtons()
    private weak var panel: TaskSidePanel?
    private var actions: TaskActions
    private let title = DropDownButton()
    private let titleText = TextBlock()
    private let harnessMark = Border()
    private let harnessName = TextBlock()
    private let activity = Grid()
    private var working: Border?
    var isPaused = false {
        didSet { if isPaused != oldValue { showWorking() } }
    }
    private var pullRequest: HeaderPullRequest?
    private var servers: HeaderServers?
    private let hostBadge = StackPanel()
    private let hostName = TextBlock()
    private let hostDot = Ellipse()
    private var drawn: State?
    private var showsHome = false
    var isBelowTabs = false {
        didSet { fitHeight() }
    }
    var isCompact = false {
        didSet {
            guard isCompact != oldValue else { return }
            titleText.fontSize = isCompact ? 12 : 13
            showHarness()
        }
    }
    var isFaded = false {
        didSet { title.opacity = isFaded ? Self.fadedOpacity : 1 }
    }
    static let fadedOpacity: Double = 0.7
    static var heightBelowTabs: Double { TextScale.shared.value.height(36, holding: 13, around: 8) }

    struct Host: Equatable {
        var name: String
        var connection: DesktopHostConnectionState
    }

    private struct State: Equatable {
        let id: UUID
        let title: String
        let harness: HarnessKind
        let status: SessionStatus
        let project: String?
        let host: Host?
        let folder: String?
    }

    init(actions: TaskActions, servers: (@MainActor (UUID) -> [TaskServerPort])? = nil) {
        self.actions = actions
        view.height = WindowChrome.titleBarHeight
        view.padding = Thickness(left: 4, top: 0, right: 12, bottom: 0)
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto])
        view.columnSpacing = 8
        line.horizontalAlignment = .left
        SidebarStyle.columns(line, [SidebarStyle.star] + Array(repeating: SidebarStyle.auto, count: 5))
        view.children.append(line)
        try? Grid.setColumn(panelButtons.view, 1)
        view.children.append(panelButtons.view)

        titleText.fontSize = 13
        titleText.fontWeight = UWP.FontWeight(weight: 500)
        titleText.foreground = WindowsTheme.text.brush
        titleText.textWrapping = .noWrap
        titleText.textTrimming = .characterEllipsis
        titleText.maxLines = 1
        title.content = titleText
        try? AutomationProperties.setHelpText(title, L10n.string("Task actions"))
        SidebarStyle.stylePlain(title)
        title.horizontalAlignment = .left
        title.cornerRadius = CornerRadius(topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6)
        title.padding = Thickness(left: 8, top: 4, right: 6, bottom: 4)
        title.verticalAlignment = .center
        line.children.append(title)

        let harness = StackPanel()
        harness.orientation = .horizontal
        harness.spacing = 6
        harness.verticalAlignment = .center
        harness.children.append(harnessMark)
        harnessName.fontSize = 12
        harnessName.foreground = WindowsTheme.secondaryText.brush
        harnessName.verticalAlignment = .center
        harness.children.append(harnessName)
        SidebarStyle.gap(8, before: [harness, activity, hostBadge])
        try? Grid.setColumn(harness, 1)
        line.children.append(harness)

        SidebarStyle.leastSquare(16, of: activity)
        try? Grid.setColumn(activity, 4)
        activity.visibility = .collapsed
        line.children.append(activity)

        hostBadge.orientation = .horizontal
        hostBadge.spacing = 5
        hostBadge.verticalAlignment = .center
        hostName.fontSize = 12
        hostName.foreground = WindowsTheme.secondaryText.brush
        hostName.textTrimming = .characterEllipsis
        hostName.maxLines = 1
        hostName.maxWidth = 180
        hostName.verticalAlignment = .center
        hostBadge.children.append(hostName)
        hostDot.width = SidebarStyle.statusDotSize
        hostDot.height = SidebarStyle.statusDotSize
        hostDot.verticalAlignment = .center
        hostBadge.children.append(hostDot)
        hostBadge.visibility = .collapsed
        try? Grid.setColumn(hostBadge, 5)
        line.children.append(hostBadge)
        view.visibility = .collapsed
        let pullRequest = HeaderPullRequest { [weak self] id in
            guard let actions = self?.actions else { return .init() }
            return .init(actions.pullRequest(of: id), others: actions.otherPullRequests(of: id))
        }
        pullRequest.onCount = { [weak self] in self?.fitWidth() }
        pullRequest.fallback = title
        panelButtons.fallback = title
        hostBadge.sizeChanged.addHandler { [weak self] _, _ in self?.fitWidth() }
        SidebarStyle.gap(8, before: [pullRequest.view])
        try? Grid.setColumn(pullRequest.view, 2)
        line.children.append(pullRequest.view)
        self.pullRequest = pullRequest
        if let servers { add(servers) }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fitWidth() }
        panelButtons.view.sizeChanged.addHandler { [weak self] _, _ in self?.fitStatus() }
        TextScale.shared.follow(self) { [weak self] in
            self?.fitHeight()
            self?.fitWidth()
        }
    }

    private func fitHeight() {
        view.height = isBelowTabs ? Self.heightBelowTabs : WindowChrome.titleBarHeight
    }

    private func add(_ read: @escaping @MainActor (UUID) -> [TaskServerPort]) {
        let servers = HeaderServers(read: read) { [weak self] server in
            guard let panel = self?.panel else {
                _ = WindowsBrowser.openLink(server.url)
                return
            }
            panel.openServer(server)
        }
        servers.onCount = { [weak self] in self?.fitStatus() }
        servers.fallback = title
        SidebarStyle.gap(8, before: [servers.view])
        try? Grid.setColumn(servers.view, 3)
        line.children.append(servers.view)
        self.servers = servers
    }

    private func fitWidth() {
        let isFolded = HeaderPanelButtons.folds(
            view.actualWidth, showsPullRequest: pullRequest?.isShown ?? false, otherPullRequests: pullRequest?.othersCount ?? 0,
            hostWidth: hostBadge.visibility == .visible ? hostBadge.actualWidth : 0, textFactor: TextScale.shared.value.ratio(12))
        let next: Visibility = isFolded ? .collapsed : .visible
        if harnessName.visibility != next { harnessName.visibility = next }
        panelButtons.isFolded = isFolded
        fitStatus()
    }

    private func fitStatus() {
        let width = view.actualWidth - (panelButtons.view.visibility == .visible ? panelButtons.view.actualWidth : 0)
        let extent = HeaderServers.Extent.fitting(width, servers: servers?.count ?? 0,
                                                  otherPullRequests: pullRequest?.othersCount ?? 0,
                                                  textFactor: TextScale.shared.value.ratio(12))
        servers?.fit(extent)
        pullRequest?.fit(extent)
    }

    var dragHandle: ButtonBase { title }

    var interactive: [FrameworkElement] {
        guard view.visibility == .visible else { return [] }
        if showsHome { return panelButtons.interactive }
        return (activity.visibility == .visible ? [title, activity] : [title]) + (pullRequest?.interactive ?? [])
            + (servers?.interactive ?? []) + (hostBadge.visibility == .visible ? [hostBadge] : []) + panelButtons.interactive
    }

    func showHome(_ panel: TaskSidePanel) {
        show(nil)
        showsHome = true
        offer(panel: panel)
        line.visibility = .collapsed
        view.visibility = .visible
    }

    func show(_ session: SessionRecord?, actions: TaskActions? = nil, host: Host? = nil, panel: TaskSidePanel? = nil,
              rail: RailFrame? = nil, find: ConversationFindDoor? = nil) {
        if showsHome {
            showsHome = false
            line.visibility = .visible
            view.visibility = .collapsed
        }
        if session == nil { offer() } else { offer(find: find, rail: rail, panel: panel) }
        servers?.show(host == nil ? session?.id : nil)
        let isLocal = host == nil && (actions ?? self.actions).managesWorkspace
        let state = session.map {
            State(id: $0.id, title: $0.title, harness: $0.harness, status: $0.status,
                  project: (actions ?? self.actions).place(of: $0), host: host,
                  folder: isLocal ? $0.workspaceURL.nativePath : nil)
        }
        let swapped = actions.map { $0 !== self.actions } ?? false
        if let actions { self.actions = actions }
        pullRequest?.show(session?.id, again: swapped)
        guard state != drawn || swapped else { return }
        let before = drawn
        drawn = state
        guard let state else {
            view.visibility = .collapsed
            activity.children.clear()
            working = nil
            showHost(nil)
            return
        }
        view.visibility = .visible
        if before?.id != state.id || swapped { title.flyout = self.actions.titleMenu(for: state.id) }
        if before?.title != state.title {
            titleText.text = state.title
            try? AutomationProperties.setName(title, state.title)
        }
        if before?.project != state.project || before?.status != state.status {
            try? AutomationProperties.setItemStatus(title, [state.project, state.status.displayName].compactMap { $0 }
                .joined(separator: ", "))
        }
        if before?.title != state.title || before?.folder != state.folder {
            try? ToolTipService.setToolTip(title, [state.title, state.folder].compactMap { $0 }.joined(separator: "\n"))
        }
        if before?.harness != state.harness {
            showHarness()
            harnessName.text = state.harness.displayName
        }
        if before?.status != state.status { showActivity(state.status) }
        if before == nil || before?.host != state.host { showHost(state.host) }
    }

    private func showHarness() {
        let size: Double = isCompact ? 13 : 14
        harnessMark.width = size
        harnessMark.height = size
        harnessMark.child = drawn.flatMap { HarnessIcon.element(for: $0.harness, size: size) }
    }

    private func offer(find: ConversationFindDoor? = nil, rail: RailFrame? = nil, panel: TaskSidePanel? = nil) {
        self.panel = panel
        panelButtons.show(find: find, rail: rail, panel: panel)
    }

    private func showHost(_ host: Host?) {
        guard let host else {
            hostBadge.visibility = .collapsed
            fitWidth()
            return
        }
        hostName.text = host.name
        hostDot.fill = SidebarHostStyle.color(host.connection).brush
        let connection = SidebarHostStyle.connectionName(host.connection)
        try? AutomationProperties.setName(hostBadge, L10n.format("%@, %@", host.name, connection))
        try? ToolTipService.setToolTip(hostBadge, L10n.format("%@ · %@", host.name, connection))
        hostBadge.visibility = .visible
        fitWidth()
    }

    private func showWorking() {
        working?.child = isPaused ? nil : WorkingRing.view(size: 12)
    }

    private func showActivity(_ status: SessionStatus) {
        activity.children.clear()
        activity.visibility = .collapsed
        working = nil
        let mark: FrameworkElement
        switch status {
        case .running:
            let place = Border()
            place.width = 12
            place.height = 12
            working = place
            showWorking()
            mark = place
        case .waitingForApproval:
            mark = SidebarStyle.glyph(ConversationStyle.Glyph.shield, size: 12, color: WindowsTheme.secondaryText)
        case .failed:
            mark = SidebarStyle.glyph(ConversationStyle.Glyph.warning, size: 12, color: SidebarStyle.red)
        case .ready, .completed:
            return
        }
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        try? AutomationProperties.setName(mark, status.displayName)
        try? ToolTipService.setToolTip(mark, status.displayName)
        activity.children.append(mark)
        activity.visibility = .visible
    }
}
