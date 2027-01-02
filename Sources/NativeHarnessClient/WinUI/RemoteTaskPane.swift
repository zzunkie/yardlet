import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class RemoteTaskPane {
    let view = Grid()
    var openTask: @MainActor (String) -> Void = { _ in }
    var openStarted: @MainActor (String, _ from: String) -> Void = { _, _ in } {
        didSet { composer.openStarted = openStarted }
    }
    var openDetail: @MainActor (TaskSideDetail) -> Void = { _ in }
    var openLink = OpenLink()
    private let agentControls = TaskAgentControls()
    private let model: RemoteHostModel
    private let drafts: RemoteComposerDrafts
    private let log: QAEventLog
    private let timeline = ConversationTimeline(fadesTop: true)
    private let composer: RemoteComposer
    private let notices = StackPanel()
    private var accountMove: AccountMoveLine?
    private var missingFolder: FolderMissingLine?
    private var providerLines: ProviderNoticeLines?
    private let refusal = TextBlock()
    private let reading = ConversationStyle.prose("", size: 12, tone: .secondary)
    private var taskID: String?
    private var ruleQuestion: ContentDialog?
    private var generation = 0
    private lazy var pace = RedrawPace { [view] in WindowCover.shared.isBehind(view) }
    private var shownNotices: RemoteTaskNotices??
    private var offersRetry: Bool?
    private var offersEdit: Bool?
    private var offersRestore = false
    private var offersSuggestions: SuggestionPlace?
    private var offersAgents: AgentPlace?
    private var offersAnswerWhileWorking: Bool?
    private var offersLinks: RemoteLinkOffers?
    private var loggedAnswer: String?
    private var isPaused = false
    private var answers: [String: Task<Bool, Never>] = [:]
    private var missedDrawing = false
    private lazy var covered = CoveredColumn(in: view, under: [timeline.view])

    struct OpenLink {
        var task: @MainActor (TaskLink, TaskLinkPlace?) -> Void = { _, _ in }
        var file: @MainActor (URL) -> Void = { _ in }
        var web: @MainActor (URL) -> Void = { _ in }
        var changes: @MainActor (String) -> Void = { _ in }
        var page: @MainActor (URL) -> Void = { _ in }
        var hostPage: @MainActor (URL) -> Void = { _ in }
    }

    private struct SuggestionPlace: Equatable {
        let conversation: ObjectIdentifier
        let options: Bool
    }

    private struct AgentPlace: Equatable {
        let taskID: String
        let subtasks: Bool
    }

    private struct Shown {
        let conversation: RemoteConversationModel
        let presentation: ConversationPresentation
        let task: RemoteTask?
        let error: String?
        let reading: String?
        let isLoadingOlder: Bool
        let retries: Bool
        let edits: Bool
        let restores: Bool
        let answersWhileWorking: Bool
        let suggestionOptions: Bool
        let subtasks: Bool
        let limit: TaskProviderNotices?
        let links: RemoteLinkOffers
        let handedOver: String?
        let isStartingTurn: Bool
        let nextStepsWait: String?
        let switches: [String: HarnessSwitchMark]
    }

    init(model: RemoteHostModel, drafts: RemoteComposerDrafts, harnessesHere: @escaping @MainActor () -> Set<HarnessKind>,
         log: QAEventLog) {
        self.model = model
        self.drafts = drafts
        self.log = log
        composer = RemoteComposer(model: model, drafts: drafts, harnessesHere: harnessesHere, log: log)
        make()
        findDoor.open = { [weak self] in _ = self?.openFind() }
    }

    var windowHandle: () -> UInt64 {
        get { composer.windowHandle }
        set { composer.windowHandle = newValue }
    }

    func setCover(_ width: Double) {
        covered.width = width
        timeline.cover = width
    }

    private func make() {
        for height in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto),
                       GridLength(value: 0, gridUnitType: .auto)] {
            let row = RowDefinition()
            row.height = height
            view.rowDefinitions.append(row)
        }
        view.children.append(timeline.view)
        let above = StackPanel()
        notices.spacing = 8
        WindowsTheme.conversationColumn(notices)
        notices.visibility = .collapsed
        above.children.append(notices)
        above.children.append(composer.editBanner)
        refusal.textWrapping = .wrap
        refusal.isTextSelectionEnabled = true
        WindowsTheme.dressSelection(of: refusal)
        WholeWords.offerCopy(on: refusal, changes: true)
        refusal.fontSize = 12
        refusal.foreground = ComposerParts.orange.brush
        WindowsTheme.conversationColumn(refusal, top: 8)
        refusal.visibility = .collapsed
        above.children.append(refusal)
        WindowsTheme.conversationColumn(reading, top: 8)
        reading.visibility = .collapsed
        above.children.append(reading)
        try? Grid.setRow(above, 1)
        view.children.append(above)
        try? Grid.setRow(composer.view, 2)
        view.children.append(composer.view)

        timeline.docksPlan = true
        timeline.speaks = true
        timeline.respond = { [weak self] request, response in self?.answer(request, response) }
        timeline.answerIsTaken = { [weak self] request in
            await self?.answers.removeValue(forKey: request.id)?.value ?? false
        }
        timeline.stillAsks = { [model] id, byRequest in
            guard let task = model.task(id) else { return false }
            return !byRequest || task.attention == .waiting
                || task.indicator == .awaitingApproval || task.indicator == .needsInput
        }
        timeline.confirmAnswer = { [weak self] _, response in await self?.confirm(response) ?? false }
        timeline.loadLineDetail = { [weak self] itemID in
            guard let self, let taskID = self.taskID else { return }
            self.model.loadDetail(taskID, itemID: itemID)
        }
        timeline.openHandoff = { [weak self] mark in
            guard let self, let taskID = self.taskID else { return }
            self.log.write("remote harness switch: preview shown")
            DesignHandoffDialog(of: mark, in: taskID, on: self.model).show(over: self.view)
        }
        timeline.loadsAhead = true
        timeline.loadEarlier = { [weak self] in
            guard let self, let taskID = self.taskID else { return }
            self.model.loadOlder(taskID)
        }
    }

    func show(_ taskID: String?) {
        guard taskID != self.taskID else { return }
        self.taskID = taskID
        try? ruleQuestion?.hide()
        shownNotices = nil
        composer.show(taskID)
        follow()
    }

    func setPaused(_ paused: Bool) {
        guard paused != isPaused else { return }
        isPaused = paused
        if !paused, missedDrawing { follow() }
        timeline.isPaused = paused
        composer.isPaused = paused
    }

    func rest() {
        timeline.rememberPlace()
        composer.leaveTask()
        setPaused(true)
    }

    func focus() { composer.focus() }

    var isTyping: Bool { composer.hasKeyboard }

    func holdKeyboard() { timeline.holdKeyboard() }

    var mayTakeKeyboard: @MainActor () -> Bool {
        get { composer.mayTakeKeyboard }
        set { composer.mayTakeKeyboard = newValue }
    }

    func emphasize(_ emphasis: ComposerCard.Emphasis) { composer.emphasize(emphasis) }

    var suggestions: TaskSuggestionActions? { timeline.suggestions }
    var taskLinks: ConversationLinks { timeline.links }

    var findDoor: ConversationFindDoor { timeline.findDoor }

    func openFind() -> Bool {
        timeline.openFind { [weak self] in self?.composer.focus() }
    }

    func findNext(backward: Bool) -> Bool {
        timeline.findNext(backward: backward)
    }

    private func follow() {
        missedDrawing = isPaused && taskID != nil
        guard !missedDrawing else { return }
        pace.draw { draw() }
    }

    private func draw() {
        generation += 1
        let current = generation
        guard let taskID else {
            timeline.show(nil, conversationID: nil)
            return
        }
        let shown = withObservationTracking {
            _ = (CodexQuestionSkips.shared.itemIDs, CodexUnsentReplies.shared.replies)
            return model.conversations[taskID].map { conversation in
                Shown(conversation: conversation, presentation: conversation.presentation, task: model.task(taskID),
                      error: model.refusal(for: taskID),
                      reading: model.files.reading.map { L10n.format("Reading %@ from %@…", $0, model.name) },
                      isLoadingOlder: conversation.isLoadingOlder,
                      retries: model.showsRetry(in: conversation, isEditing: drafts.edits[taskID] != nil),
                      edits: model.taskControls, restores: model.offersFileRewind,
                      answersWhileWorking: model.showsNextSteps,
                      suggestionOptions: model.offersSuggestionOptions, subtasks: model.offersSubtasks,
                      limit: model.limitNotices(for: conversation), links: model.linkOffers,
                      handedOver: model.browser.taskID == taskID ? model.browser.watchedTab?.requestId : nil,
                      isStartingTurn: model.isStartingTurn(taskID), nextStepsWait: model.nextStepsWait,
                      switches: NewDesign.shows(.harnessSwitch) && model.showsHarnessSwitch ? conversation.switchMarks : [:])
            }
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.pace.drawSoon { [weak self] in self?.follow() }
            }
        }
        guard let shown else {
            timeline.show(nil, conversationID: taskID)
            return
        }
        let conversation = shown.conversation, task = shown.task
        let presentation = shown.handedOver.map { shown.presentation.withoutRequest($0) } ?? shown.presentation
        let error = shown.error
        if shown.retries != offersRetry {
            offersRetry = shown.retries
            if shown.retries {
                timeline.retry = { [weak self] turnID in self?.retry(turnID) }
                timeline.answerQuestion = { [weak self] turnID, answer in
                    self?.answerQuestion(turnID, answer, whileWorking: false)
                }
                timeline.implementPlan = { [weak self] turnID, _ in self?.implementPlan(turnID) }
            } else {
                timeline.retry = nil
                timeline.answerQuestion = nil
                timeline.implementPlan = nil
            }
        }
        if shown.answersWhileWorking != offersAnswerWhileWorking {
            offersAnswerWhileWorking = shown.answersWhileWorking
            if shown.answersWhileWorking {
                timeline.answerQuestionWhileWorking = { [weak self] turnID, answer in
                    self?.answerQuestion(turnID, answer, whileWorking: true)
                }
            } else {
                timeline.answerQuestionWhileWorking = nil
            }
        }
        let suggestions = SuggestionPlace(conversation: ObjectIdentifier(conversation), options: shown.suggestionOptions)
        if suggestions != offersSuggestions {
            offersSuggestions = suggestions
            timeline.senders = model.taskMessageSenders(in: conversation)
            timeline.suggestions = model.suggestionActions(in: conversation) { [weak self] id in
                self?.openTask(id.uuidString)
            }
        }
        let agents = AgentPlace(taskID: conversation.taskID, subtasks: shown.subtasks)
        if agents != offersAgents {
            offersAgents = agents
            timeline.agents = agentActions(agents)
        }
        if shown.links != offersLinks {
            offersLinks = shown.links
            timeline.links = links(shown.links)
        }
        if shown.edits != offersEdit {
            offersEdit = shown.edits
            if shown.edits {
                timeline.editMessage = { [weak self] turn in self?.beginEdit(turn) }
                timeline.fork = { [weak self] turn in
                    guard let self, let taskID = self.taskID else { return }
                    guard !self.model.presses.holds(RemoteSidebarMirror.sessionID(for: taskID)) else {
                        return WindowsBeep.refuse()
                    }
                    let end = WindowKeyboard.ask(lasting: .seconds(30))
                    self.model.fork(taskID, turnID: turn.id) { [weak self, model = self.model] response in
                        defer { end() }
                        if response.ok, let forked = response.taskId {
                            self?.openStarted(forked, taskID)
                        } else if !response.ok {
                            model.refuse(response.error, of: taskID)
                        }
                    }
                }
            } else {
                timeline.editMessage = nil
                timeline.fork = nil
            }
        }
        if shown.restores != offersRestore {
            offersRestore = shown.restores
            if shown.restores {
                timeline.restoreFiles = { [weak self] in self?.restoreFiles() }
            } else {
                timeline.restoreFiles = nil
            }
        }
        timeline.notices = shown.limit
        timeline.placedSwitches = shown.switches
        timeline.isStartingTurn = shown.isStartingTurn
        timeline.nextStepsWait = shown.nextStepsWait
        timeline.isLoadingEarlier = shown.isLoadingOlder
        timeline.problem = task?.notices?.error ?? error
        timeline.show(presentation, conversationID: taskID,
                      isLoading: !conversation.isLoaded)
        showNotices(task?.notices, harness: conversation.harness)
        WholeWords.show(error ?? "", in: refusal)
        refusal.visibility = (error ?? "").isEmpty ? .collapsed : .visible
        WholeWords.show(shown.reading ?? "", in: reading)
        reading.visibility = shown.reading == nil ? .collapsed : .visible
        logAnswer(presentation, title: task?.title)
    }

    private func opens(_ door: @MainActor () -> Void) {
        guard model.hasSnapshot else {
            model.commandError = RemoteHostModel.message(for: RemoteHostModel.notConnected, host: model.name)
            return
        }
        door()
    }

    private func links(_ place: RemoteLinkOffers) -> ConversationLinks {
        var links = ConversationLinks()
        links.filesAreOnHost = true
        links.openTask = { [weak self] in self?.openLink.task($0, $1) }
        links.openWeb = { [weak self] in self?.openLink.web($0) }
        if place.files {
            links.openFile = { [weak self] url in self?.opens { self?.openLink.file(url) } }
            links.openCopy = { [weak self] url, place in
                guard let self, let taskID = self.taskID, let file = RemoteFileReference.location(url) else { return }
                self.opens { self.model.openCopy(of: file.relativePath, taskID: taskID, in: place, doors: .thisPC) }
            }
        }
        if place.pages { links.openInPanel = { [weak self] url in self?.opens { self?.openLink.page(url) } } }
        if place.files, place.pages {
            links.openHostPage = { [weak self] url in self?.opens { self?.openLink.hostPage(url) } }
        }
        if place.changes { links.openChanges = { [weak self] path in self?.opens { self?.openLink.changes(path) } } }
        return links
    }

    private func agentActions(_ place: AgentPlace) -> ConversationAgentActions {
        var actions = ConversationAgentActions()
        actions.openThread = { [weak self] in self?.openTask($0) }
        guard place.subtasks else { return actions }
        let controls = agentControls
        actions.openSubtask = { [weak self] in self?.openDetail(.subtask(activityID: $0.id, title: $0.title)) }
        actions.stopSubtask = { [weak self] activity in
            Task { await self?.confirmStop(of: activity, in: place.taskID) }
        }
        actions.controlsSubtasks = { true }
        actions.state = { controls.state(in: place.taskID) }
        return actions
    }

    private func confirmStop(of activity: HarnessActivity, in taskID: String) async {
        let dialog = ContentDialog()
        dialog.title = L10n.string("Stop task")
        dialog.content = ConversationStyle.prose(activity.title, size: ConversationStyle.bodySize)
        dialog.primaryButtonText = L10n.string("Stop task")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
        agentControls.stop(activity.id, in: taskID) { [model] in
            let response = await model.response(to: .subtask(taskID: taskID, activityID: activity.id, stop: true))
            guard !response.ok else { return }
            throw HarnessAdapterError.capabilityUnavailable(RemoteHostModel.message(for: response.error, host: model.name))
        }
    }

    private func logAnswer(_ presentation: ConversationPresentation, title: String?) {
        let answer = presentation.turns.last?.answers.last.flatMap { item -> String? in
            guard case let .answer(text, isStreaming) = item.kind else { return nil }
            return "remote answer\(isStreaming ? " streaming" : ""): \(QAEventLog.masked(String(text.prefix(80))))"
        }
        let line = "\(title ?? "")\n\(answer ?? "")"
        guard line != loggedAnswer else { return }
        if loggedAnswer?.hasPrefix("\(title ?? "")\n") != true, let title { log.write("remote showing: \(QAEventLog.masked(title))") }
        loggedAnswer = line
        if let answer { log.write(answer) }
    }

    private func showNotices(_ shown: RemoteTaskNotices?, harness: HarnessKind) {
        guard shownNotices != .some(shown) else { return }
        shownNotices = .some(shown)
        let held = KeptKeyboard(in: notices)
        notices.children.clear()
        if let error = shown?.error, !error.isEmpty {
            notices.children.append(ConversationMessages.errorCard(
                ConversationTurnError(title: nil, message: error, isRecoverable: true), harness: harness, retry: nil,
                signIn: nil, surface: .remoteTask))
        }
        if let path = shown?.missingFolder {
            let line = FolderMissingLine(TaskFolderMissingNotice(
                missing: TaskFolderMissing(path: path, worktreeBranch: shown?.worktreeBranch),
                isRecreating: true, recreateWorktree: {}))
            missingFolder = line
            notices.children.append(line.view)
        }
        let lines = ProviderNoticeLines()
        lines.show(shown?.providerNotices)
        if lines.view.visibility == .visible { notices.children.append(lines.view) }
        providerLines = lines
        if let taskID, let move = shown?.accountMoveNotice(cancel: { [model] in
            model.send(.cancelAccountMove(taskID: taskID))
        }) {
            let line = AccountMoveLine(move)
            line.giveKeyboard = { [weak self] in self?.composer.focus() }
            accountMove = line
            notices.children.append(line.view)
        }
        notices.visibility = notices.children.size == 0 ? .collapsed : .visible
        WindowsTheme.conversationColumn(notices, top: notices.children.size == 0 ? 0 : 8)
        guard let held, !held.returns(to: notices) else { return }
        if held.isByPointer { composer.takeKeyboard() } else { timeline.holdKeyboard() }
    }

    private func answer(_ request: ConversationRequest, _ response: ConversationRequestResponse) {
        guard let taskID else { return }
        log.write("remote answered: \(QAEventLog.masked(response.title))")
        if timeline.requestHasKeyboard { composer.focus() }
        answers[request.id] = model.respond(taskID: taskID, requestID: request.id, route: response.route)
    }

    private func confirm(_ response: ConversationRequestResponse) async -> Bool {
        guard case let .providerAction(action) = response.route, action.kind == RemoteTurnProjection.Route.standing
        else { return true }
        log.write("remote asks: \(QAEventLog.masked(action.label))")
        let words = StackPanel()
        words.spacing = 8
        words.children.append(ConversationStyle.prose(action.label, size: ConversationStyle.bodySize, semibold: true))
        words.children.append(ConversationStyle.prose(
            L10n.format("This answer stays in effect on %@ after this request.", model.name), size: ConversationStyle.bodySize))
        let dialog = ContentDialog()
        dialog.title = L10n.string("Allow and save this rule?")
        dialog.content = words
        dialog.primaryButtonText = action.decision == .deny ? L10n.string("Deny") : L10n.string("Allow")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        ruleQuestion = dialog
        defer { if ruleQuestion == dialog { ruleQuestion = nil } }
        let result = try? await dialog.showAsync()?.get()
        return result == .primary
    }

    private func retry(_ turnID: String) {
        guard let taskID else { return }
        log.write("remote retry: \(turnID)")
        model.startTurn(taskID, .nextStep(taskID: taskID, turnID: turnID, action: .retry))
    }

    private func implementPlan(_ turnID: String) {
        guard let taskID else { return }
        log.write("remote implementing codex plan: \(turnID)")
        model.startTurn(taskID, .nextStep(taskID: taskID, turnID: turnID, action: .implementPlan))
    }

    private func answerQuestion(_ turnID: String, _ answer: String, whileWorking: Bool) {
        guard let taskID else { return }
        log.write("remote answered codex question: \(turnID)")
        model.answerQuestion(answer, turnID: turnID, in: taskID, whileWorking: whileWorking)
    }

    private func restoreFiles() {
        guard let taskID else { return }
        let id = RemoteSidebarMirror.sessionID(for: taskID)
        guard let session = model.sidebar.sessions.first(where: { $0.id == id }) else { return }
        FileRestoreDialog(.onHost(model, taskID: taskID, session: session), log: log).show(in: view)
    }

    private func beginEdit(_ turn: ConversationTurn) {
        guard let taskID, let text = turn.actions.editLatest?.text else { return }
        log.write("remote edit message: \(turn.id)")
        let draft = drafts.draft(for: taskID)
        drafts.queuedEdits.removeValue(forKey: taskID)?.keepWords(in: draft)
        drafts.edits[taskID] = .begin(turnID: turn.id, text: text, after: drafts.edits[taskID], in: draft)
        composer.focus()
    }
}
