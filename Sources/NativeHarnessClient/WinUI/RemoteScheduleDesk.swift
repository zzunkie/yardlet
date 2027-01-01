import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class RemoteScheduleDesk: ScheduleEditorDesk {
    var onChange: () -> Void = {} { didSet { choices.onChange = onChange } }
    var onFound: (RemoteScheduleOptions.Found) -> Void = { _ in } { didSet { choices.onFound = onFound } }
    let calendar: Calendar
    private let model: RemoteHostModel
    private let existing: ScheduledTask?
    private let options: RemoteScheduleOptions
    private let choices: RemoteScheduleChoices
    private let saving: RemoteScheduleSaving
    private var sentPicks: [String: String] = [:]

    init(model: RemoteHostModel, draft: ScheduleDraft, existing: ScheduledTask?, log: QAEventLog) {
        self.model = model
        self.existing = existing
        calendar = model.schedules.calendar
        saving = RemoteScheduleSaving(model: model, existing: existing)
        options = RemoteScheduleOptions(existing: existing, ask: { await model.responseToRead($0) },
                                        explain: { model.schedules.refusal($0, of: existing) })
        choices = RemoteScheduleChoices(model: model, options: options, picks: .init(draft, projects: []),
                                        accountName: existing.flatMap { model.schedules.context.accountName($0) }, log: log)
    }

    var rows: any ScheduleRunRows { choices }
    var projects: [Project] { model.sidebar.projects }
    var tasks: [SessionRecord] { model.sidebar.sessions }
    var harnesses: [ScheduleRunChoices.Option] {
        (options.response?.harnesses ?? []).map { .init(value: $0.harness, title: $0.harnessName) }
    }

    func now() -> Date { Date() }
    func task(_ id: UUID) -> SessionRecord? { model.sidebar.sessions.first { $0.id == id } }
    func projectName(_ session: SessionRecord) -> String {
        model.projects.first { $0.id == session.projectID?.uuidString }?.name ?? L10n.string("Chats")
    }
    func folderTitle(_ path: String) -> String {
        existing.map { model.schedules.context.projectName($0) } ?? L10n.string("Project")
    }
    func offersWorktree(_ place: ScheduleDraft.Place) -> Bool { options.response?.worktree != nil }
    func firstAccount(for harness: HarnessKind) -> String? { nil }

    func isReady(_ picks: ScheduleRunChoices.Picks, mode: ScheduleDestination.Mode) -> Bool {
        model.isConnected && (mode == .continueTask || options.isCurrent(picks.target))
    }

    func save(_ schedule: ScheduledTask, confirmed: Bool) async -> ScheduleSaveOutcome {
        let isNewTask = schedule.destination.mode == .newTask, question = isNewTask ? options.question : nil
        if let question, !confirmed, !options.hasConsent {
            return .asks(.init(title: question.title, message: question.message, confirm: question.button))
        }
        var (schedule, picks) = model.schedules.edited(schedule, openedAs: existing, picks: options.picks,
                                                       hasPicked: options.hasPicked)
        if schedule.destination.workspacePath != AppModelRemoteBridge.hostFolder { schedule.destination.workspacePath = nil }
        sentPicks = options.picks
        let response = await saving.save(schedule, settings: isNewTask ? picks : [:], confirmed: question != nil)
        guard response.ok else {
            if response.error?.code == .notAllowed { options.readAgain() }
            let reason = model.schedules.refusal(response.error, of: existing)
            return response.error == RemoteHostModel.notConnected ? .unreached(reason) : .failed(reason)
        }
        model.schedules.load()
        return .saved(response.scheduleId.flatMap(UUID.init(uuidString:)) ?? schedule.id)
    }

    var isReached: Bool { model.isConnected }

    func lookForLostSave() async -> ScheduleSaveOutcome {
        switch await saving.lookForLost() {
        case let .saved(id):
            model.schedules.load()
            if options.picks == sentPicks, let id = UUID(uuidString: id) { return .saved(id) }
        case .missing: break
        case .unknown: return .failed(L10n.string("What you changed may already be saved. Save it again to make sure."))
        case .unreached: return .unreached(RemoteHostModel.message(for: RemoteHostModel.notConnected, host: model.name))
        }
        return .failed(L10n.string("What you typed here is not saved yet."))
    }
}

extension ScheduleRunChoices.Picks {
    var target: RemoteScheduleOptions.Target { .init(place: place, harness: harness, accountID: accountID) }
}

@MainActor
final class RemoteScheduleChoices: ScheduleRunRows {
    let view = StackPanel()
    var onPick: (ScheduleRunChoices.Picks) -> Void = { _ in }
    var onChange: () -> Void = {}
    var onFound: (RemoteScheduleOptions.Found) -> Void = { _ in }
    private let model: RemoteHostModel
    private let options: RemoteScheduleOptions
    private let accountName: String?
    private let log: QAEventLog
    private let chips = ComposerOptionChips()
    private let account = Border()
    private let settings = WrappingRow(spacing: 4)
    private let question = Border()
    private let problem = SettingsGroup.text("")
    private var rows: [FrameworkElement] = []
    private var picks: ScheduleRunChoices.Picks
    private var asked: (confirmation: ComposerPermissionSlot.Confirmation, accept: @MainActor () -> Void)?
    private var drawnAccounts: Accounts?
    private var drawnQuestion: ComposerPermissionSlot.Confirmation?
    private var asker: KeptKeyboard?
    private var generation = 0
    private var isClosed = false

    private struct Accounts: Equatable {
        var options: [ScheduleRunChoices.Option]
        var chosen: String
    }

    init(model: RemoteHostModel, options: RemoteScheduleOptions, picks: ScheduleRunChoices.Picks, accountName: String?,
         log: QAEventLog) {
        self.model = model
        self.options = options
        self.picks = picks
        self.accountName = accountName
        self.log = log
        view.spacing = 8
        rows = [ScheduleEditorDialog.row(L10n.string("Account"), account),
                ScheduleEditorDialog.row(L10n.string("Model"), settings.view), question, problem]
        settings.view.horizontalAlignment = .stretch
        problem.foreground = SidebarStyle.orange.brush
        for row in rows { view.children.append(row) }
        chips.place = .schedule
        chips.redraw = { [weak self] in self?.draw() }
        chips.choose = { [weak self] id, value, _ in self?.choose(id, value) }
        chips.confirm = { [weak self] confirmation, accept in
            self?.asked = (confirmation, accept)
            self?.draw()
        }
        follow()
    }

    func show(_ picks: ScheduleRunChoices.Picks) {
        guard picks != self.picks else { return }
        if picks.target.run != self.picks.target.run { options.forget() }
        self.picks = picks
        asked = nil
        follow()
    }

    func close() {
        isClosed = true
        chips.leaveTask()
    }

    private func follow() {
        generation += 1
        let current = generation
        let isConnected = withObservationTracking {
            _ = (options.response, options.problem, options.shownSettings, options.isCurrent(picks.target))
            return model.isConnected
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isClosed, self.generation == current else { return }
                self.follow()
            }
        }
        draw()
        onChange()
        guard isConnected else { return options.disconnected() }
        guard !options.isCurrent(picks.target) else { return }
        Task { [weak self] in
            guard let self, let found = await self.options.follow(self.picks.target), !self.isClosed else { return }
            if let harness = found.harness { self.picks.harness = harness }
            self.log.write("schedule editor: the host offers \(self.options.response?.harnesses?.count ?? 0) harnesses, "
                           + "\(self.options.response?.accounts?.count ?? 0) accounts, \(self.options.shownSettings.count) settings")
            self.onFound(found)
            self.follow()
        }
    }

    private func draw() {
        var slots = RemoteTaskSettingsProjection.options(options.shownSettings, task: nil)
        if let harness = picks.harness { slots.input = HarnessComposerInputPolicy(harness: harness) }
        guard !chips.holdsForMenu(slots) else { return }
        drawAccounts()
        if asked != nil, drawnQuestion == nil { asker = KeptKeyboard(in: settings.view) }
        let controls = (chips.trailing(slots) + chips.leading(slots)).compactMap { $0 as? FrameworkElement }
        if !options.isCurrent(picks.target) { controls.forEach(hold) }
        rows[1].visibility = options.shownSettings.isEmpty ? .collapsed : .visible
        settings.fill(controls)
        drawQuestion()
        WholeWords.show(options.problem ?? "", in: problem)
        problem.visibility = options.problem == nil ? .collapsed : .visible
    }

    private func hold(_ control: FrameworkElement) {
        guard model.isConnected, options.problem == nil, let chip = control as? Button else {
            (control as? WinUI.Control)?.isEnabled = false
            return
        }
        chip.flyout = nil
        PressUnderWay.show(true, on: chip)
    }

    private func drawAccounts() {
        let next = (picks.accountID ?? options.response?.accountId).map { chosen in
            var shown = (options.response?.accounts ?? []).filter { $0.available != false }
                .map { ScheduleRunChoices.Option(value: $0.id, title: $0.name) }
            if !shown.contains(where: { $0.value == chosen }) {
                shown.insert(.init(value: chosen, title: options.response?.scheduleAccountName ?? accountName
                    ?? L10n.string("Account")), at: 0)
            }
            return Accounts(options: shown, chosen: chosen)
        }
        guard next != drawnAccounts else { return }
        drawnAccounts = next
        rows[0].visibility = next == nil ? .collapsed : .visible
        let held = KeptKeyboard(in: account)
        account.child = next.map { next in
            SettingsGroup.picker(named: L10n.string("Account"), options: next.options.map { (value: $0.value, title: $0.title) },
                                 selected: next.chosen) { [weak self] in
                self?.drawnAccounts?.chosen = $0
                self?.chooseAccount($0)
            }
        }
        held?.restore(in: account)
    }

    private func drawQuestion() {
        let next = asked?.confirmation
        guard next != drawnQuestion else { return }
        let hadKeyboard = KeptKeyboard(in: question) != nil, isAsked = drawnQuestion == nil
        drawnQuestion = next
        question.visibility = next == nil ? .collapsed : .visible
        question.child = next.map { ScheduleRunChoices.question($0) { [weak self] in self?.answer($0) }.view }
        if isAsked, let next { ScheduleRunChoices.say(next, from: question) }
        guard next == nil else { return }
        if hadKeyboard, asker?.returns(to: settings.view) != true, let first = KeptKeyboard.controls(in: account).first {
            WindowKeyboard.give(to: first)
        }
        asker = nil
    }

    private func answer(_ accepts: Bool) {
        let accept = asked?.accept
        asked = nil
        if accepts { accept?() }
        draw()
    }

    private func chooseAccount(_ id: String) {
        guard id != picks.accountID ?? options.response?.accountId else { return }
        options.forgetSettings()
        picks.accountID = id
        picks.modelChoice = nil
        asked = nil
        log.write("schedule editor: account chosen")
        onPick(picks)
        follow()
    }

    private func choose(_ id: String, _ value: String) {
        options.choose(id, value, for: picks.target)
        log.write("schedule editor: \(id) \(value)")
    }
}
