import Foundation
import Observation
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

@MainActor
final class MainWindow {
    private let model: AppModel
    private let directory: RemoteHostDirectory
    private let log = QAEventLog.shared
    private let window = Window()
    private let root = Grid()
    private let content = Border()
    private var sidebar: TaskSidebar?
    private var actions: TaskActions?
    private var header: TaskHeader?
    private var chrome: WindowChrome?
    private var keys: TaskKeys?
    private var splitter: SidebarSplitter?
    private lazy var placement = WindowPlacement(window: window, key: DesktopWindowPlacement.mainWindowKey,
                                                 keepsPosition: true)
    private let timeline = ConversationTimeline(answersFromComposer: true)
    private let composer: TaskComposer
    private var projectionCaches: [SessionRecord.ID: ConversationProjectionCache] = [:]
    private var preparedSessionIDs: Set<SessionRecord.ID> = []
    private var conversationGeneration = 0
    private var shownSessionID: SessionRecord.ID?
    private var loggedAnswer: String?
    private let taskPane = Grid()
    private var newTask: NewTaskPane?
    private let signIn: HarnessSignIn
    private var importPane: ImportConversationPane?
    private var hostWindows: [String: RemoteHostWindow] = [:]
    private var settings: SettingsPane?
    private enum Shown { case task, newTask, other }
    private var shown = Shown.task {
        didSet { model.setShowsTasks(shown == .task, inWindow: windowID) }
    }
    private let windowID = UUID()
    var onTrayPreferenceChange: () -> Void = {}

    init(model: AppModel, directory: RemoteHostDirectory) {
        self.model = model
        self.directory = directory
        signIn = HarnessSignIn(model: model)
        composer = TaskComposer(model: model, log: QAEventLog.shared)
    }

    func open() {
        model.setShowsTasks(true, inWindow: windowID)
        placement.restore()
        window.closed.addHandler { [weak self] _, _ in self?.placement.save() }

        let grid = taskPane
        let conversationRow = RowDefinition()
        conversationRow.height = GridLength(value: 1, gridUnitType: .star)
        let noticeRow = RowDefinition()
        noticeRow.height = GridLength(value: 0, gridUnitType: .auto)
        let composerRow = RowDefinition()
        composerRow.height = GridLength(value: 0, gridUnitType: .auto)
        grid.rowDefinitions.append(conversationRow)
        grid.rowDefinitions.append(noticeRow)
        grid.rowDefinitions.append(composerRow)
        grid.children.append(timeline.view)
        let aboveComposer = StackPanel()
        aboveComposer.children.append(composer.editBanner)
        aboveComposer.children.append(composer.noticeView)
        try? Grid.setRow(aboveComposer, 1)
        grid.children.append(aboveComposer)
        try? Grid.setRow(composer.view, 2)
        grid.children.append(composer.view)
        composer.windowHandle = { [weak self] in self?.windowHandle ?? 0 }
        let newTask = NewTaskPane(model: model, log: log, signIn: signIn) { [weak self] in self?.windowHandle ?? 0 }
        newTask.onStarted = { [weak self] in self?.showSelectedTask() }
        newTask.onOpenTask = { [weak self] id in self?.show(.task(id)) }
        newTask.onImportConversation = { [weak self] in
            guard let self else { return }
            self.importPane?.present(over: self.root.xamlRoot)
        }
        newTask.reply = NewTaskHomeReplyPane(
            model: model, log: log, signIn: signIn,
            presentation: { [weak self] session in self?.presentation(of: session) },
            answer: { [weak self] request, response, session in self?.answer(request, response, in: session) })
        self.newTask = newTask
        timeline.respond = { [weak self] request, response in self?.answer(request, response) }
        timeline.retry = { [weak self] turnID in self?.retry(turnID) }
        timeline.restoreRequest = { [weak self] draft in self?.restoreRequest(draft) }
        timeline.editMessage = { [weak self] turn in self?.editMessage(turn) }
        timeline.answerQuestion = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: false) }
        timeline.answerQuestionWhileWorking = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: true) }
        timeline.signIn = signIn
        let importPane = ImportConversationPane(model: model, log: log) { [weak self] in self?.windowHandle ?? 0 }
        importPane.onImported = { [weak self] in self?.showSelectedTask() }
        self.importPane = importPane

        let actions = TaskActions(source: .local(model), log: log, host: { [weak self] in self?.root },
                                  windowHandle: { [weak self] in self?.windowHandle ?? 0 })
        self.actions = actions
        let sidebar = TaskSidebar(source: .local(model), actions: actions)
        sidebar.onChoose = { [weak self] place in self?.show(place) }
        sidebar.onNewTaskInProject = { [weak self] folder in self?.showNewTask(in: folder) }
        sidebar.onAddProject = { [weak self] in self?.addProject() }
        self.sidebar = sidebar
        let header = TaskHeader(actions: actions)
        self.header = header
        let chrome = WindowChrome(header: header.view) { [weak header] in header?.interactive ?? [] }
        self.chrome = chrome
        chrome.body.child = taskPane
        WindowChrome.styleContent(content)
        content.child = chrome.surface
        let splitter = SidebarSplitter(root: root, sidebar: sidebar.view, content: content, chrome: chrome)
        self.splitter = splitter
        let keys = TaskKeys(source: .local(model), sidebar: sidebar, splitter: splitter, actions: actions)
        keys.shown = { [weak self] in
            guard let self, self.shown == .task, let session = self.selectedSession else { return (.home, nil) }
            return (.session(session.id), session)
        }
        keys.activate = { [weak self] item in
            switch item {
            case .home: self?.showHome()
            case let .session(id): self?.show(.task(id))
            case .split, .personalAgent, .remoteTask: break
            }
        }
        keys.newTask = { [weak self] in self?.showHome() }
        keys.openModelMenu = { [weak self] in
            guard let self else { return }
            switch self.shown {
            case .task: self.composer.openModelMenu()
            case .newTask: self.newTask?.openModelMenu()
            case .other: break
            }
        }
        keys.openSettings = { [weak self] in
            self?.sidebar?.choose(.settings)
            self?.show(.settings)
        }
        keys.install(on: root)
        self.keys = keys
        chrome.frame(window, title: YardletProduct.name, sidebar: sidebar.view, content: root)
        window.activated.addHandler { [weak self] _, args in
            guard let self else { return }
            self.model.pullRequests.setApplicationActive(args?.windowActivationState != .deactivated)
            self.composer.refreshFolder()
            SidebarBlink.shared.refresh()
        }
        try? window.activate()
        placement.finishOpening()

        Task {
            await model.restoreIndex()
            log.write("tasks: \(model.store.sessions.count)")
            model.startPullRequestLookups()
            followRevealRequests()
            if let id = model.store.selectedSessionID ?? model.store.listedSessions.first?.id {
                show(.task(id))
            } else {
                showHome()
            }
        }
    }

    private func show(_ place: SidebarPlace) {
        switch place {
        case .home:
            showHome()
        case let .task(id):
            let reads = shown != .task || shownSessionID != id
            newTask?.hide()
            chrome?.body.child = taskPane
            shown = .task
            choose(id)
            if reads { Task { await model.store.markRead(id: id) } }
        case .settings:
            newTask?.hide()
            let pane = settings ?? makeSettings()
            header?.show(nil)
            chrome?.body.child = pane.view
            shown = .other
            pane.show()
            log.write("showing settings")
        }
    }

    private func showHome() {
        guard let newTask else { return }
        model.splits.showNewTask()
        header?.show(nil)
        chrome?.body.child = newTask.view
        shown = .newTask
        sidebar?.choose(.home)
        newTask.show()
    }

    private func showNewTask(in folder: URL) {
        guard let project = model.projects.project(containingRoot: folder) else { return }
        let draft = model.composerDrafts.home
        draft.projectID = project.id
        draft.workspaceURL = project.primaryRoot
        showHome()
    }

    private func addProject() {
        Task { @MainActor in
            guard let folder = WindowsFolderPicker.chooseFolder(window: windowHandle, title: L10n.string("Add project"))
            else { return }
            showNewTask(in: folder.standardizedFileURL)
        }
    }

    private func choose(_ id: SessionRecord.ID) {
        if model.splits.focusedSessionID != id { model.splits.activate(.session(id)) }
        if model.store.selectedSessionID != id { model.store.selectedSessionID = id }
        sidebar?.choose(.task(id))
        if let session = selectedSession, preparedSessionIDs.insert(id).inserted {
            Task { await model.refreshConversationStatus(for: session) }
        }
        showConversation()
    }

    private var selectedSession: SessionRecord? {
        model.store.selectedSessionID.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private func showConversation() {
        conversationGeneration += 1
        let generation = conversationGeneration
        let (session, presentation, error, loading, hasTasks, notices) = withObservationTracking {
            let session = selectedSession
            return (session, session.map(presentation(of:)), session.flatMap { model.errorBySessionID[$0.id] },
                    session.map { model.isReadingSavedConversation($0.id) } ?? false,
                    !model.store.sessions.isEmpty, session.flatMap { model.providerNotices(for: $0) })
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.conversationGeneration else { return }
                self.showConversation()
            }
        }
        if session == nil, shown == .task {
            Task { @MainActor [weak self] in
                guard let self, self.shown == .task, self.selectedSession == nil else { return }
                self.showHome()
            }
        }
        header?.show(shown == .task ? session : nil)
        if session?.id != shownSessionID {
            shownSessionID = session?.id
            if let session { log.write("showing: \(session.title)") }
            composer.show(session?.id)
        }
        let placeholder = session != nil ? (error ?? (loading ? L10n.string("Loading…") : nil)) : hasTasks ? L10n.string("Choose a task") : L10n.string("No tasks")
        timeline.workspaceURL = session?.workspaceURL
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

    private static func latestText(of turn: ConversationTurn) -> (text: String, isStreaming: Bool)? {
        for item in (turn.work + turn.answers).reversed() {
            switch item.kind {
            case let .answer(text, isStreaming), let .commentary(text, isStreaming): return (text, isStreaming)
            default: continue
            }
        }
        return nil
    }

    private func presentation(of session: SessionRecord) -> ConversationPresentation {
        let cache = projectionCaches[session.id] ?? ConversationProjectionCache()
        projectionCaches[session.id] = cache
        if let state = AppModelRemoteBridge.codexState(of: session, in: model) {
            return cache.codex(state, workspaceURL: session.workspaceURL, historySelection: nil)
        }
        return cache.transcript(model.transcriptBySessionID[session.id] ?? [], harness: session.harness,
                                status: session.status, latestTurnIsComplete: session.completionState == .completed,
                                latestTurnWasCutOff: session.completionState == .interrupted)
    }

    private func answer(_ request: ConversationRequest, _ response: ConversationRequestResponse) {
        guard let session = selectedSession else { return }
        answer(request, response, in: session)
    }

    private func answer(_ request: ConversationRequest, _ response: ConversationRequestResponse, in session: SessionRecord) {
        log.write("answered: \(response.title)")
        Task {
            switch response.route {
            case let .decision(decision): await model.respond(to: request.id, decision: decision, in: session)
            case let .providerAction(action): await model.respond(to: request.id, action: action, in: session)
            case let .answer(answer): await model.respond(to: request.id, answer: answer, in: session)
            case let .codex(reply): await model.respondCodex(to: request.id, response: reply, in: session)
            case .structured: break
            }
        }
    }

    private func retry(_ turnID: String) {
        guard let session = selectedSession else { return }
        log.write("retry: \(turnID)")
        Task { await model.retryTurn(turnID, in: session) }
    }

    private func answerQuestion(_ answer: String, whileWorking: Bool) {
        guard let session = selectedSession else { return }
        log.write("answered codex question")
        Task {
            await model.submitCodex(CodexComposerDraft(inputs: [.text(answer)]),
                                    action: whileWorking ? .steer : .automatic, to: session)
        }
    }

    private func restoreRequest(_ draft: CodexComposerDraft) {
        guard let session = selectedSession else { return }
        log.write("edit request")
        model.composerDrafts.tasks.draft(for: session.id).restore(draft)
        model.composerDrafts.persistNow()
    }

    private func editMessage(_ turn: ConversationTurn) {
        guard let session = selectedSession else { return }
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

    var windowHandle: UInt64 {
        window.appWindow.id.value
    }

    func showSelectedTask() {
        guard let id = model.store.selectedSessionID else { return showHome() }
        show(.task(id))
    }

    func hiddenToTray() {
        model.setShowsTasks(false, inWindow: windowID)
    }

    func cameForward() {
        if shown == .task, let id = shownSessionID, !model.isSessionVisible(id) {
            Task { @MainActor [weak self] in
                guard let self, self.shown == .task, self.shownSessionID == id,
                      self.model.splits.focusedSessionID == id else { return }
                await self.model.store.markRead(id: id)
            }
        }
        model.setShowsTasks(shown == .task, inWindow: windowID)
    }

    private func followRevealRequests() {
        _ = withObservationTracking { model.taskSurfaceRevealRequest } onChange: { [weak self] in
            Task { @MainActor in self?.revealRequested() }
        }
    }

    private func revealRequested() {
        followRevealRequests()
        if model.splits.selection == .home {
            showHome()
        } else if let id = model.splits.focusedSessionID {
            show(.task(id))
        }
    }

    func close() {
        for hostWindow in Array(hostWindows.values) { hostWindow.close() }
        try? window.close()
    }

    private func makeSettings() -> SettingsPane {
        let pane = SettingsPane(model: model, directory: directory, log: log)
        pane.onOpenHost = { [weak self] hostID in self?.openHost(hostID) }
        pane.onRemoveHost = { [weak self] hostID in self?.hostWindows[hostID]?.close() }
        pane.onTrayPreferenceChange = { [weak self] in self?.onTrayPreferenceChange() }
        settings = pane
        return pane
    }

    private func openHost(_ hostID: String) {
        if let open = hostWindows[hostID] {
            open.bringForward()
            return
        }
        guard let hostModel = directory.model(for: hostID) else { return }
        let hostWindow = RemoteHostWindow(model: hostModel, directory: directory, log: log)
        hostWindow.onClose = { [weak self] in
            self?.hostWindows[hostID] = nil
            self?.directory.close(hostID)
        }
        hostWindows[hostID] = hostWindow
        hostWindow.open()
    }
}
