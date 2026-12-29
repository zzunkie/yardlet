import Foundation
import UWP
import WinUI

@MainActor
final class NewTaskHomeListsView {
    let view = StackPanel()
    var onAction: (NewTaskHomeAction) -> Void = { _ in }
    var onRedraw: () -> Void = {}

    private let pullRequests: TaskPullRequestMonitor?
    private let readsFolders: Bool
    private let log: QAEventLog
    private let columnsGrid = Grid()
    private let moreProjects = Button()
    private var columnPanels: [StackPanel] = []
    private var panels: [String: Panel] = [:]
    private var made: [HomeRowFocus.Row] = []
    private var placed: [[String]] = []
    private var shownMore: String??
    private var expanded: Set<NewTaskHomeSection> = []
    private var places: [String] = []
    private var projectGit: [UUID: NewTaskFolderGitState] = [:]
    private var leftWork: [UUID: GitLeftWork] = [:]
    private var gitAsked: Set<UUID> = []
    private var leftWorkAsked: Set<UUID> = []
    private var readingGeneration = 0
    private var pullRequestTargets: [TaskPullRequestTarget] = []
    private var markRead: ([UUID]) -> Void = { _ in }
    private var setAside: ((UUID, Date) -> Void)?
    private var loggedFacts: String?
    private let screenID = UUID()

    init(pullRequests: TaskPullRequestMonitor?, readsFolders: Bool = true, log: QAEventLog) {
        self.pullRequests = pullRequests
        self.readsFolders = readsFolders
        self.log = log
        view.spacing = 20
        columnsGrid.columnSpacing = Double(NewTaskHomeLayout.columnSpacing)
        view.children.append(columnsGrid)
        ComposerParts.styleFlat(moreProjects, radius: 8)
        moreProjects.horizontalAlignment = .stretch
        moreProjects.horizontalContentAlignment = .left
        moreProjects.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        moreProjects.minHeight = 32
        moreProjects.click.addHandler { [weak self] _, _ in self?.toggle(.moreProjects) }
        moreProjects.visibility = .collapsed
        view.children.append(moreProjects)
    }

    func reset() {
        expanded = []
        places = []
        projectGit = [:]
        leftWork = [:]
        stopReading()
    }

    func hide() {
        stopReading()
        if !pullRequestTargets.isEmpty {
            pullRequestTargets = []
            pullRequests?.showHome([], screen: screenID)
        }
    }

    struct Reading {
        var drawing: Drawing
        var facts: NewTaskHomeProjectFacts
        fileprivate var summaryIDs: [String] = []
        fileprivate var targets: [TaskPullRequestTarget] = []
        fileprivate var gitRoots: [(id: UUID, root: URL)] = []
        fileprivate var idleRoots: [(id: UUID, root: URL)] = []

        var isEmpty: Bool { drawing.panels.isEmpty }
    }

    func read(activity: NewTaskHomeActivity, folder: URL?, selectedProjectID: UUID?, startsChat: Bool, replyTaskID: UUID?,
              columns: Int, rowLimit: Int) -> Reading {
        markRead = activity.onMarkRead
        setAside = activity.onSetAside
        let pullRequests = pullRequests
        let pullRequest = activity.pullRequest ?? { pullRequests?.pullRequest(for: $0) }
        let leftWork = leftWork
        let idle = NewTaskHomeListsProjection.idleProjects(
            groups: activity.groups, details: activity.details, shellBusy: activity.shellBusy,
            work: { leftWork[$0] }, pullRequest: pullRequest, stoppedSchedules: activity.stoppedSchedules,
            isSuggestionOpen: activity.isSuggestionOpen, latestTurn: activity.latestTurn, now: activity.now)
        let listed = NewTaskHomeListsProjection.projectSummaries(
            groups: activity.groups, chats: activity.chats, details: activity.details,
            shellBusy: activity.shellBusy, pullRequest: pullRequest, schedules: activity.schedules,
            isSuggestionOpen: activity.isSuggestionOpen, agents: activity.agents, answerLine: activity.answerLine,
            latestTurn: activity.latestTurn, leaving: Set(idle.map(\.id)), now: activity.now)
        let ids = listed.map(\.id)
        let summaries = NewTaskHomeListsProjection.keepingPlaces(NewTaskHomeListsProjection.places(places, listing: ids),
                                                                 of: listed)
        let layout = NewTaskHomeListsLayout.projects(
            summaries, idle: idle, expanded: expanded, rowLimit: rowLimit, columns: columns,
            isChosen: { NewTaskHomeListsLayout.isChosen($0, selectedProjectID: selectedProjectID, startsChat: startsChat) })
        let candidates = NewTaskHomeListsProjection.idleCandidates(groups: activity.groups, details: activity.details,
                                                                    shellBusy: activity.shellBusy, now: activity.now)
        let words = Words(now: activity.now, pullRequest: pullRequest, requestLine: activity.requestLine,
                          replyTaskID: replyTaskID)
        var drawing = Drawing(columns: layout.columns)
        drawing.panels = layout.items.map { item -> PanelDrawing in
            switch item {
            case let .project(panel):
                return .project(words.panel(panel, git: panel.summary.project.flatMap { projectGit[$0.id] }))
            case let .idle(idle):
                return .idle(words.idle(idle))
            }
        }
        if layout.hiddenProjects > 0 || layout.showsAllProjects {
            drawing.moreProjects = layout.showsAllProjects ? L10n.string("Show less")
                : L10n.format("Show %lld more", layout.hiddenProjects)
        }
        return Reading(
            drawing: drawing, facts: NewTaskHomeProjectFacts(summaries: summaries, idle: idle), summaryIDs: ids,
            targets: NewTaskHomeListsProjection.pullRequestCandidates(folder: folder, sessions: activity.sessions,
                                                                       idle: candidates.map(\.latest))
                .map { TaskPullRequestTarget(session: $0) },
            gitRoots: summaries.compactMap(\.project).map { ($0.id, $0.primaryRoot) },
            idleRoots: candidates.map { ($0.project.id, $0.project.primaryRoot) })
    }

    func show(_ reading: Reading) {
        places = NewTaskHomeListsProjection.places(places, listing: reading.summaryIDs)
        if reading.targets != pullRequestTargets {
            pullRequestTargets = reading.targets
            pullRequests?.showHome(reading.targets, screen: screenID)
        }
        if readsFolders {
            readGit(reading.gitRoots)
            readLeftWork(reading.idleRoots)
        }
        if let summary = reading.facts.summary, summary != loggedFacts {
            loggedFacts = summary
            log.write("home lists: \(summary)")
        }
        draw(reading.drawing)
    }

    private func readGit(_ roots: [(id: UUID, root: URL)]) {
        let wanted = roots.filter { !gitAsked.contains($0.id) }
        guard !wanted.isEmpty else { return }
        gitAsked.formUnion(wanted.map(\.id))
        let generation = readingGeneration
        Task { [weak self] in
            for (id, root) in wanted {
                let state = await NewTaskFolderGitState.read(root)
                guard let self, self.readingGeneration == generation else { return }
                self.projectGit[id] = state
                self.onRedraw()
            }
        }
    }

    private func readLeftWork(_ roots: [(id: UUID, root: URL)]) {
        let wanted = roots.filter { !leftWorkAsked.contains($0.id) }
        guard !wanted.isEmpty else { return }
        leftWorkAsked.formUnion(wanted.map(\.id))
        let generation = readingGeneration
        Task { [weak self] in
            for (id, root) in wanted {
                let work = await GitLeftWork.read(root)
                guard let self, self.readingGeneration == generation else { return }
                self.leftWork[id] = work ?? GitLeftWork()
                self.onRedraw()
            }
        }
    }

    private func stopReading() {
        readingGeneration += 1
        gitAsked = []
        leftWorkAsked = []
    }

    private func toggle(_ section: NewTaskHomeSection) {
        if expanded.contains(section) { expanded.remove(section) } else { expanded.insert(section) }
        onRedraw()
    }

    struct Drawing: Equatable {
        var columns = 1
        var panels: [PanelDrawing] = []
        var moreProjects: String?
    }

    enum PanelDrawing: Equatable {
        case project(ProjectPanel)
        case idle(IdlePanel)

        var id: String {
            switch self {
            case let .project(panel): panel.id
            case .idle: "idle"
            }
        }
    }

    struct ProjectPanel: Equatable {
        var id: String
        var section: NewTaskHomeSection
        var name: String
        var isChat: Bool
        var isChosen: Bool
        var facts: String?
        var help: String
        var choose: NewTaskHomeAction
        var pill: Pill?
        var otherPullRequests: OtherPullRequests?
        var lines: [Line]
        var toggle: String?
    }

    struct OtherPullRequests: Equatable {
        var count: Int
        var help: String
    }

    struct Pill: Equatable {
        var number: Int
        var title: String
        var tone: TaskPullRequestBadge.Tone
        var url: URL
    }

    enum Line: Equatable {
        case task(TaskLine)
        case suggestion(id: String, title: String, task: String, action: NewTaskHomeAction)
        case schedule(ScheduleLine)

        static func upcoming(_ row: NewTaskUpcomingRow, now: Date) -> Line {
            let action = NewTaskHomeListsLayout.action(row)
            switch row {
            case let .suggestion(suggestion, task):
                return .suggestion(id: row.id, title: suggestion.title, task: L10n.format("Suggested in %@", task.title),
                                   action: action)
            case let .schedule(schedule, nextRun):
                return .schedule(ScheduleLine(id: row.id, harness: schedule.destination.harness, title: schedule.name,
                                              time: NewTaskHomeListsLayout.nextRunText(nextRun, now: now), action: action))
            }
        }
    }

    struct ScheduleLine: Equatable {
        var id: String
        var harness: HarnessKind
        var title: String
        var time: String
        var action: NewTaskHomeAction
    }

    struct TaskLine: Equatable {
        var id: UUID
        var status: SidebarTaskStatus?
        var statusName: String?
        var title: String
        var harness: HarnessKind
        var weight: UInt16
        var detail: String?
        var subtasks: String?
        var pullRequestNumber: String?
        var pullRequestURL: URL?
        var time: String
        var answer: String?
        var canMarkRead: Bool
        var answersInPlace: Bool
        var isAnswering: Bool
    }

    struct IdlePanel: Equatable {
        var projects: [IdleLine]
        var toggle: String?
    }

    struct IdleLine: Equatable {
        var id: UUID
        var name: String
        var time: String
        var workLeft: String
        var help: String
        var lastActive: Date
        var pullRequestURL: URL?
        var choose: NewTaskHomeAction
        var open: NewTaskHomeAction
    }

    private struct Words {
        let now: Date
        let pullRequest: (UUID) -> TaskPullRequest?
        let requestLine: (SessionRecord) -> NewTaskHomeRequestLine?
        let replyTaskID: UUID?

        func time(_ date: Date) -> String { RelativeTime.ago(date, relativeTo: now, named: true) }

        func panel(_ panel: NewTaskHomeListsLayout.Panel, git: NewTaskFolderGitState?) -> ProjectPanel {
            let summary = panel.summary
            let first = summary.pullRequests.first
            return ProjectPanel(
                id: summary.id, section: panel.section, name: summary.name, isChat: summary.project == nil,
                isChosen: panel.isChosen, facts: NewTaskHomeListsLayout.facts(summary, git: git),
                help: NewTaskHomeListsLayout.chooseHelp(summary), choose: NewTaskHomeListsLayout.choose(summary),
                pill: first.map { Pill(number: $0.pullRequest.number, title: $0.pill.title, tone: $0.pill.tone,
                                       url: $0.pullRequest.url) },
                otherPullRequests: summary.pullRequests.count > 1 ? OtherPullRequests(
                    count: summary.pullRequests.count - 1,
                    help: summary.pullRequests.dropFirst().map { "#\($0.pullRequest.number) \($0.pill.title)" }
                        .joined(separator: "\n")) : nil,
                lines: panel.tasks.map { Line.task(task($0)) } + panel.upcoming.map { Line.upcoming($0, now: now) },
                toggle: panel.hidden > 0 || panel.isExpanded
                    ? (panel.isExpanded ? L10n.string("Show less") : L10n.format("Show %lld more", panel.hidden)) : nil)
        }

        private func task(_ task: NewTaskProjectTask) -> TaskLine {
            let session = task.session
            let pr = pullRequest(session.id).flatMap { $0.hasState ? $0 : nil }
            var line = TaskLine(
                id: session.id, status: nil, statusName: nil, title: session.title, harness: session.harness,
                weight: 400, detail: nil, subtasks: nil, pullRequestNumber: pr.map { "#\($0.number)" },
                pullRequestURL: pr?.url, time: time(session.updatedAt), answer: nil,
                canMarkRead: NewTaskHomeListsLayout.canMarkRead(task),
                answersInPlace: NewTaskHomeListsLayout.answersInPlace(task), isAnswering: replyTaskID == session.id)
            switch task {
            case let .attention(row) where row.waitsOnPerson:
                let status = row.status == .awaitingApproval ? row.status.asking(requestLine(session)) : row.status
                line.status = status
                line.statusName = status.homeName
                line.weight = 500
                line.detail = row.status.homeDetail
            case let .attention(row):
                line.status = row.status
                line.weight = 600
                line.answer = row.answerLine
            case let .running(row):
                line.status = .running
                line.weight = 500
                line.pullRequestNumber = nil
                line.pullRequestURL = nil
                if row.subtasks > 0 {
                    line.subtasks = row.subtasks == 1 ? L10n.string("1 subtask") : L10n.format("%lld subtasks", row.subtasks)
                }
                line.time = L10n.format("%@ so far", NewTaskHomeListsLayout.duration(from: row.since, to: now))
            case let .recent(_, answerLine):
                line.answer = answerLine
            }
            return line
        }

        func idle(_ idle: NewTaskHomeListsLayout.Idle) -> IdlePanel {
            IdlePanel(projects: idle.projects.map { project in
                IdleLine(id: project.id, name: project.project.name, time: time(project.lastActive),
                         workLeft: project.workLeft.joined(separator: " · "),
                         help: L10n.format("Start a task in %@", project.project.name) + "\n"
                            + L10n.format("Double-click to open “%@”", project.latestTask.title),
                         lastActive: project.lastActive, pullRequestURL: project.pullRequests.first?.pullRequest.url,
                         choose: NewTaskHomeListsLayout.action(project, opens: false),
                         open: NewTaskHomeListsLayout.action(project, opens: true))
            }, toggle: idle.hidden > 0 || idle.isExpanded
                ? (idle.isExpanded ? L10n.string("Show less") : L10n.format("Show %lld more", idle.hidden)) : nil)
        }
    }

    enum Part: Equatable {
        case header(ProjectPanel)
        case separator
        case line(Line)
        case idleTitle
        case idle(IdleLine)
        case toggle(String, NewTaskHomeSection)

        var key: String {
            switch self {
            case .header: "header"
            case .separator: "separator"
            case let .line(.task(task)): "task \(task.id)"
            case let .line(.suggestion(id, _, _, _)): "suggestion \(id)"
            case let .line(.schedule(schedule)): "schedule \(schedule.id)"
            case .idleTitle: "title"
            case let .idle(project): "idle \(project.id)"
            case .toggle: "toggle"
            }
        }

        static func parts(of panel: PanelDrawing) -> [Part] {
            switch panel {
            case let .project(project):
                var header = project
                header.lines = []
                header.toggle = nil
                return [.header(header), .separator] + project.lines.map(Part.line)
                    + (project.toggle.map { [.toggle($0, project.section)] } ?? [])
            case let .idle(idle):
                return [.idleTitle] + idle.projects.map(Part.idle) + (idle.toggle.map { [.toggle($0, .idle)] } ?? [])
            }
        }
    }

    func row(of id: UUID) -> Button? { rows.first { $0.key == "task \(id)" }?.button }

    var firstRow: Button? { rows.first?.button }

    private var rows: [HomeRowFocus.Row] { placed.joined().flatMap { panels[$0]?.rows ?? [] } }

    private struct DrawnPart {
        var part: Part
        var view: FrameworkElement
        var rows: [HomeRowFocus.Row]
    }

    private struct Panel {
        var drawing: PanelDrawing
        var view: StackPanel
        var parts: [DrawnPart]
        var rows: [HomeRowFocus.Row] { parts.flatMap(\.rows) }
    }

    private func row(_ key: String, vertical: Double = 0, isAnswering: Bool = false) -> Button {
        let button = HomeRows.button(vertical: vertical, isAnswering: isAnswering)
        made.append(.init(key: key, button: button))
        return button
    }

    private func draw(_ drawing: Drawing) {
        let focus = HomeRowFocus(in: rows)
        var kept: [String: Panel] = [:]
        for panel in drawing.panels {
            let shown = panels[panel.id]
            kept[panel.id] = if let shown, shown.drawing == panel { shown } else { fill(shown, with: panel) }
        }
        let count = max(1, drawing.columns)
        var columns = Array(repeating: [String](), count: count)
        for (index, panel) in drawing.panels.enumerated() { columns[index % count].append(panel.id) }
        if columns != placed {
            if columnPanels.count != count {
                for column in columnPanels { column.children.clear() }
                placed = Array(repeating: [], count: count)
                columnsGrid.children.clear()
                columnsGrid.columnDefinitions.clear()
                columnPanels = (0..<count).map { index in
                    let column = StackPanel()
                    column.spacing = 34
                    let definition = ColumnDefinition()
                    definition.width = GridLength(value: 1, gridUnitType: .star)
                    columnsGrid.columnDefinitions.append(definition)
                    try? Grid.setColumn(column, Int32(index))
                    columnsGrid.children.append(column)
                    return column
                }
            }
            let stays = zip(placed, columns).map { old, next in old.filter(next.contains) }
            for (index, column) in columnPanels.enumerated() {
                column.keepChildren(stays[index].compactMap { panels[$0]?.view }, shown: placed[index].compactMap { panels[$0]?.view })
            }
            for (index, column) in columnPanels.enumerated() {
                column.keepChildren(columns[index].compactMap { kept[$0]?.view }, shown: stays[index].compactMap { kept[$0]?.view })
            }
            placed = columns
        }
        panels = kept
        focus?.restore(in: rows)
        if drawing.moreProjects != shownMore {
            shownMore = drawing.moreProjects
            moreProjects.content = ComposerParts.label(drawing.moreProjects ?? "", size: 12, weight: 400)
            moreProjects.visibility = drawing.moreProjects == nil ? .collapsed : .visible
        }
    }

    private func fill(_ shown: Panel?, with panel: PanelDrawing) -> Panel {
        let stack = shown?.view ?? StackPanel(), old = shown?.parts ?? []
        stack.spacing = 1
        let kept = Dictionary(old.map { ($0.part.key, $0) }, uniquingKeysWith: { first, _ in first })
        let next = Part.parts(of: panel).map { part in
            if let same = kept[part.key], same.part == part { return same }
            made = []
            let view = make(part)
            return DrawnPart(part: part, view: view, rows: made)
        }
        made = []
        stack.keepChildren(next.map(\.view), shown: old.map(\.view))
        return Panel(drawing: panel, view: stack, parts: next)
    }

    private func make(_ part: Part) -> FrameworkElement {
        switch part {
        case let .header(panel): header(panel)
        case .separator: Self.separator()
        case let .line(.task(task)): taskRow(task)
        case let .line(.suggestion(id, title, task, action)): suggestionRow(id, title, task, action)
        case let .line(.schedule(schedule)): scheduleRow(schedule)
        case .idleTitle: Self.idleTitle()
        case let .idle(project): idleRow(project)
        case let .toggle(words, section): toggleRow(words, section: section)
        }
    }

    private static func separator() -> FrameworkElement {
        let separator = Border()
        separator.height = 1
        separator.margin = Thickness(left: HomeRows.padding, top: 0, right: HomeRows.padding, bottom: 3)
        separator.background = WindowsTheme.separator.brush
        separator.opacity = 0.7
        return separator
    }

    private func header(_ panel: ProjectPanel) -> FrameworkElement {
        let button = self.row("project \(panel.id)")
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.sign(16, size: 12), SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto,
                                   SidebarStyle.auto])
        let tint = panel.isChosen ? WindowsTheme.accent : WindowsTheme.secondaryText
        let mark = ComposerParts.glyph(panel.isChat ? ComposerParts.Glyph.fromTask : ComposerParts.Glyph.folder,
                                       size: 12, color: tint)
        mark.horizontalAlignment = .center
        row.children.append(mark)
        let name = ComposerParts.label(panel.name, size: 14, color: panel.isChosen ? WindowsTheme.accentText : WindowsTheme.text,
                                       weight: 600)
        HomeRows.shareRoom(of: row, name: name, column: 1)
        try? Grid.setColumn(name, 1)
        row.children.append(name)
        if let facts = panel.facts {
            let words = ComposerParts.label(facts, size: 12, weight: 400)
            try? Grid.setColumn(words, 2)
            row.children.append(words)
        }
        if let pill = panel.pill {
            let badge = Self.pill(pill)
            try? Grid.setColumn(badge, 3)
            row.children.append(badge)
        }
        if let others = panel.otherPullRequests {
            let more = ConversationStyle.steady(ComposerParts.label("+\(others.count)", size: 12, weight: 400))
            try? ToolTipService.setToolTip(more, others.help)
            try? Grid.setColumn(more, 4)
            row.children.append(more)
        }
        button.content = row
        try? ToolTipService.setToolTip(button, panel.help)
        try? AutomationProperties.setName(button, panel.name)
        HomeRows.tell([panel.isChosen ? L10n.string("New tasks start here") : nil, panel.facts,
                       panel.pill.map { "#\($0.number) \($0.title)" },
                       panel.otherPullRequests?.help.replacingOccurrences(of: "\n", with: ", ")], of: button)
        let action = panel.choose
        let url = panel.pill?.url
        button.click.addHandler { [weak self] _, _ in
            if ComposerKeys.isControlDown, let url {
                WindowsBrowser.open(url)
            } else {
                self?.onAction(action)
            }
        }
        return button
    }

    private func taskRow(_ task: TaskLine) -> FrameworkElement {
        let button = self.row("task \(task.id)", vertical: task.answer == nil ? 0 : 5, isAnswering: task.isAnswering)
        let row = Grid()
        row.columnSpacing = 7
        SidebarStyle.columns(row, [SidebarStyle.pixels(HomeRows.markWidth), SidebarStyle.star, SidebarStyle.auto])
        row.children.append(HomeRows.mark(task.status.map(SidebarStatusMark.view)))

        let words = StackPanel()
        words.spacing = 1
        words.verticalAlignment = .center
        let line = Grid()
        line.columnSpacing = 7
        var columns: [GridLength] = []
        func add(_ element: FrameworkElement, _ width: GridLength) {
            try? Grid.setColumn(element, Int32(columns.count))
            columns.append(width)
            line.children.append(element)
        }
        if let name = task.statusName {
            add(ComposerParts.label(name, size: 12, color: Self.wordColor(task.status), weight: 600), SidebarStyle.auto)
        }
        if let icon = HarnessIcon.element(for: task.harness, size: 14) { add(icon, SidebarStyle.auto) }
        add(ComposerParts.label(task.title, size: 13, color: WindowsTheme.text, weight: task.weight), SidebarStyle.star)
        if let detail = task.detail {
            let text = ComposerParts.label(detail, size: 12, weight: 400)
            text.maxWidth = 220
            add(text, SidebarStyle.auto)
        }
        if let subtasks = task.subtasks {
            let capsule = Border()
            capsule.background = Self.capsuleFill.brush
            capsule.cornerRadius = ComposerParts.corners(9)
            SidebarStyle.least(18, of: capsule)
            capsule.verticalAlignment = .center
            capsule.padding = Thickness(left: 6, top: 0, right: 6, bottom: 0)
            capsule.child = ConversationStyle.steady(ComposerParts.label(subtasks, size: 12, weight: 400))
            add(capsule, SidebarStyle.auto)
        }
        if let number = task.pullRequestNumber {
            add(ConversationStyle.steady(ComposerParts.label(number, size: 12, weight: 400)), SidebarStyle.auto)
        }
        add(ConversationStyle.steady(ComposerParts.label(task.time, size: 12, weight: 400)), SidebarStyle.auto)
        for width in columns {
            let column = ColumnDefinition()
            column.width = width
            line.columnDefinitions.append(column)
        }
        words.children.append(line)
        if let answer = task.answer {
            let text = ComposerParts.label(answer, size: 12, weight: 400)
            text.margin = Thickness(left: 21, top: 0, right: 0, bottom: 0)
            words.children.append(text)
        }
        try? Grid.setColumn(words, 1)
        row.children.append(words)

        let chevron = HomeRows.chevron(replies: task.answersInPlace, isAnswering: task.isAnswering)
        try? Grid.setColumn(chevron, 2)
        row.children.append(chevron)
        button.content = row
        let name = ([task.statusName, task.title].compactMap { $0 }).joined(separator: " ")
        try? AutomationProperties.setName(button, name)
        HomeRows.tell([task.isAnswering ? L10n.string("Selected") : nil, task.harness.displayName, task.detail, task.subtasks,
                       task.pullRequestNumber, task.time, task.answer], of: button)
        try? ToolTipService.setToolTip(button, task.title)

        let id = task.id
        let reply = task.answersInPlace, isAnswering = task.isAnswering
        let url = task.pullRequestURL
        button.click.addHandler { [weak self] sender, _ in
            if ComposerKeys.isControlDown, let url {
                WindowsBrowser.open(url)
            } else {
                self?.onAction(Self.press(on: id, answersInPlace: reply, isAnswering: isAnswering,
                                          byKey: KeptKeyboard.pressed(sender)))
            }
        }
        if reply { button.doubleTapped.addHandler { [weak self] _, _ in self?.onAction(.openTask(id)) } }
        guard task.canMarkRead else {
            HomeRows.reveal(chevron, in: button, isAnswering: task.isAnswering)
            return button
        }
        let dismissable = HomeRows.withDismiss(button, chevron: chevron, isAnswering: task.isAnswering,
                                               label: L10n.string("Mark task as read")) { [weak self] in
            self?.markRead([id])
        }
        made.append(.init(key: "dismiss \(id)", button: dismissable.dismiss))
        return dismissable.view
    }

    nonisolated static func press(on id: UUID, answersInPlace: Bool, isAnswering: Bool, byKey: Bool) -> NewTaskHomeAction {
        answersInPlace && !(isAnswering && byKey) ? .reply(id) : .openTask(id)
    }

    private func suggestionRow(_ id: String, _ title: String, _ task: String, _ action: NewTaskHomeAction) -> FrameworkElement {
        let button = self.row("suggestion \(id)")
        let row = Grid()
        row.columnSpacing = 7
        SidebarStyle.columns(row, [SidebarStyle.pixels(HomeRows.markWidth), SidebarStyle.auto, SidebarStyle.star,
                                   SidebarStyle.auto])
        let mark = HomeRows.smallGlyph(HomeRows.Glyph.lightbulb)
        row.children.append(mark)
        let name = ComposerParts.label(title, size: 13, color: WindowsTheme.text, weight: 400)
        HomeRows.shareRoom(of: row, name: name, column: 1)
        try? Grid.setColumn(name, 1)
        row.children.append(name)
        let source = ComposerParts.label(task, size: 12, weight: 400)
        try? Grid.setColumn(source, 2)
        row.children.append(source)
        let chevron = HomeRows.chevron()
        HomeRows.reveal(chevron, in: button)
        try? Grid.setColumn(chevron, 3)
        row.children.append(chevron)
        button.content = row
        try? AutomationProperties.setName(button, title)
        HomeRows.tell([task], of: button)
        button.click.addHandler { [weak self] _, _ in self?.onAction(action) }
        return button
    }

    private func scheduleRow(_ schedule: ScheduleLine) -> FrameworkElement {
        let button = self.row(schedule.id)
        let row = Grid()
        row.columnSpacing = 7
        SidebarStyle.columns(row, [SidebarStyle.pixels(HomeRows.markWidth), SidebarStyle.auto, SidebarStyle.star,
                                   SidebarStyle.auto, SidebarStyle.auto])
        row.children.append(HomeRows.smallGlyph(ComposerParts.Glyph.clock))
        if let icon = HarnessIcon.element(for: schedule.harness, size: 14) {
            try? Grid.setColumn(icon, 1)
            row.children.append(icon)
        }
        let name = ComposerParts.label(schedule.title, size: 13, color: WindowsTheme.text, weight: 400)
        try? Grid.setColumn(name, 2)
        row.children.append(name)
        let time = ConversationStyle.steady(ComposerParts.label(schedule.time, size: 12, weight: 400))
        try? Grid.setColumn(time, 3)
        row.children.append(time)
        let chevron = HomeRows.chevron()
        HomeRows.reveal(chevron, in: button)
        try? Grid.setColumn(chevron, 4)
        row.children.append(chevron)
        button.content = row
        try? AutomationProperties.setName(button, "\(schedule.title), \(schedule.time)")
        try? AutomationProperties.setItemStatus(button, schedule.harness.displayName)
        try? ToolTipService.setToolTip(button, schedule.title)
        let action = schedule.action
        button.click.addHandler { [weak self] _, _ in self?.onAction(action) }
        return button
    }

    private func toggleRow(_ words: String, section: NewTaskHomeSection) -> FrameworkElement {
        let button = row("toggle \(section)")
        let label = ComposerParts.label(words, size: 12, weight: 400)
        label.margin = Thickness(left: HomeRows.detailInset + 2, top: 0, right: 0, bottom: 0)
        button.content = label
        button.click.addHandler { [weak self] _, _ in self?.toggle(section) }
        return button
    }

    private static func idleTitle() -> FrameworkElement {
        let title = Grid()
        title.columnSpacing = 8
        title.minHeight = 32
        title.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        SidebarStyle.columns(title, [SidebarStyle.sign(16, size: 12), SidebarStyle.star])
        let clock = ComposerParts.glyph(HomeRows.Glyph.recurring, size: 12)
        clock.horizontalAlignment = .center
        title.children.append(clock)
        let words = ComposerParts.label(L10n.string("Left for a while"), size: 14, weight: 600)
        try? AutomationProperties.setHeadingLevel(words, .level2)
        try? Grid.setColumn(words, 1)
        title.children.append(words)
        return title
    }

    private func idleRow(_ project: IdleLine) -> FrameworkElement {
        let button = self.row("idle \(project.id)", vertical: 5)
        let row = Grid()
        row.columnSpacing = 7
        SidebarStyle.columns(row, [SidebarStyle.pixels(HomeRows.markWidth), SidebarStyle.star, SidebarStyle.auto])
        let mark = ComposerParts.glyph(ComposerParts.Glyph.folder, size: 11)
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .top
        mark.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        row.children.append(mark)
        let words = StackPanel()
        words.spacing = 1
        let line = Grid()
        line.columnSpacing = 7
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        line.children.append(ComposerParts.label(project.name, size: 13, color: WindowsTheme.text))
        let time = ComposerParts.label(project.time, size: 12, weight: 400)
        try? Grid.setColumn(time, 1)
        line.children.append(time)
        words.children.append(line)
        words.children.append(ComposerParts.label(project.workLeft, size: 12, weight: 400))
        try? Grid.setColumn(words, 1)
        row.children.append(words)
        let chevron = HomeRows.chevron()
        try? Grid.setColumn(chevron, 2)
        row.children.append(chevron)
        button.content = row
        try? AutomationProperties.setName(button, project.name)
        HomeRows.tell([project.workLeft, project.time], of: button)
        try? ToolTipService.setToolTip(button, project.help)
        let choose = project.choose
        let open = project.open
        let url = project.pullRequestURL
        button.click.addHandler { [weak self] _, _ in
            if ComposerKeys.isControlDown, let url {
                WindowsBrowser.open(url)
            } else {
                self?.onAction(choose)
            }
        }
        button.doubleTapped.addHandler { [weak self] _, _ in self?.onAction(open) }
        guard setAside != nil else {
            HomeRows.reveal(chevron, in: button)
            return button
        }
        let id = project.id
        let lastActive = project.lastActive
        let dismissable = HomeRows.withDismiss(button, chevron: chevron, label: L10n.string("Dismiss until it is active again")) {
            [weak self] in
            self?.setAside?(id, lastActive)
        }
        made.append(.init(key: "dismiss \(id)", button: dismissable.dismiss))
        return dismissable.view
    }

    private static let capsuleFill = ThemeColor(light: .ink(0.06), dark: .paper(0.06))

    private static func wordColor(_ status: SidebarTaskStatus?) -> ThemeColor {
        switch status {
        case .awaitingApproval: HomeRows.Words.green
        case .failed: HomeRows.Words.red
        default: HomeRows.Words.orange
        }
    }

    private static func pill(_ pill: Pill) -> FrameworkElement {
        let colors = PullRequestTones.colors(pill.tone)
        let border = Border()
        border.background = colors.fill.brush
        border.cornerRadius = ComposerParts.corners(9)
        border.minHeight = 18
        border.padding = Thickness(left: 6, top: 0, right: 6, bottom: 0)
        border.verticalAlignment = .center
        border.child = ConversationStyle.steady(
            ComposerParts.label("#\(pill.number) \(pill.title)", size: 12, color: colors.text))
        try? ToolTipService.setToolTip(border, pill.url.absoluteString)
        return border
    }
}
