import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class TaskConversationPane {
    let view = Grid()
    let timeline: ConversationTimeline
    let composer: TaskComposer
    private(set) var sessionID: SessionRecord.ID?
    var onRead: @MainActor (SessionRecord?) -> Void = { _ in }
    var onDraw: @MainActor (SessionRecord?) -> Void = { _ in }
    var onResume: @MainActor () -> Void = {}
    var onReplied: (@MainActor () -> Void)?
    private let model: AppModel
    let conversations: TaskConversations
    private let log: QAEventLog
    private let window: TaskSurfacePane.Window
    var windowID: UUID { window.splits.id }
    private let signIn: HarnessSignIn
    private let place: TaskComposer.Place
    private let marksSwitches: Bool
    let backgroundTasks: BackgroundTasksTray
    private lazy var covered = CoveredColumn(in: view, under: [timeline.view])
    private let errorCard: TaskErrorCard
    private let fileRewind: FileRewindCard?
    private let providerLines = ProviderNoticeLines()
    private var reads = 0
    private lazy var pace = RedrawPace { [view] in WindowCover.shared.isBehind(view) }
    private var drawnSessionID: SessionRecord.ID?
    private var followed: Followed?
    private var checkedPayment: String?
    private var limitCheck = LimitCardCheck()
    private var loggedAnswer: String?
    private(set) var isPaused = false
    private var missedDrawing = false

    private struct Followed: Equatable {
        let id: SessionRecord.ID
        let state: ConversationFollows.State
    }

    init(model: AppModel, conversations: TaskConversations, signIn: HarnessSignIn, log: QAEventLog,
         window: TaskSurfacePane.Window, place: TaskComposer.Place = .task) {
        backgroundTasks = BackgroundTasksTray(model: model, log: log)
        self.model = model
        self.conversations = conversations
        self.log = log
        self.window = window
        self.place = place
        marksSwitches = place != .sideChat && NewDesign.shows(.harnessSwitch)
        self.signIn = signIn
        timeline = ConversationTimeline(answersFromComposer: true, fadesTop: place == .task)
        composer = TaskComposer(model: model, log: log, place: place)
        timeline.isKept = true
        if place == .home { timeline.surface = .home }
        fileRewind = place == .task && NewDesign.shows(.fileRewind) ? FileRewindCard(model: model, log: log) : nil
        errorCard = TaskErrorCard(signIn: signIn, log: log, surface: timeline.surface)
        placeParts()
        connectTimeline()
        connectComposer()
    }

    func show(_ id: SessionRecord.ID?) {
        sessionID = id
        if !isPaused { backgroundTasks.show(id) }
        read()
    }

    func openFind() -> Bool {
        timeline.openFind { [weak self] in self?.composer.focus() }
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        backgroundTasks.show(paused ? nil : sessionID)
        guard !paused else {
            composer.keepTyped()
            composer.isPaused = true
            timeline.isPaused = true
            fileRewind?.show(nil, isCovered: false)
            return follow(nil)
        }
        if missedDrawing { read() } else { follow(session) }
        timeline.isPaused = false
        composer.isPaused = false
        fileRewind?.show(sessionID, isCovered: timeline.hasDock)
        onResume()
    }

    func letRowsGo() {
        guard isPaused, timeline.letRowsGo() else { return }
        missedDrawing = true
        log.write("a task left for a while let go of its rows")
    }

    private func follow(_ session: SessionRecord?) {
        let next = session.map {
            Followed(id: $0.id, state: .init(isAttached: model.isAttached($0.id), folder: $0.workspaceURL,
                                             connection: $0.connection, program: $0.runtimeExecutableURL))
        }
        guard next != followed else { return }
        if let followed, followed.id != next?.id { conversations.stopFollowing(followed.id, in: self) }
        followed = next
        if let next { conversations.follow(next.id, next.state, in: self) }
    }

    func setCover(_ width: Double) {
        covered.width = width
        timeline.cover = width
    }

    func end() {
        timeline.isKept = false
        setPaused(true)
        sessionID = nil
        leave()
        EmbeddedPages.shared.parkForgotten()
    }

    var session: SessionRecord? {
        sessionID.flatMap(model.store.session)
    }

    private func placeParts() {
        for height in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto),
                       GridLength(value: 0, gridUnitType: .auto)] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.children.append(timeline.view)
        let aboveComposer = StackPanel()
        if let fileRewind { aboveComposer.children.append(fileRewind.view) }
        aboveComposer.children.append(errorCard.view)
        aboveComposer.children.append(composer.editBanner)
        aboveComposer.children.append(composer.noticeView)
        WindowsTheme.conversationColumn(providerLines.view, top: 8)
        aboveComposer.children.append(providerLines.view)
        aboveComposer.children.append(composer.accountMoveView)
        composer.onLoseKeyboard = { [weak self] in self?.timeline.holdKeyboard() }
        aboveComposer.children.append(composer.sandboxView)
        aboveComposer.children.append(composer.statusView)
        aboveComposer.children.append(backgroundTasks.view)
        try? Grid.setRow(aboveComposer, 1)
        view.children.append(aboveComposer)
        try? Grid.setRow(composer.view, 2)
        view.children.append(composer.view)
    }

    private func connectTimeline() {
        timeline.docksPlan = true
        timeline.speaks = true
        timeline.shellRun = { [model] in model.shellCommandRun(entryID: $0) }
        timeline.respond = { [weak self] request, response in self?.answer(request, response) }
        timeline.takesDenialReasons = true
        timeline.proceedWithPlan = { [weak self] request, mode in
            self?.answer(request) { $0.proceedWithPlan(request, mode: mode, in: $1) }
        }
        timeline.stillAsks = { [model] id, byRequest in
            guard let id = UUID(uuidString: id) else { return false }
            return byRequest ? model.taskAttentionDetails[id]?.pendingRequest != nil
                : model.store.sessions.contains { $0.id == id }
        }
        timeline.retry = { [weak self] turnID in self?.retry(turnID) }
        timeline.restoreRequest = { [weak self] draft in self?.restoreRequest(draft) }
        timeline.editMessage = { [weak self] turn in self?.editMessage(turn) }
        if fileRewind == nil { timeline.restoreFiles = { [weak self] in self?.restoreFiles() } }
        timeline.answerQuestion = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: false) }
        timeline.answerQuestionWhileWorking = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: true) }
        timeline.answerWrittenQuestion = { [weak self] in self?.answerWrittenQuestion($0) }
        timeline.chooseLimitAccount = { [weak self] in self?.chooseLimitAccount() }
        timeline.implementPlan = { [weak self] _, plan in self?.implementPlan(plan) }
        timeline.loadEarlier = { [weak self] in
            guard let self, let session = self.session else { return }
            Task { await self.model.readEarlierConversation(of: session) }
        }
        timeline.loadMoreItems = { [weak self] turnID in
            guard let self, let session = self.session else { return }
            Task { await self.model.loadMoreCodexItems(for: session, turnID: turnID) }
        }
        timeline.openHandoff = { [weak self] in self?.showHandoff($0) }
        timeline.showHarnessSettings = { [weak self] in self?.showHarnessSettings() }
        errorCard.showHarnessSettings = { [weak self] in self?.showHarnessSettings() }
        errorCard.onLoseKeyboard = { [weak self] in self?.composer.focus() }
        connectFileRewind()
    }

    private func connectFileRewind() {
        guard let fileRewind else { return }
        fileRewind.openChanges = { [weak self] in self?.timeline.links.openChanges?("") }
        fileRewind.onLoseKeyboard = { [weak self] in self?.composer.focus() }
        view.sizeChanged.addHandler { [weak self] _, _ in
            guard let self else { return }
            self.fileRewind?.fit(height: self.view.actualHeight)
        }
    }

    private func showHarnessSettings() {
        guard let session else { return }
        guard model.runtimeSelections.knownURL(for: session.harness) != nil else {
            return window.openSettings(SettingsDestination(.harnesses, anchor: session.harness.rawValue))
        }
        window.actions()?.showHarnessSettings(session.id)
    }

    private func connectComposer() {
        composer.windowHandle = window.handle
        composer.onManageConnectors = window.manageConnectors
        composer.onShowHarnessSettings = { [weak self] id, section in
            self?.window.actions()?.showHarnessSettings(id, section: section)
        }
        composer.onRename = { [weak self] id in self?.window.actions()?.rename(id) }
        composer.onChooseAccount = { [weak self] id in self?.window.actions()?.chooseAccount(id) }
        composer.onOpenAccounts = window.openAccounts
        composer.onManageHarnesses = { [window] in window.openSettings(SettingsDestination(.harnesses)) }
        composer.onContinueElsewhere = window.openTask
        composer.onBranch = { [weak self] id, point in
            guard let actions = self?.window.actions() else { return }
            Task { await actions.branch(id, at: point) }
        }
    }

    private func read() {
        missedDrawing = isPaused
        guard !isPaused else { return }
        guard sessionID != nil || place == .task else {
            onRead(nil)
            return leave()
        }
        pace.draw { draw() }
    }

    private func leave() {
        reads += 1
        follow(nil)
        drawnSessionID = nil
        composer.show(nil)
        errorCard.show(nil)
        fileRewind?.show(nil, isCovered: false)
        providerLines.show(nil)
        timeline.show(nil, conversationID: nil, placeholder: nil)
    }

    private func draw() {
        reads += 1
        let read = reads
        let (session, presentation, error, refusal, loading, hasTasks, notices, forks, wanted,
             startsTurns, retries, switches) = withObservationTracking {
            let session = session, notices = session.flatMap { model.providerNotices(for: $0) }
            let presentation = session.map(conversations.presentation(of:))
            let error = session.flatMap { TaskErrorCard.Reading(of: $0, in: model, notices: notices) }
            _ = session.map { model.isAttached($0.id) }
            _ = LimitState(notices, card: presentation?.limitCardEntryID, refusal: nil)
            _ = (ComposerSendKeys.shared.choice, CodexQuestionSkips.shared.itemIDs)
            _ = marksSwitches ? session.map { model.hasAnotherHarness(than: $0) } : nil
            return (session, presentation, error,
                    session.flatMap { PaymentRefusal([presentation?.turns.last?.outcome?.error?.message, error?.message],
                                                     harness: $0.harness, notices: notices) },
                    session.map { model.isReadingSavedConversation($0.id) } ?? false,
                    !model.store.sessions.isEmpty, notices,
                    session.map { model.canBranch($0) } ?? false,
                    session.flatMap { wantedPlace(in: $0.id) },
                    session.map { conversations.startsCodexTurns(in: $0) } ?? false,
                    session.map { conversations.canRetry(in: $0) } ?? false,
                    marksSwitches ? HarnessSwitchMark.marks(in: session?.sessionChain) : [])
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.pace.drawSoon { [weak self] in self?.read() }
            }
        }
        follow(session)
        onRead(session)
        if session?.id != drawnSessionID {
            drawnSessionID = session?.id
            checkedPayment = nil
            limitCheck = LimitCardCheck()
            if let session { log.write("\(placeWord): \(QAEventLog.masked(session.title))") }
            composer.show(session?.id)
            timeline.signIn = session.map { ConversationSignInDoor(signIn: signIn, taskID: $0.id) }
            timeline.suggestions = session.map { session in
                model.taskSuggestionActions(for: session, askForFolder: window.askForFolder,
                                            openTask: window.openTask)
            }
            timeline.senders = session.map(model.taskMessageSenders)
            onDraw(session)
        }
        let placeholder = session == nil ? L10n.string(hasTasks ? "Choose a task" : "No tasks yet") : nil
        timeline.workspaceURL = session?.workspaceURL
        timeline.connectorViews = session.flatMap { model.connectorViewHost(for: $0.id) }
        if forks != (timeline.fork != nil) {
            let fork: @MainActor (ConversationTurn) -> Void = { [weak self] turn in self?.fork(turn) }
            timeline.fork = forks ? fork : nil
        }
        timeline.notices = notices
        if composer.offersOtherHarness != (timeline.chooseOtherHarness != nil) {
            let choose: @MainActor () -> Void = { [weak self] in self?.composer.openModelMenu() }
            timeline.chooseOtherHarness = timeline.chooseOtherHarness == nil ? choose : nil
        }
        timeline.paymentRefusal = refusal
        checkAccounts(refusal, notices)
        if limitCheck.isDue(card: presentation?.limitCardEntryID, offersActions: notices?.canContinue == true), let notices {
            Task { await notices.refreshAccounts() }
        }
        errorCard.show(error, notices: notices)
        providerLines.show(notices)
        timeline.problem = error?.message
        timeline.startsTurns = startsTurns
        timeline.offersRetry = retries
        timeline.switches = switches
        var codexTurnIDs: (() -> Set<String>)?
        if let session, !switches.isEmpty, AppModelRemoteBridge.codexState(of: session, in: model) != nil {
            codexTurnIDs = { [weak model] in
                let state = model.flatMap { AppModelRemoteBridge.codexState(of: session, in: $0) }
                return Set(state?.thread?.turns.map(\.id) ?? [])
            }
        }
        timeline.codexTurnIDs = codexTurnIDs
        timeline.threadID = session?.providerSessionID
        timeline.reading = place == .task ? session.map(reading(of:)) : nil
        timeline.historySelection = session.flatMap { model.codexHistorySelectionBySessionID[$0.id] }
        timeline.show(presentation, conversationID: session?.id.uuidString, placeholder: placeholder,
                      isLoading: session != nil && loading)
        fileRewind?.show(session?.id, isCovered: timeline.hasDock)
        if let wanted, let session {
            log.write("conversation place: \(timeline.show(call: wanted.callID) ? "shown" : "not found")")
            model.finishConversationPlace(wanted, in: session.id)
        }
        if let latest = presentation?.turns.last.flatMap({ Self.latestText(of: $0) }) {
            let line = "answer\(latest.isStreaming ? " streaming" : ""): \(QAEventLog.masked(String(latest.text.prefix(80))))"
            if line != loggedAnswer {
                loggedAnswer = line
                log.write(line)
            }
        }
    }

    private func wantedPlace(in id: UUID) -> ConversationPlaceRequest? {
        guard let request = model.conversationPlaceRequests[id] else { return nil }
        guard let asking = request.window else { return place == .sideChat ? nil : request }
        return place == .task && asking == window.splits.id ? request : nil
    }

    private func reading(of session: SessionRecord)
        -> (position: TranscriptReadingPosition, earlier: TranscriptReadingPosition?) {
        let workspace = model.taskWorkspaces.state(for: session.id)
        return HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline
            ? (workspace.codex, workspace.transcript) : (workspace.transcript, nil)
    }

    private func checkAccounts(_ refusal: PaymentRefusal?, _ notices: TaskProviderNotices?) {
        guard refusal?.message != checkedPayment else { return }
        checkedPayment = refusal?.message
        if refusal != nil, let notices { Task { await notices.refreshAccounts() } }
    }

    private var placeWord: String {
        switch place {
        case .sideChat: "side chat"
        case .panelTask: "panel task"
        case .home: "home reply"
        case .task: "showing"
        }
    }

    private static func latestText(of turn: ConversationTurn) -> (text: String, isStreaming: Bool)? {
        for items in [turn.answers, turn.work] {
            for item in items.reversed() {
                switch item.kind {
                case let .answer(text, isStreaming), let .commentary(text, isStreaming): return (text, isStreaming)
                default: continue
                }
            }
        }
        return nil
    }

    private func answer(_ request: ConversationRequest, _ response: ConversationRequestResponse) {
        answer(request) { $0.answer(request, response, in: $1) }
    }

    private func answer(_ request: ConversationRequest, by send: (TaskConversations, SessionRecord) -> Void) {
        guard let session = session else { return }
        let waitsOn = onReplied != nil && (model.railChildWait(session)?.requests ?? []).contains { $0.id != request.id }
        if timeline.requestHasKeyboard { composer.focus() }
        send(conversations, session)
        if !waitsOn { onReplied?() }
    }

    private func chooseLimitAccount() {
        guard let session, let notices = model.providerNotices(for: session) else { return }
        TaskAccountDialog(source: .local(model), task: session, log: log, continuing: notices.continueWithAccount).show(in: view)
    }

    private func showHandoff(_ mark: HarnessSwitchMark) {
        log.write("harness switch: preview shown")
        DesignHandoffDialog(of: mark).show(over: view)
    }

    private func retry(_ turnID: String) {
        guard let session = session else { return }
        log.write("retry: \(turnID)")
        Task { await model.retryTurn(turnID, in: session) }
    }

    private func answerWrittenQuestion(_ answer: String) {
        guard let session = session else { return }
        conversations.answerWrittenQuestion(answer, in: session)
        onReplied?()
    }

    private func answerQuestion(_ answer: String, whileWorking: Bool) {
        guard let session = session else { return }
        conversations.answerQuestion(answer, whileWorking: whileWorking, in: session)
        onReplied?()
    }

    private func implementPlan(_ plan: String) {
        guard let session = session else { return }
        conversations.implementPlan(plan, in: session)
    }

    private func restoreRequest(_ draft: CodexComposerDraft) {
        guard let session = session else { return }
        composer.keepTyped()
        let current = model.composerDrafts.tasks.draft(for: session.id)
        guard current.hasRoom(forRequest: draft) else {
            if current.editState == nil, current.submission == draft { composer.focus() }
            return
        }
        log.write("edit request")
        current.restore(draft)
        model.composerDrafts.persistNow()
    }

    private func fork(_ turn: ConversationTurn) {
        guard let session = session, let actions = window.actions() else { return }
        let isOwnTurn = model.codexPresentationBySessionID[session.id]?.thread?.turns.contains { $0.id == turn.id } == true
        Task { await actions.branch(session.id, at: isOwnTurn ? .turn(turn.id) : .latest) }
    }

    private func restoreFiles() {
        guard let session = session else { return }
        FileRestoreDialog(.here(session, in: model), log: log).show(in: view)
    }

    private func editMessage(_ turn: ConversationTurn) {
        guard let session = session else { return }
        log.write("edit message: \(turn.id)")
        if session.harness == .codex,
           let codexTurn = model.codexPresentationBySessionID[session.id]?.thread?.turns.first(where: { $0.id == turn.id }) {
            model.beginCodexEdit(codexTurn, in: session)
        } else if let target = turn.actions.editLatest {
            Task { await model.beginClaudeEdit(target.text, in: session) }
        } else if let draft = turn.actions.editDraft {
            restoreRequest(draft)
        }
    }
}
