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

    private let lists: NewTaskHomeListsView
    private let desk: NewTaskHomeDesk
    private let header = NewTaskHomeHeader()
    private let notices: HomeNotices
    private let usage = HomeUsageBand()
    private let pullRequests: TaskPullRequestMonitor?
    private let log: QAEventLog
    private let page = Grid()
    private let mainScroll = ScrollViewer()
    private let sideScroll = ScrollViewer()
    private let listed = Grid()
    private let sideColumn = ColumnDefinition()
    private var size = Size()
    private var form = Form.projects(columns: 1, hasHeader: false)

    struct Size: Equatable {
        var columns = 1
        var rowLimit = 3
        var desk = DeskLayout.one
    }

    enum Form: Equatable {
        case projects(columns: Int, hasHeader: Bool)
        case desk(DeskReading.Placement)

        var isTwo: Bool { self == .desk(.two) }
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
        page.columnDefinitions.append(mainColumn)
        page.columnDefinitions.append(sideColumn)
        view.children.append(page)

        try? Grid.setColumnSpan(header.view, 2)
        page.children.append(header.view)
        header.onChoose = { [weak self] chosen in self?.choose(chosen) }

        projects.children.append(usage.view)
        projects.children.append(lists.view)
        listed.horizontalAlignment = .center
        listed.children.append(projects)
        listed.children.append(desk.main)
        mainScroll.content = listed
        mainScroll.sizeChanged.addHandler { [weak self] _, _ in self?.fitListed() }
        try? Grid.setRow(mainScroll, 1)
        page.children.append(mainScroll)

        bottom.horizontalAlignment = .stretch
        bottom.children.append(notices.view)
        notices.onAction = { [weak self] action in self?.onAction(action) }
        try? Grid.setRow(bottom, 2)
        page.children.append(bottom)

        desk.side.margin = Thickness(left: 0, top: 0, right: 0, bottom: 16)
        sideScroll.content = desk.side
        try? Grid.setRow(sideScroll, 1)
        try? Grid.setRowSpan(sideScroll, 2)
        try? Grid.setColumn(sideScroll, 1)
        page.children.append(sideScroll)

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

    private var chosen: NewTaskHomeView {
        UserDefaults.yardlet.string(forKey: NewTaskHomeView.key).flatMap(NewTaskHomeView.init) ?? .now
    }

    private func choose(_ chosen: NewTaskHomeView) {
        guard chosen != self.chosen else { return }
        UserDefaults.yardlet.set(chosen.rawValue, forKey: NewTaskHomeView.key)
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
                       desk: DeskLayout.choose(width: width, calendarOn: false))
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
              conditions: [NewTaskHomeNotice] = [], mail: [MailThreadSummary] = []) -> Reading {
        let isFirstRun = !hasProjects && activity.sessions.isEmpty
        let showsDesk = !isFirstRun && chosen == .now
        var reading = Reading(openUsage: activity.onOpenUsage)
        reading.notices.notices = activity.notices(besides: conditions, showsUsage: activity.usage == nil || showsDesk)
        if replyTaskID == nil { reading.notices.folderRows = folderRows(activity, place) }
        if showsDesk {
            let read = desk.read(activity, folder: place.folder, layout: size.desk, replyTaskID: replyTaskID,
                                 mail: mail)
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
        let isTwo = form.isTwo, isDesk = form.isDesk
        projects.visibility = isDesk ? .collapsed : .visible
        desk.main.visibility = isDesk ? .visible : .collapsed
        sideScroll.visibility = isTwo ? .visible : .collapsed

        let pageWidth = grid + 2 * margin
        page.maxWidth = isTwo ? pageWidth : .infinity
        page.padding = Thickness(left: isTwo ? margin : 0, top: 0, right: isTwo ? margin : 0, bottom: 0)
        page.columnSpacing = isTwo ? 36 : 0
        sideColumn.width = SidebarStyle.pixels(isTwo ? max(300, (min(view.actualWidth, pageWidth) * 0.27).rounded()) : 0)

        var top = 14.0, below = 10.0
        if form == .desk(.quiet) {
            top = max(28, view.actualHeight * 0.18)
            below = 16
        }
        let isNarrow = isDesk || view.actualWidth < Double(DeskLayout.twoColumnWidth)
        let side = isTwo ? 0 : isNarrow ? inset : margin
        header.view.maxWidth = isTwo ? .infinity : isNarrow ? composer + 2 * inset : pageWidth
        header.view.margin = Thickness(left: 0, top: top, right: 0, bottom: below)
        header.view.padding = Thickness(left: side + 10, top: 0, right: side + 10, bottom: 0)

        bottom.maxWidth = isTwo ? composer : composer + 2 * inset
        bottom.padding = Thickness(left: isTwo ? 0 : inset, top: isDesk ? 12 : 14, right: isTwo ? 0 : inset, bottom: 20)
        switch form {
        case let .projects(columns, hasHeader):
            listed.maxWidth = columns > 1 ? grid : composer
            listed.margin = Thickness(left: inset, top: hasHeader ? 4 : 28, right: inset, bottom: 16)
        case .desk:
            listed.maxWidth = isTwo ? .infinity : composer
            listed.margin = Thickness(left: isTwo ? 0 : inset, top: 0, right: isTwo ? 0 : inset, bottom: 12)
        }
        fitListed()
    }

    private func fitListed() {
        listed.width = max(0, mainScroll.actualWidth - listed.margin.left - listed.margin.right)
    }

    var composerWidth: Double {
        form.isTwo ? bottom.actualWidth + 2 * Double(NewTaskHomeLayout.inset) : view.actualWidth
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
    private let choices = StackPanel()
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
        choices.orientation = .horizontal
        choices.spacing = 2
        let frame = Border()
        frame.background = WindowsTheme.subtleFill.brush
        frame.cornerRadius = ComposerParts.corners(8)
        frame.padding = Thickness(left: 2, top: 2, right: 2, bottom: 2)
        frame.verticalAlignment = .center
        frame.child = choices
        try? AutomationProperties.setName(choices, L10n.string("Home view"))
        try? Grid.setColumn(frame, 2)
        view.children.append(frame)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func show(_ reading: Shown?) {
        guard reading != shown else { return }
        let old = shown
        shown = reading
        view.visibility = reading == nil ? .collapsed : .visible
        guard let reading else { return }
        summary.text = reading.summary ?? ""
        if reading.chosen != old?.chosen { showChoices(reading.chosen) }
        let words = DeskDay.titles.map(reading.date.formatted)
        if words != titles.map(\.words) {
            titles = words.map { ($0, Self.width(ComposerParts.label($0, size: 18, weight: 600))) }
        }
        fit()
    }

    private func showChoices(_ chosen: NewTaskHomeView) {
        var focused = FocusState.unfocused
        for index in 0..<choices.children.size {
            if let button = choices.children.getAt(index) as? Button, button.focusState != .unfocused {
                focused = button.focusState
            }
        }
        choices.children.clear()
        for choice in NewTaskHomeView.allCases {
            let title = choice == .now ? L10n.string("Now") : L10n.string("Projects")
            let button = SidePanelParts.segment(title, isOn: choice == chosen) { [weak self] in self?.onChoose(choice) }
            try? AutomationProperties.setItemStatus(button, choice == chosen ? L10n.string("Selected") : "")
            choices.children.append(button)
            if choice == chosen, focused != .unfocused { _ = try? button.focus(focused) }
        }
        choicesWidth = Self.width(choices) + 4
    }

    private func fit() {
        guard view.actualWidth > 0, let last = titles.last else { return }
        let room = view.actualWidth - view.padding.left - view.padding.right - choicesWidth - 2 * view.columnSpacing
        let words = (titles.first { $0.width <= room } ?? last).words
        if date.text != words { date.text = words }
    }

    private static func width(_ element: UIElement) -> Double {
        try? element.measure(.init(width: .infinity, height: .infinity))
        return Double(element.desiredSize.width)
    }
}
