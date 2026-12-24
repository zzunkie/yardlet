import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class SchedulesPane {
    let view = Grid()
    var onOpenTask: (UUID) -> Void = { _ in }
    private let source: ScheduleSource
    private let log: QAEventLog
    private let list = StackPanel()
    private let page = StackPanel()
    private var selection: UUID?
    private var expanded: Set<ScheduleListSections.Section> = []
    private var generation = 0
    private var shown: String?
    private var editor: ScheduleEditorDialog?
    private var importPane: ScheduleImportPane?
    private var create = Button()
    private var clock: Task<Void, Never>?

    private static let rowHeight: Double = 44

    init(source: ScheduleSource, log: QAEventLog) {
        self.source = source
        self.log = log
        SidebarStyle.columns(view, [SidebarStyle.pixels(320), SidebarStyle.star])
        view.children.append(makeList())
        let pageScroller = ScrollViewer()
        pageScroller.verticalScrollBarVisibility = .auto
        pageScroller.horizontalScrollBarVisibility = .disabled
        page.spacing = 18
        page.maxWidth = 760
        page.padding = Thickness(left: 32, top: 26, right: 32, bottom: 26)
        page.horizontalAlignment = .stretch
        pageScroller.content = page
        try? Grid.setColumn(pageScroller, 1)
        view.children.append(pageScroller)
    }

    func show() {
        shown = nil
        follow()
        guard source.needsClock, clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                let left = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                try? await Task.sleep(for: .seconds(left + 0.05))
                guard !Task.isCancelled, let self else { return }
                self.follow()
            }
        }
    }

    func hide() {
        generation += 1
        clock?.cancel()
        clock = nil
    }

    func select(_ id: UUID) {
        selection = id
        shown = nil
        follow()
    }

    private func makeList() -> FrameworkElement {
        let frame = Border()
        frame.borderBrush = WindowsTheme.separator.brush
        frame.borderThickness = Thickness(left: 0, top: 0, right: 1, bottom: 0)
        let column = Grid()
        for height in [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star] {
            let row = RowDefinition()
            row.height = height
            column.rowDefinitions.append(row)
        }
        let title = TextBlock()
        title.text = L10n.string("Scheduled tasks")
        title.fontSize = 20
        title.fontWeight = UWP.FontWeight(weight: 600)
        title.foreground = WindowsTheme.text.brush
        title.margin = Thickness(left: 16, top: 20, right: 16, bottom: 10)
        column.children.append(title)
        create = Self.action("\u{E710}", L10n.string("New scheduled task")) { [weak self] in self?.openEditor(for: nil) }
        try? Grid.setRow(create, 1)
        column.children.append(create)
        if let makeImport = source.makeImport {
            let bring = Self.action("\u{E8B6}", L10n.string("Import Schedules from Other Apps…")) { [weak self] in
                guard let self else { return }
                let pane = self.importPane ?? makeImport()
                self.importPane = pane
                pane.present(over: self.view)
            }
            bring.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 6)
            try? Grid.setRow(bring, 2)
            column.children.append(bring)
        }
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        list.padding = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 12)
        list.spacing = 1
        try? AutomationProperties.setName(list, L10n.string("Scheduled tasks"))
        scroller.content = list
        try? Grid.setRow(scroller, 3)
        column.children.append(scroller)
        frame.child = column
        return frame
    }

    private static func action(_ glyph: String, _ title: String, perform: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        SidebarStyle.stylePlain(button)
        button.margin = Thickness(left: SidebarStyle.rowInset, top: 0, right: SidebarStyle.rowInset, bottom: 0)
        button.height = SidebarStyle.rowHeight
        button.content = actionLine(glyph, title)
        try? AutomationProperties.setName(button, title)
        button.click.addHandler { _, _ in perform() }
        return button
    }

    private static func actionLine(_ glyph: String, _ title: String) -> FrameworkElement {
        let line = Grid()
        SidebarStyle.columns(line, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star])
        let mark = SidebarStyle.glyph(glyph, size: 12, color: WindowsTheme.secondaryText)
        mark.horizontalAlignment = .center
        line.children.append(mark)
        let words = SidebarStyle.label(title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text)
        try? Grid.setColumn(words, 1)
        line.children.append(words)
        return line
    }

    private func follow() {
        generation += 1
        let current = generation
        let state = withObservationTracking { source.read() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        let schedules = state.schedules, canEdit = state.canEdit && source.editor != nil
        if state.note == nil, let selection, !schedules.contains(where: { $0.id == selection }) { self.selection = nil }
        if selection == nil { selection = ScheduleListSections(schedules, nextRun: source.nextRun).all.first?.id }
        let signature = "\(schedules)|\(state.starting)|\(state.now.timeIntervalSince1970)|\(state.jobs.map(\.id))"
            + "|\(selection?.uuidString ?? "")|\(expanded.map { "\($0)" }.sorted())|\(state.marks)"
            + "|\(state.note ?? "")|\(state.problem ?? "")|\(state.canEdit)"
        guard signature != shown else { return }
        shown = signature
        create.visibility = canEdit ? .visible : .collapsed
        drawList(state)
        drawPage(schedules.first { $0.id == selection }, state)
    }

    private func drawList(_ state: ScheduleSource.State) {
        let schedules = state.schedules, starting = state.starting, now = state.now, jobs = state.jobs
        let calendar = source.calendar()
        let sections = ScheduleListSections(schedules, nextRun: source.nextRun)
        let titles = source.titles(schedules)
        list.children.clear()
        if let note = state.note {
            list.children.append(Self.emptyLine(note))
        } else if schedules.isEmpty, jobs.isEmpty {
            list.children.append(Self.emptyLine(L10n.string("No scheduled tasks.")))
        } else if sections.upcoming.isEmpty, jobs.isEmpty {
            list.children.append(Self.emptyLine(L10n.string("No scheduled task will run.")))
        }
        let days = sections.upcomingByDay(now: now, calendar: calendar)
        for (index, group) in days.enumerated() {
            list.children.append(Self.groupHeader(ScheduleText.title(of: group.day), isFirst: index == 0))
            for entry in group.entries {
                list.children.append(row(entry, state, titles: titles))
            }
        }
        if !jobs.isEmpty {
            list.children.append(Self.groupHeader(L10n.string("Session schedules"), isFirst: days.isEmpty))
            let ordered = jobs.sorted {
                ($0.job.nextRun(after: now)?.date ?? .distantFuture) < ($1.job.nextRun(after: now)?.date ?? .distantFuture)
            }
            for item in ordered { list.children.append(sessionJobRow(item, now: now)) }
        }
        for section in [ScheduleListSections.Section.off, .finished] where !sections[section].isEmpty {
            list.children.append(foldHeader(section, count: sections[section].count, canEdit: state.canEdit))
            guard expanded.contains(section) else { continue }
            for entry in sections[section] {
                list.children.append(row(entry, state, titles: titles))
            }
        }
        log.write("scheduled tasks: \(sections.upcoming.count) upcoming, \(sections.off.count) off, "
                  + "\(sections.finished.count) completed, \(jobs.count) session")
    }

    private static func emptyLine(_ words: String) -> TextBlock {
        let line = SidebarStyle.label(words, size: 12, color: WindowsTheme.secondaryText)
        line.textWrapping = .wrap
        line.margin = Thickness(left: SidebarStyle.labelLeading, top: 4, right: 8, bottom: 8)
        return line
    }

    private static func groupHeader(_ title: String, isFirst: Bool) -> FrameworkElement {
        let header = SidebarStyle.label(title, size: SidebarStyle.labelFontSize, color: WindowsTheme.secondaryText)
        header.height = SidebarStyle.secondaryLineHeight
        header.verticalAlignment = .center
        header.padding = Thickness(left: 0, top: 7, right: 0, bottom: 0)
        header.margin = Thickness(left: SidebarStyle.labelLeading - SidebarStyle.rowInset, top: isFirst ? 0 : 8,
                                  right: 8, bottom: 0)
        return header
    }

    private func foldHeader(_ section: ScheduleListSections.Section, count: Int, canEdit: Bool) -> FrameworkElement {
        let isOpen = expanded.contains(section)
        let button = Button()
        SidebarStyle.stylePlain(button)
        button.height = SidebarStyle.secondaryLineHeight
        button.margin = Thickness(left: 0, top: 8, right: 0, bottom: 0)
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 6
        let title = section == .off ? L10n.string("Off scheduled tasks group")
            : L10n.string("Completed scheduled tasks group")
        line.children.append(SidebarStyle.label(title, size: SidebarStyle.labelFontSize, color: WindowsTheme.secondaryText))
        line.children.append(SidebarStyle.label("\(count)", size: SidebarStyle.labelFontSize, color: WindowsTheme.tertiaryText))
        line.children.append(SidebarStyle.glyph(isOpen ? "\u{E70D}" : "\u{E76C}", size: 8, color: WindowsTheme.secondaryText))
        line.margin = Thickness(left: SidebarStyle.labelLeading - SidebarStyle.rowInset, top: 0, right: 0, bottom: 0)
        button.content = line
        try? AutomationProperties.setName(button, "\(title), \(count), "
            + (isOpen ? L10n.string("Expanded") : L10n.string("Collapsed")))
        button.click.addHandler { [weak self] _, _ in
            guard let self else { return }
            if self.expanded.contains(section) { self.expanded.remove(section) } else { self.expanded.insert(section) }
            self.shown = nil
            self.follow()
        }
        if section == .finished, canEdit {
            let menu = MenuFlyout()
            menu.items.append(TaskActions.item(L10n.string("Delete All…")) { [weak self] in self?.confirmDeleteCompleted() })
            button.contextFlyout = menu
        }
        return button
    }

    private func row(_ entry: ScheduleListSections.Entry, _ state: ScheduleSource.State,
                     titles: [UUID: String]) -> FrameworkElement {
        let schedule = entry.schedule, now = state.now
        let isStarting = state.starting.contains(schedule.id)
        let calendar = source.calendar()
        let status = ScheduleText.row(schedule, nextRun: entry.nextRun, isStarting: isStarting, now: now, calendar: calendar)
        let shown = ScheduleText.listRow(schedule, nextRun: entry.nextRun, isStarting: isStarting, now: now,
                                         calendar: calendar)
        let destination = schedule.destination
        let continued = destination.mode == .continueTask ? destination.targetTaskID.flatMap { titles[$0] } : nil
        let quiet = !schedule.isEnabled

        let button = Button()
        SidebarStyle.stylePlain(button)
        button.height = Self.rowHeight
        button.padding = Thickness(left: 0, top: 0, right: SidebarStyle.rowTrailingPadding, bottom: 0)
        button.horizontalContentAlignment = .stretch
        if schedule.id == selection {
            button.background = WindowsTheme.selectedFill.brush
            _ = button.resources?.insert("ButtonBackground", WindowsTheme.selectedFill.brush)
            _ = button.resources?.insert("ButtonBackgroundPointerOver", WindowsTheme.selectedFill.brush)
        }
        let grid = Grid()
        SidebarStyle.columns(grid, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star])
        if let icon = HarnessIcon.element(for: destination.harness) {
            icon.opacity = quiet ? 0.5 : 1
            icon.horizontalAlignment = .center
            icon.verticalAlignment = .center
            grid.children.append(icon)
        }
        let lines = StackPanel()
        lines.spacing = 1
        lines.verticalAlignment = .center
        let top = Grid()
        SidebarStyle.columns(top, [SidebarStyle.star, SidebarStyle.auto])
        top.columnSpacing = 6
        let name = SidebarStyle.label(schedule.name, size: SidebarStyle.titleFontSize,
                                      color: quiet ? WindowsTheme.secondaryText : WindowsTheme.text)
        top.children.append(name)
        if isStarting {
            let ring = ProgressRing()
            ring.isActive = true
            ring.width = 12
            ring.height = 12
            try? Grid.setColumn(ring, 1)
            top.children.append(ring)
        } else if let time = shown.time {
            let words = SidebarStyle.label(time, size: 11, color: WindowsTheme.secondaryText)
            try? Grid.setColumn(words, 1)
            top.children.append(words)
        }
        lines.children.append(top)
        let bottom = StackPanel()
        bottom.orientation = .horizontal
        bottom.spacing = 4
        if let mark = Self.stateMark(schedule) { bottom.children.append(mark) }
        bottom.children.append(SidebarStyle.label(shown.line ?? status, size: 11, color: WindowsTheme.secondaryText))
        if destination.mode == .continueTask {
            bottom.children.append(SidebarStyle.glyph("\u{E7A7}", size: 9, color: WindowsTheme.secondaryText))
            if let continued {
                bottom.children.append(SidebarStyle.label(continued, size: 11, color: WindowsTheme.secondaryText))
            }
        }
        lines.children.append(bottom)
        try? Grid.setColumn(lines, 1)
        grid.children.append(lines)
        button.content = grid

        let eachRun = ScheduledTaskDetailProjection.eachRun(schedule, continuedTask: continued)
        try? AutomationProperties.setName(button, schedule.name)
        try? AutomationProperties.setHelpText(button, "\(destination.harness.displayName), \(status), \(eachRun)")
        try? ToolTipService.setToolTip(button, [schedule.name, ScheduleText.summary(schedule.trigger, calendar: calendar), status, eachRun]
            .joined(separator: "\n"))
        button.click.addHandler { [weak self] _, _ in self?.select(schedule.id) }
        button.contextFlyout = menu(for: schedule, isStarting: isStarting, canEdit: state.canEdit)
        return button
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

    private func sessionJobRow(_ item: ScheduledSessionJob, now: Date) -> FrameworkElement {
        let button = Button()
        SidebarStyle.stylePlain(button)
        button.height = Self.rowHeight
        button.horizontalContentAlignment = .stretch
        let grid = Grid()
        SidebarStyle.columns(grid, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star])
        let mark = SidebarStyle.glyph("\u{E823}", size: 12, color: WindowsTheme.secondaryText)
        mark.horizontalAlignment = .center
        grid.children.append(mark)
        let lines = StackPanel()
        lines.spacing = 1
        lines.verticalAlignment = .center
        lines.children.append(SidebarStyle.label(SessionJobText.title(item.job), size: SidebarStyle.titleFontSize,
                                                 color: WindowsTheme.text))
        lines.children.append(SidebarStyle.label(
            [SessionJobText.schedule(item.job), item.session.title].joined(separator: " · "), size: 11,
            color: WindowsTheme.secondaryText))
        try? Grid.setColumn(lines, 1)
        grid.children.append(lines)
        button.content = grid
        try? AutomationProperties.setName(button, SessionJobText.title(item.job))
        try? ToolTipService.setToolTip(button, SessionJobText.detail(item.job, now: now))
        button.click.addHandler { [weak self] _, _ in self?.onOpenTask(item.session.id) }
        return button
    }

    private func menu(for schedule: ScheduledTask, isStarting: Bool, canEdit: Bool) -> MenuFlyout {
        let menu = MenuFlyout()
        let run = TaskActions.item(L10n.string("Run now")) { [weak self] in self?.runNow(schedule.id) }
        run.isEnabled = !isStarting
        menu.items.append(run)
        if schedule.isEnabled {
            menu.items.append(TaskActions.item(L10n.string("Pause")) { [weak self] in self?.setEnabled(schedule.id, false) })
        } else if schedule.canResume {
            menu.items.append(TaskActions.item(L10n.string("Resume")) { [weak self] in self?.setEnabled(schedule.id, true) })
        }
        guard canEdit else { return menu }
        if source.editor != nil {
            menu.items.append(TaskActions.item(L10n.string("Edit…")) { [weak self] in self?.openEditor(for: schedule.id) })
        }
        menu.items.append(MenuFlyoutSeparator())
        menu.items.append(TaskActions.item(L10n.string("Delete…")) { [weak self] in self?.confirmDelete(schedule) })
        return menu
    }

    private func drawPage(_ schedule: ScheduledTask?, _ state: ScheduleSource.State) {
        let now = state.now
        page.children.clear()
        if let problem = state.problem {
            let line = ConversationStyle.text(problem, size: 12, selectable: false)
            line.foreground = SidebarStyle.orange.brush
            page.children.append(line)
        }
        guard let schedule else {
            let words = StackPanel()
            words.spacing = 8
            words.margin = Thickness(left: 0, top: 80, right: 0, bottom: 0)
            words.horizontalAlignment = .center
            let title = ConversationStyle.text(
                L10n.string(state.schedules.isEmpty ? "No scheduled tasks." : "Choose a scheduled task."), size: 15, tone: .secondary,
                                               selectable: false)
            title.horizontalAlignment = .center
            words.children.append(title)
            let note = ConversationStyle.text(L10n.string(
                "Yardlet starts a scheduled task while it is open. A run missed while it was closed runs once when it opens again."),
                size: 12, tone: .secondary, selectable: false)
            note.horizontalAlignment = .center
            note.textAlignment = .center
            note.maxWidth = 420
            words.children.append(note)
            page.children.append(words)
            return
        }
        let calendar = source.calendar()
        let nextRun = source.nextRun(schedule)
        page.children.append(header(schedule, nextRun: nextRun, state, calendar: calendar))
        if let notice = ScheduledTaskDetailProjection.notice(for: schedule) { page.children.append(Self.noticeView(notice)) }
        let rows = ScheduledTaskDetailProjection.rows(for: schedule, context: source.context(), nextRun: nextRun,
                                                      now: now, calendar: calendar)
        page.children.append(Self.detailCard(rows))
        page.children.append(Self.promptCard(schedule.prompt))
        page.children.append(history(schedule, now: now, calendar: calendar))
    }

    private func header(_ schedule: ScheduledTask, nextRun: Date?, _ state: ScheduleSource.State,
                        calendar: Calendar) -> FrameworkElement {
        let isStarting = state.starting.contains(schedule.id)
        let bar = StackPanel()
        bar.spacing = 12
        let words = StackPanel()
        words.spacing = 5
        let name = ConversationStyle.text(schedule.name, size: 20)
        name.fontWeight = UWP.FontWeight(weight: 600)
        name.maxLines = 2
        words.children.append(name)
        words.children.append(ConversationStyle.text(
            ScheduledTaskDetailProjection.subtitle(schedule, nextRun: nextRun, isStarting: isStarting, now: state.now,
                                                   calendar: calendar),
            size: 13, tone: .secondary))
        bar.children.append(words)
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        let run = Button()
        let runLine = StackPanel()
        runLine.orientation = .horizontal
        runLine.spacing = 6
        runLine.children.append(SidebarStyle.glyph("\u{E768}", size: 11, color: WindowsTheme.text))
        runLine.children.append(SidebarStyle.label(L10n.string("Run now"), size: 13, color: WindowsTheme.text))
        run.content = runLine
        try? AutomationProperties.setName(run, L10n.string("Run now"))
        run.isEnabled = !isStarting
        run.click.addHandler { [weak self] _, _ in self?.runNow(schedule.id) }
        buttons.children.append(run)
        if schedule.isEnabled {
            buttons.children.append(Self.button(L10n.string("Pause")) { [weak self] in self?.setEnabled(schedule.id, false) })
        } else if schedule.canResume {
            buttons.children.append(Self.button(L10n.string("Resume")) { [weak self] in self?.setEnabled(schedule.id, true) })
        }
        bar.children.append(buttons)
        guard state.canEdit else { return bar }
        if source.editor != nil {
            buttons.children.append(Self.button(L10n.string("Edit…")) { [weak self] in self?.openEditor(for: schedule.id) })
        }
        let more = Button()
        more.content = SidebarStyle.glyph("\u{E712}", size: 12, color: WindowsTheme.text)
        try? AutomationProperties.setName(more, L10n.string("More"))
        let flyout = MenuFlyout()
        flyout.items.append(TaskActions.item(L10n.string("Delete…")) { [weak self] in self?.confirmDelete(schedule) })
        more.flyout = flyout
        buttons.children.append(more)
        return bar
    }

    private static func button(_ title: String, action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = title
        button.click.addHandler { _, _ in action() }
        return button
    }

    private static func noticeView(_ notice: ScheduledTaskDetailProjection.Notice) -> FrameworkElement {
        let box = Border()
        box.background = WindowsTheme.subtleFill.brush
        box.cornerRadius = CornerRadius(topLeft: 10, topRight: 10, bottomRight: 10, bottomLeft: 10)
        box.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        let line = Grid()
        line.columnSpacing = 8
        SidebarStyle.columns(line, [SidebarStyle.auto, SidebarStyle.star])
        let mark = notice.kind == .stopped
            ? SidebarStyle.glyph("\u{E7BA}", size: 13, color: SidebarStyle.orange)
            : SidebarStyle.glyph("\u{E896}", size: 13, color: WindowsTheme.secondaryText)
        mark.verticalAlignment = .top
        line.children.append(mark)
        let words = ConversationStyle.text(notice.text, size: 13, tone: .secondary)
        try? Grid.setColumn(words, 1)
        line.children.append(words)
        box.child = line
        return box
    }

    private static func card() -> Border {
        let card = Border()
        card.background = WindowsTheme.elevated.brush
        card.borderBrush = WindowsTheme.separator.brush
        card.borderThickness = Thickness(left: 1, top: 1, right: 1, bottom: 1)
        card.cornerRadius = CornerRadius(topLeft: 10, topRight: 10, bottomRight: 10, bottomLeft: 10)
        return card
    }

    private static func detailCard(_ rows: [ScheduledTaskDetailProjection.Row]) -> FrameworkElement {
        let card = Self.card()
        let stack = StackPanel()
        for (index, row) in rows.enumerated() {
            let line = Grid()
            line.columnSpacing = 12
            line.padding = Thickness(left: 14, top: 8, right: 14, bottom: 8)
            SidebarStyle.columns(line, [SidebarStyle.pixels(120), SidebarStyle.star])
            line.children.append(ConversationStyle.text(row.title, size: 13, tone: .secondary, selectable: false))
            let value = ConversationStyle.text(row.value, size: 13)
            try? Grid.setColumn(value, 1)
            line.children.append(value)
            stack.children.append(line)
            if index < rows.count - 1 {
                let divider = Border()
                divider.height = 1
                divider.background = WindowsTheme.separator.brush
                divider.margin = Thickness(left: 14, top: 0, right: 0, bottom: 0)
                stack.children.append(divider)
            }
        }
        card.child = stack
        return card
    }

    private static func promptCard(_ prompt: String) -> FrameworkElement {
        let stack = StackPanel()
        stack.spacing = 8
        let title = ConversationStyle.text(L10n.string("Instructions"), size: 12, tone: .secondary, selectable: false)
        title.fontWeight = UWP.FontWeight(weight: 600)
        stack.children.append(title)
        let card = Self.card()
        card.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        let words = ConversationStyle.text(prompt, size: 13)
        words.maxLines = 12
        card.child = words
        stack.children.append(card)
        return stack
    }

    private func history(_ schedule: ScheduledTask, now: Date, calendar: Calendar) -> FrameworkElement {
        let stack = StackPanel()
        stack.spacing = 8
        let title = ConversationStyle.text(L10n.string("Runs"), size: 12, tone: .secondary, selectable: false)
        title.fontWeight = UWP.FontWeight(weight: 600)
        stack.children.append(title)
        let rows = ScheduledRunRow.rows(for: schedule, task: source.context().task)
        guard !rows.isEmpty else {
            stack.children.append(ConversationStyle.text(L10n.string("No runs yet."), size: 13, tone: .secondary,
                                                         selectable: false))
            return stack
        }
        for group in ScheduledRunRow.groups(rows, now: now, calendar: calendar) {
            let heading = ConversationStyle.text(group.title, size: 12, tone: .secondary, selectable: false)
            heading.margin = Thickness(left: 2, top: 6, right: 0, bottom: 0)
            stack.children.append(heading)
            let card = Self.card()
            let lines = StackPanel()
            for (index, row) in group.rows.enumerated() {
                lines.children.append(runRow(row, now: now, calendar: calendar))
                if index < group.rows.count - 1 {
                    let divider = Border()
                    divider.height = 1
                    divider.background = WindowsTheme.separator.brush
                    divider.margin = Thickness(left: 14, top: 0, right: 0, bottom: 0)
                    lines.children.append(divider)
                }
            }
            card.child = lines
            stack.children.append(card)
        }
        return stack
    }

    private func runRow(_ row: ScheduledRunRow, now: Date, calendar: Calendar) -> FrameworkElement {
        let line = Grid()
        line.columnSpacing = 10
        line.padding = Thickness(left: 14, top: 8, right: 14, bottom: 8)
        SidebarStyle.columns(line, [SidebarStyle.pixels(8), SidebarStyle.auto, SidebarStyle.star])
        if row.isUnread {
            let dot = Ellipse()
            dot.width = 6
            dot.height = 6
            dot.fill = WindowsTheme.accent.brush
            dot.verticalAlignment = .center
            line.children.append(dot)
        }
        let time = ConversationStyle.text(ScheduleText.moment(row.at, relativeTo: now, calendar: calendar), size: 13,
                                          tone: .secondary, selectable: false)
        try? Grid.setColumn(time, 1)
        line.children.append(time)
        let words = StackPanel()
        words.spacing = 2
        words.children.append(ConversationStyle.text(row.title ?? row.stateText, size: 13, selectable: false))
        if !row.detailText.isEmpty {
            words.children.append(ConversationStyle.text(row.detailText, size: 12, tone: .secondary, selectable: false))
        }
        try? Grid.setColumn(words, 2)
        line.children.append(words)
        guard let taskID = row.taskID else { return line }
        let button = Button()
        SidebarStyle.stylePlain(button)
        button.cornerRadius = CornerRadius(topLeft: 0, topRight: 0, bottomRight: 0, bottomLeft: 0)
        button.padding = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        button.horizontalContentAlignment = .stretch
        button.content = line
        try? AutomationProperties.setName(button, L10n.string("Open task") + ", " + (row.title ?? row.stateText))
        button.click.addHandler { [weak self] _, _ in self?.onOpenTask(taskID) }
        return button
    }

    private func runNow(_ id: UUID) {
        log.write("scheduled task: run now")
        source.runNow(id)
    }

    private func setEnabled(_ id: UUID, _ enabled: Bool) {
        log.write("scheduled task: \(enabled ? "resumed" : "paused")")
        source.setEnabled(id, enabled)
    }

    private func openEditor(for id: UUID?) {
        guard let editor = source.editor?(id, { [weak self] in self?.select($0) }) else { return }
        self.editor = editor
        editor.onClose = { [weak self] in self?.editor = nil }
        editor.show(in: view.xamlRoot, theme: view.actualTheme)
    }

    private func confirmDelete(_ schedule: ScheduledTask) {
        let dialog = ContentDialog()
        dialog.title = L10n.string("Delete scheduled task?")
        dialog.content = L10n.format(
            "“%@” will not run again. The tasks its runs started stay in the sidebar.", schedule.name)
        dialog.primaryButtonText = L10n.string("Delete")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.xamlRoot = view.xamlRoot
        dialog.requestedTheme = view.actualTheme
        Task { [weak self] in
            guard let result = try? await dialog.showAsync()?.get(), result == .primary, let self else { return }
            self.source.delete([schedule.id], false)
            self.log.write("scheduled task: deleted")
        }
    }

    private func confirmDeleteCompleted() {
        let ids = completed
        guard !ids.isEmpty else { return }
        let dialog = ContentDialog()
        dialog.title = L10n.format("Delete %lld completed scheduled tasks?", Int64(ids.count))
        dialog.content = L10n.string("They ran once and will not run again. The tasks their runs started stay in the sidebar.")
        dialog.primaryButtonText = L10n.string("Delete")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.xamlRoot = view.xamlRoot
        dialog.requestedTheme = view.actualTheme
        Task { [weak self] in
            guard let result = try? await dialog.showAsync()?.get(), result == .primary, let self else { return }
            let left = ids.intersection(self.completed)
            if !left.isEmpty { self.source.delete(left, true) }
        }
    }

    private var completed: Set<UUID> {
        Set(source.read().schedules.filter { ScheduleListSections.section(of: $0) == .finished }.map(\.id))
    }
}
