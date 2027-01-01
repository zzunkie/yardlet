import Foundation
import Observation
import UWP
import WindowsFoundation
import WinUI

enum SidebarPlace: Equatable {
    case home
    case task(UUID)
    case split(UUID)
    case remoteTask(String, UUID)
    case settings
    case archived
    case schedules
    case mail
    case calendar
    case personalAgent(PersonalAgentIdentity)

    init?(_ item: WindowItem) {
        switch item {
        case let .session(id): self = .task(id)
        case let .split(id): self = .split(id)
        case let .personalAgent(identity): self = .personalAgent(identity)
        case let .remoteTask(ref): self = .remoteTask(ref.hostID, ref.taskID)
        case .mail: self = .mail
        case .calendar: self = .calendar
        case .home, .bot, .notes: return nil
        }
    }

    var item: WindowItem? {
        switch self {
        case let .task(id): .session(id)
        case let .split(id): .split(id)
        case let .personalAgent(identity): .personalAgent(identity)
        case .home, .remoteTask, .settings, .archived, .schedules, .mail, .calendar: nil
        }
    }
}

enum SidebarRowKey {
    static func key(_ item: WindowItem) -> String? {
        switch item {
        case let .session(id): task(id)
        case let .split(id): split(id)
        case let .remoteTask(ref): remote(ref.hostID, ref.taskID)
        case .home, .personalAgent, .bot, .mail, .calendar, .notes: nil
        }
    }

    static func task(_ id: UUID) -> String { "task:" + id.uuidString }
    static func split(_ id: UUID) -> String { "split:" + id.uuidString }
    static func remote(_ hostID: String, _ id: UUID) -> String { "remote:\(hostID)|\(id.uuidString)" }
    static func remoteFamily(_ hostID: String, _ top: UUID) -> String { "family:" + remote(hostID, top) }

    static func remoteFamily(_ key: String) -> RemoteTaskRef? {
        guard key.hasPrefix("family:"), case let .remoteTask(top)? = item(String(key.dropFirst(7))) else { return nil }
        return top
    }

    static func item(_ key: String) -> WindowItem? {
        if key.hasPrefix("task:") { return UUID(uuidString: String(key.dropFirst(5))).map(WindowItem.session) }
        if key.hasPrefix("split:") { return UUID(uuidString: String(key.dropFirst(6))).map(WindowItem.split) }
        if key.hasPrefix("remote:"), let bar = key.lastIndex(of: "|"), let id = UUID(uuidString: String(key[key.index(after: bar)...])) {
            return .remoteTask(RemoteTaskRef(hostID: String(key[..<bar].dropFirst(7)), taskID: id))
        }
        return nil
    }

    static func item(at index: Int, in keys: [String]) -> WindowItem? {
        let items = keys.compactMap(item)
        return items.indices.contains(index) ? items[index] : nil
    }
}

@MainActor
final class TaskSidebar {
    enum Listed: Equatable {
        case tasks
        case list(SidebarTab)
        case empty(SidebarTab)
    }

    let view = Grid()
    var onShowTasks: () -> Void = {}
    private let tasks = Grid()
    private let hasTabs: Bool
    private var listed = Listed.tasks
    var onChoose: (SidebarPlace) -> Void = { _ in }
    var onPressHome: () -> Void = {}
    var onPressShown: () -> Void = {}
    var onNewTaskInProject: (URL) -> Void = { _ in }
    var onAddProject: () -> Void = {}
    var hostEvents = SidebarHostEvents()
    private(set) var layout = SidebarProjection.Layout()
    private var unfiltered: SidebarProjection.Layout?

    private let source: TaskSource
    private let splits: SplitStore?
    private let actions: TaskActions
    private let disclosure: SidebarDisclosureStore
    private let hosts: SidebarHostSource?
    private var query: String?
    private var searching: Task<Void, Never>?
    private static let searchPause = Swift.Duration.milliseconds(120)
    private let conversationSearch: ConversationSearchMemo?
    private var pullRequests: SidebarPullRequestLooks?
    private(set) var chosen: SidebarPlace?
    private var generation = 0
    private var isEnded = false
    private var unseen = UnseenRedraws()
    private let agents: SidebarAgents?

    private let places = SidebarList()
    private let mailRow = SidebarMailRow()
    private let search = TextBox()
    private let scroller = ScrollViewer()
    private let lists = StackPanel()
    private var shownPin: (key: String, isPinned: Bool)?
    private var restoredRow: ListViewItem?
    private var placeKeeping: Task<Void, Never>?
    private lazy var dragScroll = SidebarDragScroll(in: scroller)
    private lazy var reveal = SidebarReveal(in: scroller, content: lists) { [weak self] in
        self?.visibleLists.first { $0.chosenRow != nil }
    }
    private let status = TextBlock()
    private let statusLine = StackPanel()
    private let restoring = ProgressRing()
    private let pinnedTitle = SidebarStyle.label(L10n.string("Pinned"), size: SidebarStyle.sectionFontSize, semibold: true)
    private let pinned = SidebarList()
    private var numberedPins: [String] = []
    private let local: SidebarTaskBody
    private var footer: SidebarAccountFooter?
    private var pinnedRows: [String: SidebarTaskRow] = [:]
    private var summaries: [UUID: SidebarFamilySummaryRow] = [:]

    private let groupingButton = SidebarGroupingButton()
    private let activityList = SidebarActivityList()
    private(set) var isShowingActivity = false
    weak var column: SidebarColumn?
    var showsTasks: Bool { column?.page == nil && listed == .tasks }
    var showsActivity: Bool { isShowingActivity && showsTasks }
    private var activityPlaces: [UUID: TaskAttentionPlace] = [:]
    var onActivityChange: () -> Void = {}
    private let orderHold = SidebarOrderHold()
    private let hostHolds = SidebarHostHolds()
    private(set) var rowPlace = NewPlace()
    private var isPointerOverList = false
    private var isListAtTop = true
    private let localHeader = SidebarHostHeader()
    private let hostsPanel = StackPanel()
    private var hostSections: [String: SidebarHostSection] = [:]
    private var shownHosts: [SidebarHostSection] = []
    private let connectAnother = Button()
    private let folds: SidebarFolds

    init(source: TaskSource, splits: SplitStore? = nil, actions: TaskActions, footer: FrameworkElement,
         hosts: SidebarHostSource? = nil, agents: SidebarAgents? = nil, folds: SidebarFolds? = nil) {
        self.source = source
        self.splits = splits
        self.actions = actions
        self.hosts = hosts
        self.agents = agents
        conversationSearch = source.conversationSearch()
        let folds = folds ?? SidebarFolds(defaults: nil)
        self.folds = folds
        disclosure = folds.projects
        hasTabs = if case .local = source { NewDesign.shows(.sidebarTabs) } else { false }
        local = SidebarTaskBody(actions: actions, disclosure: disclosure, managesProjects: source.managesProjects)
        make(footer: footer)
        if case let .local(model) = source {
            pullRequests = SidebarPullRequestLooks(model: model) { [weak self] in self?.tasksInView() ?? [] }
#if DEBUG
            QASidebarHover.start { [weak self] in
                guard let self else { return [] }
                let bodies = [self.local] + self.hostSections.values.map(\.body)
                return Array(self.pinnedRows.values) + bodies.flatMap { Array($0.rows.values) }
            }
#endif
        }
        follow()
    }

    convenience init(source: TaskSource, splits: SplitStore, actions: TaskActions, account: SidebarAccountSource,
                     hosts: SidebarHostSource, agents: SidebarAgents?, folds: SidebarFolds) {
        let footer = SidebarAccountFooter(source: account)
        self.init(source: source, splits: splits, actions: actions, footer: footer.view, hosts: hosts, agents: agents,
                  folds: folds)
        self.footer = footer
    }

    func expand(_ project: Project) {
        disclosure.expand(SidebarProjection.disclosureKey(
            for: WorkspaceGroup(workspaceURL: project.primaryRoot, sessions: [], project: project)))
    }

    func toggleActivity(in splitter: SidebarSplitter) {
        let shows = !(splitter.isShown && showsActivity)
        if shows {
            column?.page?.onBack()
            if listed != .tasks { onShowTasks() }
        }
        activityPlaces = shows ? attentionPlaces(kept: isShowingActivity ? activityPlaces : [:]) : [:]
        isShowingActivity = shows
        if shows { splitter.show() }
        QAEventLog.shared.write("activity view: \(shows ? "on" : "off")")
        follow()
        onActivityChange()
    }

    func show(_ list: FrameworkElement?, as next: Listed) {
        guard hasTabs, next != listed else { return }
        if listed != .tasks { view.children.removeAt(0) }
        listed = next
        if let list { view.children.insertAt(0, list) }
        tasks.visibility = next == .tasks ? .visible : .collapsed
        columnChanged()
    }

    func offerTabMenu(_ menu: MenuFlyout) {
        tasks.background = SidebarStyle.clear
        tasks.contextFlyout = menu
    }

    func take(bell: Button) { footer?.take(bell: bell) }

    func columnChanged() {
        pullRequests?.rowsChanged()
        actions.hoverCard?.dismiss()
        agents?.fitMotion()
        if isShowingActivity, column?.page?.place == .schedules {
            isShowingActivity = false
            activityPlaces = [:]
            follow()
        }
        onActivityChange()
    }

    func focusRow(of place: SidebarPlace? = nil) {
        try? view.updateLayout()
        let rows = [place, chosen].compactMap { place in placeRows.first { $0.place == place }?.item.view }
        let row = place == .schedules ? rows.first ?? chosenRow : chosenRow ?? rows.first
        _ = try? row?.focus(.programmatic)
    }

    private func attentionPlaces(of ids: Set<UUID>? = nil, kept: [UUID: TaskAttentionPlace]) -> [UUID: TaskAttentionPlace] {
        let lists = source.lists(), sessions = lists.groups.flatMap(\.sessions) + lists.chats
        return TaskAttentionProjection.places(of: ids.map { ids in sessions.filter { ids.contains($0.id) } } ?? sessions,
                                              details: lists.details, shellBusy: lists.shellBusy, kept: kept)
    }

    private func markActivityRead() {
        activityPlaces = attentionPlaces(kept: activityPlaces)
        for id in activityList.unread { actions.markRead(id) }
        for row in activityList.unreadRemote { row.actions?.markRead(row.id) }
    }

    func choose(_ place: SidebarPlace?) {
        guard place != chosen else { return take(place) }
        take(place)
        guard chosenKey != nil else { return reveal.stop() }
        if chosenRow == nil {
            follow()
            unfold(for: place)
        }
        reveal.start()
    }

    private var chosenKey: String? {
        if case let .remoteTask(hostID, id) = chosen { return SidebarRowKey.remote(hostID, id) }
        return chosen?.item.flatMap(SidebarRowKey.key)
    }

    private var chosenRow: ListViewItem? { visibleLists.lazy.compactMap(\.chosenRow).first }

    private var visibleLists: [SidebarList] {
        guard !isShowingActivity else { return [activityList.list] }
        var shown = pinned.view.visibility == .visible ? [pinned] : []
        if local.view.visibility == .visible { shown += local.visibleLists }
        if hostsPanel.visibility == .visible { shown += shownHosts.flatMap(\.visibleLists) }
        return shown
    }

    private func take(_ place: SidebarPlace?) {
        let isNew = place != chosen
        chosen = place
        if isShowingActivity, case let .task(id) = place, activityPlaces[id] == nil {
            activityPlaces = attentionPlaces(of: [id], kept: activityPlaces)
        }
        markChosen()
        guard isNew else { return }
        unfold(for: place)
        notePin()
    }

    private func unfold(for place: SidebarPlace?) {
        switch place {
        case let .task(id): local.reveal(.session(id), in: unfiltered)
        case let .split(id): local.reveal(.split(id), in: unfiltered)
        case let .remoteTask(hostID, id): hostSections[hostID]?.body.reveal(.session(id))
        default: break
        }
    }

    func focusSearch() {
        if let page = column?.page {
            guard page.search == nil else { return page.focusSearch() }
            page.onBack()
        }
        if listed != .tasks { onShowTasks() }
        try? view.updateLayout()
        _ = try? search.focus(.programmatic)
        try? search.selectAll()
    }

    private func markChosen() {
        places.choose(placeRows.first { $0.place == chosen }?.key)
        agents?.choose(chosen?.item?.personalAgent)
        let rowKey = chosenKey
        pinned.choose(rowKey)
        activityList.list.choose(rowKey)
        local.choose(chosen?.item)
        for (hostID, section) in hostSections {
            if case let .remoteTask(chosenHost, id) = chosen, chosenHost == hostID {
                section.body.choose(.session(id))
            } else {
                section.body.choose(nil)
            }
        }
        footer?.choose(chosen)
    }

    private func pick(_ place: SidebarPlace) {
        guard place != chosen else { return }
        take(place)
        reveal.stop()
        onChoose(place)
    }

    private func make(footer: FrameworkElement) {
        let part = hasTabs ? tasks : view, heights = [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star]
        MailParts.rows(part, hasTabs ? heights : heights + [SidebarStyle.auto])
        if hasTabs {
            MailParts.rows(view, [SidebarStyle.star, SidebarStyle.auto])
            view.children.append(tasks)
        }

        let sign = NewDesign.shows(.sidebarRows) ? WindowsTheme.accent : WindowsTheme.secondaryText
        let home = SidebarList.actionRow(glyph: "\u{E80F}", title: L10n.string("Home"),
                                         height: SidebarStyle.homeRowHeight, weight: 500, glyphSize: 12,
                                         glyphColor: sign, chosenGlyph: "\u{EA8A}")
        let schedules = SidebarList.actionRow(glyph: "\u{E823}", title: L10n.string("Scheduled tasks"),
                                              height: SidebarStyle.homeRowHeight, glyphSize: 12,
                                              glyphColor: sign)
        let calendar = SidebarList.actionRow(glyph: CalendarParts.Glyph.calendar, title: L10n.string("Calendar"),
                                             height: SidebarStyle.homeRowHeight, glyphSize: 12,
                                             glyphColor: WindowsTheme.secondaryText)
        placeRows = [PlaceRow(key: "home", place: .home, item: home),
                     PlaceRow(key: "schedules", place: .schedules, item: schedules),
                     PlaceRow(key: "mail", place: .mail, item: mailRow.entry),
                     PlaceRow(key: "calendar", place: .calendar, item: calendar)]
        places.stepsPast = ["schedules"]
        places.onPick = { [weak self] key in
            guard let self, let row = self.placeRows.first(where: { $0.key == key }) else { return }
            self.pick(row.place)
        }
        places.onPickShown = { [weak self] in
            if let self, self.chosen == .home { self.onPressHome() }
        }
        SidebarRowSteps.follow(places.view) { [weak self] in self.map { [$0.places] } ?? [] }
        places.view.margin = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        part.children.append(places.view)

        if let agents {
            try? Grid.setRow(agents.view, 1)
            part.children.append(agents.view)
        }

        let searchRow = makeSearch()
        try? Grid.setRow(searchRow, 2)
        part.children.append(searchRow)

        lists.padding = Thickness(left: 0, top: 0, right: 0, bottom: 12)
        status.foreground = WindowsTheme.secondaryText.brush
        status.verticalAlignment = .center
        restoring.minWidth = 0
        restoring.minHeight = 0
        restoring.width = 14
        restoring.height = 14
        restoring.isActive = false
        statusLine.orientation = .horizontal
        statusLine.spacing = 8
        statusLine.visibility = .collapsed
        statusLine.children.append(restoring)
        statusLine.children.append(status)
        pinnedTitle.margin = Thickness(left: SidebarStyle.labelLeading, top: SidebarStyle.sectionGap, right: 8, bottom: 2)
        try? AutomationProperties.setHeadingLevel(pinnedTitle, .level2)
        lists.children.append(activityList.view)
        lists.children.append(pinnedTitle)
        lists.children.append(pinned.view)
        localHeader.view.visibility = .collapsed
        lists.children.append(localHeader.view)
        lists.children.append(local.view)
        lists.children.append(statusLine)
        hostsPanel.visibility = .collapsed
        lists.children.append(hostsPanel)
        makeConnectAnother()
        lists.children.append(connectAnother)
        activityList.list.onPick = { [weak self] key in self?.pickRow(key) }
        activityList.onMarkAllRead = { [weak self] in self?.markActivityRead() }
        activityList.onGrown = { [weak self] isFromEnd in self?.activityGrown(isFromEnd: isFromEnd) }
        pinned.onPick = { [weak self] key in self?.pickRow(key) }
        for list in [activityList.list, pinned] { list.onPickShown = { [weak self] in self?.onPressShown() } }
        local.onPickShown = { [weak self] in self?.onPressShown() }
        agents?.onPickShown = { [weak self] in self?.onPressShown() }
        local.onPick = { [weak self] item in
            if let place = SidebarPlace(item) { self?.pick(place) }
        }
        local.onNewTaskInProject = { [weak self] folder in self?.onNewTaskInProject(folder) }
        local.onAddProject = { [weak self] in self?.onAddProject() }
        localHeader.onToggle = { [weak self] in self?.toggleHost(.local) }
        localHeader.onNewTask = { [weak self] in self?.hostEvents.newTask(.local) }
        localHeader.fillMenu = { [weak self] menu, _ in
            menu.items.append(TaskActions.item(L10n.string("Settings")) { self?.hostEvents.settings() })
        }
        lists.bringIntoViewRequested.addHandler { [weak self] _, args in
            guard let row = self?.restoredRow, row.focusState != .unfocused else { return }
            args?.handled = true
        }
        scroller.content = lists
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        followPointer()
        SidebarRowSteps.follow(lists, takesEnter: { [weak self] in self?.rowPlace.takesPress ?? true }) { [weak self] in
            self?.visibleLists ?? []
        }
        try? Grid.setRow(scroller, 3)
        part.children.append(scroller)

        let footerFrame = Border()
        footerFrame.borderBrush = WindowsTheme.separator.brush
        footerFrame.borderThickness = Thickness(left: 0, top: 1, right: 0, bottom: 0)
        footerFrame.padding = Thickness(left: 0, top: 4, right: 0, bottom: 4)
        footerFrame.child = footer
        try? Grid.setRow(footerFrame, hasTabs ? 1 : 4)
        view.children.append(footerFrame)
    }

    private func followPointer() {
        for (event, isOver) in [(scroller.pointerEntered, true), (scroller.pointerExited, false)] {
            event.addHandler { [weak self] _, _ in self?.pointerIsOverList(isOver) }
        }
        scroller.unloaded.addHandler { [weak self] _, _ in self?.pointerIsOverList(false) }
        scroller.sizeChanged.addHandler { [weak self] _, _ in
            self?.pullRequests?.rowsChanged()
            self?.showMoreAtEnd()
        }
        lists.sizeChanged.addHandler { [weak self] _, _ in self?.showMoreAtEnd() }
        scroller.viewChanged.addHandler { [weak self] _, args in
            self?.showMoreAtEnd()
            self?.actions.hoverCard?.scrolled()
            if args?.isIntermediate == false { self?.pullRequests?.rowsChanged() }
            guard let self, self.isListAtTop != (self.scroller.verticalOffset <= 1) else { return }
            self.isListAtTop.toggle()
            self.holdOrder()
        }
    }

    private static let nearEnd = 600.0

    private func showMoreAtEnd() {
        guard showsActivity, scroller.viewportHeight > 0,
              scroller.verticalOffset > scroller.scrollableHeight - Self.nearEnd else { return }
        activityList.showMore()
    }

    private func activityGrown(isFromEnd: Bool) {
        if unseen.isPaused { activityList.setPaused(true) }
        activityList.list.choose(chosenKey)
        if isFromEnd { reveal.start() } else { reveal.rowsChanged() }
        pullRequests?.rowsDrawn(visibleLists.map(\.keys))
    }

    private func pointerIsOverList(_ isOver: Bool) {
        guard isOver != isPointerOverList else { return }
        isPointerOverList = isOver
        holdOrder()
    }

    private func holdOrder() {
        if let hosts {
            let shown: RemoteTaskRef? = if case let .remoteTask(hostID, id) = chosen, isPointerOverList || !isListAtTop {
                RemoteTaskRef(hostID: hostID, taskID: id)
            } else {
                nil
            }
            hostHolds.hold(hosts.directory.sidebarHosts, all: isPointerOverList, showing: shown)
        }
        let listed = source.listedSessions
        let state = SidebarGroupingStore.shared.grouping == .state ? source.attention : nil
        let shown: Set<UUID> = switch chosen?.item {
        case let .session(id): [id]
        case let .split(id): source.members(ofSplit: id, in: splits)
        default: []
        }
        if isPointerOverList {
            orderHold.holdAll(showing: shown, listing: listed, state: state)
        } else {
            orderHold.hold(isListAtTop ? [] : listed.filter { shown.contains($0.id) }, listing: listed, state: state)
        }
    }

    private func makeConnectAnother() {
        SidebarStyle.stylePlain(connectAnother)
        connectAnother.margin = Thickness(left: SidebarStyle.rowInset, top: SidebarHostStyle.gap, right: SidebarStyle.rowInset, bottom: 0)
        SidebarStyle.least(SidebarStyle.headerHeight, of: connectAnother)
        connectAnother.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.pixels(SidebarHostStyle.titleLeading), SidebarStyle.star])
        let plus = SidebarStyle.glyph("\u{E710}", size: 10, color: WindowsTheme.secondaryText)
        plus.width = SidebarHostStyle.markWidth
        plus.horizontalAlignment = .left
        plus.verticalAlignment = .center
        plus.margin = Thickness(left: SidebarHostStyle.markLeading, top: 0, right: 0, bottom: 0)
        row.children.append(plus)
        let title = L10n.string("Connect another computer…")
        let words = SidebarStyle.label(title)
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        connectAnother.content = row
        for (event, color) in [(connectAnother.pointerEntered, WindowsTheme.text),
                               (connectAnother.pointerExited, WindowsTheme.secondaryText)] {
            event.addHandler { _, _ in
                plus.foreground = color.brush
                words.foreground = color.brush
            }
        }
        try? AutomationProperties.setName(connectAnother, title)
        connectAnother.click.addHandler { [weak self] _, _ in self?.hostEvents.connectAnother() }
        connectAnother.visibility = .collapsed
    }

    private func makeSearch() -> Grid {
        let row = Grid()
        row.margin = Thickness(left: SidebarStyle.rowInset, top: 8, right: SidebarStyle.rowInset, bottom: 0)
        row.columnSpacing = 4
        SidebarStyle.columns(row, [SidebarStyle.star, SidebarStyle.auto])
        search.placeholderText = L10n.string("Search tasks")
        try? AutomationProperties.setName(search, L10n.string("Search tasks"))
        search.fontSize = SidebarStyle.titleFontSize
        search.minHeight = SidebarStyle.rowHeight
        search.padding = Thickness(left: SidebarStyle.gutterWidth, top: 6, right: 8, bottom: 5)
        SidebarStyle.styleSearch(search, cornerRadius: SidebarStyle.rowCornerRadius, fill: WindowsTheme.searchFill)
        search.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            let words = self.search.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let query = words.isEmpty ? nil : words
            self.searching?.cancel()
            guard query != nil else { return self.find(nil) }
            self.searching = Task { [weak self] in
                try? await Task.sleep(for: Self.searchPause)
                if !Task.isCancelled { self?.find(query) }
            }
        }
        row.children.append(search)
        let magnifier = SidebarStyle.glyph("\u{E721}", size: 12, color: WindowsTheme.secondaryText)
        magnifier.width = SidebarStyle.gutterWidth
        magnifier.horizontalAlignment = .left
        magnifier.verticalAlignment = .center
        magnifier.isHitTestVisible = false
        row.children.append(magnifier)
        SearchRow.offerClear(of: search, in: row)
        try? Grid.setColumn(groupingButton.view, 1)
        row.children.append(groupingButton.view)
        return row
    }

    private func find(_ query: String?) {
        guard query != self.query else { return }
        self.query = query
        folds.forgetSearch()
        if query == nil { conversationSearch?.clear() }
        follow()
        guard chosenRow == nil else { return reveal.start() }
        reveal.stop()
        _ = try? scroller.changeView(nil, 0, nil, true)
    }

    static func showMore(in button: Button) {
        let words = SidebarStyle.label(L10n.string("Show more"), size: SidebarStyle.titleFontSize)
        SidebarStyle.stylePlain(button)
        _ = button.resources?.insert("ButtonBackgroundPointerOver", SidebarStyle.clear)
        SidebarStyle.least(SidebarStyle.secondaryLineHeight, of: button)
        button.padding = Thickness(left: SidebarStyle.gutterWidth, top: 0, right: 0, bottom: 0)
        button.content = words
        button.pointerEntered.addHandler { _, _ in words.foreground = WindowsTheme.text.brush }
        button.pointerExited.addHandler { _, _ in words.foreground = WindowsTheme.secondaryText.brush }
        try? AutomationProperties.setName(button, L10n.string("Show more"))
    }

    private func pickRow(_ key: String) {
        if key.hasPrefix("family:") {
            PressOnce.unfolds()
            if let top = SidebarRowKey.remoteFamily(key) {
                folds.projects(of: top.hostID).toggle(SidebarProjection.familyKey(for: top.taskID))
            } else {
                disclosure.toggle(key)
            }
            markChosen()
            return
        }
        if let place = SidebarRowKey.item(key).flatMap(SidebarPlace.init) { pick(place) }
    }

    enum KeyboardPlace {
        case row(WindowItem)
        case other
    }

    func keyboardPlace(of focused: UIElement?) -> KeyboardPlace? {
        guard focused?.focusState != .pointer else { return nil }
        var above: DependencyObject? = focused
        while let part = above, part != view {
            if let row = part as? ListViewItem {
                for list in visibleLists {
                    guard let index = list.index(of: row) else { continue }
                    return SidebarRowKey.item(list.keys[index]).map { .row(remoteItem($0, in: list)) } ?? .other
                }
            }
            above = try? VisualTreeHelper.getParent(part)
        }
        return above != nil && focused?.focusState == .keyboard ? .other : nil
    }

    private func remoteItem(_ item: WindowItem, in list: SidebarList) -> WindowItem {
        guard case let .session(id) = item,
              let host = shownHosts.first(where: { $0.visibleLists.contains { $0 === list } }) else { return item }
        return .remoteTask(RemoteTaskRef(hostID: host.id, taskID: id))
    }

    func hostActions(_ hostID: String) -> TaskActions? { hosts?.actions(hostID) }

    func pinnedItem(at index: Int) -> WindowItem? { SidebarRowKey.item(at: index, in: numberedPins) }

    private func toggleHost(_ host: DesktopHostID) {
        reveal.stop()
        let key = host.disclosureKey
        let isCollapsed = host == .local ? localHeader.drawn?.isCollapsed ?? false
            : hostSections[host.remoteID ?? ""]?.header.drawn?.isCollapsed ?? false
        folds.setHost(key, isCollapsed: !isCollapsed)
        follow()
    }

    private struct PlaceRow {
        let key: String
        let place: SidebarPlace
        let item: SidebarItem
    }

    private var placeRows: [PlaceRow] = []

    private struct RemoteHostDrawing {
        let id: String
        let header: SidebarHostHeader.State
        let body: SidebarTaskBody.Drawing
    }

    private struct Drawing {
        var layout = SidebarProjection.Layout()
        var unfiltered: SidebarProjection.Layout?
        var pinned: [SidebarTaskBody.Entry] = []
        var local = SidebarTaskBody.Drawing()
        var isRestoring = false
        var showsHome = true
        var showsSchedules = true
        var showsMail = false
        var showsCalendar = false
        var hasUnseenMail = false
        var localHost: SidebarHostHeader.State?
        var remoteHosts: [RemoteHostDrawing] = []
        var remotePinned: [(host: String, entry: SidebarTaskBody.Entry)] = []
        var activity: SidebarActivityList.Drawing?

        var showsHosts: Bool { localHost != nil }
    }

    func end() {
        isEnded = true
        generation += 1
        activityList.stop()
        pullRequests?.end()
        agents?.fitMotion()
    }

    func setPaused(_ paused: Bool) {
        if unseen.setPaused(paused) { follow() }
        pauseRows()
    }

    private func pauseRows() {
        let paused = unseen.isPaused
        for row in pinnedRows.values { row.setPaused(paused) }
        for body in [local] + hostSections.values.map(\.body) { body.setPaused(paused) }
        activityList.setPaused(paused)
    }

    private func follow() {
        guard !isEnded else { return }
        generation += 1
        let generation = generation
        holdOrder()
        let drawing = withObservationTracking {
            read()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.generation, self.unseen.mayDraw() else { return }
                self.follow()
            }
        }
        let held = SidebarHeldRow(in: [places] + visibleLists), heldStop = SidebarHeldStop(in: stops)
        draw(drawing)
        if unseen.isPaused { pauseRows() }
        if held?.isGone(from: [places] + visibleLists) == true { rowPlace.appear() }
        if heldStop?.restore(in: stops) == true { rowPlace.appear() }
        if let row = held?.restore(in: [places] + visibleLists) { keepPlace(of: row) }
    }

    private var stops: [SidebarStop] {
        shownHosts.reduce(into: local.stops(of: "")) { stops, host in
            let header = host.header
            stops.append(SidebarStop(key: "host:" + host.id, button: header.header))
            stops.append(SidebarStop(key: "reconnect:" + host.id, button: header.offline, next: { header.header }))
            stops += host.body.stops(of: host.id)
        }
    }

    private func keepPlace(of row: ListViewItem) {
        guard !SidebarRowSteps.hasJustStepped else { return }
        restoredRow = row
        placeKeeping?.cancel()
        placeKeeping = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled { self?.restoredRow = nil }
        }
    }

    private func read() -> Drawing {
        let lists = source.lists(in: orderHold, splits: splits)
        let held = orderHold.heldStates, attention = source.attention
        let state: ((SessionRecord) -> TaskAttentionState)? = SidebarGroupingStore.shared.grouping == .state
            ? { held[$0.id] ?? attention($0) } : nil
        let groups = lists.groups
        let allChats = lists.chats
        let details = lists.details
        let shellBusy = lists.shellBusy
        let listed = groups.flatMap(\.sessions) + allChats
        let visibleGroups = query.map {
            TaskNavigationProjection.filteredGroups(in: groups, query: $0, projectNames: lists.projectNames,
                                                    conversationMatches: conversationMatches)
        } ?? groups
        let visibleChats = query.map {
            TaskNavigationProjection.filteredSessions(allChats, query: $0, conversationMatches: conversationMatches)
        } ?? allChats
        let waiting = Set(listed.lazy.filter {
            TaskAttentionProjection.waitingRequest(of: $0, detail: details[$0.id]) != nil
        }.map(\.id))
        var folds = disclosure.disclosure
        folds.searchLimit = SidebarDisclosure.foundRowLimit
        let layout = SidebarProjection.layout(
            visibleGroups: visibleGroups, allGroups: groups, chats: visibleChats, allChats: allChats,
            splits: lists.splits, isFiltering: query != nil, disclosure: folds,
            selection: chosen?.item ?? .home, waiting: waiting,
            archivedParents: lists.archivedParents, state: state)

        var drawing = Drawing(layout: layout, isRestoring: lists.isRestoring, showsHome: source.startsTasks)
        if query != nil, source.changesTasks {
            drawing.unfiltered = SidebarProjection.layout(
                visibleGroups: groups, allGroups: groups, chats: allChats, splits: lists.splits, isFiltering: false,
                archivedParents: lists.archivedParents)
        }
        if case let .remote(host) = source { drawing.showsSchedules = host.offersSchedules }
        drawing.showsMail = !hasTabs && source.mailbox.isEnabled
        drawing.showsCalendar = !hasTabs && source.calendar.isEnabled
        drawing.hasUnseenMail = drawing.showsMail && source.mailbox.hasUnseenMail
        if isShowingActivity {
            let active = TaskAttentionProjection.activityList(in: listed, details: details, shellBusy: shellBusy,
                                                              kept: activityPlaces)
            let shown = query.map {
                TaskNavigationProjection.filteredSessions(active, query: $0, conversationMatches: conversationMatches)
            } ?? active
            drawing.activity = SidebarActivityList.Drawing(shown, in: groups, places: source.placeNames(),
                                                           details: details, shellBusy: shellBusy)
            drawing.activity?.remote = remoteActivity()
        }
        drawing.pinned = SidebarTaskBody.entries(layout.pinned, details: details, shellBusy: shellBusy,
                                                 folds: disclosure, title: \.title)
        drawing.local = SidebarTaskBody.drawing(layout, details: details, shellBusy: shellBusy, folds: disclosure,
                                                groups: groups)
        if let hosts {
            let remotes = hosts.directory.sidebarHosts.map(hostHolds.listing)
            if !remotes.isEmpty {
                readHosts(remotes, into: &drawing, local: MultiHostSidebarProjection.LocalHost(
                    name: hosts.localName, os: .windows, layout: layout, sessions: listed, details: details))
            }
        }
        return drawing
    }

    private func remoteActivity() -> [SidebarActivityList.RemoteRow] {
        guard let hosts else { return [] }
        return hosts.directory.sidebarHosts.filter { $0.connection == .connected }.map(hostHolds.listing).flatMap { host in
            let details = host.sidebar.details
            let sessions = query.map {
                TaskNavigationProjection.filteredSessions(host.sidebar.sessions, query: $0) { _, _ in false }
            } ?? host.sidebar.sessions
            return sessions.compactMap { session -> SidebarActivityList.RemoteRow? in
                let key = SidebarRowKey.remote(host.id, session.id), detail = details[session.id]
                let needsPerson = [.waiting, .unread].contains(TaskAttentionProjection.state(of: session, detail: detail))
                guard needsPerson || key == chosenKey && activityList.holds(key) else { return nil }
                let place = [host.name, host.sidebar.place(of: session)].filter { !$0.isEmpty }.joined(separator: " · ")
                return SidebarActivityList.RemoteRow(key: key, host: host.id, id: session.id, state: SidebarTaskRow.State(
                    title: session.title, subtitle: place, mark: .harness(session.harness),
                    isUnread: session.hasUnreadUpdate,
                    status: SidebarTaskIndicatorProjection.status(of: session, detail: detail, isShellBusy: false),
                    idleStatus: session.status.displayName,
                    endMark: SidebarEndMark.mark(of: session, detail: detail, isShellBusy: false)),
                    actions: hosts.actions(host.id))
            }
        }
    }

    private func conversationMatches(_ id: SessionRecord.ID, _ query: String) -> Bool {
        conversationSearch?.matches(id, query: query) == true
    }

    private func readHosts(_ remotes: [MultiHostSidebarProjection.RemoteHost], into drawing: inout Drawing,
                           local: MultiHostSidebarProjection.LocalHost) {
        let remotes = remotes.map { remote in
            var remote = remote
            remote.disclosure = folds.projects(of: remote.id).disclosure
            remote.disclosure.searchLimit = SidebarDisclosure.foundRowLimit
            if case let .remoteTask(hostID, id) = chosen, hostID == remote.id { remote.selection = .session(id) }
            return remote
        }
        let details = Dictionary(remotes.map { ($0.id, $0.connection == .connected ? $0.sidebar.details : [:]) },
                                 uniquingKeysWith: { first, _ in first })
        let multi = MultiHostSidebarProjection.layout(local: local, remotes: remotes, collapsed: folds.hosts, matching: query)
        for section in multi.sections {
            switch section.host {
            case .local:
                drawing.localHost = SidebarHostHeader.State(
                    host: .local, title: L10n.string("This PC"), subtitle: section.name, os: section.os, connection: nil,
                    isCollapsed: section.isCollapsed, offersNewTask: section.offersNewTask)
            case let .remote(id):
                let header = SidebarHostHeader.State(
                    host: section.host, title: section.name, subtitle: section.connectionNote, os: section.os,
                    connection: section.connection, unread: section.unreadCount, attention: section.attentionCount,
                    isCollapsed: section.isCollapsed, offersNewTask: section.offersNewTask,
                    autoConnect: section.autoConnect)
                drawing.remoteHosts.append(RemoteHostDrawing(
                    id: id, header: header,
                    body: SidebarTaskBody.drawing(section.layout, details: details[id] ?? [:], shellBusy: [],
                                                  folds: folds.projects(of: id),
                                                  hostGroups: remotes.first { $0.id == id }?.sidebar.groups ?? [])))
            }
        }
        let mirrors = Dictionary(remotes.map { ($0.id, $0.sidebar) }, uniquingKeysWith: { first, _ in first })
        drawing.remotePinned = multi.sections.flatMap { section -> [(host: String, entry: SidebarTaskBody.Entry)] in
            guard case let .remote(hostID) = section.host else { return [] }
            return SidebarTaskBody.pinnedEntries(of: section, details: details[hostID] ?? [:], folds: folds.projects(of: hostID),
                                                 place: { mirrors[hostID]?.place(of: $0) }).map { (host: hostID, entry: $0) }
        }
    }

    private func draw(_ drawing: Drawing) {
        let showsActivity = drawing.activity != nil
        layout = drawing.activity?.layout ?? drawing.layout
        unfiltered = drawing.unfiltered
        showPlaces(drawing)
        let isSearching = query != nil
        activityList.show(drawing.activity, isSearching: isSearching, chosen: chosenKey, actions: actions)
        groupingButton.isAvailable = !showsActivity
        groupingButton.showValue()

        var listedPinned = Set<String>()
        var summarized = Set<UUID>()
        var pinnedItems: [(key: String, item: SidebarItem)] = drawing.pinned.map {
            entry -> (key: String, item: SidebarItem) in
            let key = entry.key
            switch entry {
            case let .task(id, state), let .split(id, state):
                listedPinned.insert(key)
                let row = pinnedRows[key] ?? SidebarTaskRow(id: id, isSplit: entry.isSplit, actions: actions) { [weak self] in
                    self?.local.family(of: id, in: self?.layout)
                }
                pinnedRows[key] = row
                row.show(state)
                return (key: key, item: row.entry)
            case let .familySummary(top, state):
                summarized.insert(top)
                let line = summaries[top] ?? SidebarFamilySummaryRow()
                summaries[top] = line
                line.show(state)
                return (key: key, item: line.entry)
            }
        }
        for (host, entry) in drawing.remotePinned {
            switch entry {
            case let .task(id, state), let .split(id, state):
                let key = SidebarRowKey.remote(host, id)
                listedPinned.insert(key)
                let family: @MainActor () -> TaskActions.Family? = { [weak self] in self?.hostSections[host]?.body.family(of: id) }
                let row = pinnedRows[key] ?? SidebarTaskRow(id: id, actions: nil, family: family)
                pinnedRows[key] = row
                row.offerMenu(hosts?.actions(host), id: id, family: family)
                row.show(state)
                pinnedItems.append((key: key, item: row.entry))
            case let .familySummary(top, state):
                summarized.insert(top)
                let line = summaries[top] ?? SidebarFamilySummaryRow()
                summaries[top] = line
                line.show(state)
                pinnedItems.append((key: SidebarRowKey.remoteFamily(host, top), item: line.entry))
            }
        }
        pinned.take(pinnedItems)
        if !isSearching { numberedPins = pinned.keys }
        for (key, row) in pinnedRows where !listedPinned.contains(key) { row.leave() }
        pinnedRows = pinnedRows.filter { listedPinned.contains($0.key) }
        summaries = summaries.filter { summarized.contains($0.key) }

        localHeader.isFirst = pinnedItems.isEmpty
        local.followsHeader = drawing.showsHosts
        local.followsPinned = !pinnedItems.isEmpty
        local.offersNewTask = drawing.showsHome
        local.draw(drawing.local, filtering: isSearching)
        drawHosts(drawing, isSearching: isSearching)

        func set(_ element: UIElement, shown: Bool) {
            element.visibility = shown && !showsActivity ? .visible : .collapsed
        }
        let isLocalOpen = drawing.localHost?.isCollapsed != true
        set(local.view, shown: isLocalOpen || (isSearching && !drawing.layout.rows.isEmpty))
        for part in [localHeader.view, hostsPanel, connectAnother] as [UIElement] { set(part, shown: drawing.showsHosts) }
        set(pinnedTitle, shown: !pinnedItems.isEmpty)
        set(pinned.view, shown: !pinnedItems.isEmpty)
        let isEmpty = !showsActivity && isLocalOpen && drawing.pinned.isEmpty && drawing.local.isEmpty
        let isRestoring = drawing.isRestoring && !(isSearching && drawing.showsHosts)
        let note = !isEmpty ? "" : isRestoring ? L10n.string("Restoring tasks…")
            : isSearching ? L10n.string("No matching tasks.") : ""
        showStatus(note, isRestoring: isRestoring, isUnderHeader: drawing.showsHosts)
        markChosen()
        followPin()
        reveal.rowsChanged()
        pullRequests?.rowsDrawn(visibleLists.map(\.keys))
    }

    private func followPin() {
        let before = shownPin
        notePin()
        guard let before, let shownPin, before.key == shownPin.key, before.isPinned != shownPin.isPinned else { return }
        reveal.start()
    }

    private func notePin() {
        shownPin = chosenRow == nil ? nil : chosenKey.map { (key: $0, isPinned: pinned.keys.contains($0)) }
    }

    var managesProjects: Bool { source.managesProjects }

    func session(_ id: UUID) -> SessionRecord? { source.listedSessions.first { $0.id == id } }

    func projectMoves(of session: SessionRecord) -> TaskProjectMove.Options { source.projectMoves(of: session) }

    var drops: SidebarDrops {
        var drops = SidebarDrops(viewport: scroller, layout: unfiltered ?? layout)
        guard source.changesTasks, showsTasks else { return drops }
        guard !isShowingActivity else {
            if splits != nil { drops.combining = Array(activityList.rows.values) }
            return drops
        }
        drops.rows = pinnedRows.values.filter { $0.actions === actions }
        guard local.view.visibility == .visible else { return drops }
        if layout.states.isEmpty {
            drops.rows += local.rows.values
        } else if splits != nil {
            drops.combining = Array(local.rows.values)
        }
        drops.projects = local.projectHeaders
        drops.projectsTitle = local.projectsTitleRow
        return drops
    }

    func carry(_ task: UUID?) {
        let row = managesProjects ? task.flatMap { session($0) } : nil
        local.isMakingProject = row.map { projectMoves(of: $0).canMakeProject } ?? false
    }

    func scroll(withDragAt point: CGPoint, in root: UIElement, seconds: Double) -> Bool {
        source.managesTasks && showsTasks && dragScroll.move(at: point, in: root, seconds: seconds)
    }

    private func tasksInView() -> [UUID] {
        guard showsTasks else { return [] }
        let height = scroller.viewportHeight
        let rows: [SidebarTaskRow] = if isShowingActivity {
            Array(activityList.rows.values)
        } else {
            Array(pinnedRows.values) + (local.view.visibility == .visible ? Array(local.rows.values) : [])
        }
        return rows.filter { row in
            guard !row.isSplit, row.entry.view.actualHeight > 0,
                  let top = try? row.entry.view.transformToVisual(scroller)?.transformPoint(Point(x: 0, y: 0)).y
            else { return false }
            return Double(top) < height && Double(top) + row.entry.view.actualHeight > 0
        }.map(\.id)
    }

    private func showPlaces(_ drawing: Drawing) {
        let rows = placeRows.filter { row in
            switch row.place {
            case .schedules: drawing.showsSchedules
            case .mail: drawing.showsMail
            case .calendar: drawing.showsCalendar
            default: drawing.showsHome
            }
        }
        places.take(rows.map { (key: $0.key, item: $0.item) })
        places.view.visibility = rows.isEmpty ? .collapsed : .visible
        mailRow.show(hasUnseenMail: drawing.hasUnseenMail)
    }

    private func showStatus(_ note: String, isRestoring: Bool, isUnderHeader: Bool) {
        status.text = note
        status.fontSize = isRestoring ? SidebarStyle.sectionFontSize : SidebarStyle.labelFontSize
        let top = isRestoring ? 2 : isUnderHeader ? 6 : SidebarStyle.sectionGap
        statusLine.margin = Thickness(left: SidebarStyle.labelLeading, top: top, right: 8, bottom: 8)
        statusLine.visibility = note.isEmpty ? .collapsed : .visible
        restoring.isActive = isRestoring && !note.isEmpty
        restoring.visibility = restoring.isActive ? .visible : .collapsed
    }

    private func drawHosts(_ drawing: Drawing, isSearching: Bool) {
        if let state = drawing.localHost { localHeader.show(state) }
        var kept = Set<String>()
        var ordered: [SidebarHostSection] = []
        for remote in drawing.remoteHosts {
            let actions = hosts?.actions(remote.id)
            var section = hostSections[remote.id]
            if section == nil || (section?.hasActions == false && actions != nil) {
                section = makeHostSection(remote.id, actions: actions)
                hostSections[remote.id] = section
            }
            guard let section else { continue }
            kept.insert(remote.id)
            section.show(remote.header, body: remote.body, isSearching: isSearching)
            ordered.append(section)
        }
        hostSections = hostSections.filter { kept.contains($0.key) }
        folds.keepProjects(of: kept)
        if ordered.map(ObjectIdentifier.init) != shownHosts.map(ObjectIdentifier.init) {
            hostsPanel.keepChildren(ordered.map(\.view), shown: shownHosts.map(\.view))
            shownHosts = ordered
        }
        guard let directory = hosts?.directory, !directory.isListUnreadable else { return }
        folds.keepHosts(Set([DesktopHostID.local.disclosureKey]
                + directory.hosts.map { DesktopHostID.remote($0.id).disclosureKey }))
    }

    private func makeHostSection(_ hostID: String, actions: TaskActions?) -> SidebarHostSection {
        let section = SidebarHostSection(id: hostID, actions: actions, disclosure: folds.projects(of: hostID))
        let host = DesktopHostID.remote(hostID)
        section.header.onToggle = { [weak self] in self?.toggleHost(host) }
        section.header.onNewTask = { [weak self] in self?.hostEvents.newTask(host) }
        section.header.onReconnect = { [weak self] in self?.hosts?.directory.reconnectNow(hostID: hostID) }
        section.header.fillMenu = { [weak self] menu, state in self?.fillHostMenu(menu, hostID: hostID, state: state) }
        section.body.onPick = { [weak self] item in
            if case let .session(id) = item { self?.pick(.remoteTask(hostID, id)) }
        }
        section.body.onPickShown = { [weak self] in self?.onPressShown() }
        section.body.onNewTaskInProject = { [weak self] folder in self?.hostEvents.newTaskInProject(hostID, folder) }
        return section
    }

    private func fillHostMenu(_ menu: MenuFlyout, hostID: String, state: SidebarHostHeader.State) {
        guard let directory = hosts?.directory else { return }
        if state.connection == .connected, directory.liveModel(hostID)?.offersHostSettings == true {
            menu.items.append(TaskActions.item(L10n.string("Host settings…")) { [weak self] in
                self?.hostEvents.openSettings(hostID)
            })
        }
        if state.connection == .connected, directory.liveModel(hostID)?.taskActions == true {
            menu.items.append(TaskActions.item(L10n.string("Archived tasks")) { [weak self] in
                self?.hostEvents.openArchived(hostID)
            })
        }
        menu.items.append(TaskActions.item(L10n.string("Open in new window")) { [weak self] in
            self?.hostEvents.openWindow(hostID)
        })
        if state.connection != .connected {
            menu.items.append(TaskActions.item(L10n.string("Reconnect")) { directory.reconnectNow(hostID: hostID) })
        }
        let automatic = ToggleMenuFlyoutItem()
        automatic.text = L10n.string("Connect automatically")
        automatic.isChecked = state.autoConnect
        automatic.click.addHandler { _, _ in directory.setAutoConnect(!state.autoConnect, for: hostID) }
        menu.items.append(automatic)
        menu.items.append(MenuFlyoutSeparator())
        menu.items.append(TaskActions.item(L10n.string("Remove computer…")) { [weak self] in
            self?.hostEvents.remove(hostID)
        })
    }
}

extension DesktopHostID {
    var remoteID: String? {
        if case let .remote(id) = self { id } else { nil }
    }
}

@MainActor
final class SidebarTaskBody {
    struct Project {
        let key: String
        let group: WorkspaceGroup
        let isCollapsed: Bool
        let rows: [Entry]
        let hiddenRowCount: Int
        let showsEmptyState: Bool
        let status: SidebarTaskStatus?
        var summary: String?
        var folders: [URL] = []
        var foldedTasks: [UUID] = []
        var endMark: SidebarRowMark?
    }

    struct Group {
        let key: String
        let title: String
        let isCollapsed: Bool
        let rows: [Entry]
        let hiddenRowCount: Int
    }

    enum Entry: Equatable {
        case task(UUID, SidebarTaskRow.State)
        case split(UUID, SidebarTaskRow.State)
        case familySummary(UUID, SidebarFamilySummaryRow.State)

        var key: String {
            switch self {
            case let .task(id, _): SidebarRowKey.task(id)
            case let .split(id, _): SidebarRowKey.split(id)
            case let .familySummary(top, _): SidebarProjection.familyKey(for: top)
            }
        }

        var isSplit: Bool {
            if case .split = self { true } else { false }
        }
    }

    struct Drawing {
        var layout = SidebarProjection.Layout()
        var chats: [Entry] = []
        var chatsHidden = 0
        var projects: [Project] = []
        var groups: [Group]?

        var isEmpty: Bool {
            chats.isEmpty && projects.allSatisfy(\.rows.isEmpty) && (groups ?? []).isEmpty
        }
    }

    let view = StackPanel()
    var onPick: (WindowItem) -> Void = { _ in }
    var onPickShown: () -> Void = {}
    var onNewTaskInProject: (URL) -> Void = { _ in }
    var onAddProject: () -> Void = {}
    var offersNewTask = true {
        didSet {
            guard offersNewTask != oldValue else { return }
            for section in projects.values { section.newTask.visibility = offersNewTask ? .visible : .collapsed }
        }
    }
    private let actions: TaskActions?
    private let disclosure: SidebarDisclosureStore
    private let managesProjects: Bool
    private var layout = SidebarProjection.Layout()
    private var chosen: WindowItem?
    private let isUnderHost: Bool
    var followsHeader = false
    var followsPinned = false
    private let chatsTitle: TextBlock
    private let chats = SidebarList()
    private let chatsMore = Button()
    private let projectsTitle = Grid()
    private var listsProjects: Bool?
    var isMakingProject = false {
        didSet { if isMakingProject != oldValue { showProjectsTitle() } }
    }
    private let projectsPanel = StackPanel()
    private var projects: [String: SidebarProjectSection] = [:]
    private var projectGroups: [String: WorkspaceGroup] = [:]
    private var shownProjectKeys: [String] = []
    private let groupsPanel = StackPanel()
    private var groups: [String: SidebarStateGroup] = [:]
    private var shownGroupKeys: [String] = []
    private(set) var rows: [UUID: SidebarTaskRow] = [:]
    private var summaries: [UUID: SidebarFamilySummaryRow] = [:]
    private var isFiltering = false

    init(actions: TaskActions?, disclosure: SidebarDisclosureStore, managesProjects: Bool, isUnderHost: Bool = false) {
        self.actions = actions
        self.disclosure = disclosure
        self.managesProjects = managesProjects
        self.isUnderHost = isUnderHost
        chatsTitle = isUnderHost ? SidebarStyle.label(L10n.string("Chats"))
            : SidebarStyle.label(L10n.string("Chats"), size: SidebarStyle.sectionFontSize, semibold: true)
        chatsTitle.margin = titleMargin(top: SidebarStyle.sectionGap)
        view.children.append(chatsTitle)
        view.children.append(chats.view)
        TaskSidebar.showMore(in: chatsMore)
        chatsMore.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        chatsMore.click.addHandler { [weak self] _, _ in self?.showMore(SidebarChats.disclosureKey) }
        view.children.append(chatsMore)
        makeProjectsTitle()
        view.children.append(projectsTitle)
        view.children.append(projectsPanel)
        view.children.append(groupsPanel)
        connect(chats)
    }

    private func connect(_ list: SidebarList) {
        list.onPick = { [weak self] key in self?.pickRow(key) }
        list.onPickShown = { [weak self] in self?.onPickShown() }
    }

    var visibleLists: [SidebarList] {
        let sections = shownProjectKeys.compactMap { projects[$0]?.list } + shownGroupKeys.compactMap { groups[$0]?.list }
        return ([chats] + sections).filter { $0.view.visibility == .visible }
    }

    func stops(of host: String) -> [SidebarStop] {
        func more(_ key: String, _ button: Button, _ list: SidebarList) -> SidebarStop {
            SidebarStop(key: "more:\(host)|\(key)", button: button, next: { list.listed.last?.view })
        }
        func stops(_ key: String, _ header: Button, _ button: Button, _ list: SidebarList) -> [SidebarStop] {
            [SidebarStop(key: "header:\(host)|\(key)", button: header), more(key, button, list)]
        }
        return [more(SidebarChats.disclosureKey, chatsMore, chats)]
            + shownProjectKeys.compactMap { projects[$0] }.flatMap { stops($0.key, $0.header, $0.more, $0.list) }
            + shownGroupKeys.compactMap { groups[$0] }.flatMap { stops($0.key, $0.header, $0.more, $0.list) }
    }

    func choose(_ item: WindowItem?) {
        chosen = item
        let key = item.flatMap(SidebarRowKey.key)
        for list in [chats] + projects.values.map(\.list) + groups.values.map(\.list) { list.choose(key) }
    }

    func setPaused(_ paused: Bool) {
        for row in rows.values { row.setPaused(paused) }
        for section in projects.values { section.setPaused(paused) }
    }

    var projectHeaders: [SidebarDrops.Header] {
        layout.sections.compactMap { section in
            guard let project = section.group.project, let shown = projects[section.disclosureKey] else { return nil }
            return .init(project: project, view: shown.header)
        }
    }

    var projectsTitleRow: FrameworkElement? { projectsTitle.visibility == .visible ? projectsTitle : nil }

    func reveal(_ item: WindowItem, in unfiltered: SidebarProjection.Layout? = nil) {
        if let key = SidebarProjection.disclosureKey(holding: item, in: unfiltered ?? layout), disclosure.isCollapsed(key) {
            disclosure.expand(key)
        }
    }

    func family(of id: UUID, in shown: SidebarProjection.Layout? = nil) -> TaskActions.Family {
        let layout = shown ?? self.layout
        let key = SidebarProjection.familyKey(for: id)
        let row = layout.rows.first { $0.id == .session(id) }
        let hasFamily = row?.hasFamily == true
        return TaskActions.Family(
            isCollapsed: hasFamily ? disclosure.isCollapsed(key) : nil,
            toggle: { [weak self] in self?.disclosure.toggle(key) },
            nesting: TaskNesting.options(for: id, in: layout), nested: row?.nestedSessions.map(\.id) ?? [])
    }

    private func titleMargin(top: Double) -> Thickness {
        isUnderHost ? Thickness(left: SidebarStyle.labelLeading, top: 6, right: 8, bottom: 6)
            : Thickness(left: SidebarStyle.labelLeading, top: top, right: 8, bottom: 2)
    }

    private func spaceTitles(hasChats: Bool) {
        let gap = SidebarStyle.sectionGap
        chatsTitle.margin = titleMargin(top: followsHeader ? 0 : gap)
        projectsTitle.margin = Thickness(left: SidebarStyle.labelLeading, top: followsHeader && !hasChats ? 0 : gap,
                                         right: SidebarStyle.labelLeading, bottom: 0)
    }

    private func makeProjectsTitle() {
        projectsTitle.margin = Thickness(left: SidebarStyle.labelLeading, top: SidebarStyle.sectionGap,
                                         right: SidebarStyle.labelLeading, bottom: 0)
        SidebarStyle.columns(projectsTitle, [SidebarStyle.star, SidebarStyle.auto])
        projectsTitle.minHeight = 22
        let title = SidebarStyle.label(L10n.string("Projects"), size: SidebarStyle.sectionFontSize, semibold: true)
        try? AutomationProperties.setHeadingLevel(title, .level2)
        projectsTitle.children.append(title)
        let add = Button()
        SidebarStyle.stylePlain(add)
        _ = add.resources?.insert("ButtonBackgroundPointerOver", SidebarStyle.clear)
        _ = add.resources?.insert("ButtonBackgroundPressed", SidebarStyle.clear)
        add.horizontalAlignment = .right
        add.verticalAlignment = .center
        add.minWidth = 22
        add.minHeight = 22
        add.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        add.cornerRadius = CornerRadius(topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6)
        let plus = SidebarStyle.glyph("\u{E710}", size: 10, color: WindowsTheme.secondaryText)
        plus.horizontalAlignment = .center
        add.content = plus
        try? AutomationProperties.setName(add, L10n.string("Add project"))
        try? ToolTipService.setToolTip(add, L10n.string("Add project"))
        add.click.addHandler { [weak self] _, _ in self?.onAddProject() }
        add.visibility = managesProjects ? .visible : .collapsed
        try? Grid.setColumn(add, 1)
        projectsTitle.children.append(add)
    }

    private func pickRow(_ key: String) {
        if key.hasPrefix("family:") {
            PressOnce.unfolds()
            disclosure.toggle(key)
            choose(chosen)
            return
        }
        if let item = SidebarRowKey.item(key) { onPick(item) }
    }

    private static func entry(_ row: SidebarRow, title: String, subtitle: String? = nil,
                              details: [UUID: TaskAttentionDetail], shellBusy: Set<UUID>,
                              folds: SidebarDisclosureStore?) -> Entry {
        func status(_ session: SessionRecord) -> SidebarTaskStatus? {
            SidebarTaskIndicatorProjection.status(of: session, detail: details[session.id],
                                                  isShellBusy: shellBusy.contains(session.id))
        }
        switch row.content {
        case let .session(session):
            return .task(session.id, SidebarTaskRow.State(
                title: title, subtitle: subtitle, mark: .harness(session.harness), isUnread: session.hasUnreadUpdate,
                status: status(session), idleStatus: session.status.displayName, place: row.familyPlace,
                isFamilyFolded: row.hasFamily ? folds?.isCollapsed(SidebarProjection.familyKey(for: session.id)) : nil,
                worktree: SidebarWorktreeProjection.detail(for: session),
                endMark: SidebarEndMark.mark(of: session, detail: details[session.id],
                                             isShellBusy: shellBusy.contains(session.id))))
        case let .split(split, members):
            return .split(split.id, SidebarTaskRow.State(
                title: title, mark: .split(isVertical: split.isVertical), isUnread: members.contains(where: \.hasUnreadUpdate),
                status: SidebarTaskIndicatorProjection.summary(of: members, details: details, shellBusy: shellBusy),
                idleStatus: members.map(\.status.displayName).joined(separator: ", "),
                members: members.map { member in
                    let words = [member.title, member.harness.displayName, status(member)?.accessibilityName]
                    return .init(id: member.id, title: member.title, help: words.compactMap { $0 }.joined(separator: " · "))
                }, endMark: SidebarEndMark.mark(of: members, details: details, shellBusy: shellBusy)))
        }
    }

    static func entries(_ rows: [SidebarRow], details: [UUID: TaskAttentionDetail], shellBusy: Set<UUID>,
                        folds: SidebarDisclosureStore? = nil,
                        subtitle: (SidebarRow) -> String? = { _ in nil }, title: (SidebarRow) -> String) -> [Entry] {
        rows.flatMap { family -> [Entry] in
            var entries = family.rowsWithChildren.map { row in
                entry(row, title: title(row), subtitle: row.isNestedChild ? nil : subtitle(row), details: details,
                      shellBusy: shellBusy, folds: folds)
            }
            if !family.hiddenChildren.isEmpty, case let .session(top) = family.content {
                entries.append(.familySummary(top.id, SidebarFamilySummaryRow.State(
                    counts: SidebarFamilySummary.counts(of: family.hiddenChildren, details: details,
                                                        shellBusy: shellBusy),
                    showsMore: !family.children.isEmpty)))
            }
            return entries
        }
    }

    static func pinnedEntries(of section: MultiHostSidebarProjection.Section, details: [UUID: TaskAttentionDetail],
                              folds: SidebarDisclosureStore?, place: (SessionRecord) -> String?) -> [Entry] {
        entries(section.layout.pinned, details: details, shellBusy: [], folds: folds, subtitle: { row in
            guard case let .session(session) = row.content else { return section.hostBadge }
            return [section.hostBadge, place(session)].compactMap(\.self).joined(separator: " · ")
        }, title: \.title).map { entry in
            guard section.connection == .offline, case .task(let id, var state) = entry else { return entry }
            state.isOffline = true
            return .task(id, state)
        }
    }

    static func drawing(_ layout: SidebarProjection.Layout, details: [UUID: TaskAttentionDetail],
                        shellBusy: Set<UUID>, folds: SidebarDisclosureStore? = nil,
                        groups: [WorkspaceGroup] = [], hostGroups: [WorkspaceGroup] = []) -> Drawing {
        var drawing = Drawing(layout: layout)
        if !layout.states.isEmpty {
            let place = SidebarProjection.listedPlaces(in: groups)
            drawing.groups = layout.states.map { section in
                let places = Dictionary(uniqueKeysWithValues: section.rows.flatMap(\.rowsWithChildren).compactMap { row in
                    place(row).map { (row.id, $0) }
                })
                return Group(
                    key: section.disclosureKey, title: section.title, isCollapsed: section.isCollapsed,
                    rows: entries(section.rows, details: details, shellBusy: shellBusy, folds: folds,
                                  subtitle: { places[$0.id]?.subtitle }) { places[$0.id]?.title ?? $0.title },
                    hiddenRowCount: section.hiddenRowCount)
            }
            return drawing
        }
        if let chats = layout.chats {
            drawing.chats = entries(chats.rows, details: details, shellBusy: shellBusy, folds: folds,
                                    title: SidebarProjection.chatRowTitle)
            drawing.chatsHidden = chats.hiddenRowCount
        }
        let complete = Dictionary(groups.map { ($0.workspaceURL, $0) }, uniquingKeysWith: { first, _ in first })
        let onHost = Dictionary(hostGroups.map { ($0.workspaceURL, $0) }, uniquingKeysWith: { first, _ in first })
        drawing.projects = layout.sections.map { section in
            let complete = complete[section.group.workspaceURL]
            let group = complete ?? onHost[section.group.workspaceURL] ?? section.group
            let names = SidebarProjection.projectNames(for: group)
            return Project(
                key: section.disclosureKey, group: group, isCollapsed: section.isCollapsed,
                rows: entries(section.rows, details: details, shellBusy: shellBusy, folds: folds) { row in
                    SidebarProjection.rowTitle(for: row, projectNames: names)
                },
                hiddenRowCount: section.hiddenRowCount, showsEmptyState: section.showsEmptyState,
                status: section.isCollapsed ? SidebarTaskIndicatorProjection.summary(
                    of: section.allRows.flatMap(\.familySessions), details: details, shellBusy: shellBusy) : nil,
                summary: complete.map { ProjectSidebarPresentation.taskSummary(of: $0.sessions, shellBusy: shellBusy) },
                folders: complete?.roots ?? [],
                foldedTasks: section.isCollapsed ? section.allRows.flatMap(\.familySessions).map(\.id) : [],
                endMark: section.isCollapsed ? SidebarEndMark.mark(
                    of: section.allRows.flatMap(\.familySessions), details: details, shellBusy: shellBusy) : nil)
        }
        return drawing
    }

    func draw(_ drawing: Drawing, filtering: Bool = false) {
        isFiltering = filtering
        layout = drawing.layout
        projectGroups = Dictionary(drawing.projects.map { ($0.key, $0.group) }) { first, _ in first }
        var listed = Set<UUID>()
        var summarized = Set<UUID>()
        func items(_ entries: [Entry]) -> [(key: String, item: SidebarItem)] {
            entries.map { entry in
                switch entry {
                case let .task(id, state), let .split(id, state):
                    listed.insert(id)
                    let row = rows[id] ?? SidebarTaskRow(id: id, isSplit: entry.isSplit, actions: actions) { [weak self] in
                        self?.family(of: id)
                    }
                    rows[id] = row
                    row.show(state)
                    return (key: entry.key, item: row.entry)
                case let .familySummary(top, state):
                    summarized.insert(top)
                    let line = summaries[top] ?? SidebarFamilySummaryRow()
                    summaries[top] = line
                    line.show(state)
                    return (key: entry.key, item: line.entry)
                }
            }
        }

        var plans: [(list: SidebarList, rows: [SidebarList.Row])] = [(chats, items(drawing.chats))]
        var sections: [SidebarProjectSection] = []
        var keptKeys = Set<String>()
        for project in drawing.projects {
            let section = projects[project.key] ?? makeProject(project.key)
            projects[project.key] = section
            keptKeys.insert(project.key)
            section.show(.init(name: project.group.displayName, summary: project.summary, folders: project.folders,
                               isCollapsed: project.isCollapsed, showsMore: project.hiddenRowCount > 0,
                               showsEmptyState: project.showsEmptyState, status: project.status, endMark: project.endMark),
                         foldedTasks: project.foldedTasks)
            plans.append((section.list, items(project.rows)))
            sections.append(section)
        }
        for (key, section) in projects where !keptKeys.contains(key) {
            plans.append((section.list, []))
        }
        let shownGroups = (drawing.groups ?? []).map { state -> SidebarStateGroup in
            let group = groups[state.key] ?? makeGroup(state.key)
            groups[state.key] = group
            group.show(title: state.title, isCollapsed: state.isCollapsed, hiddenRowCount: state.hiddenRowCount)
            plans.append((group.list, items(state.rows)))
            return group
        }
        let keptGroups = Set(shownGroups.map(\.key))
        for (key, group) in groups where !keptGroups.contains(key) { plans.append((group.list, [])) }
        SidebarList.take(plans)
        let shownProjects = shownProjectKeys.compactMap { projects[$0]?.view }
        projects = projects.filter { keptKeys.contains($0.key) }
        for (id, row) in rows where !listed.contains(id) { row.leave() }
        rows = rows.filter { listed.contains($0.key) }
        summaries = summaries.filter { summarized.contains($0.key) }

        let projectKeys = sections.map(\.key)
        if projectKeys != shownProjectKeys {
            shownProjectKeys = projectKeys
            projectsPanel.keepChildren(sections.map(\.view), shown: shownProjects)
        }
        let shownStates = shownGroupKeys.compactMap { groups[$0]?.view }
        groups = groups.filter { keptGroups.contains($0.key) }
        let groupKeys = shownGroups.map(\.key)
        if groupKeys != shownGroupKeys {
            shownGroupKeys = groupKeys
            groupsPanel.keepChildren(shownGroups.map(\.view), shown: shownStates)
        }
        let gap = followsHeader || followsPinned ? 0 : SidebarStyle.sectionGap - 4
        groupsPanel.margin = Thickness(left: 0, top: gap, right: 0, bottom: 0)
        groupsPanel.visibility = shownGroups.isEmpty ? .collapsed : .visible

        chatsTitle.visibility = drawing.chats.isEmpty ? .collapsed : .visible
        chats.view.visibility = drawing.chats.isEmpty ? .collapsed : .visible
        chatsMore.visibility = drawing.chatsHidden > 0 ? .visible : .collapsed
        listsProjects = isUnderHost || drawing.groups != nil ? nil : Self.listsProjects(drawing, filtering: filtering)
        showProjectsTitle()
        spaceTitles(hasChats: !drawing.chats.isEmpty)
        choose(chosen)
    }

    static func listsProjects(_ drawing: Drawing, filtering: Bool) -> Bool {
        !drawing.projects.isEmpty || (!filtering && drawing.layout.pinned.isEmpty && drawing.chats.isEmpty)
    }

    private func showProjectsTitle() {
        projectsTitle.visibility = listsProjects.map { $0 || isMakingProject } == true ? .visible : .collapsed
    }

    private func showMore(_ key: String) {
        PressOnce.unfolds()
        disclosure.showMore(isFiltering ? SidebarDisclosure.searchKey(key) : key)
    }

    private func makeGroup(_ key: String) -> SidebarStateGroup {
        let group = SidebarStateGroup(key: key)
        group.onToggle = { [weak self] in self?.disclosure.toggle(key) }
        group.onShowMore = { [weak self] in self?.showMore(key) }
        connect(group.list)
        return group
    }

    private func makeProject(_ key: String) -> SidebarProjectSection {
        let section = SidebarProjectSection(key: key, isUnderHost: isUnderHost) { [weak actions] tasks in
            actions?.rowFacts(of: tasks, isTask: false) ?? SidebarRowFacts()
        }
        section.onToggle = { [weak self] in self?.disclosure.toggle(key) }
        section.onShowMore = { [weak self] in self?.showMore(key) }
        connect(section.list)
        let group: @MainActor () -> WorkspaceGroup? = { [weak self] in self?.projectGroups[key] }
        section.newTask.visibility = offersNewTask ? .visible : .collapsed
        let newTask: @MainActor () -> Void = { [weak self] in
            guard let self, self.offersNewTask, let folder = group()?.workspaceURL else { return }
            self.onNewTaskInProject(folder)
        }
        section.onNewTask = newTask
        if let actions {
            let offered: @MainActor () -> (@MainActor () -> Void)? = { [weak self] in
                self?.offersNewTask == true ? newTask : nil
            }
            section.header.contextFlyout = actions.projectMenu(for: group, newTask: offered)
            section.options.flyout = actions.projectMenu(for: group, newTask: offered)
        } else {
            section.options.visibility = .collapsed
        }
        return section
    }
}

@MainActor
final class SidebarProjectSection {
    struct State: Equatable {
        var name: String
        var summary: String?
        var folders: [URL] = []
        var isCollapsed = false
        var showsMore = false
        var showsEmptyState = false
        var status: SidebarTaskStatus?
        var endMark: SidebarRowMark?

        func help(_ facts: SidebarRowFacts) -> String {
            let folders = folders.map { folder in
                let isWindows = PathRules.windows.isAbsolute(ProjectSidebarPresentation.normalizedPath(for: folder))
                return ProjectSidebarPresentation.displayPath(for: folder, rules: isWindows ? .windows : .posix)
            }
            let fold = L10n.string(isCollapsed ? "Expand folder" : "Collapse folder")
            return ([name, summary].compactMap(\.self) + folders + [fold] + [status?.help].compactMap(\.self)
                + facts.help(worktree: nil)).joined(separator: "\n")
        }

        func spoken(_ facts: SidebarRowFacts) -> String {
            ([L10n.string(isCollapsed ? "Collapsed" : "Expanded"), summary, status?.accessibilityName,
              endMark == .blocked ? SidebarRowMark.blocked.title : nil].compactMap(\.self)
                + facts.spoken(worktree: nil)).joined(separator: ", ")
        }
    }

    let key: String
    let view = StackPanel()
    let header = Button()
    let options = Button()
    let newTask = Button()
    let list = SidebarList()
    var onToggle: () -> Void = {}
    var onShowMore: () -> Void = {}
    var onNewTask: () -> Void = {}
    private let headerRow = Grid()
    private let hoverButtons = StackPanel()
    private let name: TextBlock
    private var isHovering = false
    private let caret = SidebarStyle.glyph("\u{E76C}", size: 8, color: WindowsTheme.secondaryText)
    private let facts: @MainActor ([UUID]) -> SidebarRowFacts
    private lazy var end = SidebarRowEnd { [weak self] in
        guard let self, !self.foldedTasks.isEmpty else { return SidebarRowFacts() }
        return self.facts(self.foldedTasks)
    }
    private var foldedTasks: [UUID] = []
    private let isUnderHost: Bool
    let more = Button()
    private let empty = SidebarStyle.label(L10n.string("No chats"), size: SidebarStyle.titleFontSize,
                                           color: WindowsTheme.tertiaryText)
    private var drawn: State?

    init(key: String, isUnderHost: Bool = false, facts: @escaping @MainActor ([UUID]) -> SidebarRowFacts) {
        self.key = key
        self.isUnderHost = isUnderHost
        self.facts = facts
        name = SidebarStyle.label("", semibold: !isUnderHost)
        let words = Grid()
        SidebarStyle.least(SidebarStyle.headerHeight, of: words)
        SidebarStyle.columns(words, [SidebarStyle.star, SidebarStyle.auto])
        let top = Grid()
        top.horizontalAlignment = .left
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto])
        top.children.append(name)
        caret.margin = Thickness(left: 4, top: 1, right: 0, bottom: 0)
        caret.verticalAlignment = .center
        try? Grid.setColumn(caret, 1)
        top.children.append(caret)
        words.children.append(top)
        try? Grid.setColumn(end.view, 1)
        words.children.append(end.view)
        end.onFacts = { [weak self] in self?.describe() }
        SidebarStyle.stylePlain(header)
        if isUnderHost { _ = header.resources?.insert("ButtonBackgroundPointerOver", SidebarStyle.clear) }
        header.padding = Thickness(left: SidebarStyle.labelLeading - SidebarStyle.rowInset, top: 0,
                                   right: SidebarStyle.rowTrailingPadding, bottom: 0)
        header.content = words
        try? AutomationProperties.setHeadingLevel(header, .level3)
        header.click.addHandler { [weak self] _, _ in self?.onToggle() }
        headerRow.margin = Thickness(left: SidebarStyle.rowInset, top: 4, right: SidebarStyle.rowInset, bottom: 0)
        headerRow.children.append(header)
        hoverButtons.orientation = .horizontal
        hoverButtons.horizontalAlignment = .right
        hoverButtons.verticalAlignment = .center
        hoverButtons.margin = Thickness(left: 0, top: 0, right: 3, bottom: 0)
        hoverButtons.opacity = 0
        newTask.click.addHandler { [weak self] _, _ in self?.onNewTask() }
        for (button, glyph, name) in [(options, "\u{E712}", L10n.string("Project options")),
                                      (newTask, "\u{E70F}", L10n.string("New task in project"))] {
            SidebarStyle.stylePlain(button)
            SidebarStyle.leastSquare(24, of: button)
            button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
            button.cornerRadius = CornerRadius(topLeft: 6, topRight: 6, bottomRight: 6, bottomLeft: 6)
            button.isTabStop = false
            let mark = SidebarStyle.glyph(glyph, size: 11, color: WindowsTheme.secondaryText)
            mark.horizontalAlignment = .center
            button.content = mark
            try? AutomationProperties.setName(button, name)
            try? ToolTipService.setToolTip(button, name)
            hoverButtons.children.append(button)
        }
        headerRow.children.append(hoverButtons)
        headerRow.pointerEntered.addHandler { [weak self] _, _ in self?.showHoverButtons(true) }
        headerRow.pointerExited.addHandler { [weak self] _, _ in self?.showHoverButtons(false) }
        view.children.append(headerRow)
        view.children.append(list.view)
        TaskSidebar.showMore(in: more)
        more.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        more.click.addHandler { [weak self] _, _ in self?.onShowMore() }
        view.children.append(more)
        empty.margin = Thickness(left: SidebarStyle.rowInset + SidebarStyle.gutterWidth, top: 6, right: 8, bottom: 6)
        view.children.append(empty)
    }

    private func showHoverButtons(_ shown: Bool) {
        isHovering = shown
        hoverButtons.opacity = shown ? 1 : 0
        end.view.visibility = shown ? .collapsed : .visible
        header.padding.right = shown ? SidebarStyle.hoverButtonsRoom : SidebarStyle.rowTrailingPadding
        name.foreground = (shown ? WindowsTheme.text : WindowsTheme.secondaryText).brush
        SidebarStyle.showCaret(caret, isCollapsed: drawn?.isCollapsed == true, isHovering: shown)
    }

    func setPaused(_ paused: Bool) { end.setPaused(paused) }

    func show(_ state: State, foldedTasks: [UUID]) {
        if foldedTasks != self.foldedTasks {
            self.foldedTasks = foldedTasks
            end.follow()
        }
        guard state != drawn else { return }
        drawn = state
        name.text = state.name
        SidebarStyle.showCaret(caret, isCollapsed: state.isCollapsed, isHovering: isHovering)
        list.view.visibility = state.isCollapsed ? .collapsed : .visible
        view.padding = Thickness(left: 0, top: 0, right: 0, bottom: state.isCollapsed || isUnderHost ? 0 : 8)
        more.visibility = state.showsMore ? .visible : .collapsed
        empty.visibility = state.showsEmptyState ? .visible : .collapsed
        end.show(status: state.status, mark: state.endMark)
        try? AutomationProperties.setName(header, L10n.format("Project %@", state.name))
        describe()
    }

    private func describe() {
        guard let drawn else { return }
        try? ToolTipService.setToolTip(header, drawn.help(end.facts))
        try? AutomationProperties.setItemStatus(header, drawn.spoken(end.facts))
    }
}
