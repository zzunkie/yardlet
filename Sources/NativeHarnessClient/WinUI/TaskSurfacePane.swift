import Foundation
import Observation
import UWP
@preconcurrency import WindowsFoundation
import WinUI

@MainActor
final class TaskSurfacePane {
    struct Window {
        var splits: SplitStore
        var isInFront: @MainActor () -> Bool
        var root: @MainActor () -> FrameworkElement?
        var handle: @MainActor () -> UInt64
        var actions: @MainActor () -> TaskActions?
        var openTask: @MainActor (SessionRecord.ID) -> Void
        var openSchedule: @MainActor (UUID) -> Void
        var manageConnectors: @MainActor (_ adding: Bool) -> Void
        var askForFolder: @MainActor (@escaping (URL?) -> Void) -> Void
        var startSuggestedTask: @MainActor (_ prompt: String, _ from: SessionRecord) -> Void
        var openSettings: @MainActor (SettingsDestination) -> Void
        var openAccounts: @MainActor (HarnessKind) -> Void

        @MainActor
        func offerResults(in links: inout ConversationLinks, of model: AppModel) {
            links.openSettings = openSettings
            links.schedules = ConversationScheduleDoors(center: model.scheduledTasks, open: openSchedule)
        }

        @MainActor
        func openChanges(of task: SessionRecord, in workspaces: TaskWorkspaceStore) {
            openTask(task.id)
            let workspace = workspaces.state(for: task.id)
            workspace.setPanels(TaskSurfaceNavigationProjection.showing("diff", in: workspace.panels))
            if workspace.sideDetail != nil { workspace.closePanelDetail() }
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
    private var besides: [BesideConversation] = []
    private let railChips = ComposerOptionChips()
    private let agentControls = TaskAgentControls()
    private lazy var agents = TaskAgentDoors(model: model, conversations: conversations, controls: agentControls) { [weak self] in
        self?.view
    }
    private lazy var railFeed = RailFeed(model: model, controls: agentControls) { [weak self] in
        self.map { WindowCover.shared.isBehind($0.conversation.view) } ?? false
    }
    var drag: TaskDrag? {
        didSet {
            railPane.drag = drag
            if let drag { sidePanel.offerDrags(drag) }
        }
    }
    private lazy var railPane = RailPane(
        preferences: model.sessionRailPreferences, workspaces: model.taskWorkspaces, log: log
    ) { [weak self, railChips] reading in self?.railActions(reading) ?? RailActions(chips: railChips) }
    private(set) var isPaused = false
    private(set) var isResting = false
    private let keptRows = KeptRows()
    var emphasis = ComposerCard.Emphasis.alone {
        didSet { for conversation in [conversation] + besides.map(\.conversation) { conversation.composer.emphasis = emphasis } }
    }

    init(model: AppModel, conversations: TaskConversations, signIn: HarnessSignIn, log: QAEventLog, window: Window) {
        self.model = model
        self.conversations = conversations
        self.log = log
        self.window = window
        self.signIn = signIn
        conversation = TaskConversationPane(model: model, conversations: conversations, signIn: signIn, log: log, window: window)
        conversation.onRead = { [weak self] in self?.showAround($0) }
        conversation.onDraw = { [weak self] in self?.drawAround($0) }
        timeline.findDoor.open = { [weak self] in _ = self?.openFind() }
        connectRail()
        connectBackgroundTasks()
        connectTerminal()
        connectSideChat()
    }

    var view: Grid { terminal.view }

    func show(_ id: SessionRecord.ID) {
        if isResting, id == sessionID {
            log.write("showing a kept task")
            composer.refreshFolder()
        }
        isResting = false
        keptRows.comeBack()
        conversation.show(id)
        pauseConversations()
        rail.setPaused(isPaused)
    }

    func rest() {
        guard !isResting else { return }
        isResting = true
        for conversation in [conversation] + besides.map(\.conversation) {
            conversation.timeline.rememberPlace()
            conversation.composer.leaveTask()
        }
        railChips.leaveTask()
        pauseConversations()
        sidePanel.show(nil)
        terminal.show(nil)
        rail.leaveTask()
        keptRows.leave { [weak self] in self?.letRowsGo() }
    }

    private func letRowsGo() {
        guard isResting else { return }
        for conversation in [conversation] + besides.map(\.conversation) { conversation.letRowsGo() }
        conversations.letUnusedGo()
    }

    func end() {
        onShow = { _ in }
        rest()
        keptRows.comeBack()
        sidePanel.show(nil)
        for conversation in [conversation] + besides.map(\.conversation) { conversation.end() }
    }

    func setPaused(_ paused: Bool) {
        isPaused = paused
        pauseConversations()
        terminal.isPaused = paused
        rail.setPaused(paused || isResting)
        railFeed.isUnseen = paused
    }

    private func pauseConversations() {
        let isUnseen = isPaused || isResting
        conversation.setPaused(isUnseen)
        for beside in besides { beside.setPaused(isUnseen) }
        sidePanel.isPaused = isUnseen
    }

    func setOnScreen(_ isOnScreen: Bool) {
        sidePanel.isOnScreen = isOnScreen
        terminal.isOnScreen = isOnScreen
    }

    func windowChanged(isActive: Bool) {
        composer.refreshFolder()
        if isActive { railFeed.refresh() }
    }

    func openFind() -> Bool {
        conversation.openFind()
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
        timeline.agents = session.map { agents.actions(for: $0, in: window.splits.id) { [weak self] in self?.sidePanel.open($0) } }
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
        beside.timeline.links.openChanges = { [weak self, weak beside] _ in
            if let task = beside?.session { self?.openChanges(of: task) }
        }
        return SideChatPane(model: model, beside: self.beside(beside), log: log)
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
            openChanges: { [weak self, weak beside] _ in
                if let task = beside?.session { self?.openChanges(of: task) }
            },
            startSuggestedTask: { [weak self, weak beside] prompt in
                if let task = beside?.session { self?.window.startSuggestedTask(prompt, task) }
            },
            pages: EmbeddedPageActions(draft: { [weak beside] in beside?.composer.add($0) }))
        window.offerResults(in: &beside.timeline.links, of: model)
        beside.composer.onContinueElsewhere = { [weak self] in self?.sidePanel.openTask($0) }
        return SidePanelTaskPane(model: model, splits: window.splits, beside: self.beside(beside),
                                 openTask: window.openTask)
    }

    private func beside(_ conversation: TaskConversationPane) -> BesideConversation {
        let beside = BesideConversation(conversation: conversation, agents: agents, log: log)
        besides.append(beside)
        conversation.composer.emphasis = emphasis
        return beside
    }

    private func openFile(_ url: URL, of task: SessionRecord) {
        guard !Self.sharesPanel(task, with: session) else { return sidePanel.openFile(url) }
        let shown = session?.id
        WorkspaceFilePlace.find(url, in: task.workspaceURL) { [weak self] place in
            guard let self, self.session?.id == shown else { return }
            if case let .folder(folder) = place {
                WindowsFileExplorer.open(folder)
                return
            }
            self.window.openTask(task.id)
            LocalRefusals.shared.clear(.opening)
            if !self.model.taskWorkspaces.state(for: task.id).openFileTab(place, in: task.workspaceURL) {
                WindowsBeep.refuse(place, of: url)
            }
        }
    }

    private func connectTerminal() {
        sidePanel.terminal = terminal
        sidePanel.taskTitle = { [model] id in model.store.sessions.first { $0.id == id }?.title ?? "" }
        sidePanel.attachElement = { [model] task, element in
            model.composerDrafts.tasks.draft(for: task).browserComments.append(element)
        }
        sidePanel.reviewNotes = { [model] id in
            let draft = model.composerDrafts.tasks.draft(for: id)
            return DiffLinesView.Notes(read: { draft.diffComments }, write: { draft.diffComments = $0 },
                                       edit: { draft.keepCommentEdit($1, of: $0) })
        }
        sidePanel.reviewChanged = { [weak self] id in
            if self?.sessionID == id { self?.railFeed.refresh() }
        }
        sidePanel.fileRewind = { [model] in model.taskFileRewindActions(of: $0) }
        sidePanel.lastTurn = { [model] id in
            model.store.sessions.first { $0.id == id }.map { AppModelRemoteBridge.lastTurn(of: $0, in: model) } ?? .notOffered
        }
        sidePanel.codexChanges = { [model] id in
            let list = CodexChangeList()
            return {
                guard let session = model.store.session(id),
                      HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline else { return [] }
                return AppModelRemoteBridge.codexState(of: session, in: model).map {
                    list.changes(from: $0, workspaceURL: session.workspaceURL)
                } ?? []
            }
        }
        sidePanel.fileTasks = { [weak self, model] id in
            FileTaskServices(currentTaskID: id, lookup: { await model.tasks(touching: $0) },
                             open: { [weak self] in self?.openFileTask($0) })
        }
        terminal.windowHandle = window.handle
        sidePanel.windowHandle = window.handle
        sidePanel.isInFront = window.isInFront
        terminal.isInFront = window.isInFront
        terminal.onLeave = { [weak self] in self?.sidePanel.leaveKeyboard() }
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
            guard let task = await model.task(linkedBy: link) else {
                log.write("task link: not found")
                return WindowsExternalApps.openMissingTask(link)
            }
            log.write("task link: \(QAEventLog.masked(task.title))")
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
        Task { [model, asking = window.splits.id] in await model.revealCall(item.callID, in: item.id, window: asking) }
    }

    private func connectBackgroundTasks() {
        let tray = conversation.backgroundTasks
        tray.railLists = { [weak self] card in
            guard let self, self.rail.isOnScreen else { return false }
            let preferences = self.model.sessionRailPreferences.preferences
            return NewDesign.shows(.rail) ? !preferences.isHidden(SessionRailInfoGroup.running) : !preferences.isHidden(card)
        }
        agents.connect(conversation) { [weak self] in self?.sidePanel.open($0) }
        rail.onPlace = { [weak tray] in tray?.read() }
    }

    private func connectRail() {
        rail.isPanelOpen = { [weak self] in self?.sidePanel.state.mode != nil }
        rail.onLoseKeyboard = { [weak self] in self?.timeline.holdKeyboard() }
        rail.onToggle = { [weak self] in self?.sidePanel.fit() }
        sidePanel.keepsRail = { [weak self] in self?.rail.isWanted ?? false }
        sidePanel.onCover = { [weak self] in self?.conversation.setCover($0) }
        let details = agents.details
        sidePanel.makeDetail = { [weak self] detail, target in
            guard let self, case let .local(id, _, _) = target else { return nil }
            return details.make(detail, in: id, links: self.timeline.links)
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
        actions.openFile = { [weak self] in self?.sidePanel.openFile($0) }
        actions.openInItsApp = { WindowsFileExplorer.openOrReveal($0) }
        actions.openChanges = { [weak self] in self?.openChanges() }
        actions.openBrowserTab = { [weak self] in self?.model.showBrowserTab($0, under: session.id) }
        if TaskAccountSwitch.supports(session.harness) {
            actions.chooseAccount = { [weak self] in self?.window.actions()?.chooseAccount(session.id) }
        }
        actions.checkUsage = { [weak self] in
            guard let model = self?.model else { return }
            Task { await model.checkUsageAccounts(policy: .ifOlderThan(60)) }
        }
        actions.chooseOption = { [weak self] id, value, apply in self?.composer.choose(id, value, apply) }
        actions.compact = composer.compact(reading.options, isRunning: AppModel.isWorking(session),
                                           isAttached: reading.isAttached, isEditing: reading.isEditing)
        actions.setConnector = { [weak self] id, on in self?.model.connectorCenter?.setConnector(id, on: on, inTask: session.id) }
        actions.signInConnector = { [weak self] in self?.composer.signInConnector($0) }
        actions.refreshConnectors = { [weak self] in await self?.model.refreshMCPServers(for: session) }
        actions.manageConnectors = window.manageConnectors
        actions.suggestions = timeline.suggestions
        actions.openTask = window.openTask
        actions.openDetail = { [weak self] in self?.sidePanel.open($0) }
        actions.answers = railAnswers(session)
        actions.openSchedule = window.openSchedule
        let changes = reading.content.changes
        actions.pullRequest = pullRequestActions(session.id, of: changes?.pullRequestState?.url ?? changes?.pullRequest?.url)
        actions.otherPullRequest = { [weak self, id = session.id] in
            self?.pullRequestActions(PullRequestDetailCenter.key(taskID: id, other: $0.url), of: $0.url)
        }
        connectStops(reading, to: &actions)
        return actions
    }

    private func openChanges() {
        if sidePanel.state.mode != .review { sidePanel.toggle(.review) }
    }

    private func openChanges(of task: SessionRecord) {
        guard !Self.sharesPanel(task, with: session) else { return openChanges() }
        window.openChanges(of: task, in: model.taskWorkspaces)
    }

    nonisolated static func sharesPanel(_ task: SessionRecord, with owner: SessionRecord?) -> Bool {
        guard let owner else { return false }
        return task.id == owner.id || Project.isSamePath(task.workspaceURL, owner.workspaceURL)
    }

    private func railAnswers(_ session: SessionRecord) -> RailAnswers {
        let model = model, conversations = conversations
        let answering: @MainActor (SessionRailAgents.Agent) -> SessionRecord? = { agent in
            let id = if case let .childTask(child) = agent.kind { child } else { session.id }
            return model.store.sessions.first { $0.id == id }
        }
        let isWorking: @MainActor (SessionRecord) -> Bool? = { task in
            if AppModel.isWorking(task) || model.codexPresentationBySessionID[task.id]?.activeTurnID != nil { return true }
            let isHeld = model.composerDrafts.tasks.draft(for: task.id).editState != nil || !model.followUps.queue(for: task.id).isEmpty
            return isHeld ? nil : false
        }
        return RailAnswers(
            respond: { agent, request, response in
                if let task = answering(agent) { conversations.answer(request, response, in: task) }
            },
            question: { agent in
                guard let task = answering(agent), isWorking(task) != nil else { return nil }
                return { answer in
                    guard let task = answering(agent) else { return }
                    conversations.answerQuestion(answer, whileWorking: isWorking(task) ?? false, in: task)
                }
            })
    }

    private func pullRequestActions(_ id: UUID, of url: URL?) -> RailPullRequestActions {
        let details = model.pullRequestDetails
        return RailPullRequestActions(
            refresh: { Task { await details.refresh(id) } },
            loadLog: { check in Task { await details.loadLog(taskID: id, check: check) } },
            closeLog: { details.closeLog(taskID: id, check: $0) },
            rerunFailed: { checks in Task { await details.rerunFailed(taskID: id, checks: checks) } },
            requestMerge: { [weak self] in self?.confirmMerge($0, in: id) },
            setAutoFix: { details.setAutoFix($0, taskID: id) },
            draftFix: { [weak self] in self?.composer.add($0) })
            .only { details.isAbout(url, taskID: id) }
    }

    private func confirmMerge(_ kind: PullRequestMergeRequest.Kind, in id: UUID) {
        let details = model.pullRequestDetails
        guard let asked = details.state(for: id)?.detail else { return }
        details.requestMerge(taskID: id, kind)
        let question = RailPullRequest.question(kind, number: asked.number)
        let dialog = ContentDialog()
        dialog.title = question.title
        dialog.primaryButtonText = question.confirm
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: view.xamlRoot)
        Task {
            guard let result = try? await dialog.showAsync()?.get(), result == .primary else {
                return details.cancelMerge(taskID: id)
            }
            guard details.state(for: id)?.detail?.url == asked.url else { return }
            details.requestMerge(taskID: id, kind, of: asked)
            await details.confirmMerge(taskID: id)
        }
    }

    private func connectStops(_ reading: RailFeed.Reading, to actions: inout RailActions) {
        let session = reading.session, model = model, agents = agents, controls = agentControls, task = session.id.uuidString
        let stopSubtask: @MainActor (HarnessActivity) -> Void = { agents.stopSubtask($0, in: session.id) }
        actions.stopAgent = { agent in
            switch agent.kind {
            case let .harnessSubtask(activity): stopSubtask(activity)
            case let .yardletAgent(id?, _):
                guard let run = model.sessionTools.run(id) else { return }
                controls.stop(agent.controlKey, in: task) { await model.stopAgentRun(run) }
            case let .childTask(id): controls.stop(agent.controlKey, in: task) { await model.stopChildTask(id) }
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
        actions.stopEverything = {
            agents.confirmStopAll {
                for row in rows { stopSubtask(row.activity) }
                guard hasTerminals else { return }
                LocalRefusals.shared.clear(.stopping)
                Task {
                    do {
                        try await model.stopAllCodexBackgroundTerminals(of: session)
                    } catch {
                        guard await !model.hasNoCodexBackgroundTerminals(session) else { return }
                        WindowsBeep.refuse(L10n.format("The background commands could not be stopped: %@",
                                                       error.localizedDescription), about: .stopping)
                    }
                }
            }
        }
    }
}
