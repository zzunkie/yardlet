import Foundation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class ScheduleEditorDialog {
    var onSaved: (UUID) -> Void = { _ in }
    var onClose: () -> Void = {}
    private let desk: any ScheduleEditorDesk
    private let existing: ScheduledTask?
    private let log: QAEventLog
    private var draft: ScheduleDraft
    private let dialog = ContentDialog()
    private let name = TextBox()
    private let prompt = TextBox()
    private let whenPanel = StackPanel()
    private let nextRun = TextBlock()
    private let eachPanel = StackPanel()
    private let problem = TextBlock()
    private let question = Border()
    private var isSaving = false
    private var failure: String?
    private var offered: Offered?

    private struct Offered: Equatable {
        var harnesses: [ScheduleRunChoices.Option]
        var worktree: Bool
        var harness: HarnessKind?
        var startsInNewWorktree: Bool
    }

    private var calendar: Calendar { desk.calendar }

    init(desk: any ScheduleEditorDesk, draft: ScheduleDraft, existing: ScheduledTask?, log: QAEventLog) {
        self.desk = desk
        self.draft = draft
        self.existing = existing
        self.log = log
        dialog.title = existing == nil ? L10n.string("New scheduled task") : L10n.string("Edit scheduled task")
        dialog.primaryButtonText = existing == nil ? L10n.string("Create") : L10n.string("Save")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.content = makeContent()
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            args?.cancel = true
            self?.save(confirmed: false)
        }
        desk.rows.onPick = { [weak self] picks in
            guard let self else { return }
            self.draft.accountID = picks.accountID
            self.draft.modelChoice = picks.modelChoice
            self.draft.browserProfile = picks.browserProfile
            self.changed()
        }
        desk.onChange = { [weak self] in self?.check() }
        desk.onFound = { [weak self] found in
            guard let self else { return }
            if let harness = found.harness { self.draft.harness = harness }
            if let starts = found.startsInNewWorktree { self.draft.startsInNewWorktree = starts }
            if self.offered != self.offeredNow { self.redrawEach() } else { self.check() }
        }
        redrawWhen()
        redrawEach()
        check()
    }

    func show(in root: XamlRoot?, theme: ElementTheme) {
        dialog.xamlRoot = root
        dialog.requestedTheme = theme
        log.write("schedule editor: shown")
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.dialog.showAsync()?.get()
            self.desk.rows.close()
            self.onClose()
            self.log.write("schedule editor: closed")
        }
    }

    private func save(confirmed: Bool) {
        draft.name = name.text
        draft.prompt = prompt.text
        guard !isSaving, problemText() == nil, desk.isReady(picks, mode: draft.mode) else { return }
        isSaving = true
        changed()
        let schedule = draft.schedule(
            projects: desk.projects, existing: existing, now: desk.now(), calendar: calendar,
            targetHarness: draft.mode == .continueTask ? targetTask?.harness : nil)
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.desk.save(schedule, confirmed: confirmed)
            self.isSaving = false
            switch outcome {
            case let .saved(id):
                self.log.write("scheduled task: \(self.existing == nil ? "created" : "saved") \(schedule.trigger)")
                try? self.dialog.hide()
                self.onSaved(id)
            case let .asks(confirmation):
                self.question.child = ScheduleRunChoices.question(confirmation) { [weak self] accepts in
                    self?.question.child = nil
                    if accepts { self?.save(confirmed: true) }
                }
            case let .failed(reason):
                self.failure = reason
            }
            self.check()
        }
    }

    private func changed() {
        failure = nil
        question.child = nil
        check()
    }

    private func makeContent() -> UIElement {
        let scroller = ScrollViewer()
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        scroller.maxHeight = 560
        let stack = StackPanel()
        stack.spacing = 10
        stack.width = 480
        stack.padding = Thickness(left: 0, top: 0, right: 12, bottom: 0)

        stack.children.append(Self.caption(L10n.string("Name")))
        name.text = draft.name
        try? AutomationProperties.setName(name, L10n.string("Name"))
        name.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.draft.name = self.name.text
        }
        stack.children.append(name)

        stack.children.append(Self.caption(L10n.string("Instructions")))
        prompt.text = draft.prompt
        prompt.acceptsReturn = true
        prompt.textWrapping = .wrap
        prompt.minHeight = 96
        prompt.maxHeight = 220
        try? AutomationProperties.setName(prompt, L10n.string("Instructions"))
        prompt.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.draft.prompt = self.prompt.text
            self.changed()
        }
        stack.children.append(prompt)

        stack.children.append(Self.caption(L10n.string("Schedule")))
        let kinds = ScheduleDraft.Kind.allCases.map { (value: $0.rawValue, title: $0.title) }
        stack.children.append(SettingsGroup.choice(named: L10n.string("Schedule"), options: kinds,
                                                   selected: draft.kind.rawValue) { [weak self] value in
            guard let self, let kind = ScheduleDraft.Kind(rawValue: value) else { return }
            self.draft.kind = kind
            self.redrawWhen()
        })
        whenPanel.spacing = 8
        stack.children.append(whenPanel)
        nextRun.fontSize = 12
        nextRun.foreground = WindowsTheme.secondaryText.brush
        nextRun.textWrapping = .wrap
        stack.children.append(nextRun)

        stack.children.append(Self.caption(L10n.string("Each run")))
        let newTask = RadioButton()
        newTask.content = L10n.string("New task each time")
        newTask.groupName = "schedule-each-run"
        newTask.isChecked = draft.mode == .newTask
        newTask.checked.addHandler { [weak self] _, _ in
            self?.draft.mode = .newTask
            self?.redrawEach()
        }
        let continueTask = RadioButton()
        continueTask.content = L10n.string("Continue a task")
        continueTask.groupName = "schedule-each-run"
        continueTask.isChecked = draft.mode == .continueTask
        continueTask.checked.addHandler { [weak self] _, _ in
            self?.draft.mode = .continueTask
            self?.redrawEach()
        }
        let modes = StackPanel()
        modes.orientation = .horizontal
        modes.spacing = 16
        modes.children.append(newTask)
        modes.children.append(continueTask)
        stack.children.append(modes)
        eachPanel.spacing = 8
        stack.children.append(eachPanel)

        let note = SettingsGroup.text(L10n.string("Yardlet runs scheduled tasks only while it is open."))
        note.margin = Thickness(left: 0, top: 6, right: 0, bottom: 0)
        stack.children.append(note)
        problem.fontSize = 12
        problem.textWrapping = .wrap
        problem.foreground = SidebarStyle.orange.brush
        stack.children.append(question)
        stack.children.append(problem)
        scroller.content = stack
        return scroller
    }

    private static func caption(_ words: String) -> TextBlock {
        let caption = SettingsGroup.text(words, isTitle: true)
        caption.margin = Thickness(left: 0, top: 4, right: 0, bottom: 0)
        return caption
    }

    static func row(_ label: String, _ control: FrameworkElement) -> Grid {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.pixels(96), SidebarStyle.star])
        let words = SettingsGroup.text(label)
        words.verticalAlignment = .center
        row.children.append(words)
        control.horizontalAlignment = .left
        try? Grid.setColumn(control, 1)
        row.children.append(control)
        return row
    }

    private func redrawWhen() {
        whenPanel.children.clear()
        switch draft.kind {
        case .daily, .weekly:
            for timeRow in draft.timeRows { whenPanel.children.append(timeLine(timeRow)) }
            let add = SettingsGroup.button(L10n.string("Add time")) { [weak self] in
                self?.draft.addTime()
                self?.redrawWhen()
            }
            add.isEnabled = draft.nextTime != nil
            whenPanel.children.append(add)
            if draft.kind == .weekly {
                whenPanel.children.append(dayChoices(draft.days) { [weak self] days in self?.draft.days = days })
            }
        case .interval:
            let hours = ScheduleTrigger.intervalHours.map { hours in
                (value: "\(hours)", title: hours == 1 ? L10n.string("Every hour") : L10n.format("Every %lld hours", Int64(hours)))
            }
            whenPanel.children.append(SettingsGroup.choice(named: L10n.string("Schedule"), options: hours,
                                                           selected: "\(draft.intervalHours)") { [weak self] value in
                self?.draft.intervalHours = Int(value) ?? 1
                self?.check()
            })
            whenPanel.children.append(dayChoices(draft.intervalDays) { [weak self] days in self?.draft.intervalDays = days })
        case .once:
            whenPanel.children.append(onceLine())
        }
        check()
    }

    private func timeLine(_ timeRow: ScheduleDraft.TimeRow) -> FrameworkElement {
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 6
        line.children.append(hourMinute(timeRow.time) { [weak self] time in
            self?.draft.setTime(time, of: timeRow.id)
            self?.check()
        })
        if draft.timeRows.count > 1 {
            let remove = SettingsGroup.button(L10n.string("Remove time")) { [weak self] in
                self?.draft.removeTime(timeRow.id)
                self?.redrawWhen()
            }
            line.children.append(remove)
        }
        return line
    }

    private func hourMinute(_ time: ScheduleTime, change: @escaping @MainActor (ScheduleTime) -> Void) -> FrameworkElement {
        var current = time
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 4
        let hours = (0..<24).map { (value: "\($0)", title: String(format: "%02d", $0)) }
        line.children.append(SettingsGroup.choice(named: L10n.string("Time"), options: hours,
                                                  selected: "\(time.hour)") { value in
            current = ScheduleTime(hour: Int(value) ?? 0, minute: current.minute)
            change(current)
        })
        let colon = SettingsGroup.text(":")
        colon.verticalAlignment = .center
        line.children.append(colon)
        var minutes = Array(stride(from: 0, to: 60, by: 5))
        if !minutes.contains(time.minute) { minutes.append(time.minute); minutes.sort() }
        line.children.append(SettingsGroup.choice(named: L10n.string("Time"), options: minutes.map {
            (value: "\($0)", title: String(format: "%02d", $0))
        }, selected: "\(time.minute)") { value in
            current = ScheduleTime(hour: current.hour, minute: Int(value) ?? 0)
            change(current)
        })
        return line
    }

    private func dayChoices(_ days: Set<ScheduleWeekday>,
                            change: @escaping @MainActor (Set<ScheduleWeekday>) -> Void) -> FrameworkElement {
        var chosen = days
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 2
        let symbols = calendar.shortWeekdaySymbols
        for day in ScheduleWeekday.ordered(ScheduleWeekday.everyDay, calendar: calendar) {
            let box = CheckBox()
            box.content = symbols[day.rawValue - 1]
            box.minWidth = 0
            box.isChecked = days.contains(day)
            try? AutomationProperties.setName(box, calendar.weekdaySymbols[day.rawValue - 1])
            box.click.addHandler { [weak self] sender, _ in
                guard let box = sender as? CheckBox else { return }
                if box.isChecked == true { chosen.insert(day) } else { chosen.remove(day) }
                change(chosen)
                self?.check()
            }
            line.children.append(box)
        }
        return line
    }

    private func onceLine() -> FrameworkElement {
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 8
        let today = calendar.startOfDay(for: desk.now())
        var days = (0..<60).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        let chosenDay = calendar.startOfDay(for: draft.onceAt)
        if !days.contains(chosenDay) { days.append(chosenDay); days.sort() }
        let options = days.map { day in
            (value: "\(Int(day.timeIntervalSince1970))", title: day.formatted(date: .abbreviated, time: .omitted))
        }
        line.children.append(SettingsGroup.choice(named: L10n.string("Schedule"), options: options,
                                                  selected: "\(Int(chosenDay.timeIntervalSince1970))") { [weak self] value in
            guard let self, let seconds = Double(value) else { return }
            let parts = self.calendar.dateComponents([.hour, .minute], from: self.draft.onceAt)
            let day = Date(timeIntervalSince1970: seconds)
            self.draft.onceAt = self.calendar.date(bySettingHour: parts.hour ?? 9, minute: parts.minute ?? 0, second: 0,
                                                   of: day) ?? day
            self.check()
        })
        let parts = calendar.dateComponents([.hour, .minute], from: draft.onceAt)
        line.children.append(hourMinute(ScheduleTime(hour: parts.hour ?? 9, minute: parts.minute ?? 0)) { [weak self] time in
            guard let self else { return }
            let day = self.calendar.startOfDay(for: self.draft.onceAt)
            self.draft.onceAt = self.calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day) ?? day
            self.check()
        })
        return line
    }

    private var offeredNow: Offered {
        Offered(harnesses: desk.harnesses, worktree: desk.offersWorktree(draft.place), harness: draft.harness,
                startsInNewWorktree: draft.startsInNewWorktree)
    }

    private func redrawEach() {
        offered = offeredNow
        eachPanel.children.clear()
        switch draft.mode {
        case .continueTask:
            let sessions = desk.tasks.sorted { $0.updatedAt > $1.updatedAt }.prefix(60)
            var options = sessions.map { (value: $0.id.uuidString, title: taskTitle($0)) }
            if let target = draft.targetTaskID, !options.contains(where: { $0.value == target.uuidString }),
               let session = desk.task(target) {
                options.insert((value: target.uuidString, title: taskTitle(session)), at: 0)
            }
            if draft.targetTaskID == nil { options.insert((value: "", title: L10n.string("Choose a task")), at: 0) }
            let note = SettingsGroup.text(continueNote())
            let task = SettingsGroup.choice(named: L10n.string("Task"), options: options,
                                            selected: draft.targetTaskID?.uuidString ?? "") { [weak self] value in
                guard let self else { return }
                self.draft.targetTaskID = UUID(uuidString: value)
                note.text = self.continueNote()
                self.check()
            }
            eachPanel.children.append(Self.row(L10n.string("Task"), task))
            eachPanel.children.append(note)
        case .newTask:
            var places: [(value: String, title: String)] = desk.projects.filter { !$0.isHidden }.map {
                (value: "project:" + $0.id.uuidString, title: $0.name)
            }
            if case let .folder(path) = draft.place {
                places.append((value: "folder:" + path, title: desk.folderTitle(path)))
            }
            places.append((value: "chat", title: L10n.string("Chat (no project)")))
            eachPanel.children.append(Self.row(L10n.string("Project"), SettingsGroup.choice(
                named: L10n.string("Project"), options: places, selected: Self.placeKey(draft.place)) { [weak self] value in
                guard let self else { return }
                self.draft.place = Self.place(from: value)
                self.redrawEach()
            }))
            if desk.offersWorktree(draft.place) {
                let options = [(value: "local", title: L10n.string("Local")),
                               (value: "worktree", title: L10n.string("New worktree"))]
                eachPanel.children.append(Self.row(L10n.string("Runs in"), SettingsGroup.choice(
                    named: L10n.string("Runs in"), options: options,
                    selected: draft.startsInNewWorktree ? "worktree" : "local") { [weak self] value in
                    self?.draft.startsInNewWorktree = value == "worktree"
                    self?.offered?.startsInNewWorktree = value == "worktree"
                }))
            }
            let current = draft.harness?.rawValue ?? ""
            var harnesses = desk.harnesses.map { (value: $0.value, title: $0.title) }
            if let chosen = draft.harness, !harnesses.map(\.value).contains(current) {
                harnesses.append((value: current, title: chosen.displayName))
            }
            if current.isEmpty { harnesses.insert((value: "", title: L10n.string("Choose harness")), at: 0) }
            eachPanel.children.append(Self.row(L10n.string("Harness"), SettingsGroup.choice(
                named: L10n.string("Harness"), options: harnesses, selected: current) { [weak self] value in
                guard let self else { return }
                let previous = self.draft.harness?.rawValue ?? ""
                guard value != previous else { return }
                self.draft.harness = value.isEmpty ? nil : HarnessKind(rawValue: value)
                self.draft.accountID = self.draft.harness.flatMap { self.desk.firstAccount(for: $0) }
                self.draft.modelChoice = nil
                self.offered?.harness = self.draft.harness
                self.desk.rows.show(self.picks)
                self.changed()
            }))
            desk.rows.show(picks)
            eachPanel.children.append(desk.rows.view)
        }
        check()
    }

    private var picks: ScheduleRunChoices.Picks { .init(draft, projects: desk.projects) }

    private var targetTask: SessionRecord? {
        draft.targetTaskID.flatMap { desk.task($0) }
    }

    private func taskTitle(_ session: SessionRecord) -> String {
        "\(session.title) — \(desk.projectName(session))"
    }

    private func continueNote() -> String {
        targetTask.map {
            L10n.format("Each run is sent to “%@” as its next message, with its own harness, account and model.", $0.title)
        } ?? L10n.string("Each run is sent to the task as its next message.")
    }

    private static func placeKey(_ place: ScheduleDraft.Place) -> String {
        switch place {
        case let .project(id): "project:" + id.uuidString
        case let .folder(path): "folder:" + path
        case .chat: "chat"
        }
    }

    private static func place(from key: String) -> ScheduleDraft.Place {
        if key.hasPrefix("project:"), let id = UUID(uuidString: String(key.dropFirst(8))) { return .project(id) }
        if key.hasPrefix("folder:") { return .folder(String(key.dropFirst(7))) }
        return .chat
    }

    private func problemText() -> String? {
        draft.problem(now: desk.now(), calendar: calendar)
    }

    private func check() {
        let now = desk.now()
        let issue = problemText() ?? failure
        let words = SessionTitleProjection.provisionalTitle(from: draft.prompt)
        name.placeholderText = words.isEmpty ? L10n.string("Named after the instructions") : words
        problem.text = issue ?? ""
        problem.visibility = issue == nil ? .collapsed : .visible
        dialog.isPrimaryButtonEnabled = problemText() == nil && !isSaving && desk.isReady(picks, mode: draft.mode)
        if let next = draft.nextRun(now: now, calendar: calendar) {
            nextRun.text = L10n.format("Next run %@", ScheduleText.moment(next, relativeTo: now, calendar: calendar))
            nextRun.visibility = .visible
        } else {
            nextRun.visibility = .collapsed
        }
    }
}
