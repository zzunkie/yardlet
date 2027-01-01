import Foundation

struct NewTaskHomeListsLayout {
    struct Panel {
        let summary: NewTaskProjectSummary
        let isChosen: Bool
        let tasks: [NewTaskProjectTask]
        let upcoming: [NewTaskUpcomingRow]
        let hidden: Int
        let isExpanded: Bool

        var section: NewTaskHomeSection { .project(summary.id) }

        var entries: [NewTaskHomeListKeyboard.Entry] {
            [.row(section, NewTaskHomeListKeyboard.headerID)]
                + tasks.map { .row(section, $0.id.uuidString) }
                + upcoming.map { .row(section, $0.id) }
                + (hidden > 0 || isExpanded ? [.toggle(section)] : [])
        }
    }

    struct Idle {
        let projects: [NewTaskIdleProject]
        let hidden: Int
        let isExpanded: Bool

        var entries: [NewTaskHomeListKeyboard.Entry] {
            projects.map { .row(.idle, $0.id.uuidString) } + (hidden > 0 || isExpanded ? [.toggle(.idle)] : [])
        }
    }

    enum Item: Identifiable {
        case project(Panel)
        case idle(Idle)

        var id: String {
            switch self {
            case let .project(panel): panel.summary.id
            case .idle: "idle"
            }
        }

        var entries: [NewTaskHomeListKeyboard.Entry] {
            switch self {
            case let .project(panel): panel.entries
            case let .idle(idle): idle.entries
            }
        }
    }

    var panels: [Panel] = []
    var idle: Idle?
    var columns = 1
    var hiddenProjects = 0
    var showsAllProjects = false
    var folderRows: [NewTaskFolderRow] = []

    var items: [Item] {
        var items = panels.map(Item.project)
        if let idle { items.insert(.idle(idle), at: min(columns, items.count)) }
        return items
    }

    var entries: [NewTaskHomeListKeyboard.Entry] {
        items.flatMap(\.entries)
            + (hiddenProjects > 0 || showsAllProjects ? [.toggle(.moreProjects)] : [])
            + folderRows.map { .row(.folder, $0.id) }
    }

    static let projectLines = 3
    static let folderLines = 2
    static let idleLines = 3

    static func projects(
        _ summaries: [NewTaskProjectSummary], idle: [NewTaskIdleProject] = [], expanded: Set<NewTaskHomeSection>,
        rowLimit: Int, columns: Int, isChosen: (NewTaskProjectSummary) -> Bool
    ) -> NewTaskHomeListsLayout {
        let idleExpanded = expanded.contains(.idle)
        let idlePanel = idle.isEmpty ? nil : Idle(
            projects: idleExpanded ? idle : Array(idle.prefix(Self.idleLines)),
            hidden: idleExpanded ? 0 : max(0, idle.count - Self.idleLines),
            isExpanded: idleExpanded && idle.count > Self.idleLines)
        func panel(_ summary: NewTaskProjectSummary) -> Panel {
            let isExpanded = expanded.contains(.project(summary.id))
            let total = summary.tasks.count + summary.upcoming.count
            let shown = isExpanded ? total : min(total, Self.projectLines)
            let tasks = Array(summary.tasks.prefix(shown))
            return Panel(summary: summary, isChosen: isChosen(summary), tasks: tasks,
                         upcoming: Array(summary.upcoming.prefix(shown - tasks.count)),
                         hidden: total - shown, isExpanded: isExpanded && total > Self.projectLines)
        }
        let share = rowLimit * max(1, columns)
        let showsAll = expanded.contains(.moreProjects)
        let shown = showsAll ? summaries : Array(summaries.prefix(share))
        return NewTaskHomeListsLayout(panels: shown.map(panel), idle: idlePanel, columns: max(1, columns),
                                      hiddenProjects: summaries.count - shown.count,
                                      showsAllProjects: showsAll && summaries.count > share)
    }

    static func isChosen(_ summary: NewTaskProjectSummary, selectedProjectID: UUID?, startsChat: Bool) -> Bool {
        switch summary.place {
        case let .project(project): !startsChat && project.id == selectedProjectID
        case .chats: startsChat
        }
    }

    static func facts(_ summary: NewTaskProjectSummary, git state: NewTaskFolderGitState?) -> String? {
        var parts: [String] = []
        if summary.project != nil, let state, let branch = state.branch, !state.isDefaultBranch {
            parts.append(branch)
            if let count = state.uncommittedFiles, count > 0 {
                parts.append(count == 1 ? L10n.string("1 uncommitted file")
                             : L10n.format("%lld uncommitted files", count))
            }
        }
        if summary.finishedToday > 0 { parts.append(L10n.format("%lld finished today", summary.finishedToday)) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func nextRunText(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return L10n.format("Today %@", time) }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) {
            return L10n.format("Tomorrow %@", time)
        }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func chooseHelp(_ summary: NewTaskProjectSummary) -> String {
        summary.project == nil ? L10n.string("Start a chat with no project") : L10n.format("Start a task in %@", summary.name)
    }

    static func duration(from start: Date, to end: Date) -> String {
        #if canImport(Darwin)
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = end.timeIntervalSince(start) < 3600 ? [.minute] : [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: max(60, end.timeIntervalSince(start))) ?? ""
        #else
        let units: Set<Duration.UnitsFormatStyle.Unit> = end.timeIntervalSince(start) < 3600 ? [.minutes] : [.hours, .minutes]
        return Duration.seconds(max(60, end.timeIntervalSince(start)))
            .formatted(.units(allowed: units, width: .abbreviated, maximumUnitCount: 2))
        #endif
    }

    static func choose(_ summary: NewTaskProjectSummary) -> NewTaskHomeAction {
        summary.project.map { .chooseProject($0.id) } ?? .chooseChat
    }

    static func canMarkRead(_ task: NewTaskProjectTask) -> Bool {
        if case let .attention(row) = task { return row.canMarkRead }
        return false
    }

    static func answersInPlace(_ task: NewTaskProjectTask) -> Bool {
        if case .attention = task { return true }
        return false
    }

    static func action(_ task: NewTaskProjectTask, opens: Bool) -> NewTaskHomeAction {
        answersInPlace(task) && !opens ? .reply(task.id) : .openTask(task.id)
    }

    static func action(_ idle: NewTaskIdleProject, opens: Bool) -> NewTaskHomeAction {
        opens ? .openTask(idle.latestTask.id) : .chooseProject(idle.project.id)
    }

    static func action(_ row: NewTaskUpcomingRow) -> NewTaskHomeAction {
        switch row {
        case let .schedule(schedule, _): .openSchedule(schedule.id)
        case let .suggestion(_, task): .openTask(task.id)
        }
    }
}

extension SidebarTaskStatus {
    var homeName: String {
        switch self {
        case .failed: L10n.string("Failed")
        case .usageLimit: L10n.string("Usage limit")
        default: accessibilityName
        }
    }

    var homeDetail: String? {
        switch self {
        case let .failed(message?):
            let summary = TranscriptRecoveryProjection.errorSummary(message)
            return summary.isEmpty ? nil : ConversationLineWording.oneLine(summary)
        case let .usageLimit(limit):
            return ProviderNoticeText.limitReset(limit)
        default:
            return nil
        }
    }
}

enum NewTaskHomeLayout {
    static let composerWidth: CGFloat = 760
    static let gridWidth: CGFloat = 1360
    static let columnWidth: CGFloat = 400
    static let columnSpacing: CGFloat = 40
    static let inset: CGFloat = 28

    static func replyHeight(_ height: CGFloat) -> CGFloat {
        max(min(height * 0.5, 560), min(320, height - 260))
    }

    static func fitsBeside(width: CGFloat, actions: CGFloat, spacing: CGFloat, minimumWords: CGFloat) -> Bool {
        width - actions - spacing >= minimumWords
    }

    static func columns(width: CGFloat) -> Int {
        let room = min(width - 2 * inset, gridWidth)
        return max(1, min(3, Int((room + columnSpacing) / (columnWidth + columnSpacing))))
    }
}
