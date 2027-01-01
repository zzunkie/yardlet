import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class ScheduleDetailPage {
    struct Doors {
        var run: @MainActor (UUID) -> Void
        var setEnabled: @MainActor (UUID, Bool) -> Void
        var edit: @MainActor (UUID) -> Void
        var delete: @MainActor (UUID) -> Void
        var openTask: @MainActor (UUID) -> Void
        var create: @MainActor () -> Void
        var bring: @MainActor () -> Void
    }

    struct State {
        var schedule: ScheduledTask?
        var hasSchedules: Bool
        var isLoading: Bool
        var problem: String?
        var nextRun: Date?
        var isStarting: Bool
        var canEdit: Bool
        var canDelete: Bool
        var canImport: Bool
        var now: Date
        var calendar: Calendar
        var context: ScheduledTaskContext
        var older: RemoteSchedule?
        var elsewhere: String?
    }

    struct Run: Equatable {
        var id: UUID
        var time: String
        var title: String
        var detail: String
        var state: ScheduledRunRow.State
        var taskID: UUID?
        var isUnread: Bool

        var spokenName: String {
            [L10n.string("Open task"), title, time, detail].filter { !$0.isEmpty }.joined(separator: ", ")
        }
    }

    enum Part: Equatable {
        case notice(ScheduledTaskDetailProjection.Notice)
        case details([ScheduledTaskDetailProjection.Row])
        case prompt(String)
        case runs([RunDay])
        case words(String)
    }

    struct RunDay: Equatable {
        var title: String
        var runs: [Run]
    }

    let view = ScrollViewer()
    private let doors: Doors
    private let page = StackPanel()
    private let problem = ConversationStyle.prose("", size: 12, selectable: false)
    private let header: ScheduleDetailHeader
    private let empty: ScheduleEmptyPage
    private var runButtons: [UUID: Button] = [:]
    private var details: (rows: [ScheduledTaskDetailProjection.Row], values: [TextBlock], card: FrameworkElement)?
    private lazy var parts = KeyedRows<Part>(spacing: 18) { [unowned self] in self.make($0.row) }

    init(doors: Doors) {
        self.doors = doors
        header = ScheduleDetailHeader(doors: doors)
        empty = ScheduleEmptyPage(create: doors.create, bring: doors.bring)
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
        page.spacing = 18
        page.maxWidth = 760
        page.padding = Thickness(left: 32, top: 26, right: 32, bottom: 26)
        problem.foreground = SidebarStyle.orange.brush
        for part in [problem, header.view, parts.view] as [FrameworkElement] { page.children.append(part) }
        let ground = Grid()
        ground.children.append(page)
        ground.children.append(empty.view)
        view.content = ground
    }

    static func parts(_ schedule: ScheduledTask, _ state: State) -> [KeyedRows<Part>.Entry] {
        if let older = state.older { return OlderHostSchedule.parts(older, state) }
        var entries: [KeyedRows<Part>.Entry] = []
        if let notice = ScheduledTaskDetailProjection.notice(for: schedule) {
            entries.append(.init(id: "notice", row: .notice(notice)))
        }
        entries.append(.init(id: "details", row: .details(ScheduledTaskDetailProjection.rows(
            for: schedule, context: state.context, nextRun: state.nextRun, now: state.now, calendar: state.calendar))))
        entries.append(.init(id: "prompt", row: .prompt(schedule.prompt)))
        let rows = ScheduledRunRow.rows(for: schedule, task: state.context.task)
        let days = ScheduledRunRow.groups(rows, now: state.now, calendar: state.calendar).map { group in
            RunDay(title: group.title, runs: group.rows.map { row in
                Run(id: row.id, time: ScheduleText.moment(row.at, relativeTo: state.now, calendar: state.calendar),
                    title: row.title ?? row.stateText, detail: row.detailText, state: row.state, taskID: row.taskID,
                    isUnread: row.isUnread)
            })
        }
        entries.append(.init(id: "runs", row: .runs(days)))
        return entries
    }

    func show(_ state: State) {
        WholeWords.show(state.problem ?? "", in: problem)
        problem.visibility = state.problem == nil ? .collapsed : .visible
        header.view.visibility = state.schedule == nil ? .collapsed : .visible
        parts.view.visibility = header.view.visibility
        empty.view.visibility = state.schedule == nil && !state.isLoading ? .visible : .collapsed
        guard let schedule = state.schedule else {
            return empty.show(hasSchedules: state.hasSchedules, canCreate: state.canEdit, canImport: state.canImport)
        }
        header.show(schedule, state)
        let focused = runButtons.first { $0.value.focusState != .unfocused }
        parts.show(Self.parts(schedule, state))
        guard let focused, let button = runButtons[focused.key], button !== focused.value else { return }
        try? view.updateLayout()
        WindowKeyboard.give(in: view) { [weak self] in self?.runButtons[focused.key] }
    }

    private func make(_ part: Part) -> FrameworkElement {
        switch part {
        case let .notice(notice): Self.box(of: notice)
        case let .details(rows): card(of: rows)
        case let .prompt(words): Self.card(of: words)
        case let .runs(days): history(days)
        case let .words(words): ConversationStyle.prose(words, size: 12, tone: .secondary)
        }
    }

    private static func box(of notice: ScheduledTaskDetailProjection.Notice) -> FrameworkElement {
        let box = Border()
        box.background = WindowsTheme.subtleFill.brush
        box.cornerRadius = ConversationStyle.corners(10)
        box.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        let mark = notice.kind == .stopped
            ? SidebarStyle.glyph("\u{E7BA}", size: 13, color: SidebarStyle.orange)
            : SidebarStyle.glyph("\u{E896}", size: 13, color: WindowsTheme.secondaryText)
        box.child = ConversationStyle.marked(mark, ConversationStyle.prose(notice.text, size: 13, tone: .secondary), spacing: 8)
        return box
    }

    private static func card() -> Border {
        let card = Border()
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = ConversationStyle.corners(10)
        return card
    }

    private static func card(lines: [FrameworkElement]) -> Border {
        let card = Self.card(), stack = StackPanel()
        for (index, line) in lines.enumerated() {
            if index > 0 {
                let divider = Border()
                divider.height = 1
                divider.background = WindowsTheme.separator.brush
                divider.margin = Thickness(left: 14, top: 0, right: 0, bottom: 0)
                stack.children.append(divider)
            }
            stack.children.append(line)
        }
        card.child = stack
        return card
    }

    private func card(of rows: [ScheduledTaskDetailProjection.Row]) -> FrameworkElement {
        if let details, details.rows.map(\.title) == rows.map(\.title) {
            for (place, row) in rows.enumerated() where details.rows[place] != row {
                WholeWords.show(row.value, in: details.values[place])
            }
            self.details?.rows = rows
            return details.card
        }
        let values = rows.map { ConversationStyle.prose($0.value, size: 13) }
        let card = Self.card(lines: zip(rows, values).map { row, value in
            let line = Grid()
            line.columnSpacing = 12
            line.padding = Thickness(left: 14, top: 8, right: 14, bottom: 8)
            SidebarStyle.columns(line, [SidebarStyle.words(120, size: 13, atMost: 220), SidebarStyle.star])
            line.children.append(ConversationStyle.prose(row.title, size: 13, tone: .secondary, selectable: false))
            try? Grid.setColumn(value, 1)
            line.children.append(value)
            return line
        })
        details = (rows, values, card)
        return card
    }

    private static func caption(_ title: String) -> TextBlock {
        let words = ConversationStyle.prose(title, size: 12, tone: .secondary, semibold: true, selectable: false)
        try? AutomationProperties.setHeadingLevel(words, .level2)
        return words
    }

    private static func card(of prompt: String) -> FrameworkElement {
        let stack = StackPanel()
        stack.spacing = 8
        stack.children.append(caption(L10n.string("Instructions")))
        let card = Self.card()
        card.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        let words = ConversationStyle.prose(prompt, size: 13)
        words.maxLines = 12
        words.textTrimming = .characterEllipsis
        card.child = words
        stack.children.append(card)
        return stack
    }

    private func history(_ days: [RunDay]) -> FrameworkElement {
        runButtons = [:]
        let stack = StackPanel()
        stack.spacing = 8
        stack.children.append(Self.caption(L10n.string("Runs")))
        if days.isEmpty {
            stack.children.append(ConversationStyle.prose(L10n.string("No runs yet."), size: 13, tone: .secondary, selectable: false))
        }
        for day in days {
            let title = ConversationStyle.prose(day.title, size: 12, tone: .tertiary, selectable: false)
            title.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
            try? AutomationProperties.setHeadingLevel(title, .level3)
            stack.children.append(title)
            stack.children.append(Self.card(lines: day.runs.map(line)))
        }
        return stack
    }

    private func line(_ run: Run) -> FrameworkElement {
        let line = Grid()
        line.columnSpacing = 10
        line.padding = Thickness(left: 14, top: 8, right: 14, bottom: 8)
        SidebarStyle.columns(line, [SidebarStyle.pixels(6), SidebarStyle.words(165, size: 13, atMost: 280),
                                    SidebarStyle.star, SidebarStyle.auto])
        if run.isUnread {
            let dot = Ellipse()
            dot.width = 6
            dot.height = 6
            dot.fill = WindowsTheme.accent.brush
            dot.verticalAlignment = .top
            dot.margin = Thickness(left: 0, top: 6, right: 0, bottom: 0)
            line.children.append(dot)
        }
        let time = ConversationStyle.steady(ConversationStyle.prose(run.time, size: 13, selectable: false))
        try? Grid.setColumn(time, 1)
        line.children.append(time)
        let words = StackPanel()
        words.spacing = 2
        words.children.append(ConversationStyle.text(run.title, size: 13, selectable: false, wraps: false))
        if !run.detail.isEmpty {
            let detail = ConversationStyle.prose(run.detail, size: 12, selectable: false)
            detail.foreground = Self.tint(run.state).brush
            detail.maxLines = 2
            detail.textTrimming = .characterEllipsis
            words.children.append(detail)
        }
        try? Grid.setColumn(words, 2)
        line.children.append(words)
        guard let taskID = run.taskID else { return line }
        let arrow = ConversationStyle.icon(ConversationStyle.Glyph.chevronRight, size: 10, brush: WindowsTheme.tertiaryText.brush)
        arrow.verticalAlignment = .top
        arrow.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        try? Grid.setColumn(arrow, 3)
        line.children.append(arrow)
        let button = Button()
        SidebarStyle.stylePlain(button)
        button.cornerRadius = ConversationStyle.corners(0)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.content = line
        try? AutomationProperties.setName(button, run.spokenName)
        HoverHint.show(L10n.string("Open task"), on: button)
        button.click.addHandler { [doors] _, _ in doors.openTask(taskID) }
        runButtons[run.id] = button
        return button
    }

    private static func tint(_ state: ScheduledRunRow.State) -> ThemeColor {
        switch state {
        case .failed, .cutOff, .notStarted: SidebarStyle.red
        case .waiting: SidebarStyle.orange
        default: WindowsTheme.secondaryText
        }
    }
}

@MainActor
final class ScheduleDetailHeader {
    let view = Grid()
    private let name = ConversationStyle.prose("", size: 17, semibold: true)
    private let subtitle = ConversationStyle.prose("", size: 13, tone: .secondary)
    private let buttons = StackPanel()
    private let run = ConversationStyle.compactButton()
    private let pause = ConversationStyle.compactButton()
    private let edit = ConversationStyle.compactButton(L10n.string("Edit…"))
    private let more: Button
    private var shown: (id: UUID, isEnabled: Bool)?
    private var place = NewPlace()
    private var isBelow = false

    init(doors: ScheduleDetailPage.Doors) {
        more = MailParts.iconButton("\u{E712}", name: L10n.string("More"), size: 12, side: 26) {}
        view.columnSpacing = 12
        SidebarStyle.columns(view, [SidebarStyle.star, SidebarStyle.auto])
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.auto])
        name.maxLines = 2
        name.textTrimming = .characterEllipsis
        try? AutomationProperties.setHeadingLevel(name, .level1)
        let words = StackPanel()
        words.spacing = 5
        words.children.append(name)
        words.children.append(subtitle)
        view.children.append(words)
        run.content = ConversationStyle.row([
            SidebarStyle.glyph("\u{E768}", size: 10, color: WindowsTheme.text),
            SidebarStyle.label(L10n.string("Run now"), color: WindowsTheme.text)
        ])
        try? AutomationProperties.setName(run, L10n.string("Run now"))
        let menu = MenuFlyout()
        menu.items.append(TaskActions.item(L10n.string("Delete…")) { [weak self] in
            if let id = self?.shown?.id { doors.delete(id) }
        })
        more.flyout = menu
        run.click.addHandler { [weak self] _, _ in
            if let self, !PressUnderWay.isUnderWay(self.run), let id = self.pressed?.id { doors.run(id) }
        }
        pause.click.addHandler { [weak self] _, _ in
            if let shown = self?.pressed { doors.setEnabled(shown.id, !shown.isEnabled) }
        }
        edit.click.addHandler { [weak self] _, _ in
            if let id = self?.shown?.id { doors.edit(id) }
        }
        buttons.orientation = .horizontal
        buttons.spacing = 12
        buttons.verticalAlignment = .top
        for button in [run, pause, edit, more] {
            button.verticalAlignment = .center
            buttons.children.append(button)
        }
        try? Grid.setColumn(buttons, 1)
        view.children.append(buttons)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    private var pressed: (id: UUID, isEnabled: Bool)? { place.takesPress ? shown : nil }

    func show(_ schedule: ScheduledTask, _ state: ScheduleDetailPage.State) {
        if let shown, shown != (schedule.id, schedule.isEnabled) { place.appear() }
        shown = (schedule.id, schedule.isEnabled)
        set(name, schedule.name)
        set(subtitle, state.older.map(OlderHostSchedule.subtitle) ?? ScheduledTaskDetailProjection.subtitle(
            schedule, nextRun: state.nextRun, isStarting: state.isStarting, now: state.now, calendar: state.calendar))
        PressUnderWay.show(state.isStarting, on: run)
        pause.content = L10n.string(schedule.isEnabled ? "Pause" : "Resume")
        pause.visibility = schedule.isEnabled || schedule.canResume ? .visible : .collapsed
        edit.visibility = state.canEdit ? .visible : .collapsed
        more.visibility = state.canDelete ? .visible : .collapsed
        fit()
    }

    private func set(_ block: TextBlock, _ words: String) {
        if WholeWords.plain(block.text) != words { WholeWords.show(words, in: block) }
    }

    private func fit() {
        let width = view.actualWidth
        guard width > 0 else { return }
        try? buttons.measure(.init(width: .infinity, height: .infinity))
        let below = width < Double(buttons.desiredSize.width) + 212
        guard below != isBelow else { return }
        isBelow = below
        view.rowSpacing = below ? 12 : 0
        try? Grid.setRow(buttons, below ? 1 : 0)
        try? Grid.setColumn(buttons, below ? 0 : 1)
        try? Grid.setColumnSpan(buttons, below ? 2 : 1)
    }
}

@MainActor
private final class ScheduleEmptyPage {
    let view = StackPanel()
    private let title = ConversationStyle.prose("", size: 15, semibold: true, selectable: false)
    private let buttons = StackPanel()
    private let create: Button
    private let bring: Button

    init(create: @escaping @MainActor () -> Void, bring: @escaping @MainActor () -> Void) {
        let createTitle = L10n.string("New scheduled task")
        self.create = NewDesign.shows(.settingsLook) ? DesignParts.button(createTitle, as: .primary, action: create)
            : ConversationStyle.prominentButton(createTitle, action: create)
        self.bring = SettingsGroup.button(L10n.string("Import Schedules from Other Apps…"), action: bring)
        view.spacing = 14
        view.margin = Thickness(left: 32, top: 32, right: 32, bottom: 32)
        view.verticalAlignment = .center
        let note = ConversationStyle.prose(L10n.string(
            "Yardlet starts a scheduled task while it is open. A run missed while it was closed runs once when it opens again."),
            size: 12, tone: .secondary, selectable: false)
        note.maxWidth = 420
        for words in [title, note] {
            words.horizontalAlignment = .center
            words.textAlignment = .center
        }
        buttons.spacing = 10
        buttons.horizontalAlignment = .center
        for button in [self.create, self.bring] {
            button.horizontalAlignment = .center
            buttons.children.append(button)
        }
        let clock = ConversationStyle.icon(ConversationStyle.Glyph.clock, size: 30)
        for part in [clock, title, note, buttons] as [FrameworkElement] { view.children.append(part) }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func show(hasSchedules: Bool, canCreate: Bool, canImport: Bool) {
        WholeWords.show(L10n.string(hasSchedules ? "Choose a scheduled task." : "No scheduled tasks."), in: title)
        create.visibility = canCreate ? .visible : .collapsed
        bring.visibility = canImport ? .visible : .collapsed
        buttons.visibility = canCreate || canImport ? .visible : .collapsed
        fit()
    }

    private func fit() {
        let isWide = view.actualWidth >= 420
        buttons.orientation = isWide ? .horizontal : .vertical
    }
}
