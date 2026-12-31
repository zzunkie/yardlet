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
    private var start: ScheduleDraft
    private let dialog = ContentDialog()
    private lazy var leaving = DialogLeaving(dialog)
    private let scroller = ScrollViewer()
    private let name = TextBox()
    private let prompt = TextBox()
    private let whenPanel = StackPanel()
    private let nextRun = TextBlock()
    private let eachPanel = StackPanel()
    private let problem = TextBlock()
    private let question = Border()
    private var timeFields: [ScheduleTimeField] = []
    private var dateField: ScheduleDateField?
    private var days: ScheduleDayChoices?
    private var times: WrappingRow?
    private var taskPicker: ScheduleTaskPicker?
    private static let longestSave: Duration = .seconds(15)
    private var savingSince: ContinuousClock.Instant?
    private var isSaving: Bool { savingSince != nil }
    private var mustWait: Bool { savingSince.map { .now - $0 < Self.longestSave } ?? false }
    private var held: (keyboard: KeptKeyboard, promise: KeyboardPromise)?
    private var failure: String?
    private var lost: ScheduleDraft?
    private var hasLooked = false
    private var isLooking = false
    private var isClosed = false
    private var offered: Offered?
    private var hasMoved = false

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
        start = draft
        self.existing = existing
        self.log = log
        dialog.title = existing == nil ? L10n.string("New scheduled task") : L10n.string("Edit scheduled task")
        dialog.primaryButtonText = existing == nil ? L10n.string("Create") : L10n.string("Save")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .primary
        dialog.content = makeContent()
        dialog.primaryButtonClick.addHandler { [weak self] _, args in
            if self?.leaving.discards() == true { return }
            args?.cancel = true
            self?.save(confirmed: false)
        }
        start.name = name.text
        start.prompt = instructions
        leaving.hasTyped = { [weak self] in
            guard let self else { return false }
            self.takeTyped()
            return self.draft.isWritten(over: self.start)
        }
        leaving.goBack = { [weak self] in self?.check() }
        dialog.closing.addHandler { [weak self] _, args in
            guard let self else { return }
            if self.mustWait || !self.leaving.mayClose() { args?.cancel = true }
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

    func show(in root: XamlRoot?) {
        dialog.place(over: root)
        (scroller.content as? StackPanel)?.width = ContentDialog.width(480, over: root)
        _ = dialog.resources?.insert("ContentDialogMaxHeight", 840.0)
        scroller.maxHeight = root.map { min(620, max(220, Double($0.size.height) - 216)) } ?? 620
        log.write("schedule editor: shown")
        Task { [weak self] in
            guard let self else { return }
            _ = try? await self.dialog.showAsync()?.get()
            self.isClosed = true
            self.desk.rows.close()
            self.onClose()
            self.log.write("schedule editor: closed")
        }
    }

    private var instructions: String { YardletInstructionsSettings.normalizedNewlines(prompt.text) }

    private func takeTyped() {
        draft.name = name.text
        draft.prompt = instructions
        for field in timeFields { field.read() }
    }

    private func save(confirmed: Bool) {
        takeTyped()
        guard !isSaving, !isLooking, problemText() == nil, desk.isReady(picks, mode: draft.mode) else { return check() }
        savingSince = .now
        lost = nil
        changed()
        let sent = draft
        let schedule = draft.schedule(
            projects: desk.projects, existing: existing, now: desk.now(), calendar: calendar,
            targetHarness: draft.mode == .continueTask ? targetTask?.harness : nil)
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.desk.save(schedule, confirmed: confirmed)
            self.savingSince = nil
            switch outcome {
            case let .saved(id):
                self.log.write("scheduled task: \(self.existing == nil ? "created" : "saved") \(schedule.trigger)")
                self.leaving.finish()
                self.onSaved(id)
            case let .asks(confirmation):
                let asked = ScheduleRunChoices.question(confirmation) { [weak self] accepts in
                    self?.ask(nil)
                    if accepts { self?.save(confirmed: true) }
                }
                self.ask(asked.view)
                self.check()
                try? self.question.updateLayout()
                WindowKeyboard.give(to: asked.cancel)
                ScheduleRunChoices.say(confirmation, from: self.question)
                return
            case let .failed(reason):
                self.failure = reason
            case let .unreached(reason):
                self.failure = reason
                self.lost = sent
                self.hasLooked = false
            }
            self.check()
        }
    }

    private func lookForLostSave() {
        if !desk.isReached { hasLooked = false }
        guard let sent = lost, desk.isReached, !hasLooked, !isLooking, !isSaving, !isClosed else { return }
        hasLooked = true
        isLooking = true
        failure = nil
        Task { [weak self] in
            guard let self else { return }
            let outcome = await self.desk.lookForLostSave()
            self.isLooking = false
            guard !self.isClosed else { return }
            self.takeTyped()
            switch outcome {
            case let .saved(id):
                self.log.write("scheduled task: found after a lost answer")
                self.lost = nil
                if self.draft == sent {
                    self.leaving.finish()
                    return self.onSaved(id)
                }
                self.failure = L10n.string("What you typed here is not saved yet.")
            case let .failed(reason):
                self.lost = nil
                self.failure = reason
            case let .unreached(reason): self.failure = reason
            case .asks: break
            }
            self.check()
        }
    }

    private func changed() {
        failure = nil
        ask(nil)
        check()
    }

    private func ask(_ words: UIElement?) {
        question.child = words
        question.margin = Thickness(left: 0, top: words == nil ? 0 : 12, right: 0, bottom: 0)
    }

    private func makeContent() -> UIElement {
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        let stack = StackPanel()
        stack.spacing = 16
        stack.padding = Thickness(left: 0, top: 0, right: 12, bottom: 0)

        name.text = draft.name
        ConnectorSetupParts.compact(name)
        try? AutomationProperties.setName(name, L10n.string("Name"))
        name.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.draft.name = self.name.text
        }
        stack.children.append(Self.group(L10n.string("Name"), [name]))

        prompt.acceptsReturn = true
        HeldKeys.repeats(in: prompt)
        prompt.text = draft.prompt
        prompt.textWrapping = .wrap
        prompt.fontSize = 13
        prompt.minHeight = 96
        prompt.maxHeight = 220
        try? AutomationProperties.setName(prompt, L10n.string("Instructions"))
        DroppedWords.take(on: name)
        DroppedWords.take(on: prompt)
        prompt.textChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.draft.prompt = self.instructions
            self.changed()
        }
        stack.children.append(Self.group(L10n.string("Instructions"), [prompt]))

        let kinds = ScheduleDraft.Kind.allCases.map { (value: $0.rawValue, title: $0.title) }
        let kind = ChoiceSegments.make(named: L10n.string("Schedule"), options: kinds,
                                       selected: draft.kind.rawValue) { [weak self] value in
            guard let self, let kind = ScheduleDraft.Kind(rawValue: value) else { return }
            self.draft.kind = kind
            self.redrawWhen()
        }
        kind.horizontalAlignment = .left
        whenPanel.spacing = 10
        nextRun.fontSize = 12
        nextRun.foreground = WindowsTheme.secondaryText.brush
        nextRun.textWrapping = .wrap
        stack.children.append(Self.group(L10n.string("Schedule"), [kind, whenPanel, nextRun]))

        let modes = [(value: "new", title: L10n.string("New task each time")),
                     (value: "continue", title: L10n.string("Continue a task"))]
        let mode = ChoiceSegments.make(named: L10n.string("Each run"), options: modes,
                                       selected: draft.mode == .continueTask ? "continue" : "new") { [weak self] value in
            self?.draft.mode = value == "continue" ? .continueTask : .newTask
            self?.redrawEach()
        }
        mode.horizontalAlignment = .left
        eachPanel.spacing = 8
        stack.children.append(Self.group(L10n.string("Each run"), [mode, eachPanel]))

        problem.fontSize = 12
        problem.textWrapping = .wrap
        scroller.content = stack
        scroller.previewKeyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .enter, ComposerKeys.isControlDown else { return }
            args.handled = true
            self.save(confirmed: false)
        }
        let content = Grid()
        MailParts.rows(content, [SidebarStyle.star, SidebarStyle.auto, SidebarStyle.auto])
        for (row, part) in ([scroller, question, problem] as [FrameworkElement]).enumerated() {
            try? Grid.setRow(part, Int32(row))
            content.children.append(part)
        }
        return content
    }

    private static func group(_ title: String, _ parts: [FrameworkElement]) -> StackPanel {
        let group = StackPanel()
        group.spacing = 6
        group.children.append(SettingsGroup.text(title))
        let content = StackPanel()
        content.spacing = 10
        for part in parts { content.children.append(part) }
        group.children.append(content)
        return group
    }

    static func row(_ label: String, _ control: FrameworkElement) -> Grid {
        let row = Grid()
        row.columnSpacing = 12
        SidebarStyle.columns(row, [SidebarStyle.words(96, size: 12, atMost: 180), SidebarStyle.star])
        let words = SettingsGroup.text(label)
        words.verticalAlignment = .center
        words.textAlignment = .right
        row.children.append(words)
        control.horizontalAlignment = .left
        try? Grid.setColumn(control, 1)
        row.children.append(control)
        return row
    }

    private func redrawWhen() {
        whenPanel.children.clear()
        timeFields = []
        switch draft.kind {
        case .daily, .weekly:
            if draft.kind == .weekly {
                whenPanel.children.append(dayChoices(draft.days) { [weak self] days in self?.draft.days = days })
            }
            whenPanel.children.append(timeRow())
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
            showOnce()
        }
        check()
    }

    private func timeRow() -> FrameworkElement {
        let row = Grid()
        row.columnSpacing = 8
        SidebarStyle.columns(row, [SidebarStyle.auto, SidebarStyle.star])
        let label = ConversationStyle.prose(L10n.string("Time"), size: 13, selectable: false)
        label.margin = Thickness(left: 0, top: 3, right: 0, bottom: 0)
        row.children.append(label)
        let times = WrappingRow(spacing: 8)
        self.times = times
        fillTimes()
        try? Grid.setColumn(times.view, 1)
        row.children.append(times.view)
        return row
    }

    private func fillTimes(returnsKeyboard: Bool = false) {
        timeFields = []
        let words = ConversationStyle.row([ComposerParts.glyph("\u{E710}", size: 10), SidebarStyle.label(L10n.string("Add time"))])
        let add = ConversationStyle.plainButton(words, name: L10n.string("Add time")) { [weak self] in
            self?.draft.addTime()
            self?.fillTimes(returnsKeyboard: true)
            self?.check()
        }
        add.minHeight = ComposerParts.controlHeight
        add.padding = Thickness(left: 6, top: 0, right: 6, bottom: 0)
        add.margin = Thickness(left: -6, top: 0, right: 0, bottom: 0)
        add.isEnabled = draft.nextTime != nil
        add.opacity = add.isEnabled ? 1 : 0.4
        times?.fill(draft.timeRows.map(timeLine) + [add])
        guard returnsKeyboard else { return }
        try? times?.view.updateLayout()
        _ = try? add.focus(.programmatic)
    }

    private func timeLine(_ timeRow: ScheduleDraft.TimeRow) -> FrameworkElement {
        let line = StackPanel()
        line.orientation = .horizontal
        line.spacing = 4
        line.children.append(timeField(timeRow.time) { [weak self] in self?.draft.setTime($0, of: timeRow.id) })
        guard draft.timeRows.count > 1 else { return line }
        let remove = ComposerParts.iconButton("\u{ECC9}", name: L10n.string("Remove time"), size: 13,
                                              foreground: WindowsTheme.secondaryText, fill: nil, radius: 6,
                                              side: ComposerParts.controlHeight)
        remove.click.addHandler { [weak self] _, _ in
            guard let self, PressOnce.takes() else { return }
            self.draft.removeTime(timeRow.id)
            self.fillTimes(returnsKeyboard: true)
            self.check()
        }
        line.children.append(remove)
        return line
    }

    private func timeField(_ time: ScheduleTime, change: @escaping @MainActor (ScheduleTime) -> Void) -> FrameworkElement {
        let field = ScheduleTimeField(time, calendar: calendar) { [weak self] time in
            change(time)
            self?.check()
        }
        timeFields.append(field)
        return field.view
    }

    private func dayChoices(_ chosen: Set<ScheduleWeekday>,
                            change: @escaping @MainActor (Set<ScheduleWeekday>) -> Void) -> FrameworkElement {
        let choices = ScheduleDayChoices(chosen, calendar: calendar) { [weak self] days in
            change(days)
            self?.check()
        }
        days = choices
        return choices.view
    }

    private func showOnce() {
        let now: @MainActor () -> Date = { [desk] in desk.now() }
        let field = ScheduleDateField(calendar: calendar, now: now, moment: { [weak self] in self?.draft.onceAt ?? now() },
                                      pick: { [weak self] in
            self?.draft.onceAt = $0
            self?.check()
        })
        dateField = field
        whenPanel.children.append(field.view)
        let parts = calendar.dateComponents([.hour, .minute], from: draft.onceAt)
        let time = ScheduleTime(hour: parts.hour ?? 9, minute: parts.minute ?? 0)
        whenPanel.children.append(timeField(time) { [weak self] time in
            guard let self else { return }
            let day = self.calendar.startOfDay(for: self.draft.onceAt)
            self.draft.onceAt = self.calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day) ?? day
        })
    }

    private var offeredNow: Offered {
        Offered(harnesses: desk.harnesses, worktree: desk.offersWorktree(draft.place), harness: draft.harness,
                startsInNewWorktree: draft.startsInNewWorktree)
    }

    private func redrawEach() {
        offered = offeredNow
        hasMoved = false
        let held = KeptKeyboard(in: eachPanel)
        eachPanel.children.clear()
        switch draft.mode {
        case .continueTask:
            var sessions = desk.tasks.sorted { $0.updatedAt > $1.updatedAt }
            if let target = targetTask, !sessions.contains(where: { $0.id == target.id }) { sessions.insert(target, at: 0) }
            let note = SettingsGroup.text(continueNote())
            let picker = ScheduleTaskPicker(sessions.map {
                .init(id: $0.id, title: $0.title, place: desk.projectName($0), harness: $0.harness)
            }, chosen: draft.targetTaskID) { [weak self] id in
                guard let self else { return }
                self.draft.targetTaskID = id
                WholeWords.show(self.continueNote(), in: note)
                self.check()
            }
            taskPicker = picker
            eachPanel.children.append(Self.row(L10n.string("Task"), picker.view))
            eachPanel.children.append(note)
        case .newTask:
            var places: [(value: String, title: String)] = ScheduleDraft.projects(desk.projects, for: existing).map {
                (value: "project:" + $0.id.uuidString, title: $0.name)
            }
            if let destination = existing?.destination, let id = destination.projectID,
               !places.contains(where: { $0.value == Self.placeKey(.project(id)) }) {
                places.append((value: Self.placeKey(.project(id)),
                               title: destination.workspacePath.map { desk.folderTitle($0) } ?? L10n.string("Project")))
            }
            if case let .folder(path) = draft.place {
                places.append((value: "folder:" + path, title: desk.folderTitle(path)))
            }
            places.append((value: "chat", title: L10n.string("Chat (no project)")))
            eachPanel.children.append(Self.row(L10n.string("Project"), SettingsGroup.picker(
                named: L10n.string("Project"), options: places, selected: Self.placeKey(draft.place)) { [weak self] value in
                guard let self else { return }
                let place = Self.place(from: value)
                if self.existing == nil { self.draft.moveNew(to: place) } else { self.draft.place = place }
                self.hasMoved = true
            } onClose: { [weak self] in
                if self?.hasMoved == true { self?.redrawEach() }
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
            eachPanel.children.append(Self.row(L10n.string("Harness"), SettingsGroup.picker(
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
        held?.restore(in: eachPanel)
        check()
    }

    private var picks: ScheduleRunChoices.Picks { .init(draft, projects: desk.projects) }

    private var targetTask: SessionRecord? {
        draft.targetTaskID.flatMap { desk.task($0) }
    }

    private func continueNote() -> String {
        targetTask.map {
            L10n.format("Each run is sent to “%@” as its next message, with its own harness, account and model.", $0.title)
        } ?? L10n.string("Each run is sent to the task as its next message.")
    }

    static func placeKey(_ place: ScheduleDraft.Place) -> String {
        switch place {
        case let .project(id): "project:" + id.uuidString
        case let .folder(path): "folder:" + path
        case .chat: "chat"
        }
    }

    static func place(from key: String) -> ScheduleDraft.Place {
        if key.hasPrefix("project:"), let id = UUID(uuidString: String(key.dropFirst(8))) { return .project(id) }
        if key.hasPrefix("folder:") { return .folder(String(key.dropFirst(7))) }
        return .chat
    }

    private func problemText() -> String? {
        guard timeFields.allSatisfy(\.isComplete) else { return L10n.string("Enter the minutes as 00 to 59.") }
        return draft.problem(now: desk.now(), calendar: calendar)
    }

    private func holdStill() {
        let isOff = mustWait
        guard scroller.isEnabled == isOff else { return }
        if isOff { held = KeptKeyboard(in: scroller).map { ($0, WindowKeyboard.promise()) } }
        scroller.isEnabled = !isOff
        guard !isOff, let held else { return }
        self.held = nil
        if WindowKeyboard.holds(held.promise) { held.keyboard.restore(in: scroller) }
    }

    private func check() {
        lookForLostSave()
        holdStill()
        let now = desk.now()
        let issue = problemText() ?? failure ?? (isSaving ? L10n.string("Saving…") : nil)
        let words = SessionTitleProjection.provisionalTitle(from: draft.prompt)
        name.placeholderText = words.isEmpty ? L10n.string("Named after the instructions") : words
        WholeWords.show(issue ?? "", in: problem)
        problem.foreground = (problemText() == nil && failure != nil ? SidebarStyle.orange : WindowsTheme.secondaryText).brush
        problem.margin = Thickness(left: 0, top: issue == nil ? 0 : 12, right: 0, bottom: 0)
        problem.visibility = issue == nil ? .collapsed : .visible
        if !leaving.isAsking {
            dialog.isPrimaryButtonEnabled = problemText() == nil && !isSaving && !isLooking && desk.isReady(picks, mode: draft.mode)
        }
        let next = problemText() == nil ? draft.nextRun(now: now, calendar: calendar) : nil
        let coming = next.map { L10n.format("Next run %@", ScheduleText.moment($0, relativeTo: now, calendar: calendar)) }
        WholeWords.show(coming ?? L10n.string("Yardlet runs scheduled tasks only while it is open."), in: nextRun)
    }
}
