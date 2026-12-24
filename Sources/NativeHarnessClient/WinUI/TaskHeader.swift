import Foundation
import UWP
import WinUI

@MainActor
final class TaskHeader {
    let view = Grid()
    private let line = Grid()
    private let panelButtons = StackPanel()
    private let reviewButton = ComposerParts.iconButton(ComposerParts.Glyph.file, name: L10n.string("Review"), size: 12,
                                                        foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private let browserButton = ComposerParts.iconButton("\u{E774}", name: L10n.string("Browser"), size: 12,
                                                         foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private let filesButton = ComposerParts.iconButton(ComposerParts.Glyph.folder, name: L10n.string("Files"), size: 12,
                                                       foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private let sideChatButton = ComposerParts.iconButton("\u{E8F2}", name: L10n.string("Side chat"), size: 12,
                                                          foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private let railButton = ComposerParts.iconButton("\u{E8FD}", name: L10n.string("Show session rail"), size: 12,
                                                      foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private let terminalButton = ComposerParts.iconButton("\u{E756}", name: L10n.string("Terminal"), size: 12,
                                                          foreground: WindowsTheme.secondaryText, fill: nil, radius: 7)
    private weak var rail: RailFrame?
    private var railIsShown: Bool?
    private weak var panel: TaskSidePanel?
    private var shownPanel: TaskSidePanel.State?
    private var actions: TaskActions
    private let title = DropDownButton()
    private let titleText = TextBlock()
    private let harnessMark = Border()
    private let harnessName = TextBlock()
    private let activity = Grid()
    private var pullRequest: HeaderPullRequest?
    private var servers: HeaderServers?
    private let hostBadge = StackPanel()
    private let hostName = TextBlock()
    private let hostDot = Ellipse()
    private var drawn: State?
    private var showsHome = false
    var isBelowTabs = false {
        didSet { view.height = isBelowTabs ? Self.heightBelowTabs : WindowChrome.titleBarHeight }
    }
    private static let heightBelowTabs: Double = 40
    private static let foldedWidth: Double = 362

    struct Host: Equatable {
        var name: String
        var connection: DesktopHostConnectionState
    }

    private struct State: Equatable {
        let id: UUID
        let title: String
        let harness: HarnessKind
        let status: SessionStatus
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
        line.columnSpacing = 8
        view.children.append(line)
        let plusMinus = ComposerParts.label("\u{00B1}", size: 14, color: WindowsTheme.secondaryText, weight: 400)
        plusMinus.horizontalAlignment = .center
        reviewButton.content = plusMinus
        panelButtons.orientation = .horizontal
        panelButtons.spacing = 4
        panelButtons.verticalAlignment = .center
        railButton.visibility = .collapsed
        railButton.click.addHandler { [weak self] _, _ in self?.rail?.toggle() }
        panelButtons.children.append(railButton)
        terminalButton.visibility = .collapsed
        terminalButton.click.addHandler { [weak self] _, _ in self?.panel?.terminal?.toggle() }
        panelButtons.children.append(terminalButton)
        for (button, mode) in panelModes {
            button.visibility = .collapsed
            button.click.addHandler { [weak self] _, _ in self?.panel?.toggle(mode) }
            panelButtons.children.append(button)
        }
        panelButtons.visibility = .collapsed
        WindowsShortcutPreferences.follow { [weak self] in
            self?.describeKeys()
            return self != nil
        }
        try? Grid.setColumn(panelButtons, 1)
        view.children.append(panelButtons)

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
        title.maxWidth = 480
        title.verticalAlignment = .center
        line.children.append(title)

        let harness = StackPanel()
        harness.orientation = .horizontal
        harness.spacing = 6
        harness.verticalAlignment = .center
        harnessMark.width = 14
        harnessMark.height = 14
        harness.children.append(harnessMark)
        harnessName.fontSize = 12
        harnessName.foreground = WindowsTheme.secondaryText.brush
        harnessName.verticalAlignment = .center
        harness.children.append(harnessName)
        try? Grid.setColumn(harness, 1)
        line.children.append(harness)

        activity.width = 16
        activity.height = 16
        activity.verticalAlignment = .center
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
        let pullRequest = HeaderPullRequest { [weak self] id in self?.actions.pullRequest(of: id) }
        try? Grid.setColumn(pullRequest.view, 2)
        line.children.append(pullRequest.view)
        self.pullRequest = pullRequest
        if let servers { add(servers) }
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let next: Visibility = self.view.actualWidth < Self.foldedWidth ? .collapsed : .visible
            if self.harnessName.visibility != next { self.harnessName.visibility = next }
            self.fitServers()
        }
        panelButtons.sizeChanged.addHandler { [weak self] _, _ in self?.fitServers() }
    }

    private func add(_ read: @escaping @MainActor (UUID) -> [TaskServerPort]) {
        let servers = HeaderServers(read: read) { [weak self] server in
            guard let panel = self?.panel else {
                _ = WindowsBrowser.openLink(server.url)
                return
            }
            panel.openServer(server)
        }
        try? Grid.setColumn(servers.view, 3)
        line.children.append(servers.view)
        self.servers = servers
    }

    private func fitServers() {
        servers?.fit(view.actualWidth - (panelButtons.visibility == .visible ? panelButtons.actualWidth : 0))
    }

    var dragHandle: ButtonBase { title }

    var interactive: [FrameworkElement] {
        guard view.visibility == .visible else { return [] }
        let buttons = [railButton, terminalButton, reviewButton, browserButton, filesButton, sideChatButton]
            .filter { $0.visibility == .visible }
        if showsHome { return buttons }
        return (activity.visibility == .visible ? [title, activity] : [title]) + (pullRequest?.interactive ?? [])
            + (servers?.interactive ?? []) + buttons
    }

    func showHome(_ panel: TaskSidePanel) {
        show(nil)
        showsHome = true
        bind(panel)
        line.visibility = .collapsed
        view.visibility = .visible
    }

    func show(_ session: SessionRecord?, actions: TaskActions? = nil, host: Host? = nil, panel: TaskSidePanel? = nil,
              rail: RailFrame? = nil) {
        if showsHome {
            showsHome = false
            line.visibility = .visible
            view.visibility = .collapsed
        }
        bind(session == nil ? nil : panel)
        bind(session == nil ? nil : rail)
        servers?.show(host == nil ? session?.id : nil)
        let isLocal = host == nil && (actions ?? self.actions).managesWorkspace
        let state = session.map {
            State(id: $0.id, title: $0.title, harness: $0.harness, status: $0.status, host: host,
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
            showHost(nil)
            return
        }
        view.visibility = .visible
        if before?.id != state.id || swapped { title.flyout = self.actions.titleMenu(for: state.id) }
        if before?.title != state.title {
            titleText.text = state.title
            try? AutomationProperties.setName(title, state.title)
        }
        if before?.title != state.title || before?.folder != state.folder {
            try? ToolTipService.setToolTip(title, [state.title, state.folder].compactMap { $0 }.joined(separator: "\n"))
        }
        if before?.harness != state.harness {
            harnessMark.child = HarnessIcon.element(for: state.harness, size: 14)
            harnessName.text = state.harness.displayName
        }
        if before?.status != state.status { showActivity(state.status) }
        if before == nil || before?.host != state.host { showHost(state.host) }
    }

    private func bind(_ panel: TaskSidePanel?) {
        if self.panel !== panel {
            self.panel?.onState = {}
            self.panel = panel
            panel?.onState = { [weak self, weak panel] in
                guard let self, let panel, self.panel === panel else { return }
                self.showPanel(panel.state)
            }
        }
        showPanel(panel?.state)
    }

    private func bind(_ rail: RailFrame?) {
        if self.rail !== rail {
            self.rail?.onState = {}
            self.rail = rail
            rail?.onState = { [weak self] in self?.showRail() }
        }
        showRail()
    }

    private func describeKeys() {
        for (button, title, shortcut) in [(terminalButton, "Terminal", WindowsShortcut.toggleTerminal),
                                          (reviewButton, "Review", .surfaceReview), (browserButton, "Browser", .surfaceBrowser)] {
            try? ToolTipService.setToolTip(button, shortcut.named(L10n.string(title)))
        }
        if let title = rail?.toggleTitle {
            try? ToolTipService.setToolTip(railButton, WindowsShortcut.toggleSessionRail.named(title))
        }
    }

    private func showRail() {
        let isShown = rail?.state.isOnScreen
        guard isShown != railIsShown else { return }
        railIsShown = isShown
        railButton.visibility = isShown == nil ? .collapsed : .visible
        ComposerParts.styleFlat(railButton, rest: isShown == true ? WindowsTheme.selectedFill.brush : nil)
        if let title = rail?.toggleTitle {
            try? AutomationProperties.setName(railButton, title)
        }
        describeKeys()
        showButtons()
    }

    private var panelModes: [(Button, TaskSidePanel.Mode)] {
        [(reviewButton, .review), (browserButton, .browser), (filesButton, .files), (sideChatButton, .sideChat)]
    }

    private func showButtons() {
        panelButtons.visibility = railIsShown == nil && shownPanel?.offered.isEmpty != false ? .collapsed : .visible
    }

    private func showPanel(_ state: TaskSidePanel.State?) {
        guard state != shownPanel else { return }
        shownPanel = state
        let offered = state?.offered ?? []
        terminalButton.visibility = state?.isTerminalShown == nil ? .collapsed : .visible
        ComposerParts.styleFlat(terminalButton, rest: state?.isTerminalShown == true ? WindowsTheme.selectedFill.brush : nil)
        for (button, mode) in panelModes {
            button.visibility = offered.contains(mode) ? .visible : .collapsed
            let isOn = state?.mode == mode
            ComposerParts.styleFlat(button, rest: isOn ? WindowsTheme.selectedFill.brush : nil)
        }
        showButtons()
    }

    private func showHost(_ host: Host?) {
        guard let host else {
            hostBadge.visibility = .collapsed
            return
        }
        hostName.text = host.name
        hostDot.fill = SidebarHostStyle.color(host.connection).brush
        let line = L10n.format("%@, %@", host.name, SidebarHostStyle.connectionName(host.connection))
        try? AutomationProperties.setName(hostBadge, line)
        hostBadge.visibility = .visible
    }

    private func showActivity(_ status: SessionStatus) {
        activity.children.clear()
        activity.visibility = .collapsed
        let mark: FrameworkElement
        switch status {
        case .running:
            let ring = ProgressRing()
            ring.isActive = true
            ring.width = 12
            ring.height = 12
            mark = ring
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
