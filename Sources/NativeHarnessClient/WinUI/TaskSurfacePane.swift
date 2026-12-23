import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TaskSurfacePane {
    struct Window {
        var root: @MainActor () -> FrameworkElement?
        var handle: @MainActor () -> UInt64
        var actions: @MainActor () -> TaskActions?
        var openTask: @MainActor (SessionRecord.ID) -> Void
        var openSchedule: @MainActor (UUID) -> Void
        var manageConnectors: @MainActor (_ adding: Bool) -> Void
        var askForFolder: @MainActor () -> URL?
    }

    let timeline = ConversationTimeline(answersFromComposer: true)
    let composer: TaskComposer
    private(set) lazy var rail = RailFrame(conversation: conversation, pane: railPane, feed: railFeed,
                                           workspaces: model.taskWorkspaces, log: log)
    private(set) lazy var sidePanel = TaskSidePanel(conversation: rail.view, workspaces: model.taskWorkspaces, log: log)
    private(set) lazy var terminal = TaskTerminalPanel(above: sidePanel.view, workspaces: model.taskWorkspaces, log: log)
    private(set) var sessionID: SessionRecord.ID?
    var onShow: @MainActor (SessionRecord?) -> Void = { _ in }
    private let model: AppModel
    private let conversations: TaskConversations
    private let log: QAEventLog
    private let window: Window
    private let conversation = Grid()
    private let railChips = ComposerOptionChips()
    private let agentControls = TaskAgentControls()
    private lazy var railFeed = RailFeed(model: model, controls: agentControls)
    private lazy var railPane = RailPane(
        preferences: model.sessionRailPreferences, workspaces: model.taskWorkspaces, log: log
    ) { [weak self, railChips] reading in self?.railActions(reading) ?? RailActions(chips: railChips) }
    private var reads = 0
    private let pace = RedrawPace()
    private var isPaused = false
    private(set) var isResting = false
    private var drawnSessionID: SessionRecord.ID?
    private var loggedAnswer: String?

    init(model: AppModel, conversations: TaskConversations, signIn: HarnessSignIn, log: QAEventLog, window: Window) {
        self.model = model
        self.conversations = conversations
        self.log = log
        self.window = window
        composer = TaskComposer(model: model, log: log)
        place()
        connectTimeline(signIn)
        connectComposer()
        connectRail()
        connectTerminal()
    }

    var view: Grid { terminal.view }

    func show(_ id: SessionRecord.ID) {
        sessionID = id
        isResting = false
        rail.setPaused(isPaused)
        if let session { conversations.prepare(session) }
        read()
    }

    func rest() {
        guard !isResting else { return }
        isResting = true
        reads += 1
        terminal.show(nil)
        rail.setPaused(true)
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        rail.setPaused(paused || isResting)
    }

    func windowChanged(isActive: Bool) {
        composer.refreshFolder()
        if isActive { railFeed.refresh() }
    }

    func openFind() -> Bool {
        timeline.openFind { [weak self] in self?.composer.focus() }
    }

    private var session: SessionRecord? {
        sessionID.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private func place() {
        for height in [GridLength(value: 1, gridUnitType: .star), GridLength(value: 0, gridUnitType: .auto),
                       GridLength(value: 0, gridUnitType: .auto)] {
            let row = RowDefinition()
            row.height = height
            conversation.rowDefinitions.append(row)
        }
        conversation.children.append(timeline.view)
        let aboveComposer = StackPanel()
        aboveComposer.children.append(composer.editBanner)
        aboveComposer.children.append(composer.noticeView)
        aboveComposer.children.append(composer.accountMoveView)
        aboveComposer.children.append(composer.statusView)
        try? Grid.setRow(aboveComposer, 1)
        conversation.children.append(aboveComposer)
        try? Grid.setRow(composer.view, 2)
        conversation.children.append(composer.view)
    }

    private func connectTimeline(_ signIn: HarnessSignIn) {
        timeline.respond = { [weak self] request, response in self?.answer(request, response) }
        timeline.retry = { [weak self] turnID in self?.retry(turnID) }
        timeline.restoreRequest = { [weak self] draft in self?.restoreRequest(draft) }
        timeline.editMessage = { [weak self] turn in self?.editMessage(turn) }
        timeline.restoreFiles = { [weak self] in self?.restoreFiles() }
        timeline.answerQuestion = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: false) }
        timeline.answerQuestionWhileWorking = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: true) }
        timeline.signIn = signIn
        timeline.loadEarlier = { [weak self] in
            guard let self, let session = self.session else { return }
            Task { await self.model.readEarlierConversation(of: session) }
        }
        timeline.loadMoreItems = { [weak self] turnID in
            guard let self, let session = self.session else { return }
            Task { await self.model.loadMoreCodexItems(for: session, turnID: turnID) }
        }
        timeline.showHarnessSettings = { [weak self] in
            guard let self, let id = self.session?.id else { return }
            self.window.actions()?.showHarnessSettings(id)
        }
    }

    private func connectComposer() {
        composer.windowHandle = window.handle
        composer.onManageConnectors = window.manageConnectors
        composer.onShowHarnessSettings = { [weak self] id, section in
            self?.window.actions()?.showHarnessSettings(id, section: section)
        }
        composer.onRename = { [weak self] id in self?.window.actions()?.rename(id) }
        composer.onContinueElsewhere = window.openTask
        composer.onBranch = { [weak self] id, point in
            guard let actions = self?.window.actions() else { return }
            Task { await actions.branch(id, at: point) }
        }
    }

    private func read() {
        pace.draw { draw() }
    }

    private func draw() {
        reads += 1
        let read = reads
        let (session, presentation, error, loading, hasTasks, notices, forks) = withObservationTracking {
            let session = session
            return (session, session.map(conversations.presentation(of:)), session.flatMap { model.errorBySessionID[$0.id] },
                    session.map { model.isReadingSavedConversation($0.id) } ?? false,
                    !model.store.sessions.isEmpty, session.flatMap { model.providerNotices(for: $0) },
                    session.map { model.canBranch($0) } ?? false)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, read == self.reads else { return }
                self.pace.drawSoon { [weak self] in self?.read() }
            }
        }
        sidePanel.show(session.map {
            .local(id: $0.id, workspace: $0.workspaceURL, additionalRoots: $0.additionalRootURLs)
        })
        terminal.show(session.map {
            TaskTerminalPanel.Target(id: $0.id, folder: $0.workspaceURL, additionalFolders: $0.additionalRootURLs)
        })
        onShow(session)
        if session?.id != drawnSessionID {
            drawnSessionID = session?.id
            if let session { log.write("showing: \(session.title)") }
            composer.show(session?.id)
            timeline.suggestions = session.map { session in
                model.taskSuggestionActions(for: session, askForFolder: window.askForFolder,
                                            openTask: { [weak self] in self?.model.revealTask($0) })
            }
            timeline.agents = session.map(agentActions)
            railFeed.suggestions = timeline.suggestions
            rail.show(session?.id)
        }
        let placeholder = session != nil ? (error ?? (loading ? L10n.string("Loading…") : nil)) : hasTasks ? L10n.string("Choose a task") : L10n.string("No tasks")
        timeline.workspaceURL = session?.workspaceURL
        if forks != (timeline.fork != nil) {
            let fork: @MainActor (ConversationTurn) -> Void = { [weak self] turn in self?.fork(turn) }
            timeline.fork = forks ? fork : nil
        }
        timeline.notices = notices
        timeline.show(presentation, conversationID: session?.id.uuidString, placeholder: placeholder)
        if let latest = presentation?.turns.last.flatMap({ Self.latestText(of: $0) }) {
            let line = "answer\(latest.isStreaming ? " streaming" : ""): \(latest.text.prefix(80))"
            if line != loggedAnswer {
                loggedAnswer = line
                log.write(line)
            }
        }
    }

    private func connectTerminal() {
        sidePanel.terminal = terminal
        sidePanel.taskTitle = { [model] id in model.store.sessions.first { $0.id == id }?.title ?? "" }
        sidePanel.attachElement = { [model] task, element in
            model.composerDrafts.tasks.draft(for: task).browserComments.append(element)
        }
        terminal.windowHandle = window.handle
        sidePanel.windowHandle = window.handle
        terminal.onLeave = { [weak self] in self?.composer.focus() }
        sidePanel.onLeave = { [weak self] in self?.composer.focus() }
        timeline.links = ConversationLinks(runInTerminal: { [weak self] in self?.terminal.run($0) },
                                           openTask: { [weak self] in self?.openTask($0, in: $1) },
                                           openFile: { [weak self] in self?.sidePanel.openFile($0) },
                                           openInPanel: { [weak self] in self?.sidePanel.openPage($0) })
        terminal.attachSelection = { [weak self] selection, title in self?.composer.attach(selection, from: title) }
    }

    private func openTask(_ link: TaskLink, in place: TaskLinkPlace?) {
        guard let session = model.store.sessions.first(where: { $0.id == sessionID }) else { return }
        Task {
            if case let .conversation(id) = link,
               let subagent = await model.antigravitySubagents(of: session).first(where: { UUID(uuidString: $0.conversationID) == id }) {
                sidePanel.open(.panel(.antigravitySubagent(subagent.conversationID, title: subagent.displayTitle)))
                return
            }
            guard let task = await model.task(linkedBy: link) else { return log.write("task link: not found") }
            log.write("task link: \(task.title)")
            switch place {
            case .newTab: window.actions()?.openInNewTab?(task.id)
            case .splitView: window.actions()?.openInSplitView?(task.id)
            case .sidePanel, nil: window.openTask(task.id)
            }
        }
    }

    private func connectRail() {
        rail.isPanelOpen = { [weak self] in self?.sidePanel.state.mode != nil }
        rail.onToggle = { [weak self] in self?.sidePanel.fit() }
        sidePanel.keepsRail = { [weak self] in self?.rail.isWanted ?? false }
        let details = TaskDetailPanes(model: model, controls: agentControls) { [conversations] request, response, session in
            conversations.answer(request, response, in: session)
        }
        sidePanel.makeDetail = { detail, target, onClose in
            guard case let .local(id, _, _) = target else { return nil }
            return details.make(detail, in: id, onClose: onClose)
        }
        railFeed.onRead = { [weak self] in self?.railPane.show($0) }
        railChips.host = window.root
        railChips.choose = { [weak self] id, value, apply in self?.composer.choose(id, value, apply) }
        railChips.prepareModels = { [weak self] in await self?.composer.prepareModels(hasChoices: $0) }
        railChips.prepare = { [weak self] in await self?.composer.prepareSettings() }
        railChips.redraw = { [weak self] in
            self?.railFeed.read()
            self?.railPane.redraw(.settings)
        }
    }

    private func railActions(_ reading: RailFeed.Reading) -> RailActions {
        let session = reading.session
        var actions = RailActions(chips: railChips)
        actions.openURL = { WindowsBrowser.openLink($0) }
        actions.reveal = { WindowsFileExplorer.reveal($0) }
        actions.openFile = { url in
            let opens = SessionRailContent.documentExtensions.contains(url.pathExtension.lowercased())
            if opens { WindowsFileExplorer.open(url) } else { WindowsFileExplorer.reveal(url) }
        }
        actions.openChanges = { [weak self] in
            guard let self, self.sidePanel.state.mode != .review else { return }
            self.sidePanel.toggle(.review)
        }
        if TaskAccountSwitch.supports(session.harness) {
            actions.chooseAccount = { [weak self] in self?.window.actions()?.chooseAccount(session.id) }
        }
        actions.chooseOption = { [weak self] id, value, apply in self?.composer.choose(id, value, apply) }
        actions.compact = composer.compact(reading.options)
        actions.setConnector = { [weak self] id, on in self?.model.connectorCenter?.setConnector(id, on: on, inTask: session.id) }
        actions.signInConnector = { [weak self] in self?.composer.signInConnector($0) }
        actions.manageConnectors = window.manageConnectors
        actions.suggestions = timeline.suggestions
        actions.openTask = window.openTask
        actions.openDetail = { [weak self] in self?.sidePanel.open($0) }
        actions.answers = railAnswers(session)
        actions.openSchedule = window.openSchedule
        actions.pullRequest = pullRequestActions(session)
        connectStops(reading, to: &actions)
        return actions
    }

    private func railAnswers(_ session: SessionRecord) -> RailAnswers {
        let model = model, conversations = conversations
        let answering: @MainActor (SessionRailAgents.Agent) -> SessionRecord? = { agent in
            guard case let .childTask(id) = agent.kind else { return session }
            return model.store.sessions.first { $0.id == id }
        }
        return RailAnswers(
            respond: { agent, request, response in
                if let task = answering(agent) { conversations.answer(request, response, in: task) }
            },
            question: { agent in
                guard let task = answering(agent) else { return nil }
                let isWorking = task.status == .running || task.status == .waitingForApproval
                    || model.codexPresentationBySessionID[task.id]?.activeTurnID != nil
                guard isWorking || (model.composerDrafts.tasks.draft(for: task.id).editState == nil
                    && model.followUps.queue(for: task.id).isEmpty) else { return nil }
                return { conversations.answerQuestion($0, whileWorking: isWorking, in: task) }
            })
    }

    private func pullRequestActions(_ session: SessionRecord) -> RailPullRequestActions {
        let id = session.id, details = model.pullRequestDetails
        return RailPullRequestActions(
            refresh: { Task { await details.refresh(id) } },
            loadLog: { check in Task { await details.loadLog(taskID: id, check: check) } },
            closeLog: { details.closeLog(taskID: id, check: $0) },
            rerunFailed: { checks in Task { await details.rerunFailed(taskID: id, checks: checks) } },
            requestMerge: { [weak self] in self?.confirmMerge($0, in: id) },
            setAutoFix: { details.setAutoFix($0, taskID: id) },
            draftFix: { [weak self] in self?.composer.add($0) })
    }

    private func confirmMerge(_ kind: PullRequestMergeRequest.Kind, in id: SessionRecord.ID) {
        let details = model.pullRequestDetails
        guard let number = details.state(for: id)?.detail?.number else { return }
        details.requestMerge(taskID: id, kind)
        let question = RailPullRequest.question(kind, number: number)
        let dialog = ContentDialog()
        dialog.title = question.title
        dialog.primaryButtonText = question.confirm
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.xamlRoot = view.xamlRoot
        dialog.requestedTheme = view.actualTheme
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else {
                return details.cancelMerge(taskID: id)
            }
            await details.confirmMerge(taskID: id)
        }
    }

    private func agentActions(_ session: SessionRecord) -> ConversationAgentActions {
        let id = session.id, model = model, controls = agentControls
        var actions = ConversationAgentActions()
        actions.openThread = { threadID in
            Task { await model.openCodexSubagent(threadID: threadID, from: session) }
        }
        actions.openSubtask = { [weak self] in
            self?.sidePanel.open(.subtask(activityID: $0.id, title: $0.title))
        }
        actions.stopSubtask = { [weak self] in self?.stopSubtask($0, in: id) }
        actions.runInBackground = { activity in
            controls.moveToBackground(activity.id, in: id.uuidString) {
                guard let session = model.store.sessions.first(where: { $0.id == id }) else { return }
                try await model.backgroundClaudeSubtask(activityID: activity.id, from: session)
            }
        }
        actions.controlsSubtasks = { model.isAttached(id) }
        actions.state = { controls.state(in: id.uuidString) }
        actions.run = { model.sessionTools.run(agentID: $0, prompt: $1, hostTaskID: id) }
        actions.openRun = { [weak self] in self?.sidePanel.open(.panel(.agentRun($0.id, title: $0.name))) }
        actions.stopRun = { run in Task { await model.stopAgentRun(run) } }
        return actions
    }

    private func stopSubtask(_ activity: HarnessActivity, in id: SessionRecord.ID) {
        agentControls.stop(activity.id, in: id.uuidString) { [model] in
            guard let session = model.store.sessions.first(where: { $0.id == id }) else { return }
            try await model.stopClaudeSubtask(activityID: activity.id, from: session)
        }
    }

    private func connectStops(_ reading: RailFeed.Reading, to actions: inout RailActions) {
        let session = reading.session, model = model, controls = agentControls, task = session.id.uuidString
        let stopSubtask: @MainActor (HarnessActivity) -> Void = { [weak self] in self?.stopSubtask($0, in: session.id) }
        actions.stopAgent = { agent in
            switch agent.kind {
            case let .harnessSubtask(activity): stopSubtask(activity)
            case let .yardletAgent(id?, _):
                guard let run = model.sessionTools.run(id) else { return }
                controls.stop(agent.controlKey, in: task) { await model.stopAgentRun(run) }
            default: break
            }
        }
        guard reading.isAttached else { return }
        actions.stopTask = stopSubtask
        actions.stopTerminal = { terminal in
            controls.stop(terminal.id, in: task) { try await model.stopCodexBackgroundTerminal(terminal.processID, of: session) }
        }
        let rows = (reading.content.backgroundTasks?.rows ?? []).filter(\.canStop)
        let hasTerminals = !reading.content.backgroundTerminals.isEmpty
        actions.stopEverything = { [weak self] in
            self?.confirmStopAll {
                for row in rows { stopSubtask(row.activity) }
                if hasTerminals { Task { try? await model.stopAllCodexBackgroundTerminals(of: session) } }
            }
        }
    }

    private func confirmStopAll(_ stop: @escaping @MainActor () -> Void) {
        let dialog = ContentDialog()
        dialog.title = L10n.string("Stop all running tasks?")
        dialog.primaryButtonText = L10n.string("Stop all")
        dialog.closeButtonText = L10n.string("Keep running")
        dialog.defaultButton = .close
        dialog.xamlRoot = view.xamlRoot
        dialog.requestedTheme = view.actualTheme
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else { return }
            stop()
        }
    }

    private static func latestText(of turn: ConversationTurn) -> (text: String, isStreaming: Bool)? {
        for item in (turn.work + turn.answers).reversed() {
            switch item.kind {
            case let .answer(text, isStreaming), let .commentary(text, isStreaming): return (text, isStreaming)
            default: continue
            }
        }
        return nil
    }

    private func answer(_ request: ConversationRequest, _ response: ConversationRequestResponse) {
        guard let session = session else { return }
        conversations.answer(request, response, in: session)
    }

    private func retry(_ turnID: String) {
        guard let session = session else { return }
        log.write("retry: \(turnID)")
        Task { await model.retryTurn(turnID, in: session) }
    }

    private func answerQuestion(_ answer: String, whileWorking: Bool) {
        guard let session = session else { return }
        conversations.answerQuestion(answer, whileWorking: whileWorking, in: session)
    }

    private func restoreRequest(_ draft: CodexComposerDraft) {
        guard let session = session else { return }
        log.write("edit request")
        model.composerDrafts.tasks.draft(for: session.id).restore(draft)
        model.composerDrafts.persistNow()
    }

    private func fork(_ turn: ConversationTurn) {
        guard let session = session, let actions = window.actions() else { return }
        let isOwnTurn = model.codexPresentationBySessionID[session.id]?.thread?.turns.contains { $0.id == turn.id } == true
        Task { await actions.branch(session.id, at: isOwnTurn ? .turn(turn.id) : .latest) }
    }

    private func restoreFiles() {
        guard let session = session else { return }
        FileRestoreDialog(model: model, session: session, log: log).show(in: view)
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
