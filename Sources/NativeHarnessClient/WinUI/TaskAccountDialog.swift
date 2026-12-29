import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class TaskAccountDialog {
    private static let width: Double = 620
    private static let maxListHeight: Double = 360
    private let source: TaskSource
    private let task: SessionRecord
    private let log: QAEventLog
    private let continuing: (@MainActor (ProviderConnection) -> Void)?
    private let manage: (@MainActor (HarnessKind) -> Void)?
    private let dialog = ContentDialog()
    private let refresh = ComposerParts.iconButton(ComposerParts.Glyph.retry, name: L10n.string("Refresh usage"), size: 13,
                                                   foreground: WindowsTheme.text, fill: nil, radius: 6)
    private let problem = SettingsGroup.prose()
    private lazy var report = FeedbackDialog.link { [weak self] _ in self?.reportProblem() }
    private var feedback: PrivateFeedbackContext?
    private let empty = SettingsGroup.text("")
    private let move = AccountMoveLine()
    private let loading = ConversationStyle.spinner(size: 20)
    private lazy var list = AccountListRows(.cards, resetContext: source.usageResetContext,
                                            onClosed: { [weak self] in self?.follow() },
                                            onDrawn: { [weak self] in self?.write($0) },
                                            perform: { [weak self] in self?.perform($0, on: $1) })
    private var hostAccounts: [RemoteAccount]?
    private var hostProblem: String?
    private var choiceProblem: String?
    private var shownProblem: String?
    private var toldProblem: String?
    private var isReading = false
    private var isChoosing = false
    private var isOpen = true
    private var awaitsChoice = false
    private var generation = 0

    private struct State {
        var sections: [[AccountListEntry]] = []
        var empty: String?
        var problem: String?
        var isChecking = false
        var isLoading = false
        var move: TaskAccountMoveNotice?
    }

    init(source: TaskSource, task: SessionRecord, log: QAEventLog,
         continuing: (@MainActor (ProviderConnection) -> Void)? = nil,
         manage: (@MainActor (HarnessKind) -> Void)? = nil) {
        self.source = source
        self.task = task
        self.log = log
        self.continuing = continuing
        self.manage = source.showsAccountSettings ? manage : nil
    }

    func show(in owner: FrameworkElement) {
        let width = ContentDialog.width(Self.width, over: owner.xamlRoot)
        let content = StackPanel()
        content.spacing = 12
        content.width = width
        let header = Grid()
        header.columnSpacing = 12
        SidebarStyle.columns(header, [SidebarStyle.star, SidebarStyle.auto])
        let title = SettingsGroup.text(source.session(task.id)?.title ?? task.title)
        title.fontSize = SettingsStyle.controlFontSize
        title.textWrapping = .noWrap
        title.textTrimming = .characterEllipsis
        title.verticalAlignment = .center
        header.children.append(title)
        refresh.click.addHandler { [weak self] _, _ in
            if let self, !PressUnderWay.isUnderWay(self.refresh) { self.check(.refresh) }
        }
        try? Grid.setColumn(refresh, 1)
        header.children.append(refresh)
        problem.foreground = ComposerParts.orange.brush
        let scroller = ScrollViewer()
        list.moveByKeys()
        scroller.content = list.view
        scroller.maxHeight = Self.maxListHeight
        scroller.verticalScrollBarVisibility = .auto
        scroller.horizontalScrollBarVisibility = .disabled
        for element in [header, move.view, problem, report, empty, loading, scroller] as [UIElement] {
            content.children.append(element)
        }

        _ = dialog.resources?.insert("ContentDialogMaxWidth", width + 48)
        dialog.title = L10n.string(continuing == nil ? "Choose account" : "Continue with another account")
        dialog.content = content
        dialog.closeButtonText = L10n.string("Done")
        dialog.place(over: owner.xamlRoot)
        dialog.begins { [weak self] in
            guard let self else { return }
            self.awaitsChoice = !self.list.focusFirstChoice()
            self.tellProblem()
        }
        content.gotFocus.addHandler { [weak self] _, _ in self?.tellProblem() }
        dialog.previewKeyDown.addHandler { [weak self] _, _ in self?.awaitsChoice = false }
        follow()
        check(.ifStale)
        log.write("task account: shown")
        Task {
            let result = try? await dialog.showAsync()?.get()
            isOpen = false
            generation += 1
            if let feedback { return FeedbackDialog.open(feedback, from: owner) }
            if result == .primary { manage?(task.harness) }
        }
    }

    private func reportProblem() {
        feedback = .problem(surface: .localTask, harness: nil, failure: .init(kind: "accountCheck"),
                            message: WholeWords.plain(problem.text))
        try? dialog.hide()
    }

    private func follow() {
        guard isOpen else { return }
        generation += 1
        let current = generation
        let state = withObservationTracking {
            var state = read()
            state.move = pendingMove()
            return state
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        PressUnderWay.show(state.isChecking, on: refresh)
        ConnectorSetupParts.show(loading, when: state.isLoading)
        move.show(state.move)
        Self.show(state.problem, in: problem)
        shownProblem = state.problem
        tellProblem()
        report.visibility = isLocal ? problem.visibility : .collapsed
        Self.show(state.empty, in: empty)
        list.show(state.sections)
        PressUnderWay.show(isChoosing, on: list.view)
        takeChoice()
        dialog.primaryButtonText = state.empty != nil && manage != nil ? L10n.string("Manage accounts") : ""
    }

    private func takeChoice() {
        guard awaitsChoice else { return }
        awaitsChoice = false
        let take: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.awaitsChoice = !self.list.focusFirstChoice()
        }
        if !WindowKeyboard.waits(for: list.view, take) { take() }
    }

    private func tellProblem() {
        guard let words = shownProblem else { return toldProblem = nil }
        guard words != toldProblem, problem.isLoaded, ScreenReader.isInFront(problem) else { return }
        toldProblem = words
        ScreenReader.say(words, from: problem)
    }

    private static func show(_ words: String?, in block: TextBlock) {
        WholeWords.show(words ?? "", in: block)
        block.visibility = words == nil ? .collapsed : .visible
    }

    private var isLocal: Bool {
        if case .local = source { true } else { false }
    }

    private var session: SessionRecord { source.session(task.id) ?? task }

    private var mode: AccountListMode { continuing == nil ? .switchTask(session) : .continueAfterLimit(session) }

    private func read() -> State {
        switch source {
        case let .local(model):
            let mode = mode, store = model.connections
            let choices = AccountListProjection.choices(mode, store: store)
            return State(sections: AccountListProjection.groups(choices).map {
                             AccountListEntry.entries($0, mode: mode, store: store)
                         },
                         empty: AccountListProjection.emptyText(mode, choices: choices), problem: store.errorMessage,
                         isChecking: store.isChecking(anyOf: AccountListProjection.harnesses(mode)))
        case .remote:
            let accounts = hostAccounts ?? []
            let hasNoOther = hostAccounts != nil && accounts.allSatisfy { $0.current == true }
            return State(sections: accounts.map { [AccountListEntry.entry($0, harness: task.harness)] },
                         empty: hasNoOther ? AccountListProjection.noOtherAccountText(for: task.harness) : nil,
                         problem: choiceProblem ?? hostProblem, isChecking: isReading || isChoosing,
                         isLoading: hostAccounts == nil && hostProblem == nil)
        }
    }

    private func pendingMove() -> TaskAccountMoveNotice? {
        guard continuing == nil else { return nil }
        let notice = switch source {
        case let .local(model): model.shownAccountMove(for: session)
        case let .remote(model): model.task(task.id.uuidString)?.notices?.accountMoveNotice { [id = task.id.uuidString] in
            model.send(.cancelAccountMove(taskID: id))
        }
        }
        return notice.map { notice in
            TaskAccountMoveNotice(accountName: notice.accountName, waitsFor: notice.waitsFor) { [weak self] in
                self?.log.write("task account: change cancelled")
                self?.list.focusFirstChoice()
                notice.cancel()
            }
        }
    }

    private func check(_ policy: AccountCheckPolicy) {
        switch source {
        case let .local(model):
            let mode = mode
            let choices = AccountListProjection.choices(mode, store: model.connections)
            Task {
                await model.connections.checkList(mode, choices: choices, policy: policy,
                                                  rechecksSubscription: policy == .refresh,
                                                  runtimeSelections: model.runtimeSelections)
            }
        case let .remote(model):
            readHostAccounts(from: model, refresh: policy == .refresh)
        }
    }

    private func readHostAccounts(from model: RemoteHostModel, refresh: Bool) {
        guard !isReading else { return }
        isReading = true
        if refresh { hostProblem = nil }
        follow()
        Task {
            await askHost(model, refresh: refresh)
            isReading = false
            follow()
        }
    }

    private func askHost(_ model: RemoteHostModel, refresh: Bool) async {
        do {
            hostAccounts = try await model.readTaskAccounts(task.id.uuidString, refresh: refresh)
            hostProblem = nil
        } catch {
            hostProblem = RemoteHostModel.message(for: error, host: model.name)
        }
    }

    private func choose(_ account: RemoteAccount, on model: RemoteHostModel) {
        guard !isChoosing else { return }
        isChoosing = true
        choiceProblem = nil
        follow()
        Task {
            if await model.chooseTaskAccount(account.id, taskID: task.id.uuidString) {
                log.write("task account: chosen")
                try? dialog.hide()
            } else {
                choiceProblem = model.commandError
            }
            isChoosing = false
            follow()
        }
    }

    private func perform(_ action: AccountRowAction, on choice: AccountChoice) {
        guard action == .choose else { return }
        switch source {
        case let .local(model):
            guard let connection = choice.switchTarget else { return }
            log.write("task account: chosen")
            let session = session
            try? dialog.hide()
            if let continuing { return continuing(connection) }
            Task { await model.chooseAccount(connection, for: session) }
        case let .remote(model):
            guard let account = hostAccounts?.first(where: { $0.id == choice.snapshot?.id }) else { return }
            choose(account, on: model)
        }
    }

    private func write(_ entries: [AccountListEntry]) {
        log.write("task accounts: " + entries.map { entry in
            switch entry {
            case .header: "group"
            case let .row(state): "\(state.isSelected ? "current" : state.canChoose ? "choice" : state.choice.status)"
            }
        }.joined(separator: ", "))
    }
}
