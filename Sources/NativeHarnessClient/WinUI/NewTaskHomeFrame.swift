import Foundation
import UWP
import WinUI

@MainActor
final class NewTaskHomeFrame {
    let view = Grid()
    let projects = StackPanel()
    let bottom = StackPanel()
    var onAction: (NewTaskHomeAction) -> Void = { _ in }
    var onRedraw: () -> Void = {}
    var onReturnToBox: () -> Bool = { false }

    private let lists: NewTaskHomeListsView
    private let desk: NewTaskHomeDesk
    private let header = NewTaskHomeHeader()
    private let notices: HomeNotices
    private let usage = HomeUsageBand()
    private let pullRequests: TaskPullRequestMonitor?
    private let log: QAEventLog
    private let page = Grid()
    private let mainArea = Grid()
    private let mainRow = RowDefinition()
    private let finishedRow = RowDefinition()
    private let mainScroll = ScrollViewer()
    private let finishedScroll = ScrollViewer()
    private let sideScroll = ScrollViewer()
    private lazy var finishedArea = Self.fading(finishedScroll)
    private lazy var sideArea = Self.fading(sideScroll)
    private let listed = Grid()
    private let sideColumn = ColumnDefinition()
    private let dayColumn = ColumnDefinition()
    private var size = Size()
    private var turn = HomeTabTurn()
    private var listsHaveKeyboard = false
    private var form = Form.projects(columns: 1, hasHeader: false)

    struct Size: Equatable {
        var columns = 1
        var rowLimit = 3
        var desk = DeskLayout.one
        var deskWithCalendar = DeskLayout.one
    }

    enum Form: Equatable {
        case projects(columns: Int, hasHeader: Bool)
        case desk(DeskReading.Placement)

        var isWide: Bool {
            if case let .desk(placement) = self { return placement.hasSide }
            return false
        }

        var isZones: Bool { self == .desk(.zones) }
    }

    struct Reading {
        var lists: NewTaskHomeListsView.Reading?
        var desk: DeskReading?
        var header: NewTaskHomeHeader.Shown?
        var notices = HomeNotices.Shown()
        var usage: HomeUsageBand.Shown?
        fileprivate var openUsage: () -> Void = {}

        var showsRecentTasks: Bool { lists?.isEmpty == true }
    }

    init(pullRequests: TaskPullRequestMonitor?, readsFolders: Bool = true, log: QAEventLog) {
        self.log = log
        self.pullRequests = pullRequests
        notices = HomeNotices(log: log)
        lists = NewTaskHomeListsView(pullRequests: pullRequests, readsFolders: readsFolders, log: log)
        desk = NewTaskHomeDesk(pullRequests: pullRequests, log: log)
        make()
    }

    private func make() {
        for height in [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto] {
            let row = RowDefinition()
            row.height = height
            page.rowDefinitions.append(row)
        }
        let mainColumn = ColumnDefinition()
        mainColumn.width = SidebarStyle.star
        for column in [mainColumn, sideColumn, dayColumn] { page.columnDefinitions.append(column) }
        ListKeys.moveToNearest(in: page)
        for part in [listed, desk.finished, desk.side] as [WinUI.Panel] { ListKeys.moveInScrolled(part) }
        bottom.xyFocusKeyboardNavigation = .disabled
        view.children.append(page)

        try? Grid.setColumnSpan(header.view, 3)
        page.children.append(header.view)
        header.onChoose = { [weak self] chosen in self?.choose(chosen) }

        projects.children.append(usage.view)
        projects.children.append(lists.view)
        listed.horizontalAlignment = .center
        listed.children.append(projects)
        listed.children.append(desk.main)
        mainScroll.content = listed
        mainScroll.sizeChanged.addHandler { [weak self] _, _ in self?.fitListed() }
        mainArea.rowDefinitions.append(mainRow)
        mainArea.rowDefinitions.append(finishedRow)
        mainArea.children.append(Self.fading(mainScroll))
        desk.finished.margin = Thickness(left: 0, top: 8, right: 0, bottom: 16)
        finishedScroll.content = desk.finished
        try? Grid.setRow(finishedArea, 1)
        mainArea.children.append(finishedArea)
        for part in [mainArea, desk.main, desk.finished] as [FrameworkElement] {
            part.sizeChanged.addHandler { [weak self] _, _ in self?.fitFinished() }
        }
        try? Grid.setRow(mainArea, 1)
        page.children.append(mainArea)

        bottom.horizontalAlignment = .stretch
        bottom.children.append(notices.view)
        notices.onAction = { [weak self] action in self?.onAction(action) }
        try? Grid.setRow(bottom, 2)
        page.children.append(bottom)

        desk.side.margin = Thickness(left: 0, top: 0, right: 0, bottom: 16)
        sideScroll.content = desk.side
        try? Grid.setRow(sideArea, 1)
        try? Grid.setColumn(sideArea, 1)
        page.children.append(sideArea)
        try? Grid.setRow(desk.day, 1)
        try? Grid.setColumn(desk.day, 2)
        page.children.append(desk.day)

        for part in [mainArea, sideArea, desk.day, notices.view] as [FrameworkElement] { followTab(in: part) }
        lists.onAction = { [weak self] action in self?.onAction(action) }
        lists.onRedraw = { [weak self] in self?.onRedraw() }
        desk.onAction = { [weak self] action in self?.onAction(action) }
        desk.onRedraw = { [weak self] in self?.onRedraw() }
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.place()
            if self.measure() { self.onRedraw() }
        }
        place()
    }

    func followTab(from box: TextBox) {
        var comesByTab = false
        box.gettingFocus.addHandler { _, args in comesByTab = args?.direction == .next || args?.direction == .previous }
        box.gotFocus.addHandler { [weak self] _, _ in
            self?.turn.boxTookKeyboard(byTab: comesByTab)
            comesByTab = false
        }
        box.textChanged.addHandler { [weak self] _, _ in self?.turn.typed() }
    }

    func enterLists(at id: UUID? = nil) -> Bool {
        guard turn.goesToLists else { return false }
        let row = form.isDesk ? id.flatMap(desk.row) ?? desk.firstRow : id.flatMap(lists.row) ?? lists.firstRow
        for next in [row, notices.firstRow].compactMap({ $0 }) where (try? next.focus(.keyboard)) == true {
            turn.enteredLists()
            return true
        }
        return false
    }

    private func followTab(in part: FrameworkElement) {
        part.gotFocus.addHandler { [weak self] _, _ in self?.listsHaveKeyboard = true }
        part.lostFocus.addHandler { [weak self] _, _ in
            self?.listsHaveKeyboard = false
            Task { @MainActor in
                if let self, !self.listsHaveKeyboard { self.turn.leftLists() }
            }
        }
        part.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, !args.keyStatus.wasKeyDown, self.turn.isInLists,
                  TaskKeys.chord(args.key) == WindowsKeyChord(WindowsKeyChord.tab) else { return }
            self.turn.returnsToBox()
            args.handled = self.onReturnToBox()
            if !args.handled { self.turn.boxRefused() }
        }
    }

    private var chosen: NewTaskHomeView { ShownPreferences.shared.homeView }

    private func choose(_ chosen: NewTaskHomeView) {
        guard chosen != self.chosen else { return }
        ShownPreferences.shared.set(chosen.rawValue, for: NewTaskHomeView.key)
        log.write("home view: \(chosen.rawValue)")
        onRedraw()
    }

    func reset() {
        lists.reset()
        desk.reset()
        _ = measure()
    }

    func hide() {
        lists.hide()
        desk.hide()
    }

    private func measure() -> Bool {
        let height = view.xamlRoot.map { Double($0.size.height) / InterfaceScale.shared.value } ?? view.actualHeight
        let width = CGFloat(view.actualWidth)
        let now = Size(columns: NewTaskHomeLayout.columns(width: width),
                       rowLimit: NewTaskHomeListsProjection.rowLimit(windowHeight: CGFloat(height)),
                       desk: DeskLayout.choose(width: width, calendarOn: false),
                       deskWithCalendar: DeskLayout.choose(width: width, calendarOn: true))
        guard now != size else { return false }
        size = now
        return true
    }

    struct Place {
        var folder: URL?
        var git = NewTaskFolderGitState.none
        var projectID: UUID?
        var startsChat = false
        var isInRepository = false
        var startsInNewWorktree = false
    }

    func read(_ activity: NewTaskHomeActivity, hasProjects: Bool, place: Place, replyTaskID: UUID?,
              conditions: [NewTaskHomeNotice] = [], mail: [MailThreadSummary] = [], calendar: DeskCalendar? = nil) -> Reading {
        let isFirstRun = !hasProjects && activity.sessions.isEmpty
        let showsDesk = !isFirstRun && chosen == .now
        var reading = Reading(openUsage: activity.onOpenUsage)
        reading.notices.notices = activity.notices(besides: conditions, showsUsage: activity.usage == nil || showsDesk)
        if replyTaskID == nil { reading.notices.folderRows = folderRows(activity, place) }
        if showsDesk {
            let read = desk.read(activity, folder: place.folder, layout: calendar == nil ? size.desk : size.deskWithCalendar,
                                 replyTaskID: replyTaskID, mail: mail, calendar: calendar)
            reading.desk = read
            reading.header = .init(date: activity.now, summary: read.summary, chosen: .now)
            return reading
        }
        let read = lists.read(activity: activity, folder: place.folder, selectedProjectID: place.projectID,
                              startsChat: place.startsChat, replyTaskID: replyTaskID, columns: size.columns,
                              rowLimit: size.rowLimit)
        reading.lists = read
        reading.usage = HomeUsageBand.read(activity, columns: size.columns)
        if !isFirstRun { reading.header = .init(date: activity.now, summary: read.facts.summary, chosen: .projects) }
        return reading
    }

    private func folderRows(_ activity: NewTaskHomeActivity, _ place: Place) -> [NewTaskFolderRow] {
        let pullRequests = pullRequests
        return NewTaskHomeListsProjection.folderRows(
            folder: place.folder, startsChat: place.startsChat,
            isInRepository: place.isInRepository, startsInNewWorktree: place.startsInNewWorktree,
            git: place.git, sessions: activity.sessions, details: activity.details, shellBusy: activity.shellBusy,
            pullRequest: activity.pullRequest ?? { pullRequests?.pullRequest(for: $0) })
            .filter(\.isOfferedOnHome).prefix(NewTaskHomeListsLayout.folderLines).map { $0 }
    }

    func show(_ reading: Reading) {
        header.show(reading.header)
        notices.show(reading.notices)
        if reading.lists != nil { usage.show(reading.usage, open: reading.openUsage) }
        if let read = reading.desk {
            if !form.isDesk { lists.hide() }
            desk.show(read)
            place(.desk(read.placement))
        } else if let read = reading.lists {
            if form.isDesk { desk.hide() }
            lists.show(read)
            lists.view.visibility = read.isEmpty ? .collapsed : .visible
            place(.projects(columns: size.columns, hasHeader: reading.header != nil))
        }
    }

    private static func fading(_ scroller: ScrollViewer) -> Grid {
        EdgeFade.area(scroller, [.bottom], length: 22)
    }

    private func place(_ form: Form) {
        guard form != self.form else { return }
        let changesView = form.isDesk != self.form.isDesk
        self.form = form
        place()
        if changesView { _ = try? mainScroll.changeView(nil, 0, nil, true) }
    }

    private func place() {
        let composer = Double(NewTaskHomeLayout.composerWidth), grid = Double(NewTaskHomeLayout.gridWidth)
        let inset = Double(NewTaskHomeLayout.inset), margin = 30.0
        let isWide = form.isWide, isZones = form.isZones, isDesk = form.isDesk
        projects.visibility = isDesk ? .collapsed : .visible
        desk.main.visibility = isDesk ? .visible : .collapsed
        sideArea.visibility = isWide ? .visible : .collapsed
        desk.day.visibility = isZones ? .visible : .collapsed

        let pageWidth = grid + 2 * margin, room = min(view.actualWidth, pageWidth)
        page.maxWidth = isWide ? pageWidth : .infinity
        page.padding = Thickness(left: isWide ? margin : 0, top: 0, right: isWide ? margin : 0, bottom: 0)
        let gap: Double = isZones ? 28 : 36
        let side = isZones ? max(280, (room * 0.26).rounded()) : max(300, (room * 0.27).rounded())
        sideColumn.width = SidebarStyle.pixels(isWide ? side + gap : 0)
        dayColumn.width = SidebarStyle.pixels(isZones ? max(280, (room * 0.24).rounded()) + gap : 0)
        sideArea.margin = Thickness(left: gap, top: 0, right: 0, bottom: 0)
        desk.day.margin = sideArea.margin
        try? Grid.setRowSpan(sideArea, isZones ? 1 : 2)
        try? Grid.setColumnSpan(bottom, isZones ? 3 : 1)

        var top = 14.0, below = 10.0
        if form == .desk(.quiet) {
            top = max(28, view.actualHeight * 0.18)
            below = 16
        }
        let isNarrow = isDesk || view.actualWidth < Double(DeskLayout.twoColumnWidth)
        let edge = isWide ? 0 : isNarrow ? inset : margin
        header.view.maxWidth = isWide ? .infinity : isNarrow ? composer + 2 * inset : pageWidth
        header.view.margin = Thickness(left: 0, top: top, right: 0, bottom: below)
        header.view.padding = Thickness(left: edge + 10, top: 0, right: edge + 10, bottom: 0)

        bottom.maxWidth = isWide ? composer : composer + 2 * inset
        bottom.padding = Thickness(left: isWide ? 0 : inset, top: isDesk ? 12 : 14, right: isWide ? 0 : inset, bottom: 20)
        switch form {
        case let .projects(columns, hasHeader):
            listed.maxWidth = columns > 1 ? grid : composer
            listed.margin = Thickness(left: inset, top: hasHeader ? 4 : 28, right: inset, bottom: 24)
        case .desk:
            listed.maxWidth = isWide ? .infinity : composer
            listed.margin = Thickness(left: isWide ? 0 : inset, top: 0, right: isWide ? 0 : inset, bottom: isZones ? 16 : 12)
        }
        fitListed()
        fitFinished()
    }

    private func fitFinished() {
        let done = desk.finished.actualHeight, room = mainArea.actualHeight
        guard form.isZones, done > 0, room > 0 else {
            finishedArea.visibility = form.isZones ? .visible : .collapsed
            mainRow.height = SidebarStyle.star
            finishedRow.height = SidebarStyle.auto
            return
        }
        finishedArea.visibility = .visible
        let waiting = desk.main.actualHeight + listed.margin.bottom
        let below = min(done + desk.finished.margin.top + desk.finished.margin.bottom, max(room - waiting, room / 2))
        let height = min(waiting, room - below)
        guard mainRow.height.gridUnitType != .pixel || abs(mainRow.height.value - height) > 0.5 else { return }
        mainRow.height = SidebarStyle.pixels(height)
        finishedRow.height = SidebarStyle.star
    }

    private func fitListed() {
        listed.width = max(0, mainScroll.actualWidth - listed.margin.left - listed.margin.right)
    }

    var composerWidth: Double {
        form.isWide ? bottom.actualWidth + 2 * Double(NewTaskHomeLayout.inset) : view.actualWidth
    }
}

private extension NewTaskHomeFrame.Form {
    var isDesk: Bool {
        if case .desk = self { return true }
        return false
    }
}

@MainActor
final class NewTaskHomeHeader {
    let view = Grid()
    var onChoose: (NewTaskHomeView) -> Void = { _ in }

    private let date = ComposerParts.label("", size: 18, color: WindowsTheme.text, weight: 600)
    private let summary = ComposerParts.label("", size: 13, weight: 400)
    private let choices = Border()
    private var choice: NewTaskHomeView?
    private var titles: [(words: String, width: Double)] = []
    private var choicesWidth: Double = 0
    private var shown: Shown?

    struct Shown: Equatable {
        var date: Date
        var summary: String?
        var chosen: NewTaskHomeView
    }

    init() {
        view.columnSpacing = 12
        view.minHeight = 40
        view.visibility = .collapsed
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        try? AutomationProperties.setHeadingLevel(date, .level1)
        view.children.append(date)
        summary.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        try? Grid.setColumn(summary, 1)
        view.children.append(summary)
        choices.verticalAlignment = .center
        try? Grid.setColumn(choices, 2)
        view.children.append(choices)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func show(_ reading: Shown?) {
        guard reading != shown else { return }
        shown = reading
        view.visibility = reading == nil ? .collapsed : .visible
        guard let reading else { return }
        summary.text = reading.summary ?? ""
        if reading.chosen != choice { showChoices(reading.chosen) }
        let words = DeskDay.titles.map(reading.date.formatted)
        if words != titles.map(\.words) {
            titles = words.map { ($0, HomeRows.width(ComposerParts.label($0, size: 18, weight: 600))) }
        }
        fit()
    }

    private func showChoices(_ chosen: NewTaskHomeView) {
        choice = chosen
        let options = NewTaskHomeView.allCases.map { (value: $0.rawValue, title: L10n.string($0 == .now ? "Now" : "Projects")) }
        let segments = ChoiceSegments.make(named: L10n.string("Home view"), options: options, selected: chosen.rawValue) {
            [weak self] value in
            guard let self, let chosen = NewTaskHomeView(rawValue: value) else { return }
            self.choice = chosen
            self.onChoose(chosen)
        }
        choices.child = segments
        choicesWidth = HomeRows.width(segments)
    }

    private func fit() {
        guard view.actualWidth > 0, let last = titles.last else { return }
        let room = view.actualWidth - view.padding.left - view.padding.right - choicesWidth - 2 * view.columnSpacing
        let words = (titles.first { $0.width <= room } ?? last).words
        if date.text != words { date.text = words }
    }
}
