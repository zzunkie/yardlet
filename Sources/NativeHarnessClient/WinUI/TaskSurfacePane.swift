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
        var startSuggestedTask: @MainActor (_ prompt: String, _ from: SessionRecord) -> Void
        var openSettings: @MainActor (SettingsDestination) -> Void

        @MainActor
        func offerResults(in links: inout ConversationLinks, of model: AppModel) {
            links.openSettings = openSettings
            links.schedules = ConversationScheduleDoors(center: model.scheduledTasks, open: openSchedule)
        }
    }

    private let conversation: TaskConversationPane
    var timeline: ConversationTimeline { conversation.timeline }
    var composer: TaskComposer { conversation.composer }
    var sessionID: SessionRecord.ID? { conversation.sessionID }
    private(set) lazy var rail = RailFrame(conversation: conversation.view, pane: railPane, feed: railFeed,
                                           workspaces: model.taskWorkspaces, log: log)
    private(set) lazy var sidePanel = TaskSidePanel(conversation: rail.view, workspaces: model.taskWorkspaces, log: log)
    private(set) lazy var terminal = TaskTerminalPanel(above: sidePanel.view, workspaces: model.taskWorkspaces, log: log)
    var onShow: @MainActor (SessionRecord?) -> Void = { _ in }
    private let model: AppModel
    private let conversations: TaskConversations
    private let log: QAEventLog
    private let window: Window
    private let signIn: HarnessSignIn
    private lazy var sideChat = makeSideChat()
    private lazy var panelTask = makePanelTask()
    private var besides: [TaskConversationPane] = []
    private let railChips = ComposerOptionChips()
    private let agentControls = TaskAgentControls()
    private lazy var railFeed = RailFeed(model: model, controls: agentControls)
    var drag: TaskDrag? {
        didSet {
            railPane.drag = drag
            if let drag { sidePanel.offerDrags(drag) }
        }
    }
    private lazy var railPane = RailPane(
        preferences: model.sessionRailPreferences, workspaces: model.taskWorkspaces, log: log
    ) { [weak self, railChips] reading in self?.railActions(reading) ?? RailActions(chips: railChips) }
    private var isPaused = false
    private(set) var isResting = false

    init(model: AppModel, conversations: TaskConversations, signIn: HarnessSignIn, log: QAEventLog, window: Window) {
        self.model = model
        self.conversations = conversations
        self.log = log
        self.window = window
        self.signIn = signIn
        conversation = TaskConversationPane(model: model, conversations: conversations, signIn: signIn, log: log, window: window)
        conversation.onRead = { [weak self] in self?.showAround($0) }
        conversation.onDraw = { [weak self] in self?.drawAround($0) }
        connectRail()
        connectBackgroundTasks()
        connectTerminal()
        connectSideChat()
    }

    var view: Grid { terminal.view }

    func show(_ id: SessionRecord.ID) {
        isResting = false
        rail.setPaused(isPaused)
        conversation.show(id)
        pauseConversations()
    }

    func rest() {
        guard !isResting else { return }
        isResting = true
        pauseConversations()
        terminal.show(nil)
        rail.setPaused(true)
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        rail.setPaused(paused || isResting)
        pauseConversations()
    }

    private func pauseConversations() {
        for conversation in [conversation] + besides { conversation.setPaused(isPaused || isResting) }
    }

    func windowChanged(isActive: Bool) {
        composer.refreshFolder()
        if isActive { railFeed.refresh() }
    }

    func openFind() -> Bool {
        timeline.openFind { [weak self] in self?.composer.focus() }
    }

    private var session: SessionRecord? { conversation.session }

    private func showAround(_ session: SessionRecord?) {
        sidePanel.show(session.map {
            .local(id: $0.id, workspace: $0.workspaceURL, additionalRoots: $0.additionalRootURLs)
        })
        terminal.show(session.map {
            TaskTerminalPanel.Target(id: $0.id, folder: $0.workspaceURL, additionalFolders: $0.additionalRootURLs)
        })
        onShow(session)
    }

    private func drawAround(_ session: SessionRecord?) {
        timeline.agents = session.map(agentActions)
        railFeed.suggestions = timeline.suggestions
        rail.show(session?.id)
    }

    private func connectSideChat() {
        sidePanel.sideChat = { [weak self] in self?.sideChat }
        sidePanel.tasks = SidePanelTasks(model: model) { [weak self] in self?.panelTask }
        composer.onOpenSideChat = { [weak self] in self?.sidePanel.openSideChat() }
    }

    private func makeSideChat() -> SideChatPane {
        let beside = TaskConversationPane(model: model, conversations: conversations, signIn: signIn, log: log,
                                          window: window, place: .sideChat)
        beside.timeline.links = timeline.links
        beside.timeline.links.pages.draft = { [weak beside] in beside?.composer.add($0) }
        besides.append(beside)
        return SideChatPane(model: model, conversation: beside, log: log)
    }

    private func makePanelTask() -> SidePanelTaskPane {
        let beside = TaskConversationPane(model: model, conversations: conversations, signIn: signIn, log: log,
                                          window: window, place: .panelTask)
        beside.timeline.links = ConversationLinks(
            openTask: { [weak self, weak beside] link, place in
                if let task = beside?.session { self?.openTask(link, in: place, from: task) }
            },
            openFile: { [weak self, weak beside] url in
                if let task = beside?.session { self?.openFile(url, of: task) }
            },
            openInPanel: { [weak self] in self?.sidePanel.openPage($0) },
            startSuggestedTask: { [weak self, weak beside] prompt in
                if let task = beside?.session { self?.window.startSuggestedTask(prompt, task) }
            },
            pages: EmbeddedPageActions(draft: { [weak beside] in beside?.composer.add($0) }))
        window.offerResults(in: &beside.timeline.links, of: model)
        besides.append(beside)
        return SidePanelTaskPane(model: model, conversation: beside, openTask: window.openTask)
    }

    private func openFile(_ url: URL, of task: SessionRecord) {
        if let folder = WorkspaceFileLocation.folder(url, in: task.workspaceURL) {
            WindowsFileExplorer.open(folder)
            return
        }
        guard task.workspaceURL != session?.workspaceURL else { return sidePanel.openFile(url) }
        window.openTask(task.id)
        if !model.taskWorkspaces.state(for: task.id).openFileTab(url, in: task.workspaceURL) { WindowsBeep.refuse() }
    }

    private func connectTerminal() {
        sidePanel.terminal = terminal
        sidePanel.taskTitle = { [model] id in model.store.sessions.first { $0.id == id }?.title ?? "" }
        sidePanel.attachElement = { [model] task, element in
            model.composerDrafts.tasks.draft(for: task).browserComments.append(element)
        }
        sidePanel.reviewNotes = { [model] id in
            let draft = model.composerDrafts.tasks.draft(for: id)
            return DiffLinesView.Notes(read: { draft.diffComments }, write: { draft.diffComments = $0 })
        }
        sidePanel.lastTurn = { [model] id in
            model.store.sessions.first { $0.id == id }.map { AppModelRemoteBridge.lastTurn(of: $0, in: model) } ?? .notOffered
        }
        sidePanel.codexChanges = { [model] id in
            guard let session = model.store.sessions.first(where: { $0.id == id }),
                  HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline else { return nil }
            return {
                AppModelRemoteBridge.codexState(of: session, in: model).map {
                    CodexWorkSurfaceProjection.changes(from: $0, workspaceURL: session.workspaceURL)
                } ?? []
            }
        }
        sidePanel.fileTasks = { [weak self, model] id in
            FileTaskServices(currentTaskID: id, lookup: { await model.tasks(touching: $0) },
                             open: { [weak self] in self?.openFileTask($0) })
        }
        terminal.windowHandle = window.handle
        sidePanel.windowHandle = window.handle
        terminal.onLeave = { [weak self] in self?.composer.focus() }
        sidePanel.onLeave = { [weak self] in self?.composer.focus() }
        timeline.links = ConversationLinks(runInTerminal: { [weak self] in self?.terminal.run($0) },
                                           openTask: { [weak self] link, place in
                                               if let self, let task = self.session { self.openTask(link, in: place, from: task) }
                                           },
                                           openFile: { [weak self] in self?.sidePanel.openFile($0) },
                                           openInPanel: { [weak self] in self?.sidePanel.openPage($0) },
                                           openChanges: { [weak self] _ in self?.openChanges() },
                                           startSuggestedTask: { [weak self] prompt in
                                               if let self, let task = self.session { self.window.startSuggestedTask(prompt, task) }
                                           },
                                           pages: EmbeddedPageActions(draft: { [weak self] in self?.composer.add($0) }))
        window.offerResults(in: &timeline.links, of: model)
        terminal.attachSelection = { [weak self] selection, title in self?.composer.attach(selection, from: title) }
    }

    private func openTask(_ link: TaskLink, in place: TaskLinkPlace?, from session: SessionRecord) {
        let owner = sessionID
        Task {
            if case let .conversation(id) = link,
               let subagent = await model.antigravitySubagents(of: session).first(where: { UUID(uuidString: $0.conversationID) == id }) {
                guard session.id == sessionID else { return window.openTask(session.id) }
                sidePanel.open(.panel(.antigravitySubagent(subagent.conversationID, title: subagent.displayTitle)))
                return
            }
            guard let task = await model.task(linkedBy: link) else { return log.write("task link: not found") }
            log.write("task link: \(task.title)")
            switch place {
            case .newTab: window.actions()?.openInNewTab?(task.id)
            case .splitView: window.actions()?.openInSplitView?(task.id)
            case .sidePanel: if owner == sessionID { sidePanel.openTask(task.id) }
            case nil: window.openTask(task.id)
            }
        }
    }

    private func openFileTask(_ item: FileTasks.Item) {
        if TaskKeys.isControlDown, let openInNewTab = window.actions()?.openInNewTab {
            openInNewTab(item.id)
        } else {
            window.openTask(item.id)
        }
        Task { [model] in await model.revealCall(item.callID, in: item.id) }
    }

    private func connectBackgroundTasks() {
        let tray = conversation.backgroundTasks
        tray.railLists = { [weak self] card in
            guard let self, self.rail.isOnScreen else { return false }
            return !self.model.sessionRailPreferences.preferences.isHidden(card)
        }
        tray.controls = { [weak self] in
            guard let self, let id = self.sessionID else { return HarnessActivityControlState() }
            return self.agentControls.state(in: id.uuidString)
        }
        tray.open = { [weak self] in self?.sidePanel.open($0) }
        tray.stop = { [weak self] activity in
            guard let self, let id = self.sessionID else { return }
            self.stopSubtask(activity, in: id)
        }
        tray.stopAll = { [weak self] in self?.confirmStopAll($0) }
        rail.onPlace = { [weak tray] in tray?.read() }
    }

    private func connectRail() {
        rail.isPanelOpen = { [weak self] in self?.sidePanel.state.mode != nil }
        rail.onToggle = { [weak self] in self?.sidePanel.fit() }
        sidePanel.keepsRail = { [weak self] in self?.rail.isWanted ?? false }
        let details = TaskDetailPanes(model: model, controls: agentControls) { [conversations] request, response, session in
            conversations.answer(request, response, in: session)
        }
        sidePanel.makeDetail = { detail, target in
            guard case let .local(id, _, _) = target else { return nil }
            return details.make(detail, in: id)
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
        actions.openFile = { WindowsFileExplorer.openOrReveal($0) }
        actions.openChanges = { [weak self] in self?.openChanges() }
        actions.openBrowserTab = { [weak self] in self?.model.showBrowserTab($0, under: session.id) }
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

    private func openChanges() {
        if sidePanel.state.mode != .review { sidePanel.toggle(.review) }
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
}
