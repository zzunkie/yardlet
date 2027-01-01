import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class SidebarActivityList {
    struct Row: Equatable {
        let id: UUID
        let state: SidebarTaskRow.State
    }

    struct RemoteRow {
        let key: String
        let host: String
        let id: UUID
        let state: SidebarTaskRow.State
        let actions: TaskActions?
    }

    struct Drawing {
        let layout: SidebarProjection.Layout
        let rows: [Row]
        var remote: [RemoteRow] = []

        init(_ sessions: [SessionRecord], in groups: [WorkspaceGroup], places: (SessionRecord) -> String,
             details: [UUID: TaskAttentionDetail], shellBusy: Set<UUID>) {
            layout = .list(sessions.map { SidebarRow(content: .session($0)) })
            let listed = Set(sessions.map(\.id))
            let holders = Dictionary(groups.flatMap { group in
                group.sessions.lazy.map(\.id).filter(listed.contains).map { ($0, [group]) }
            }, uniquingKeysWith: { first, _ in first })
            rows = sessions.map { session in
                let place = places(session)
                return Row(id: session.id, state: SidebarTaskRow.State(
                    title: SidebarProjection.taskTitle(of: session, in: holders[session.id] ?? []), subtitle: place.isEmpty ? nil : place,
                    mark: .harness(session.harness), isUnread: session.hasUnreadUpdate,
                    status: SidebarTaskIndicatorProjection.status(of: session, detail: details[session.id],
                                                                  isShellBusy: shellBusy.contains(session.id)),
                    idleStatus: session.status.displayName, worktree: SidebarWorktreeProjection.detail(for: session),
                    endMark: SidebarEndMark.mark(of: session, detail: details[session.id],
                                                 isShellBusy: shellBusy.contains(session.id))))
            }
        }
    }

    let view = StackPanel()
    let list = SidebarList()
    var onMarkAllRead: () -> Void = {}
    private let header = Grid()
    private let empty = SidebarStyle.label("")
    private(set) var rows: [UUID: SidebarTaskRow] = [:]
    private var remoteRows: [String: SidebarTaskRow] = [:]
    private var drawn: [Row] = []
    private var drawnRemote: [RemoteRow] = []
    private weak var actions: TaskActions?
    private var steps = ListRowSteps()
    private var growing: Task<Void, Never>?
    private static let rowsAtOnce = 15
    var onGrown: (_ isFromEnd: Bool) -> Void = { _ in }

    var unread: [UUID] { drawn.filter(\.state.isUnread).map(\.id) }
    var unreadRemote: [RemoteRow] { drawnRemote.filter(\.state.isUnread) }

    func holds(_ key: String) -> Bool { drawnRemote.contains { $0.key == key } }

    func setPaused(_ paused: Bool) {
        for row in Array(rows.values) + Array(remoteRows.values) { row.setPaused(paused) }
    }

    init() {
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        header.margin = Thickness(left: SidebarStyle.labelLeading, top: SidebarStyle.sectionGap, right: 8, bottom: 2)
        header.children.append(SidebarStyle.label(L10n.string("Priority"), size: SidebarStyle.sectionFontSize, semibold: true))
        let title = L10n.string("Activity view options")
        let options = ComposerParts.iconButton("\u{E712}", name: title, size: 11, foreground: WindowsTheme.secondaryText,
                                               fill: nil, radius: 6, side: 22)
        let menu = MenuFlyout()
        fill(menu)
        menu.opening.addHandler { [weak self] sender, _ in
            guard let menu = sender as? MenuFlyout else { return }
            self?.fill(menu)
            DesignMenus.dress(menu, of: .sidebarRows)
        }
        options.flyout = menu
        try? Grid.setColumn(options, 1)
        header.children.append(options)
        view.children.append(header)
        view.children.append(list.view)
        empty.margin = Thickness(left: SidebarStyle.labelLeading, top: 6, right: SidebarStyle.labelLeading, bottom: 6)
        view.children.append(empty)
        view.visibility = .collapsed
        list.makeMore = { [weak self] atEnd in self?.makeMore(atEnd: atEnd) ?? false }
    }

    private func fill(_ menu: MenuFlyout) {
        menu.items.clear()
        let item = TaskActions.item(L10n.string("Mark all as read")) { [weak self] in self?.onMarkAllRead() }
        item.isEnabled = !unread.isEmpty || !unreadRemote.isEmpty
        menu.items.append(item)
    }

    func show(_ drawing: Drawing?, isSearching: Bool, chosen: String?, actions: TaskActions) {
        view.visibility = drawing == nil ? .collapsed : .visible
        drawn = drawing?.rows ?? []
        drawnRemote = drawing?.remote ?? []
        self.actions = actions
        empty.text = L10n.string(isSearching ? "No matching tasks." : "Nothing needs attention")
        empty.opacity = isSearching ? 1 : 0.7
        empty.visibility = drawn.isEmpty && drawnRemote.isEmpty ? .visible : .collapsed
        if drawing == nil { steps = ListRowSteps() } else { steps.keepNearby(made, chosen: chosen, in: keys) }
        drawRows()
    }

    private var keys: [String] { drawn.map { SidebarRowKey.task($0.id) } + drawnRemote.map(\.key) }

    private var made: Set<String> { Set(rows.keys.map(SidebarRowKey.task)).union(remoteRows.keys) }

    func showMore() {
        guard growing == nil, steps.hidesSome(of: drawn.count + drawnRemote.count) else { return }
        steps.showMore()
        drawRows()
        onGrown(false)
    }

    private func makeMore(atEnd: Bool) -> Bool {
        let count = drawn.count + drawnRemote.count
        guard rows.count + remoteRows.count < count else { return false }
        if atEnd { steps.reachEnd(of: count) } else if growing == nil { steps.showMore() }
        drawRows()
        onGrown(false)
        return true
    }

    func stop() {
        growing?.cancel()
        growing = nil
    }

    private func drawRows() {
        stop()
        let wanted = Array(keys.prefix(steps.limit)), isFromEnd = steps.startsAtEnd
        let next = Set(steps.pass(wanted, made: made, atOnce: Self.rowsAtOnce))
        var kept: [UUID: SidebarTaskRow] = [:], keptRemote: [String: SidebarTaskRow] = [:]
        var items: [SidebarList.Row] = []
        for shown in drawn where next.contains(SidebarRowKey.task(shown.id)) {
            let row = rows[shown.id] ?? SidebarTaskRow(id: shown.id, actions: actions) { nil }
            kept[shown.id] = row
            row.show(shown.state)
            items.append((key: SidebarRowKey.task(shown.id), item: row.entry))
        }
        for shown in drawnRemote where next.contains(shown.key) {
            let row = remoteRows[shown.key] ?? SidebarTaskRow(id: shown.id, actions: nil) { nil }
            keptRemote[shown.key] = row
            row.offerMenu(shown.actions, id: shown.id)
            row.show(shown.state)
            items.append((key: shown.key, item: row.entry))
        }
        list.take(items)
        for (id, row) in rows where kept[id] == nil { row.leave() }
        for (key, row) in remoteRows where keptRemote[key] == nil { row.leave() }
        rows = kept
        remoteRows = keptRemote
        guard !ListRowSteps.holdsAll(wanted, made: next) else { return }
        growing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            guard !Task.isCancelled, let self else { return }
            self.drawRows()
            self.onGrown(isFromEnd)
        }
    }
}

@MainActor
final class ActivityButton {
    let view: Button
    private let dot = Ellipse()
    private let sidebar: TaskSidebar
    private let splitter: SidebarSplitter
    private let needsAttention: @MainActor () -> Bool
    private var needs = false
    private var withholdsHint = false

    init(sidebar: TaskSidebar, splitter: SidebarSplitter, needsAttention: @escaping @MainActor () -> Bool) {
        self.sidebar = sidebar
        self.splitter = splitter
        self.needsAttention = needsAttention
        view = SidebarTitleButtons.button("\u{EA8F}", ActivityViewToggle.title(isShown: false))
        try? AutomationProperties.setHelpText(view, L10n.string("See chats that are unread, active, or awaiting a response"))
        let mark = Grid(), bell = view.content as? FrameworkElement
        view.content = nil
        if let bell { mark.children.append(bell) }
        dot.width = 7
        dot.height = 7
        dot.fill = WindowsTheme.accent.brush
        dot.horizontalAlignment = .right
        dot.verticalAlignment = .top
        dot.margin = Thickness(left: 0, top: -2, right: -3, bottom: 0)
        mark.children.append(dot)
        view.content = mark
        view.click.addHandler { [weak self] _, _ in
            if let self { self.sidebar.toggleActivity(in: self.splitter) }
        }
        view.gettingFocus.addHandler { [weak self] _, args in
            if let args, args.direction == .none, args.focusState != .pointer { self?.withholdHint() }
        }
        sidebar.onActivityChange = { [weak self] in self?.draw() }
        follow()
        WindowsShortcutPreferences.follow { [weak self] in
            self?.showHint()
            return self != nil
        }
    }

    private func withholdHint() {
        withholdsHint = true
        try? ToolTipService.setToolTip(view, nil)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            self?.withholdsHint = false
            self?.showHint()
        }
    }

    private func showHint() {
        guard !withholdsHint else { return }
        let toggle = ActivityViewToggle(isOn: sidebar.showsActivity, needsAttention: needs, toggle: {})
        try? ToolTipService.setToolTip(view, WindowsShortcut.toggleActivityView.named(toggle.help))
    }

    private func follow() {
        needs = withObservationTracking {
            needsAttention()
        } onChange: { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        draw()
    }

    private func draw() {
        let toggle = ActivityViewToggle(isOn: sidebar.showsActivity, needsAttention: needs, toggle: {})
        dot.visibility = needs ? .visible : .collapsed
        view.background = toggle.isOn ? WindowsTheme.selectedFill.brush : SidebarStyle.clear
        try? AutomationProperties.setName(view, toggle.accessibilityLabel)
        showHint()
    }
}
