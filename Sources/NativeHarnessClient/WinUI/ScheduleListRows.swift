import Foundation
import UWP
import WinUI

@MainActor
final class ScheduleListRows {
    struct Doors {
        var select: @MainActor (UUID) -> Void
        var openTask: @MainActor (UUID) -> Void
        var toggle: @MainActor (ScheduleListSections.Section) -> Void
        var deleteCompleted: @MainActor () -> Void
        var menu: @MainActor (ScheduledTask, _ isStarting: Bool, _ canEdit: Bool) -> MenuFlyout
    }

    struct ScheduleRow: Equatable {
        var schedule: ScheduledTask
        var time: String?
        var line: String
        var continued: String?
        var spoken: String
        var help: String
        var isStarting: Bool
        var isSelected: Bool
        var canEdit: Bool
    }

    struct JobRow: Equatable {
        var item: ScheduledSessionJob
        var title: String
        var time: String?
        var line: String
        var spoken: String
        var help: String
    }

    enum Row: Equatable {
        case words(String)
        case day(String, isFirst: Bool)
        case schedule(ScheduleRow)
        case job(JobRow)
        case fold(ScheduleListSections.Section, [ScheduleListSections.Entry], isOpen: Bool, offersDeletion: Bool)

        var isHead: Bool {
            switch self {
            case .day: true
            case let .fold(_, _, isOpen, _): isOpen
            case .words, .schedule, .job: false
            }
        }
    }

    typealias Entry = KeyedRows<Row>.Entry

    var view: StackPanel { rows.view }
    var onLostRow: () -> Void = {}
    private let doors: Doors
    private var controls: [String: Control] = [:]
    private var listed: [Entry] = []
    private var chosen: String?
    private var bringsChosen = false
    private var made: Set<String> = []
    private var steps = ListRowSteps()
    private var growing: Task<Void, Never>?
    private static let rowsAtOnce = 15
    private lazy var rows = KeyedRows<Row>(spacing: 1) { [unowned self] in self.make($0) }

    init(doors: Doors) {
        self.doors = doors
        view.margin = Thickness(left: SidebarStyle.rowInset, top: 10, right: SidebarStyle.rowInset, bottom: 12)
        try? AutomationProperties.setName(view, L10n.string("Scheduled tasks"))
    }

    func show(_ entries: [Entry], chosen: UUID?) {
        listed = entries
        if chosen?.uuidString != self.chosen { bringsChosen = chosen.map { !made.contains($0.uuidString) } ?? false }
        self.chosen = chosen?.uuidString
        steps.keep(made, chosen: self.chosen, in: Self.rows(of: entries))
        draw()
    }

    func showMore() {
        guard growing == nil, steps.hidesSome(of: Self.rows(of: listed).count) else { return }
        steps.showMore()
        draw()
    }

    func stop() {
        growing?.cancel()
        growing = nil
    }

    private func draw() {
        stop()
        let wanted = Array(Self.rows(of: listed).prefix(steps.limit))
        let next = Set(steps.pass(wanted, made: made.union([chosen].compactMap(\.self)), atOnce: Self.rowsAtOnce))
        made = next
        put(Self.shown(listed, made: next))
        guard !ListRowSteps.holdsAll(wanted, made: next) else { return bringChosen() }
        growing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(8))
            guard !Task.isCancelled, let self else { return }
            self.draw()
        }
    }

    private func bringChosen() {
        guard bringsChosen, let row = chosen.flatMap({ controls[$0] }) else { return }
        bringsChosen = false
        try? view.updateLayout()
        try? row.startBringIntoView()
    }

    static func rows(of entries: [Entry]) -> [String] { entries.filter { !$0.row.isHead }.map(\.id) }

    static func shown(_ entries: [Entry], made: Set<String>) -> [Entry] {
        var shown: [Entry] = [], head: Entry?
        for entry in entries {
            if entry.row.isHead {
                head = entry
            } else if made.contains(entry.id) {
                if let head { shown.append(head) }
                head = nil
                shown.append(entry)
            }
        }
        return shown
    }

    private func put(_ entries: [Entry]) {
        let focused = controls.first { $0.value.focusState != .unfocused }, state = focused?.value.focusState ?? .programmatic
        rows.show(entries)
        let kept = Set(entries.flatMap { [$0.id, Self.options(of: $0.id)] })
        controls = controls.filter { kept.contains($0.key) }
        guard let focused else { return }
        guard let control = controls[focused.key] else { return onLostRow() }
        if control !== focused.value, control.focusState == .unfocused {
            try? view.updateLayout()
            WindowKeyboard.give(focused.key.hasSuffix(Self.optionsEnding) ? state : .programmatic, in: view) { [weak self] in
                self?.controls[focused.key]
            }
        }
    }

    private static let optionsEnding = " options"

    private static func options(of entry: String) -> String { entry + optionsEnding }

    func control(of schedule: UUID?) -> Control? { schedule.flatMap { controls[$0.uuidString] } }

    static func entries(_ state: ScheduleSource.State, sections: ScheduleListSections, source: ScheduleSource, selection: UUID?,
                        expanded: Set<ScheduleListSections.Section>) -> [Entry] {
        let now = state.now, calendar = source.calendar(), titles = source.titles(state.schedules)
        func row(_ entry: ScheduleListSections.Entry) -> Entry {
            Entry(id: entry.id.uuidString, row: .schedule(scheduleRow(
                entry, state, calendar: calendar, isSelected: entry.id == selection,
                continued: entry.schedule.destination.targetTaskID.flatMap { titles[$0] })))
        }
        var entries: [Entry] = []
        if let note = state.note {
            entries.append(Entry(id: "words", row: .words(note)))
        } else if sections.upcoming.isEmpty, state.jobs.isEmpty {
            entries.append(Entry(id: "words", row: .words(L10n.string(
                state.schedules.isEmpty ? "No scheduled tasks." : "No scheduled task will run."))))
        }
        let days = sections.upcomingByDay(now: now, calendar: calendar)
        for (index, group) in days.enumerated() {
            let title = ScheduleText.title(of: group.day)
            entries.append(Entry(id: "day:" + title, row: .day(title, isFirst: index == 0)))
            entries += group.entries.map(row)
        }
        if !state.jobs.isEmpty {
            entries.append(Entry(id: "jobs", row: .day(L10n.string("Session schedules"), isFirst: days.isEmpty)))
            let dated = state.jobs.map { ($0, $0.job.nextRun(after: now)?.date) }
            for (item, next) in dated.sorted(by: { ($0.1 ?? .distantFuture) < ($1.1 ?? .distantFuture) }) {
                entries.append(Entry(id: "job:" + item.id, row: .job(jobRow(item, next: next, now: now, calendar: calendar))))
            }
        }
        for section in [ScheduleListSections.Section.off, .finished] where !sections[section].isEmpty {
            let isOpen = expanded.contains(section)
            entries.append(Entry(id: "fold:\(section)", row: .fold(section, sections[section], isOpen: isOpen,
                                                                   offersDeletion: section == .finished && state.canEdit)))
            if isOpen { entries += sections[section].map(row) }
        }
        return entries
    }

    private static func scheduleRow(_ entry: ScheduleListSections.Entry, _ state: ScheduleSource.State, calendar: Calendar,
                                    isSelected: Bool, continued: String?) -> ScheduleRow {
        let schedule = entry.schedule, isStarting = state.starting.contains(schedule.id)
        if let older = state.older[schedule.id] {
            let status = OlderHostSchedule.status(older, isStarting: isStarting)
            return ScheduleRow(schedule: schedule, line: status, spoken: "\(older.harnessName), \(status)",
                               help: OlderHostSchedule.help(older), isStarting: isStarting || older.running,
                               isSelected: isSelected, canEdit: false)
        }
        let status = ScheduleText.row(schedule, nextRun: entry.nextRun, isStarting: isStarting, now: state.now, calendar: calendar)
        let shown = ScheduleText.listRow(schedule, nextRun: entry.nextRun, isStarting: isStarting, now: state.now,
                                         calendar: calendar)
        let continued = schedule.destination.mode == .continueTask ? continued : nil
        let eachRun = ScheduledTaskDetailProjection.eachRun(schedule, continuedTask: continued)
        return ScheduleRow(
            schedule: schedule, time: shown.time, line: shown.line ?? status, continued: continued,
            spoken: "\(schedule.destination.harness.displayName), \(status), \(eachRun)",
            help: [schedule.name, ScheduleText.summary(schedule.trigger, calendar: calendar), status, eachRun]
                .joined(separator: "\n"),
            isStarting: isStarting, isSelected: isSelected, canEdit: state.canEdit)
    }

    private static func jobRow(_ item: ScheduledSessionJob, next: Date?, now: Date, calendar: Calendar) -> JobRow {
        let title = SessionJobText.title(item.job), detail = SessionJobText.detail(item.job, now: now)
        return JobRow(item: item, title: title,
                      time: next.map { ScheduleText.shortMoment($0, relativeTo: now, calendar: calendar) },
                      line: SessionJobText.schedule(item.job, calendar: calendar),
                      spoken: "\(detail), \(L10n.format("Continues “%@”", item.session.title))",
                      help: [title, detail, item.session.title].joined(separator: "\n"))
    }

    private func make(_ entry: Entry) -> FrameworkElement {
        switch entry.row {
        case let .words(words): return Self.words(words)
        case let .day(title, isFirst): return Self.day(title, isFirst: isFirst)
        case let .schedule(row):
            let button = scheduleButton(row)
            controls[entry.id] = button
            return button
        case let .job(row):
            let button = jobButton(row)
            controls[entry.id] = button
            return button
        case let .fold(section, entries, isOpen, offersDeletion):
            let header = ScheduleFoldHeader.make(section, entries, isOpen: isOpen, offersDeletion: offersDeletion,
                                                 deleteAll: doors.deleteCompleted) { [doors] in doors.toggle(section) }
            controls[entry.id] = header.button
            controls[Self.options(of: entry.id)] = header.more
            return header.view
        }
    }

    private static func words(_ words: String) -> TextBlock {
        let line = SidebarStyle.label(words, size: 12)
        WholeWords.wrap(line)
        line.margin = Thickness(left: SidebarStyle.labelLeading - SidebarStyle.rowInset, top: 0, right: 9, bottom: 0)
        return line
    }

    private static func day(_ title: String, isFirst: Bool) -> TextBlock {
        let header = SidebarStyle.label(title)
        SidebarStyle.least(SidebarStyle.secondaryLineHeight, of: header)
        header.padding = Thickness(left: 0, top: 7, right: 0, bottom: 0)
        header.margin = Thickness(left: SidebarStyle.labelLeading - SidebarStyle.rowInset, top: isFirst ? 0 : 8,
                                  right: 8, bottom: 0)
        try? AutomationProperties.setHeadingLevel(header, .level2)
        return header
    }

    private func scheduleButton(_ row: ScheduleRow) -> Button {
        let schedule = row.schedule, isQuiet = !schedule.isEnabled
        let icon = HarnessIcon.element(for: schedule.destination.harness)
        if isQuiet { icon?.opacity = 0.5 }
        let trailing = row.isStarting ? ConversationStyle.spinner(size: 14) : row.time.map(Self.time)
        let button = Self.button(
            icon: icon, isSelected: row.isSelected,
            top: Self.titleLine(schedule.name, color: isQuiet ? WindowsTheme.secondaryText : WindowsTheme.text, trailing: trailing),
            bottom: Self.secondLine(row.line, mark: Self.stateMark(schedule), continued: row.continued,
                                    continuesTask: schedule.destination.mode == .continueTask))
        try? AutomationProperties.setName(button, schedule.name)
        try? AutomationProperties.setHelpText(button, row.spoken)
        if row.isSelected { try? AutomationProperties.setItemStatus(button, L10n.string("Selected")) }
        try? ToolTipService.setToolTip(button, row.help)
        button.click.addHandler { [doors] _, _ in doors.select(schedule.id) }
        button.contextFlyout = doors.menu(schedule, row.isStarting, row.canEdit)
        return button
    }

    private func jobButton(_ row: JobRow) -> Button {
        let session = row.item.session
        let button = Self.button(
            icon: HarnessIcon.element(for: session.harness), isSelected: false,
            top: Self.titleLine(row.title, color: WindowsTheme.text, trailing: row.time.map(Self.time)),
            bottom: Self.secondLine(row.line, mark: nil, continued: session.title, continuesTask: true))
        try? AutomationProperties.setName(button, row.title)
        try? AutomationProperties.setHelpText(button, row.spoken)
        try? ToolTipService.setToolTip(button, row.help)
        button.click.addHandler { [doors] _, _ in doors.openTask(session.id) }
        return button
    }

    private static func button(icon: FrameworkElement?, isSelected: Bool, top: Grid, bottom: Grid) -> Button {
        let button = Button()
        SidebarStyle.stylePlain(button, isSelected: isSelected)
        SidebarStyle.least(SidebarStyle.twoLineRowHeight, of: button)
        button.padding = Thickness(left: 0, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        let grid = Grid()
        SidebarStyle.columns(grid, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star])
        if let icon {
            icon.horizontalAlignment = .center
            icon.verticalAlignment = .center
            grid.children.append(icon)
        }
        let lines = StackPanel()
        lines.spacing = 1
        lines.verticalAlignment = .center
        lines.children.append(top)
        lines.children.append(bottom)
        try? Grid.setColumn(lines, 1)
        grid.children.append(lines)
        button.content = grid
        return button
    }

    private static func titleLine(_ title: String, color: ThemeColor, trailing: FrameworkElement?) -> Grid {
        let line = Grid()
        SidebarStyle.columns(line, [SidebarStyle.star, SidebarStyle.auto])
        line.columnSpacing = 6
        line.children.append(SidebarStyle.label(title, size: SidebarStyle.titleFontSize, color: color))
        if let trailing {
            try? Grid.setColumn(trailing, 1)
            line.children.append(trailing)
        }
        return line
    }

    private static func time(_ time: String) -> TextBlock { ConversationStyle.steady(SidebarStyle.label(time, size: 11)) }

    private static func secondLine(_ words: String, mark: FrameworkElement?, continued: String?, continuesTask: Bool) -> Grid {
        let line = Grid(), label = SidebarStyle.label(words, size: 11)
        SidebarStyle.columns(line, [SidebarStyle.auto] + (continuesTask ? [SidebarStyle.auto] : []) + [SidebarStyle.star])
        if let mark {
            mark.margin = Thickness(left: 0, top: 0, right: 4, bottom: 0)
            line.children.append(mark)
        }
        try? Grid.setColumn(label, 1)
        line.children.append(label)
        guard continuesTask else { return line }
        let marks: Double = mark == nil ? 20 : 33
        line.sizeChanged.addHandler { _, args in
            if let args { label.maxWidth = max(0, Double(args.newSize.width) - marks) }
        }
        let task = Grid()
        task.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        task.columnSpacing = 2
        SidebarStyle.columns(task, [SidebarStyle.auto, SidebarStyle.star])
        task.children.append(SidebarStyle.label("\u{21B3}", size: 11, semibold: true))
        if let continued {
            let title = SidebarStyle.label(continued, size: 11)
            try? Grid.setColumn(title, 1)
            task.children.append(title)
        }
        try? Grid.setColumn(task, 2)
        line.children.append(task)
        return line
    }

    static func stateMark(_ schedule: ScheduledTask) -> FrameworkElement? {
        if schedule.state.stopReason == .repeatedFailures {
            return SidebarStyle.glyph("\u{E7BA}", size: 9, color: SidebarStyle.orange)
        }
        if !schedule.isEnabled, schedule.state.stopReason == nil {
            return SidebarStyle.glyph("\u{E769}", size: 9, color: WindowsTheme.secondaryText)
        }
        return nil
    }
}
