import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class SchedulesPane {
    var view: ScrollViewer { page.view }
    let list: SidebarPage
    var onOpenTask: (UUID) -> Void = { _ in }
    private let source: ScheduleSource
    private let log: QAEventLog
    private let page: ScheduleDetailPage
    private var selection: UUID?
    private var unfolded: UUID?
    private var saved: UUID?
    private var expanded: Set<ScheduleListSections.Section> = []
    private var generation = 0
    private var shown: ScheduleSeen?
    private var isShown = false
    private var unseen = UnseenRedraws()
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
        page = ScheduleDetailPage(doors: .init(
            run: { doors.pane?.runNow($0) }, setEnabled: { doors.pane?.setEnabled($0, $1) },
            edit: { doors.pane?.openEditor(for: $0) }, delete: { doors.pane?.confirmDelete($0) },
            openTask: { doors.pane?.onOpenTask($0) }, create: { doors.pane?.openEditor(for: nil) },
            bring: { doors.pane?.openImport() }))
        list = SidebarPage(.schedules, title: L10n.string("Scheduled tasks"), list: rows.view)
        doors.pane = self
        list.onNearEnd = { [weak self] in self?.rows.showMore() }
        list.chosenRow = { [weak self] in
            guard let self else { return nil }
            return self.rows.control(of: self.selection) ?? (self.create.visibility == .visible ? self.create : nil)
        }
        rows.onLostRow = { [weak self] in
            guard let list = self?.list, !WindowKeyboard.waits(for: list.view, { [weak list] in list?.focus() }) else { return }
            list.focus()
        }
        makeActions()
    }

    private final class Doors {
        weak var pane: SchedulesPane?
    }

    func show() {
        isShown = true
        shown = nil
        follow()
        guard source.needsClock, clock == nil else { return }
        clock = Task { [weak self] in
            while !Task.isCancelled {
                let left = 60 - Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                try? await Task.sleep(for: .seconds(left + 0.05))
                guard !Task.isCancelled, let self else { return }
                if self.unseen.mayDraw() { self.follow() }
            }
        }
    }

    func hide() {
        isShown = false
        generation += 1
        rows.stop()
        clock?.cancel()
        clock = nil
    }

    func setPaused(_ paused: Bool) {
        if unseen.setPaused(paused), isShown { follow() }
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
        let (state, seen) = withObservationTracking {
            let state = source.read()
            choose(in: state)
            return (state, ScheduleSeen(state, source: source, selection: selection, expanded: expanded))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current, self.unseen.mayDraw() else { return }
                self.follow()
            }
        }
        guard seen != shown else { return }
        shown = seen
        let schedules = state.schedules, canEdit = state.canEdit && source.editor != nil
        create.visibility = canEdit ? .visible : .collapsed
        drawList(state)
        let schedule = schedules.first { $0.id == selection }
        let older = schedule.flatMap { state.older[$0.id] }, canChange = older == nil
        page.show(.init(
            schedule: schedule, hasSchedules: !schedules.isEmpty, isLoading: state.note != nil, problem: state.problem,
            nextRun: schedule.flatMap { source.nextRun($0) }, isStarting: selection.map(state.starting.contains) ?? false,
            canEdit: canEdit && canChange, canDelete: state.canEdit && canChange, canImport: source.makeImport != nil, now: state.now,
            calendar: source.calendar(), context: source.context(),
            older: older, elsewhere: state.elsewhere))
    }

    private func choose(in state: ScheduleSource.State) {
        let schedules = state.schedules
        if let saved, schedules.contains(where: { $0.id == saved }) {
            self.saved = nil
            selection = saved
            unfolded = nil
        }
        if state.note == nil, let selection, !schedules.contains(where: { $0.id == selection }) { self.selection = nil }
        if selection == nil { selection = ScheduleListSections(schedules, nextRun: source.nextRun).all.first?.id }
        guard selection != unfolded, let chosen = schedules.first(where: { $0.id == selection }) else { return }
        unfolded = chosen.id
        let section = ScheduleListSections.section(of: chosen)
        if section != .upcoming { expanded.insert(section) }
    }

    private func drawList(_ state: ScheduleSource.State) {
        let sections = ScheduleListSections(state.schedules, nextRun: source.nextRun)
        rows.show(ScheduleListRows.entries(state, sections: sections, source: source, selection: selection, expanded: expanded),
                  chosen: selection)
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
        menu.items.append(TaskActions.item(L10n.string("Delete…")) { [weak self] in self?.confirmDelete(schedule.id) })
        return menu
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

    private func confirmDelete(_ id: UUID) {
        guard let schedule = source.read().schedules.first(where: { $0.id == id }) else { return }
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
