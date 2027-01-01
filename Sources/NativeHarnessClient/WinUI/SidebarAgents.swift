import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class SidebarAgents {
    struct Doors {
        var open: @MainActor (PersonalAgentIdentity) -> Void
        var openInNewTab: @MainActor (PersonalAgentIdentity) -> Void
        var openInSplitView: @MainActor (PersonalAgentIdentity) -> Void
        var canOpenInSplitView: @MainActor () -> Bool
        var accounts: @MainActor () -> Void
    }

    private struct Entry: Equatable {
        var agent: PersonalAgent
        var look: AgentAvatar.Look
        var motion: PersonalAgentSpriteLayout.Motion
        var status: SidebarAgentRow.Status?
        var unread: PersonalAgentUnread?
    }

    private struct Drawing: Equatable {
        var isExpanded: Bool
        var hasUnread: Bool
        var isLoading: Bool
        var accounts: [AccountChoice]
        var accountID: String
        var rows: [Entry]
        var note: String?
        var failure: PersonalAgentFailure?
    }

    let view = StackPanel()
    private let agents: PersonalAgentsWindowState
    private let watch: PersonalAgentWatch
    private let doors: Doors
    private let heading = Button()
    private let title = SidebarStyle.label(L10n.string("Personal agents"))
    private let caret = SidebarStyle.glyph("\u{E76C}", size: 8, color: WindowsTheme.secondaryText)
    private let unread = SidebarAgentRow.dot()
    private let account = Button()
    private let accountTitle = MiddleLabel(size: 11, weight: 400, offersWhole: false)
    private let refresh: Button
    private let ring = ConnectorSetupParts.ring(12)
    private let list = SidebarList()
    private let note = StackPanel()
    private var rows: [String: SidebarAgentRow] = [:]
    private var identities: [String: PersonalAgentIdentity] = [:]
    private var chosen: PersonalAgentIdentity?
    private var drawn: Drawing?
    private var isHovering = false
    private var petsMove = false
    var isInView: @MainActor () -> Bool = { false }
    var onPickShown: @MainActor () -> Void = {}

    init(_ agents: PersonalAgentsWindowState, watch: PersonalAgentWatch, doors: Doors) {
        self.agents = agents
        self.watch = watch
        self.doors = doors
        refresh = ComposerParts.iconButton("\u{E72C}", name: L10n.string("Refresh personal agents"), size: 10,
                                           foreground: WindowsTheme.secondaryText, fill: nil, radius: 6, side: 24)
        layOut()
        fitAccount()
        TextScale.shared.follow(self) { [weak self] in self?.fitAccount() }
        follow()
    }

    func choose(_ identity: PersonalAgentIdentity?) {
        chosen = identity
        markChosen()
    }

    func fitMotion() {
        let moves = isInView()
        guard moves != petsMove else { return }
        petsMove = moves
        for row in rows.values { row.isStill = !moves }
        QAEventLog.shared.write(moves ? "sidebar pets move" : "sidebar pets hold still")
    }

    private static func key(_ identity: PersonalAgentIdentity) -> String {
        "agent:" + [identity.provider.rawValue, identity.accountID, identity.agentID, identity.roomID].joined(separator: "|")
    }

    private func fitAccount() { accountTitle.view.maxWidth = 100 * TextScale.shared.value.ratio(11) }

    private func layOut() {
        view.margin = Thickness(left: 0, top: 10, right: 0, bottom: 0)
        let header = Grid()
        header.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        header.columnSpacing = 2
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        SidebarStyle.stylePlain(heading)
        _ = heading.resources?.insert("ButtonBackgroundPointerOver", SidebarStyle.clear)
        SidebarStyle.least(SidebarStyle.headerHeight, of: heading)
        heading.padding = Thickness(left: SidebarStyle.labelLeading - SidebarStyle.rowInset, top: 0, right: 4, bottom: 0)
        caret.verticalAlignment = .center
        unread.margin = Thickness(left: 2, top: 0, right: 0, bottom: 0)
        heading.content = ConversationStyle.row([title, caret, unread], spacing: 4)
        heading.click.addHandler { [weak self] _, _ in self?.agents.isExpanded.toggle() }
        heading.pointerEntered.addHandler { [weak self] _, _ in self?.hover(true) }
        heading.pointerExited.addHandler { [weak self] _, _ in self?.hover(false) }
        header.children.append(heading)

        ComposerParts.styleFlat(account)
        SidebarStyle.least(20, of: account)
        account.padding = Thickness(left: 4, top: 0, right: 4, bottom: 0)
        account.verticalAlignment = .center
        account.content = ConversationStyle.row([
            accountTitle.view, ComposerParts.glyph(ComposerParts.Glyph.chevronDown, size: 7)
        ], spacing: 3)
        try? ToolTipService.setToolTip(account, L10n.string("ChatGPT account"))
        try? Grid.setColumn(account, 1)
        header.children.append(account)

        try? ToolTipService.setToolTip(refresh, L10n.string("Refresh"))
        refresh.click.addHandler { [weak self] _, _ in
            guard let self, !PressUnderWay.isUnderWay(self.refresh) else { return }
            self.agents.reconnect()
        }
        ring.margin = Thickness(left: 6, top: 0, right: 6, bottom: 0)
        ring.verticalAlignment = .center
        for control in [refresh, ring] as [FrameworkElement] {
            try? Grid.setColumn(control, 2)
            header.children.append(control)
        }
        view.children.append(header)
        view.children.append(list.view)
        note.spacing = 4
        note.margin = Thickness(left: SidebarStyle.labelLeading, top: 2, right: SidebarStyle.rowTrailingPadding, bottom: 4)
        view.children.append(note)
        list.onPick = { [weak self] key in self?.pick(key) }
        list.onPickShown = { [weak self] in self?.onPickShown() }
        SidebarRowSteps.follow(list.view) { [weak self] in self.map { [$0.list] } ?? [] }
    }

    private func pick(_ key: String) {
        guard let identity = identities[key] else { return }
        if TaskKeys.isControlDown {
            markChosen()
            doors.openInNewTab(identity)
        } else if identity != chosen {
            doors.open(identity)
        }
    }

    private func markChosen() {
        list.choose(chosen.map(Self.key))
        for (key, row) in rows { row.isChosen = identities[key] == chosen }
    }

    private func hover(_ isHovering: Bool) {
        self.isHovering = isHovering
        title.foreground = (isHovering ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        SidebarStyle.showCaret(caret, isCollapsed: drawn?.isExpanded != true, isHovering: isHovering)
    }

    private func follow() {
        let drawing = withObservationTracking { read() } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        draw(drawing)
    }

    private func read() -> Drawing {
        let center = agents.center, isExpanded = agents.isExpanded
        var drawing = Drawing(isExpanded: isExpanded, hasUnread: watch.hasUnread, isLoading: center.isLoading, accounts: [],
                              accountID: agents.accountID, rows: [])
        guard isExpanded else { return drawing }
        drawing.accounts = agents.accounts
        drawing.rows = center.agents.map { agent in
            Entry(agent: agent, look: .init(agent, in: center), motion: center.motion(for: agent),
                  status: .init(of: agent, in: center), unread: watch.unread[agent.id])
        }
        guard center.agents.isEmpty else { return drawing }
        if let failure = center.failure {
            drawing.failure = failure
            drawing.note = failure.message
        } else {
            drawing.note = L10n.string(center.isLoading || !center.hasLoaded
                ? "Loading personal agents…" : "No personal agents in this account")
        }
        return drawing
    }

    private func draw(_ next: Drawing) {
        guard next != drawn else { return }
        let old = drawn
        drawn = next
        if old?.rows.isEmpty == false, next.rows.isEmpty || old?.accountID != next.accountID { AgentAvatar.forgetPictures() }
        hover(isHovering)
        ConnectorSetupParts.show(unread, when: !next.isExpanded && next.hasUnread)
        let words = [L10n.string(next.isExpanded ? "Expanded" : "Collapsed"), next.hasUnread ? L10n.string("Unread") : ""]
        try? AutomationProperties.setName(heading, L10n.string("Personal agents"))
        try? AutomationProperties.setHeadingLevel(heading, .level2)
        try? AutomationProperties.setItemStatus(heading, words.filter { !$0.isEmpty }.joined(separator: ", "))
        ConnectorSetupParts.show(account, when: next.isExpanded && next.accounts.count > 1)
        let keepsRefresh = KeptKeyboard(in: refresh) != nil
        KeptKeyboard.show(refresh, when: next.isExpanded && (!next.isLoading || keepsRefresh), or: heading)
        PressUnderWay.show(next.isLoading && keepsRefresh, on: refresh)
        ConnectorSetupParts.show(ring, when: next.isExpanded && next.isLoading && !keepsRefresh)
        if old?.accounts != next.accounts || old?.accountID != next.accountID { drawAccount(next) }
        drawRows(next.isExpanded ? next.rows : [])
        if old?.note != next.note || old?.isExpanded != next.isExpanded {
            KeptKeyboard.keep(in: note, or: heading) { drawNote(next) }
        }
    }

    private func drawAccount(_ next: Drawing) {
        let title = next.accounts.first { $0.id == next.accountID }?.title ?? "ChatGPT"
        accountTitle.show(title)
        try? AutomationProperties.setName(account, L10n.string("ChatGPT account") + ", " + title)
        let menu = DesignMenus.menu(of: .sidebarRows)
        for choice in next.accounts {
            menu.items.append(TaskActions.item(choice.title) { [weak self] in self?.agents.accountID = choice.id })
        }
        menu.items.append(MenuFlyoutSeparator())
        menu.items.append(TaskActions.item(L10n.string("Accounts…")) { [weak self] in self?.doors.accounts() })
        account.flyout = menu
    }

    private func drawRows(_ entries: [Entry]) {
        var kept: [String: SidebarAgentRow] = [:]
        identities = [:]
        var items: [(key: String, item: SidebarItem)] = []
        for entry in entries {
            let key = Self.key(entry.agent.id)
            guard kept[key] == nil else { continue }
            let row = rows[key] ?? SidebarAgentRow(.init(
                newTab: { [weak self] in self?.doors.openInNewTab(entry.agent.id) },
                splitView: { [weak self] in self?.doors.openInSplitView(entry.agent.id) },
                canSplit: { [weak self] in self?.doors.canOpenInSplitView() ?? false }))
            row.isStill = !petsMove
            row.show(entry.agent.name, look: entry.look, motion: entry.motion, status: entry.status, unread: entry.unread)
            kept[key] = row
            identities[key] = entry.agent.id
            items.append((key: key, item: row.entry))
        }
        rows = kept
        list.take(items)
        ConnectorSetupParts.show(list.view, when: !items.isEmpty)
        markChosen()
    }

    private func drawNote(_ next: Drawing) {
        note.children.clear()
        let words = next.isExpanded ? next.note : nil
        ConnectorSetupParts.show(note, when: words != nil)
        guard let words else { return }
        note.children.append(ConversationStyle.prose(words, size: 12, tone: .secondary, selectable: false))
        guard let failure = next.failure else { return }
        note.children.append(AgentParts.remedy(for: failure, accounts: { [weak self] in self?.doors.accounts() },
                                               retry: { [weak self] in self?.agents.reconnect() }))
    }
}

@MainActor
final class SidebarAgentRow {
    enum Status: Equatable {
        case offline, paused, working

        @MainActor
        init?(of agent: PersonalAgent, in center: PersonalAgentCenter) {
            if agent.connection == .offline { self = .offline }
            else if center.isPaused(agent) { self = .paused }
            else if center.motion(for: agent) == .working { self = .working }
            else { return nil }
        }

        var words: String {
            switch self {
            case .offline: L10n.string("Offline")
            case .paused: L10n.string("Paused")
            case .working: L10n.string("Working")
            }
        }

        @MainActor
        var color: ThemeColor {
            switch self {
            case .offline: SidebarStyle.orange
            case .paused: WindowsTheme.tertiaryText
            case .working: WindowsTheme.secondaryText
            }
        }
    }

    let entry: SidebarItem
    private let avatar = AgentAvatar(size: 18, plays: true)
    private let name = SidebarStyle.label("", size: SidebarStyle.titleFontSize, color: WindowsTheme.text)
    private let status = SidebarStyle.label("", size: 11)
    private let mark = SidebarAgentRow.dot()
    var isStill = true {
        didSet { avatar.isPaused = isStill }
    }
    var isChosen = false {
        didSet { if isChosen != oldValue { name.fontWeight = UWP.FontWeight(weight: isChosen ? 500 : 400) } }
    }

    struct Places {
        var newTab: @MainActor () -> Void
        var splitView: @MainActor () -> Void
        var canSplit: @MainActor () -> Bool
    }

    init(_ places: Places) {
        let grid = Grid()
        SidebarStyle.least(SidebarStyle.rowHeight, of: grid)
        SidebarStyle.columns(grid, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star, SidebarStyle.auto,
                                    SidebarStyle.auto])
        let item = ListViewItem()
        entry = SidebarItem(view: item, plate: SidebarList.shape(item, around: grid))
        avatar.isPaused = true
        avatar.view.horizontalAlignment = .center
        avatar.view.verticalAlignment = .center
        grid.children.append(avatar.view)
        status.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        mark.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        let parts: [FrameworkElement] = [name, status, mark]
        for (column, part) in parts.enumerated() {
            try? Grid.setColumn(part, Int32(column + 1))
            grid.children.append(part)
        }
        item.content = grid
        let menu = DesignMenus.menu(of: .sidebarRows)
        menu.items.append(TaskActions.item(L10n.string("Open in New Tab"), action: places.newTab))
        menu.items.append(TaskActions.item(L10n.string("Open in Split View"), action: places.splitView))
        menu.opening.addHandler { sender, _ in
            guard let menu = sender as? MenuFlyout, let split = menu.items.getAt(1) else { return }
            split.isEnabled = places.canSplit()
        }
        item.contextFlyout = menu
    }

    static func dot() -> Ellipse {
        let dot = Ellipse()
        dot.width = SidebarStyle.statusDotSize
        dot.height = SidebarStyle.statusDotSize
        dot.verticalAlignment = .center
        dot.fill = WindowsTheme.accent.brush
        dot.visibility = .collapsed
        return dot
    }

    func show(_ title: String, look: AgentAvatar.Look, motion: PersonalAgentSpriteLayout.Motion, status: Status?,
              unread: PersonalAgentUnread?) {
        avatar.show(look, motion: motion)
        name.text = title
        self.status.text = status?.words ?? ""
        self.status.foreground = (status?.color ?? WindowsTheme.secondaryText).brush
        ConnectorSetupParts.show(self.status, when: status != nil)
        ConnectorSetupParts.show(mark, when: unread != nil)
        mark.fill = (unread == .request ? SidebarStyle.orange : WindowsTheme.accent).brush
        try? AutomationProperties.setName(entry.view, title)
        try? AutomationProperties.setItemStatus(entry.view, [status?.words, unread?.accessibilityName].compactMap { $0 }
            .joined(separator: ", "))
    }
}
