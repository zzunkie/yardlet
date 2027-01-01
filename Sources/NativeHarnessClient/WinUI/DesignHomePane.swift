import Foundation
import UWP
import WinUI

@MainActor
final class DesignHomePane: NewTaskHomePage {
    let view = Grid()
    let projects = StackPanel()
    let bottom = StackPanel()
    var onAction: (NewTaskHomeAction) -> Void = { _ in }
    var onRedraw: () -> Void = {}
    var onReturnToBox: () -> Bool {
        get { tabs.onReturnToBox }
        set { tabs.onReturnToBox = newValue }
    }

    private static let barInset = 14.0
    private static let barWidth = Double(DesignMetrics.column) + 2 * barInset

    private let column = DesignHomeColumn()
    private let lists: NewTaskHomeListsView
    private let notices: HomeNotices
    private let pullRequests: TaskPullRequestMonitor?
    private let log: QAEventLog
    private let screenID = UUID()
    private let tabs = HomeTabKeys()
    private let page = Grid()
    private let above = RowDefinition()
    private let under = RowDefinition()
    private let scroll = ScrollViewer()
    private let quietScroll = ScrollViewer()
    private let quietList = StackPanel()
    private lazy var area = EdgeFade.area(scroll, [.top, .bottom], length: Double(DesignSpaceMetrics.s24))
    private let title = ComposerParts.label(L10n.string("What would you like to do?"), size: Double(DesignTypeMetrics.title),
                                            color: WindowsTheme.text, weight: 600)
    private var folds = DesignHomeReading.Folds()
    private var places: [DeskZone: [String]] = [:]
    private var targets: [TaskPullRequestTarget] = []
    private var activity = NewTaskHomeActivity()
    private var rowLimit = 3
    private var isQuiet: Bool?
    private var loggedSummary: String?

    init(pullRequests: TaskPullRequestMonitor?, readsFolders: Bool = true, log: QAEventLog) {
        self.pullRequests = pullRequests
        self.log = log
        notices = HomeNotices(log: log)
        lists = NewTaskHomeListsView(pullRequests: pullRequests, readsFolders: readsFolders, log: log)
        make()
    }

    private func make() {
        let star = SidebarStyle.star, auto = SidebarStyle.auto
        above.height = star
        under.height = SidebarStyle.pixels(0)
        for row in [above, Self.row(auto), Self.row(auto), under] { page.rowDefinitions.append(row) }
        KeyboardRest.prepare(page)
        view.children.append(page)

        column.view.horizontalAlignment = .center
        column.view.margin = DesignHomeParts.sides(Double(DesignHomeMetrics.side), 20, Double(DesignHomeMetrics.side), 24)
        scroll.content = column.view
        scroll.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        page.children.append(area)

        title.horizontalAlignment = .center
        WholeWords.wrap(title)
        title.textAlignment = .center
        title.margin = DesignHomeParts.sides(Self.barInset, 24, Self.barInset, 14)
        title.visibility = .collapsed
        try? AutomationProperties.setHeadingLevel(title, .level1)
        try? Grid.setRow(title, 1)
        page.children.append(title)

        bottom.maxWidth = Self.barWidth + 2 * Self.barInset
        bottom.horizontalAlignment = .stretch
        bottom.padding = DesignHomeParts.sides(Self.barInset, 0, Self.barInset, 14)
        bottom.children.append(notices.view)
        try? Grid.setRow(bottom, 2)
        page.children.append(bottom)

        quietList.spacing = 22
        quietList.horizontalAlignment = .center
        quietList.margin = DesignHomeParts.sides(Double(DesignHomeMetrics.side), 8, Double(DesignHomeMetrics.side), 24)
        projects.children.append(lists.view)
        projects.visibility = .collapsed
        quietList.children.append(projects)
        quietScroll.content = quietList
        quietScroll.visibility = .collapsed
        quietScroll.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        try? Grid.setRow(quietScroll, 3)
        page.children.append(quietScroll)

        for part in [area, quietScroll, notices.view] as [FrameworkElement] { tabs.follow(in: part) }
        ListKeys.moveRows(in: projects)
        notices.onAction = { [weak self] in self?.onAction($0) }
        lists.onAction = { [weak self] in self?.onAction($0) }
        lists.onRedraw = { [weak self] in self?.onRedraw() }
        column.onAction = { [weak self] in self?.onAction($0) }
        column.onApprove = { [weak self] in self?.approve($0, allowing: $1) }
        column.onMarkRead = { [weak self] in self?.activity.onMarkRead($0) }
        column.onToggle = { [weak self] in self?.toggle($0) }
        TextScale.shared.follow(self) { [weak self] in
            self?.column.forget()
            self?.onRedraw()
        }
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self, self.measure() else { return }
            self.onRedraw()
        }
    }

    private static func row(_ height: GridLength) -> RowDefinition {
        let row = RowDefinition()
        row.height = height
        return row
    }

    private func fit() {
        let room = min(Double(DesignMetrics.column), scroll.actualWidth - 2 * Double(DesignHomeMetrics.side))
        if room > 0, column.view.width != room {
            column.view.width = room
            column.fit(width: room)
        }
        let below = min(Double(DesignMetrics.column), quietScroll.actualWidth - 2 * Double(DesignHomeMetrics.side))
        if below > 0, quietList.width != below { quietList.width = below }
    }

    private func measure() -> Bool {
        let height = view.xamlRoot.map { Double($0.size.height) / InterfaceScale.shared.value } ?? view.actualHeight
        let limit = NewTaskHomeListsProjection.rowLimit(windowHeight: CGFloat(height))
        guard limit != rowLimit else { return false }
        rowLimit = limit
        return true
    }

    private func toggle(_ fold: DesignHomeColumn.Fold) {
        switch fold {
        case .news: folds.showsAllNews.toggle()
        case let .family(id): folds.openFamilies.formSymmetricDifference([id])
        case .running: ShownPreferences.shared.set(!ShownPreferences.shared.homeShowsRunning, for: NewTaskHomeView.runningOpenKey)
        }
        onRedraw()
    }

    private func approve(_ card: DesignHomeReading.Card, allowing: Bool) {
        guard let session = activity.sessions.first(where: { $0.id == card.id }), activity.approves(session),
              activity.requestLine(session) == card.request else {
            log.write("home card: what it asks has changed")
            return onRedraw()
        }
        log.write("home card: \(allowing ? "allowed once" : "denied")")
        activity.onApprove(session, allowing)
    }

    func followTab(from box: TextBox) { tabs.follow(from: box) }

    func enterLists(at id: UUID?) -> Bool {
        tabs.enter {
            [column.button(id.map { "\($0)" }) ?? column.button(column.steps.first),
             projects.visibility == .visible ? ListKeys.firstControl(in: projects) : nil, notices.firstRow]
        }
    }

    func moment(_ now: Date) -> Date { max(now, CurrentDay.shared.start) }

    func reset() {
        folds = .init()
        places = [:]
        loggedSummary = nil
        lists.reset()
        _ = measure()
        _ = try? scroll.changeView(nil, 0, nil, true)
    }

    func hide() {
        lists.hide()
        guard !targets.isEmpty else { return }
        targets = []
        pullRequests?.showHome([], screen: screenID)
    }

    func read(_ activity: NewTaskHomeActivity, hasProjects: Bool, place: NewTaskHomeFrame.Place, replyTaskID: UUID?,
              conditions: [NewTaskHomeNotice], mail: [MailThreadSummary], calendar: DeskCalendar?) -> NewTaskHomeFrame.Reading {
        self.activity = activity
        folds.showsRunning = ShownPreferences.shared.homeShowsRunning
        let pullRequests = pullRequests
        let desk = activity.desk { pullRequests?.pullRequest(for: $0) }.keeping(places)
        var reading = NewTaskHomeFrame.Reading(openUsage: activity.onOpenUsage)
        reading.design = DesignHomeReading(desk, of: activity, folds: folds, replyTaskID: replyTaskID, calendar: calendar)
        reading.notices.notices = activity.notices(besides: conditions, showsUsage: true)
        if replyTaskID == nil { reading.notices.folderRows = place.folderRows(activity, pullRequests: pullRequests) }
        if !hasProjects, activity.sessions.isEmpty {
            reading.lists = lists.read(activity: activity, folder: place.folder, selectedProjectID: place.projectID,
                                       startsChat: place.startsChat, replyTaskID: replyTaskID, columns: 1, rowLimit: rowLimit)
        }
        return reading
    }

    func show(_ reading: NewTaskHomeFrame.Reading) {
        notices.show(reading.notices)
        guard let design = reading.design else { return }
        places = Desk.places(places, listing: design.listed)
        if design.targets != targets {
            targets = design.targets
            pullRequests?.showHome(design.targets, screen: screenID)
        }
        if design.summary != loggedSummary {
            loggedSummary = design.summary
            log.write("home design: \(design.summary)")
        }
        let held = column.held
        column.isQuiet = design.isQuiet
        column.show(design)
        place(isQuiet: design.isQuiet)
        showLists(reading.lists)
        if let held { keepKeyboard(held) }
    }

    private func showLists(_ reading: NewTaskHomeListsView.Reading?) {
        if let reading {
            lists.show(reading)
            lists.view.visibility = reading.isEmpty ? .collapsed : .visible
        } else if projects.visibility == .visible {
            lists.hide()
        }
        projects.visibility = reading == nil ? .collapsed : .visible
    }

    private func keepKeyboard(_ held: (key: String, line: Int, state: FocusState)) {
        let key = column.steps.kept(held.key, at: held.line)
        guard let button = column.button(key) else { return KeyboardRest.take(in: page) }
        guard button.focusState == .unfocused else { return }
        try? button.updateLayout()
        button.focusInPlace(held.state)
        if key != held.key { button.leaveOutQuickPress() }
    }

    private func place(isQuiet: Bool) {
        guard isQuiet != self.isQuiet else { return }
        self.isQuiet = isQuiet
        let panel = isQuiet ? quietList : column.view, old = isQuiet ? column.view : quietList
        var index: UInt32 = 0
        if old.children.indexOf(column.running, &index) { old.children.removeAt(index) }
        panel.children.insertAt(isQuiet ? 0 : panel.children.size, column.running)
        area.visibility = isQuiet ? .collapsed : .visible
        title.visibility = isQuiet ? .visible : .collapsed
        quietScroll.visibility = isQuiet ? .visible : .collapsed
        under.height = isQuiet ? GridLength(value: 2, gridUnitType: .star) : SidebarStyle.pixels(0)
        _ = try? scroll.changeView(nil, 0, nil, true)
    }

    var composerWidth: Double { view.actualWidth }
}
