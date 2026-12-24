import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class SchedulesPane {
    let view = ScrollViewer()
    let list: SidebarPage
    var onOpenTask: (UUID) -> Void = { _ in }
    private let source: ScheduleSource
    private let log: QAEventLog
    private let page = StackPanel()
    private var selection: UUID?
    private var unfolded: UUID?
    private var saved: UUID?
    private var expanded: Set<ScheduleListSections.Section> = []
    private var generation = 0
    private var shown: String?
    private var editor: ScheduleEditorDialog?
    private var importPane: ScheduleImportPane?
    private var create = Button()
    private var clock: Task<Void, Never>?
    private let rows: ScheduleListRows

    init(source: ScheduleSource, log: QAEventLog) {
        self.source = source
        self.log = log
        let doors = Doors()
        rows = ScheduleListRows(doors: .init(
            select: { doors.pane?.select($0) }, openTask: { doors.pane?.onOpenTask($0) },
            toggle: { doors.pane?.toggle($0) }, deleteCompleted: { doors.pane?.confirmDeleteCompleted() },
            menu: { doors.pane?.menu(for: $0, isStarting: $1, canEdit: $2) ?? MenuFlyout() }))
        list = SidebarPage(.schedules, title: L10n.string("Scheduled tasks"), list: rows.view)
        doors.pane = self
        list.chosenRow = { [weak self] in
            guard let self else { return nil }
            return self.rows.control(of: self.selection) ?? (self.create.visibility == .visible ? self.create : nil)
        }
        rows.onLostRow = { [weak self] in self?.list.focus() }
        makeActions()
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
        page.spacing = 18
        page.maxWidth = 760
        page.padding = Thickness(left: 32, top: 26, right: 32, bottom: 26)
        page.horizontalAlignment = .stretch
        view.content = page
    }

    private final class Doors {
        weak var pane: SchedulesPane?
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
        saved = nil
        unfolded = nil
        shown = nil
        follow()
    }

    private func selectSaved(_ id: UUID) {
        saved = id
        shown = nil
        follow()
    }

    private func makeActions() {
        create = SidebarPage.action("\u{E710}", L10n.string("New scheduled task"), weight: 500, isFilled: true) { [weak self] in
            self?.openEditor(for: nil)
        }
        create.margin = Thickness(left: SidebarStyle.rowInset, top: 4, right: SidebarStyle.rowInset, bottom: 0)
        list.head.children.append(create)
        guard source.makeImport != nil else { return }
        let title = L10n.string("Import Schedules from Other Apps…")
        let bring = SidebarPage.action("\u{E8B6}", title, color: WindowsTheme.secondaryText) { [weak self] in self?.openImport() }
        try? ToolTipService.setToolTip(bring, title)
        list.show(foot: bring)
    }

    private func openImport() {
        guard let pane = importPane ?? source.makeImport?() else { return }
        importPane = pane
        pane.present(over: view)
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
        if let saved, schedules.contains(where: { $0.id == saved }) {
            self.saved = nil
            selection = saved
            unfolded = nil
        }
        if state.note == nil, let selection, !schedules.contains(where: { $0.id == selection }) { self.selection = nil }
        if selection == nil { selection = ScheduleListSections(schedules, nextRun: source.nextRun).all.first?.id }
        if selection != unfolded, let chosen = schedules.first(where: { $0.id == selection }) {
            unfolded = chosen.id
            let section = ScheduleListSections.section(of: chosen)
            if section != .upcoming { expanded.insert(section) }
        }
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
        let sections = ScheduleListSections(state.schedules, nextRun: source.nextRun)
        rows.show(ScheduleListRows.entries(state, sections: sections, source: source, selection: selection, expanded: expanded))
        log.write("scheduled tasks: \(sections.upcoming.count) upcoming, \(sections.off.count) off, "
                  + "\(sections.finished.count) completed, \(state.jobs.count) session")
    }

    private func toggle(_ section: ScheduleListSections.Section) {
        if expanded.contains(section) { expanded.remove(section) } else { expanded.insert(section) }
        shown = nil
        follow()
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
            let detail = ConversationStyle.text(row.detailText, size: 12, tone: .secondary, selectable: false)
            detail.foreground = Self.tint(row.state).brush
            words.children.append(detail)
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

    private static func tint(_ state: ScheduledRunRow.State) -> ThemeColor {
        switch state {
        case .failed, .notStarted: SidebarStyle.red
        case .waiting: SidebarStyle.orange
        default: WindowsTheme.secondaryText
        }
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
        guard let editor = source.editor?(id, { [weak self] in self?.selectSaved($0) }) else { return }
        self.editor = editor
        editor.onClose = { [weak self] in self?.editor = nil }
        editor.show(in: view.xamlRoot)
    }

    private func confirmDelete(_ schedule: ScheduledTask) {
        let dialog = ContentDialog()
        dialog.title = L10n.string("Delete scheduled task?")
        dialog.content = L10n.format(
            "“%@” will not run again. The tasks its runs started stay in the sidebar.", schedule.name)
        dialog.primaryButtonText = L10n.string("Delete")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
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
        dialog.place(over: view.xamlRoot)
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
