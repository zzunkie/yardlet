import Foundation
import Observation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class MainWindow {
    private let model: AppModel
    private let directory: RemoteHostDirectory
    private let log = QAEventLog.shared
    private let window = Window()
    private let root = Grid()
    private let content = Border()
    private var sidebar: TaskSidebar?
    private lazy var actions = TaskActions(source: .local(model), log: log, host: { [weak self] in self?.root },
                                           windowHandle: { [weak self] in self?.windowHandle ?? 0 })
    private var header: TaskHeader?
    private var chrome: WindowChrome?
    private let tabRow = WindowTabRow()
    private let history = HistoryButtons()
    private lazy var drag = TaskDrag(root: root, log: log)
    private var activityButton: ActivityButton?
    private var externalAgentApprovals: ExternalAgentApprovals?
    private var tabsGeneration = 0
    private var showsTabs = false
    private var shownItem: WindowItem?
    private var remoteTitles: [RemoteTaskRef: SessionRecord] = [:]
    private lazy var notices = WindowNotices(model: model, log: log)
    private var keys: TaskKeys?
    private lazy var palette = CommandPalettePane(log: log)
    private var splitter: SidebarSplitter?
    private lazy var placement = WindowPlacement(window: window, key: DesktopWindowPlacement.mainWindowKey,
                                                 keepsPosition: true)
    private let conversations: TaskConversations
    private lazy var panes = SplitTaskPanes(makeSurface: { [unowned self] in self.makeSurface() },
                                            makeHeader: { [unowned self] in self.makeHeader() })
    private var surface: TaskSurfacePane { panes.current }
    private lazy var splitTitle = SplitTitle(menu: actions.splitMenu { [weak self] in self?.model.splits.activeSplit })
    private var pullRequestSession: SessionRecord?
    private var newTask: NewTaskPane?
    private var homeWorkspace: HomeWorkspace?
    private let signIn: HarnessSignIn
    private var importPane: ImportConversationPane?
    private var appImport: OtherAppImportPane?
    private var hostWindows: [String: RemoteHostWindow] = [:]
    private var hostDetails: [String: RemoteHostDetail] = [:]
    private var hostDrafts: [String: RemoteComposerDrafts] = [:]
    private var hostActions: [String: TaskActions] = [:]
    private var shownHost: String?
    private var hostsGeneration = 0
    private var shownReviewID: UUID?
    private let hostFrame = Grid()
    private let hostContent = Border()
    private var placedContent: UIElement?
    private let hostPicker = NewTaskHostPicker()
    private var pickerGeneration = 0
    private var pickerChosen: DesktopHostID?
    private var settings: SettingsPane?
    private var archived: ArchivedTasksPane?
    private var schedules: SchedulesPane?
    private var mail: MailPane?
    private var isShowingMail = false
    private var calendar: CalendarPane?
    private var isShowingCalendar = false
    private let agents: PersonalAgentsWindowState?
    private var agentScreen: AgentScreen?
    private var agentsKey: String?
    private var agentsLoading: Task<Void, Never>?
    private let updater: WindowsUpdater?
    private enum Shown { case task, newTask, remote, agent, other }
    private var shown = Shown.task {
        didSet {
            model.setShowsTasks(showsTasks, inWindow: windowID)
            pauseUnseen()
            if shown != oldValue { followTabs() }
        }
    }
    private var isSplitShown = false
    private var showsTasks: Bool { shown == .task || (isSplitShown && shown != .other) }
    private var showsHomeWorkspace: Bool { shown == .newTask && !isSplitShown }
    private var shownDetail: RemoteHostDetail? {
        guard shown == .remote else { return nil }
        return isSplitShown ? (panes.focusedGuest as? RemotePaneGuest)?.detail : shownHost.flatMap { hostDetails[$0] }
    }
    private var shownPanel: TaskSidePanel? {
        shown == .task ? surface.sidePanel : showsHomeWorkspace ? homeWorkspace?.sidePanel : nil
    }
    private let windowID = UUID()
    private let activity = WindowActivity()
    private var isSeen = true
    private var hasSavedForQuit = false
    var onTrayPreferenceChange: () -> Void = {}
    var onOfferUpdate: () -> Void = {}
    var onRestart: () -> Void = {}

    init(model: AppModel, directory: RemoteHostDirectory, updater: WindowsUpdater? = nil) {
        self.model = model
        self.directory = directory
        self.updater = updater
        signIn = HarnessSignIn(model: model)
        agents = Self.makeAgents(model)
        conversations = TaskConversations(model: model, log: QAEventLog.shared)
    }

    func open() {
        model.setShowsTasks(true, inWindow: windowID)
        directory.openHostWindow = { [weak self] in self?.openHost($0) }
        placement.restore()
        window.closed.addHandler { [weak self] _, _ in self?.saveBeforeQuit() }

        let newTask = NewTaskPane(model: model, log: log, signIn: signIn) { [weak self] in self?.windowHandle ?? 0 }
        newTask.onStarted = { [weak self] in self?.showSelectedTask() }
        newTask.onOpenTask = { [weak self] id in self?.show(.task(id)) }
        newTask.onOpenSchedule = { [weak self] id in self?.showSchedule(id) }
        newTask.onOpenEvent = { [weak self] event in self?.showEvent(event) }
        newTask.onOpenUsage = { [weak self] in
            self?.showSettings()
            self?.settings?.show(.usage)
        }
        newTask.onManageAccounts = { [weak self] in self?.showAccounts(of: $0, adding: $1) }
        newTask.onManageHarnesses = { [weak self] in
            self?.showSettings()
            self?.settings?.show(.harnesses)
        }
        newTask.onImportConversation = { [weak self] in
            guard let self else { return }
            self.importPane?.present(over: self.root.xamlRoot)
        }
        newTask.reply = NewTaskHomeReplyPane(
            model: model, log: log, signIn: signIn,
            presentation: { [conversations] session in conversations.presentation(of: session) },
            answer: { [conversations] request, response, session in conversations.answer(request, response, in: session) },
            askForFolder: { [weak self] in self?.askForTaskFolder() })
        self.newTask = newTask
        let conversation: @MainActor () -> TaskConversationPane = { [model, conversations, signIn, log, surfaceWindow] in
            TaskConversationPane(model: model, conversations: conversations, signIn: signIn, log: log, window: surfaceWindow,
                                 place: .panelTask)
        }
        homeWorkspace = HomeWorkspace(model: model, home: newTask, log: log, window: surfaceWindow, makeConversation: conversation)
        homeWorkspace?.sidePanel.offerDrags(drag)
        let importPane = ImportConversationPane(model: model, log: log) { [weak self] in self?.windowHandle ?? 0 }
        importPane.onImported = { [weak self] in self?.showSelectedTask() }
        self.importPane = importPane
        let appImport = OtherAppImportPane(model: model, log: log)
        appImport.onOpenTask = { [weak self] in self?.showSelectedTask() }
        self.appImport = appImport
        newTask.onImportFromOtherApps = { [weak self] in
            guard let self else { return }
            self.appImport?.present(over: self.root)
        }

        actions.drag = drag
        let hosts = SidebarHostSource(
            directory: directory, localName: ProcessInfo.processInfo.environment["COMPUTERNAME"] ?? "Windows",
            actions: { [weak self] hostID in self?.hostTaskActions(hostID) })
        let sidebar = TaskSidebar(source: .local(model), actions: actions, account: accountSource(), hosts: hosts,
                                  agents: makeAgentRows())
        sidebar.onChoose = { [weak self] place in self?.show(place) }
        actions.onNewNestedTask = { [weak self] session in
            guard let self else { return }
            self.model.startNestedDraft(under: session)
            self.showHome()
        }
        actions.onMovedToProject = { [weak sidebar] project in sidebar?.expand(project) }
        actions.hoverCard = SidebarHoverCard { [weak self] in self?.root }
        sidebar.takeDrags(drag)
        connectDrag()
        actions.manageAccounts = { [weak self] in self?.showAccounts(of: $0, adding: false) }
        actions.openInNewTab = { [weak self] in self?.openInNewTab(.session($0)) }
        actions.openSplitInNewTab = { [weak self] in self?.openInNewTab(.split($0)) }
        actions.openInSplitView = { [weak self] in self?.openInSplitView($0) }
        actions.canOpenInSplitView = { [weak self] in self?.canOpenInSplitView($0) ?? false }
        actions.openInSidePanel = { [weak self] in self?.shownPanel?.openTask($0) }
        actions.canOpenInSidePanel = { [weak self] in self?.shownPanel?.canOpenTask($0) ?? false }
        actions.onBackToConversation = { [weak self] id in
            guard let self else { return }
            self.show(.task(id))
            self.surface.sidePanel.close()
            self.surface.composer.focus()
        }
        sidebar.onNewTaskInProject = { [weak self] folder in self?.showNewTask(in: folder) }
        sidebar.onAddProject = { [weak self] in self?.addProject() }
        sidebar.hostEvents = SidebarHostEvents(
            newTask: { [weak self] host in self?.showNewTask(on: host) },
            newTaskInProject: { [weak self] hostID, folder in self?.showRemoteNewTask(hostID, folder: folder) },
            openWindow: { [weak self] hostID in self?.openHost(hostID) },
            openSettings: { [weak self] hostID in
                self?.openHost(hostID)
                self?.hostWindows[hostID]?.showSettings()
            },
            openArchived: { [weak self] hostID in
                self?.openHost(hostID)
                self?.hostWindows[hostID]?.showArchived()
            },
            remove: { [weak self] hostID in self?.confirmRemoval(of: hostID) },
            settings: { [weak self] in self?.showSettings() },
            connectAnother: { [weak self] in self?.showSettings(connecting: true) })
        self.sidebar = sidebar
        makeHostFrame()
        let header = makeHeader()
        self.header = header
        let titles = Grid()
        titles.children.append(header.view)
        titles.children.append(splitTitle.view)
        let chrome = WindowChrome(header: titles, leading: history.view) { [weak self, weak header] in
            guard let self else { return [] }
            let titles = self.showsTabs ? self.tabRow.interactive : (header?.interactive ?? []) + [self.splitTitle.view]
            return self.history.interactive + titles
        }
        self.chrome = chrome
        connectTabs()
        connectPanes()
        connectHistory()
        chrome.body.child = surface.view
        chrome.footer.child = notices.view
        WindowChrome.styleContent(content)
        content.child = chrome.surface
        let splitter = SidebarSplitter(root: root, sidebar: sidebar.view, content: content, chrome: chrome)
        self.splitter = splitter
        let keys = TaskKeys(source: .local(model), sidebar: sidebar, splitter: splitter, actions: actions)
        keys.shown = { [weak self] in
            guard let self else { return (.home, nil) }
            let session = self.shown == .task ? self.selectedSession : nil
            if self.showsTasks, let split = self.activeSplit?.split { return (.split(split.id), session) }
            return (session.map { .session($0.id) } ?? .home, session)
        }
        keys.activate = { [weak self] item in
            switch item {
            case .home: self?.showHome()
            case let .session(id): self?.show(.task(id))
            case let .split(id): self?.show(.split(id))
            case let .personalAgent(identity): self?.show(.personalAgent(identity))
            case .remoteTask: break
            }
        }
        keys.newTab = { [weak self] in self?.showHome() }
        keys.closeTab = { [weak self] in self?.closeTab() }
        keys.reopenClosedTab = { [weak self] in self?.reopenClosedTab() }
        keys.selectTab = { [weak self] in self?.selectTab(offset: $0) }
        keys.panes = TaskKeys.Panes(
            split: { [weak self] in self?.splitPane($0) }, close: { [weak self] in self?.closePane() },
            toggleMaximized: { [weak self] in self?.toggleMaximizedPane() },
            moveFocus: { [weak self] in self?.movePaneFocus($0) })
        keys.panel = { [weak self] in
            guard let self else { return nil }
            return self.shown == .remote ? self.shownDetail?.panel : self.shownPanel
        }
        keys.focusMessage = { [weak self] in
            if self?.shown == .task { self?.surface.composer.focus() }
            if self?.showsHomeWorkspace == true { self?.newTask?.focus() }
            if self?.shown == .agent { self?.agentScreen?.focus() }
            self?.shownDetail?.focus()
        }
        keys.goBack = { [weak self] in self?.goBack() }
        keys.goForward = { [weak self] in self?.goForward() }
        keys.newTask = { [weak self] in self?.showHome() }
        keys.openModelMenu = { [weak self] in
            guard let self else { return }
            switch self.shown {
            case .task: self.surface.composer.openModelMenu()
            case .newTask: self.newTask?.openModelMenu()
            case .remote, .agent, .other: break
            }
        }
        keys.openSettings = { [weak self] in self?.showSettings() }
        keys.toggleRail = { [weak self] in
            guard let self else { return }
            switch self.shown {
            case .task: self.surface.rail.toggle()
            case .remote:
                if let detail = self.shownDetail, detail.shownSession != nil {
                    detail.railFrame.toggle()
                }
            default: break
            }
        }
        keys.openPalette = { [weak self] focused in self?.showPalette(from: focused) }
        keys.isCovered = { [weak self] in self?.palette.isShown == true }
        keys.findOnPage = { [weak self] in
            guard let self else { return false }
            if let settings = self.settings, settings.view.isLoaded {
                settings.focusSearch()
                return true
            }
            if self.isShowingMail, let mail = self.mail {
                mail.focusSearch()
                return true
            }
            switch self.shown {
            case .task: return self.surface.openFind()
            case .remote: return self.shownDetail?.openFind() ?? false
            case .newTask, .agent, .other: return false
            }
        }
        keys.findNext = { [weak self] backward in
            guard let self else { return false }
            switch self.shown {
            case .task: return self.surface.timeline.findNext(backward: backward)
            case .remote: return self.shownDetail?.findNext(backward: backward) ?? false
            case .newTask, .agent, .other: return false
            }
        }
        WebPageKeys.window = { [weak keys] press in keys?.take(press) ?? false }
        self.keys = keys
        WindowsAgentToolService.shared.confirmsSignIn = { [weak self] in await self?.confirmConnectorSignIn($0) ?? false }
        externalAgentApprovals = WindowsAgentToolService.shared.externalAgents.map { bridge in
            ExternalAgentApprovals(bridge: bridge) { [weak self] in self?.root }
        }
        let bell = ActivityButton(sidebar: sidebar, splitter: splitter) { [model] in model.attentionBadgeCount > 0 }
        activityButton = bell
        chrome.frame(window, title: YardletProduct.name, sidebar: sidebar.view, sidebarButton: bell.view, content: root,
                     keys: keys)
        window.activated.addHandler { [weak self] _, args in
            guard let self else { return }
            self.model.resourceMonitor.setApplicationActive(args?.windowActivationState != .deactivated)
            self.model.pullRequests.setApplicationActive(args?.windowActivationState != .deactivated)
            self.panes.windowChanged(isActive: args?.windowActivationState != .deactivated)
            self.activity.note(isActive: args?.windowActivationState != .deactivated)
            if args?.windowActivationState == .deactivated { self.drag.stop() }
            if args?.windowActivationState == .deactivated { self.actions.hoverCard?.dismiss() }
            SidebarBlink.shared.refresh()
            if args?.windowActivationState != .deactivated { self.settings?.windowBecameActive() }
        }
        QABackground.open(window)
        placement.finishOpening()

        Task {
            let newestRuntimes = Task { await model.runtimeSelections.findNewest() }
            await model.restoreIndex()
            log.write("tasks: \(model.store.sessions.count)")
            model.startPullRequestLookups()
            model.startBackgroundWork(afterFinding: newestRuntimes)
            followRevealRequests()
            followReviewRequests()
            followMail()
            followCalendar()
            followAgents()
            followPairedHosts()
            followTabs()
            if shown != .other { showItem(model.splits.selection) }
        }
    }

    private func show(_ place: SidebarPlace) {
        switch place {
        case .home:
            showHome()
        case let .task(id):
            let reads = shown != .task || surface.sessionID != id
            leaveRemote()
            stopPicker()
            choose(id)
            if reads { Task { await model.store.markRead(id: id) } }
        case let .split(id):
            leaveRemote()
            stopPicker()
            model.splits.activate(.split(id))
            showItem(model.splits.selection)
        case let .remoteTask(hostID, id):
            showRemoteTask(hostID, id: id)
        case .settings:
            leaveRemote()
            stopPicker()
            leaveHome()
            let pane = settings ?? makeSettings()
            showOther(pane.view)
            pane.show()
            log.write("showing settings")
        case .archived:
            leaveRemote()
            stopPicker()
            leaveHome()
            let pane = archived ?? makeArchived()
            showOther(pane.view)
            pane.show()
            log.write("showing archived tasks")
        case .schedules:
            leaveRemote()
            stopPicker()
            leaveHome()
            let pane = schedules ?? makeSchedules()
            showOther(pane.view)
            pane.show()
            log.write("showing scheduled tasks")
        case .mail:
            leaveRemote()
            stopPicker()
            leaveHome()
            showOther((mail ?? makeMail()).view)
        case .calendar:
            leaveRemote()
            stopPicker()
            leaveHome()
            showOther((calendar ?? makeCalendar()).view)
        case let .personalAgent(identity):
            showAgent(identity)
        }
    }

    private func showOther(_ element: UIElement) {
        header?.show(nil)
        setBody(element)
        shownItem = nil
        shown = .other
    }

    private func showItem(_ item: WindowItem) {
        guard item != shownItem else { return }
        switch item {
        case let .session(id): show(.task(id))
        case let .remoteTask(ref) where hostDetail(ref.hostID) != nil: showRemoteTask(ref.hostID, id: ref.taskID)
        case .split: showSplit()
        case let .personalAgent(identity) where agents != nil: showAgent(identity)
        case .home, .personalAgent, .remoteTask: showHome()
        }
    }

    private func connectTabs() {
        tabRow.actions = WindowTabRow.Actions(
            select: { [weak self] item in
                guard let self else { return }
                self.model.splits.selectTab(item)
                self.showItem(self.model.splits.selection)
            },
            close: { [weak self] in self?.closeTab($0) },
            closeOthers: { [weak self] in self?.model.splits.closeOtherTabs(than: $0) },
            closeToRight: { [weak self] in self?.model.splits.closeTabs(toTheRightOf: $0) },
            togglePin: { [weak self] in self?.model.splits.togglePinTab($0) },
            move: { [weak self] in self?.model.splits.moveTab($0, before: $1) },
            reopenClosed: { [weak self] in self?.reopenClosedTab() },
            newTab: { [weak self] in self?.showHome() })
    }

    private func followTabs() {
        tabsGeneration += 1
        let generation = tabsGeneration
        let (drawing, isShown, selection, split, name, visits) = withObservationTracking { readTabs() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.tabsGeneration else { return }
                self.followTabs()
            }
        }
        tabRow.show(drawing)
        if isShown != showsTabs {
            showsTabs = isShown
            chrome?.show(tabs: isShown ? tabRow.view : nil)
            header?.isBelowTabs = isShown
            log.write("window tabs: \(isShown ? "\(drawing.tabs.count) shown" : "hidden")")
        }
        splitTitle.show(name)
        history.show(visits)
        if let shownItem, selection != shownItem {
            showItem(selection)
        } else if shownItem != nil, let split, split != panes.drawing {
            showSplit()
        }
    }

    private var isShowingTab: Bool { shown != .other && model.splits.selection != .home }

    private func splitName(_ split: SplitGroup) -> String {
        split.customName ?? split.panes.compactMap { pane in
            pane.sessionID.flatMap { id in model.store.sessions.first { $0.id == id }?.title }
                ?? pane.agent.flatMap { agents?.name(of: $0) } ?? pane.remote.flatMap { remoteTitles[$0]?.title }
        }.joined(separator: " + ")
    }

    private var activeSplit: SplitTaskPanes.Drawing? {
        model.splits.activeSplit.map { SplitTaskPanes.Drawing(split: $0, maximized: model.splits.maximizedPane?.id) }
    }

    private func readTabs() -> (drawing: WindowTabRow.Drawing, isShown: Bool, selection: WindowItem,
                                split: SplitTaskPanes.Drawing?, splitName: String?, history: HistoryButtons.State) {
        let splits = model.splits, selection = splits.selection, isShowingTab = isShowingTab, split = activeSplit
        let history = HistoryButtons.State(canGoBack: shown == .other || splits.canGoBack, canGoForward: splits.canGoForward)
        for ref in splits.tabs.compactMap(\.remoteTask) + splits.splits.flatMap(\.remoteTasks) {
            let sessions = directory.sidebarHost(ref.hostID)?.sidebar.sessions
            if let session = sessions?.first(where: { $0.id == ref.taskID }) { remoteTitles[ref] = session }
        }
        guard !model.isRestoringIndex, splits.showsTabStrip(isShowingTab: isShowingTab) else {
            let name = isShowingTab ? split.map { splitName($0.split) } : nil
            return (WindowTabRow.Drawing(), false, selection, split, name, history)
        }
        let tabs = WindowTabProjection.tabs(
            splits.tabs, sessions: model.store.sessions, splits: splits.splits, details: model.taskAttentionDetails,
            shellBusy: model.shellBusySessionIDs, pinned: splits.pinnedTabs, agentNames: agents?.names ?? [:],
            unreadAgents: Set(model.personalAgentWatch.unread.keys), remoteTasks: remoteTitles)
        return (WindowTabRow.Drawing(tabs: tabs, selection: isShowingTab ? selection : nil,
                                     canReopenClosed: splits.canReopenClosedTab), true, selection, split, nil, history)
    }

    private func connectHistory() {
        history.goBack = { [weak self] in self?.goBack() }
        history.goForward = { [weak self] in self?.goForward() }
        history.takeMouseButtons(on: root)
    }

    private func goBack() {
        if shown != .other {
            guard model.splits.canGoBack else { return }
            model.splits.goBack()
        }
        followPanes()
    }

    private func goForward() {
        guard model.splits.canGoForward else { return }
        model.splits.goForward()
        followPanes()
    }

    private func connectPanes() {
        panes.area.onResize = { [weak self] path, fractions in self?.model.splits.resize(at: path, fractions: fractions) }
        panes.onFocus = { [weak self] id in
            self?.model.splits.focusPane(id)
            self?.followPanes()
        }
        panes.makeGuest = { [weak self] in self?.makeGuest($0) }
        panes.onClose = { [weak self] in self?.closePane($0) }
        panes.onToggleMaximized = { [weak self] id in
            self?.model.splits.focusPane(id)
            self?.toggleMaximizedPane()
        }
    }

    private func showSplit() {
        guard let drawing = activeSplit, let newTask else { return showHome() }
        let focused = drawing.split.focusedPane, before = isSplitShown && shown != .other ? panes.drawing?.split : nil
        leaveRemote()
        stopPicker()
        if !focused.isEmpty { newTask.hide() }
        homeWorkspace?.release()
        header?.show(nil)
        setBody(panes.area.view)
        panes.show(drawing, newTask: newTask.view)
        shown = focused.agent != nil ? .agent : focused.remote != nil ? .remote : focused.isEmpty ? .newTask : .task
        shownItem = model.splits.selection
        sidebar?.choose(focused.agent.map(SidebarPlace.personalAgent)
            ?? focused.remote.map { .remoteTask($0.hostID, $0.taskID) } ?? .split(drawing.split.id))
        model.pullRequests.show(model.pullRequestTargets())
        if let id = focused.sessionID, before?.focusedSessionID != id { Task { await model.store.markRead(id: id) } }
        if focused.isEmpty, before?.focusedPaneID != focused.id || before?.focusedPane.isEmpty == false { newTask.show() }
        let focusedNumber = (drawing.split.panes.firstIndex { $0.id == focused.id } ?? 0) + 1
        log.write("split view: \(drawing.split.panes.count) panes, \(focusedNumber) focused\(drawing.maximized == nil ? "" : ", maximized")")
    }

    private func makeGuest(_ id: PaneGuestID) -> PaneGuest? {
        switch id {
        case let .agent(identity):
            log.write("pane guest: agent")
            return makeAgentScreen().map { AgentPaneGuest(identity, on: $0) }
                ?? MissingPaneGuest(L10n.string("Personal agent"))
        case let .remote(ref):
            guard let hostModel = directory.model(for: ref.hostID) else {
                return MissingPaneGuest(L10n.string("This computer is no longer paired."))
            }
            log.write("pane guest: \(hostModel.name)")
            let detail = makeHostDetail(hostModel)
            detail.openElsewhere = { [weak self] next in
                switch next {
                case let .task(taskID): self?.show(.remoteTask(ref.hostID, RemoteSidebarMirror.sessionID(for: taskID)))
                case .newTask: self?.showRemoteNewTask(ref.hostID)
                default: break
                }
            }
            return RemotePaneGuest(ref, in: detail) { [weak self] in self?.hostTaskActions(ref.hostID) }
        }
    }

    private func followPanes() {
        shownItem = nil
        showItem(model.splits.selection)
    }

    private func focusShownPane() {
        switch shown {
        case .task: surface.composer.focus()
        case .newTask: newTask?.focus()
        case .agent: agentScreen?.focus()
        case .remote: shownDetail?.focus()
        case .other: break
        }
    }

    private func canSplit(_ direction: SplitDirection) -> Bool {
        guard isShowingTab, let body = chrome?.body else { return false }
        var width = body.actualWidth, height = body.actualHeight
        if let active = activeSplit, active.maximized == nil {
            guard let frame = active.split.root.frames()[active.split.focusedPaneID] else { return false }
            width *= frame.width
            height *= frame.height
        }
        return SplitPaneSizes.canSplit(width: width, height: height, direction)
    }

    private func splitPane(_ direction: SplitDirection) {
        guard canSplit(direction) else { return }
        model.splits.split(direction, pinned: selectedSession?.isPinned ?? false)
        followPanes()
        focusShownPane()
    }

    private func closePane(_ id: UUID? = nil) {
        guard showsTasks, model.splits.canClosePane else { return }
        model.splits.closePane(id)
        followPanes()
        focusShownPane()
    }

    private func toggleMaximizedPane() {
        guard showsTasks, model.splits.activeSplit != nil else { return }
        model.splits.toggleMaximizedPane()
        followPanes()
        focusShownPane()
    }

    private func movePaneFocus(_ direction: PaneFocusDirection) {
        guard showsTasks, model.splits.activeSplit != nil else { return }
        model.splits.moveFocus(direction)
        followPanes()
        focusShownPane()
    }

    private func canOpenInSplitView(_ id: UUID) -> Bool {
        switch model.splits.selection {
        case .home: true
        case let .session(current): current != id && canSplit(.right)
        case .split: model.splits.activeSplit?.pane(hosting: id) != nil || canSplit(.right)
        case .personalAgent, .remoteTask: canSplit(.right)
        }
    }

    private func canOpenInSplitView(_ ref: RemoteTaskRef) -> Bool {
        switch model.splits.selection {
        case .home: true
        case let .remoteTask(current): current != ref && canSplit(.right)
        case .split: model.splits.activeSplit?.pane(hostingRemote: ref) != nil || canSplit(.right)
        case .session, .personalAgent: canSplit(.right)
        }
    }

    private func openInSplitView(_ ref: RemoteTaskRef) {
        guard canOpenInSplitView(ref) else { return }
        guard model.splits.openRemoteInSplitView(ref) else { return show(.remoteTask(ref.hostID, ref.taskID)) }
        followPanes()
        focusShownPane()
    }

    private func canOpenAgentInSplitView() -> Bool {
        switch model.splits.selection {
        case .home, .personalAgent, .remoteTask: false
        case .session: canSplit(.right)
        case .split: isShowingTab && model.splits.activeSplit?.agent != nil || canSplit(.right)
        }
    }

    private func openInSplitView(_ agent: PersonalAgentIdentity) {
        guard canOpenAgentInSplitView(), model.splits.openPersonalAgentInSplitView(agent) else {
            return show(.personalAgent(agent))
        }
        followPanes()
        focusShownPane()
    }

    private func openInSplitView(_ id: UUID) {
        guard canOpenInSplitView(id) else { return }
        guard model.splits.selection != .home else { return show(.task(id)) }
        guard model.splits.openInSplitView(id, pinned: selectedSession?.isPinned ?? false) else { return }
        followPanes()
        focusShownPane()
    }

    private func splitCommands() -> SplitCommandItems {
        var commands = SplitCommandItems()
        commands.canSplit = { [weak self] in self?.canSplit($0) ?? false }
        commands.split = { [weak self] in self?.splitPane($0) }
        guard showsTasks, let split = model.splits.activeSplit else { return commands }
        let actions = actions, splits = model.splits, members = actions.members(of: split)
        commands.active = split
        commands.name = splitName(split)
        commands.isMaximized = splits.maximizedPane != nil
        commands.close = { [weak self] in self?.closePane() }
        commands.toggleMaximized = { [weak self] in self?.toggleMaximizedPane() }
        commands.moveFocus = { [weak self] in self?.movePaneFocus($0) }
        commands.end = { splits.dissolve(split.id) }
        commands.rename = { actions.rename(split) }
        commands.togglePinned = { splits.togglePinned(split.id) }
        if !members.isEmpty { commands.archive = { actions.archive(split) } }
        return commands
    }

    private func connectDrag() {
        tabRow.taskDrag = drag
        panes.drag = drag
        panes.dragPreview = { [model] id in
            model.store.sessions.first { $0.id == id }.map { .init(title: $0.title, harness: $0.harness) }
        }
        drag.onStart = { [weak self] in self?.actions.hoverCard?.dismiss() }
        drag.targets.geometry = { [weak self] in self?.dropGeometry() ?? WindowDropGeometry() }
        drag.targets.drop = { [weak self] in self?.drop($0, on: $1, in: $2) }
    }

    private func dropGeometry() -> WindowDropGeometry {
        var geometry = WindowDropGeometry()
        if showsTabs { geometry.windowTabs = tabRow.dropStrip(in: root) }
        guard shown != .other, model.splits.selection != .home else { return geometry }
        if isSplitShown {
            geometry.panes = panes.dropPanes(in: root)
        } else if let body = chrome?.body, let frame = TaskDrag.frame(of: body, in: root) {
            geometry.panes = [.init(paneID: nil, sessionID: shown == .task ? surface.sessionID : nil, frame: frame)]
        }
        return geometry
    }

    private func drop(_ subject: WindowDragSubject, on place: TaskDrag.Place, in geometry: WindowDropGeometry) {
        guard let task = subject.task, model.store.sessions.contains(where: { $0.id == task }) else { return }
        switch place {
        case let .window(.windowTabs(index)):
            model.splits.openInOwnTab(task, before: geometry.windowTabs?.id(before: index) as? WindowItem)
        case let .window(.pane(pane, direction)):
            model.splits.place(task, beside: pane, direction: direction, pinned: selectedSession?.isPinned ?? false)
        case let .window(.swapPane(pane)): model.splits.swap(task, withPane: pane)
        case .window(.panelTabs), .railCard: return
        case let .split(id): model.splits.add(task, to: id)
        case let .nest(parent, _, _): return actions.nest(task, under: parent)
        case let .project(project): return actions.move(task, to: project)
        case .newProject: return actions.makeProject(from: task)
        }
        followPanes()
        focusShownPane()
    }

    private func openInNewTab(_ item: WindowItem) {
        model.splits.openInNewTab(item)
        showItem(model.splits.selection)
    }

    private func closeTab(_ item: WindowItem? = nil) {
        guard item != nil || model.splits.canCloseTab(isShowingTab: isShowingTab) else { return }
        model.splits.closeTab(item)
        if shown != .other { showItem(model.splits.selection) }
    }

    private func reopenClosedTab() {
        guard model.splits.canReopenClosedTab else { return }
        model.splits.reopenClosedTab()
        showItem(model.splits.selection)
    }

    private func selectTab(offset: Int) {
        guard showsTabs else { return }
        model.splits.selectTab(offset: offset, isShowingTab: isShowingTab)
        showItem(model.splits.selection)
    }

    private func leaveHome() {
        newTask?.hide()
        homeWorkspace?.rest()
    }

    private func showHome() {
        guard let newTask, let homeWorkspace else { return }
        leaveRemote()
        panes.release()
        model.splits.showNewTask()
        shownItem = .home
        homeWorkspace.show()
        header?.showHome(homeWorkspace.sidePanel)
        if directory.hosts.isEmpty {
            stopPicker()
            setBody(homeWorkspace.view)
        } else {
            setBody(hostFrame, content: homeWorkspace.view)
            followPicker(chosen: .local)
        }
        shown = .newTask
        sidebar?.choose(.home)
        newTask.show()
    }

    private func showSchedule(_ id: UUID) {
        sidebar?.choose(.schedules)
        show(.schedules)
        schedules?.select(id)
    }

    private func showArchived() {
        sidebar?.choose(.archived)
        show(.archived)
    }

    private func accountSource() -> SidebarAccountSource {
        SidebarAccountSource(menu: { [model, updater] in
            SidebarAccountMenu.make(
                settingsSections: SettingsPane.sections(model: model), usage: model.connections.usageLines(),
                usageToday: model.tokenUsage.todayLine, updateIsWaiting: updater?.isWaiting ?? false,
                checksForUpdates: updater?.downloaded == nil, refreshing: model.isFollowingSessionLists
            ).offering { destination in
                switch destination {
                case .checkForUpdates, .installUpdate: updater != nil
                default: true
                }
            }
        }, checkUsage: { [model] in await model.checkUsageAccounts() },
        sendFeedback: { [weak self] in
            guard let self else { return }
            let surface: PrivateFeedbackContext.Surface = switch self.shown {
            case .task: .localTask
            case .newTask: .home
            case .remote: .remoteTask
            case .agent, .other: .settings
            }
            FeedbackDialog.open(.feedback(surface: surface), from: self.root)
        },
        update: { [updater] in updater?.line },
        onSelect: { [weak self] in self?.open($0) })
    }

    private func open(_ destination: SidebarAccountMenu.Destination) {
        switch destination {
        case .settings: showSettings()
        case let .settingsSection(section):
            showSettings()
            settings?.show(section)
        case .usage, .addAccount, .accountUsage:
            showAccounts(of: destination.harness, adding: destination == .addAccount)
        case .archivedTasks: showArchived()
        case .importConversation: importPane?.present(over: root.xamlRoot)
        case .importFromOtherApps: appImport?.present(over: root)
        case .refreshFromOtherApps: Task { await model.followSessionListsNow() }
        case .checkForUpdates:
            showSettings()
            settings?.checkForUpdates()
        case .taskResourceUsage: showResourceUsage()
        case .installUpdate: onOfferUpdate()
        case .updateWaiting: break
        case .cancelUpdateWait: updater?.stopWaiting()
        }
    }

    private func showResourceUsage() {
        TaskResourceWindow.open(over: windowHandle, monitor: model.resourceMonitor) { [model] task in
            model.revealTask(task)
            model.bringForwardFromMenuBar()
        }
    }

    private func showAccounts(of harness: HarnessKind?, adding: Bool) {
        showSettings()
        settings?.revealAccounts(of: harness, adding: adding)
    }

    private func showSettings(connecting: Bool = false) {
        sidebar?.choose(.settings)
        show(.settings)
        if connecting { settings?.revealConnect() }
    }

    private func showPalette(from focused: Control?) {
        guard let splitter, let sidebar else { return }
        var commands = CommandPaletteCommands(source: .local(model), actions: actions, splitter: splitter,
                                              sidebar: sidebar,
                                              showTask: { [weak self] id in self?.show(.task(id)) })
        commands.shown = shown == .task ? selectedSession : nil
        commands.panel = shownPanel
        commands.rail = shown == .task ? surface.rail : nil
        commands.splits = splitCommands()
        commands.newTask = { [weak self] in self?.showHome() }
        commands.showArchived = { [weak self] in self?.showArchived() }
        commands.showResourceUsage = { [weak self] in self?.showResourceUsage() }
        commands.owner = root
        commands.importConversation = { [weak self] in
            guard let self else { return }
            self.importPane?.present(over: self.root.xamlRoot)
        }
        commands.importFromOtherApps = { [weak self] in
            guard let self else { return }
            self.appImport?.present(over: self.root)
        }
        commands.showSettings = { [weak self] section in
            self?.showSettings()
            if let section { self?.settings?.show(section) }
        }
        let tasks = (commands.dated + hostTasks()).sorted { $0.date > $1.date }.map(\.item)
        palette.show(.init(commands: commands.items, tasks: tasks, settings: { [weak self] query in
            guard let self else { return [] }
            let pane = self.settings ?? self.makeSettings()
            return CommandPaletteItem.settings(pane.found(query, limit: CommandPaletteSelection.settingLimit)) { [weak self] place in
                self?.showSettings()
                self?.settings?.open(place)
            }
        }), in: root, from: focused)
    }

    private func hostTasks() -> [(date: Date, item: CommandPaletteItem)] {
        let open = shown == .other ? nil : model.splits.shownRemoteTask
        return directory.sidebarHosts.flatMap { host in
            host.sidebar.sessions.filter { open != RemoteTaskRef(hostID: host.id, taskID: $0.id) }.map { session in
                (session.updatedAt, CommandPaletteItem(
                    id: "remote-task-\(host.id)-\(session.id)", title: session.title,
                    subtitle: L10n.format("%@ · %@", host.name, host.sidebar.place(of: session)),
                    systemName: "desktopcomputer", isTask: true,
                    action: { [weak self] in self?.show(.remoteTask(host.id, session.id)) }))
            }
        }
    }

    private func setBody(_ element: UIElement, content: UIElement? = nil) {
        if placedContent !== content {
            hostContent.child = nil
            placedContent = nil
        }
        isSplitShown = element === panes.area.view
        if !isSplitShown { panes.leaveGuests() }
        chrome?.body.child = element
        showMail(element === mail?.view)
        showCalendar(element === calendar?.view)
        if element !== agentScreen?.view, !panes.holdsAgent || !isSplitShown { agentScreen?.hide() }
        if let content, placedContent !== content {
            hostContent.child = content
            placedContent = content
        }
    }

    private func showMail(_ shows: Bool) {
        guard shows != isShowingMail, let mail else { return }
        isShowingMail = shows
        if shows { mail.show() } else { mail.hide() }
        model.mailbox.setVisible(shows, window: windowID)
    }

    private func followMail() {
        let (revealed, isOn) = withObservationTracking {
            (model.mailReveal, model.mailbox.isEnabled)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followMail() }
        }
        if let revealed {
            model.mailReveal = nil
            sidebar?.choose(.mail)
            show(.mail)
            mail?.select(revealed)
        } else if !isOn, isShowingMail {
            showHome()
        }
    }

    private func makeMail() -> MailPane {
        let center = model.mailbox
        let pane = MailPane(center: center, doors: .init(
            askAgent: { [weak self] thread in
                guard let self, let account = center.account(thread.summary.id.accountID) else { return }
                self.startTask(about: MailText.handoff(thread, account: account, accounts: center.accounts))
            },
            openLink: { [model] in model.openMailLink($0, elsewhere: { WindowsBrowser.openLink($0) }) },
            openConnectors: { [weak self] in
                self?.showSettings()
                self?.settings?.revealConnectors(adding: false)
            },
            googleAccounts: { [model] in
                model.connectorCenter?.googleAccountsMissingFromMailbox.compactMap(\.address) ?? []
            },
            addGoogleAccounts: { [weak self] in
                self?.showSettings()
                self?.settings?.setUpConnector("gmail")
            },
            browser: { [model] in model.taskWorkspaces.mail },
            windowHandle: { [weak self] in self?.windowHandle ?? 0 }), log: log)
        mail = pane
        return pane
    }

    private func showCalendar(_ shows: Bool) {
        guard shows != isShowingCalendar, let calendar else { return }
        isShowingCalendar = shows
        if shows { calendar.show() } else { calendar.hide() }
    }

    private func followCalendar() {
        let isOn = withObservationTracking { model.calendar.isEnabled } onChange: { [weak self] in
            Task { @MainActor in self?.followCalendar() }
        }
        if !isOn, isShowingCalendar { showHome() }
    }

    private func showEvent(_ event: CalendarEvent) {
        (calendar ?? makeCalendar()).window.reveal(event)
        sidebar?.choose(.calendar)
        show(.calendar)
    }

    private func makeCalendar() -> CalendarPane {
        let pane = CalendarPane(center: model.calendar, doors: .init(
            schedules: { [model] in model.scheduledTasks.schedules },
            openSchedule: { [weak self] in self?.showSchedule($0) },
            askAgent: { [weak self] in self?.startTask(about: $0) },
            openLink: { WindowsBrowser.openLink($0) },
            openConnectors: { [weak self] in
                self?.showSettings()
                self?.settings?.revealConnectors(adding: false)
            }), log: log)
        calendar = pane
        return pane
    }

    private static func makeAgents(_ model: AppModel) -> PersonalAgentsWindowState? {
#if DEBUG
        if let providers = StandInAgents.providers {
            return PersonalAgentsWindowState(model: model, center: PersonalAgentCenter(), providers: providers)
        }
#endif
        guard !QABackground.isOn else { return nil }
        return PersonalAgentsWindowState(model: model, center: PersonalAgentCenter(
            drafts: .live, preparer: PersonalAgentImagePreparation.live, responses: DotsResponseJournalFiles.live,
            readings: model.personalAgentReadings))
    }

    private func makeAgentRows() -> SidebarAgents? {
        agents.map { agents in
            SidebarAgents(agents, watch: model.personalAgentWatch, doors: .init(
                open: { [weak self] in self?.show(.personalAgent($0)) },
                openInNewTab: { [weak self] in self?.openInNewTab(.personalAgent($0)) },
                openInSplitView: { [weak self] in self?.openInSplitView($0) },
                canOpenInSplitView: { [weak self] in self?.canOpenAgentInSplitView() ?? false },
                accounts: { [weak self] in self?.showAgentAccounts() }))
        }
    }

    private func showAgentAccounts() {
        showSettings()
        settings?.show(.accounts)
    }

    private func followAgents() {
        guard let agents else { return }
        agents.follow(model.personalAgentWatch)
        followAgentSource()
        followAgentReveal()
    }

    private func followAgentSource() {
        guard let agents else { return }
        let key = withObservationTracking { agents.loadKey } onChange: { [weak self] in
            Task { @MainActor in self?.followAgentSource() }
        }
        guard key != agentsKey else { return }
        agentsKey = key
        agentsLoading?.cancel()
        agentsLoading = Task { await agents.load() }
    }

    private func followAgentReveal() {
        let reveal = withObservationTracking { model.personalAgentReveal } onChange: { [weak self] in
            Task { @MainActor in self?.followAgentReveal() }
        }
        guard let reveal else { return }
        model.personalAgentReveal = nil
        agents?.choose(account: reveal.accountChoiceID)
        show(.personalAgent(reveal.agent))
    }

    private func showAgent(_ identity: PersonalAgentIdentity) {
        guard let screen = makeAgentScreen() else { return showHome() }
        follow(.personalAgent(identity))
        guard model.splits.activeSplit == nil else { return showSplit() }
        leaveRemote()
        stopPicker()
        leaveHome()
        panes.release()
        header?.show(nil)
        setBody(screen.view)
        screen.show(identity)
        shown = .agent
        sidebar?.choose(.personalAgent(identity))
    }

    private func makeAgentScreen() -> AgentScreen? {
        if let agentScreen { return agentScreen }
        guard let agents else { return nil }
        let screen = AgentScreen(agents, doors: .init(
            accounts: { [weak self] in self?.showAgentAccounts() }, openWeb: { WindowsBrowser.openLink($0) },
            windowHandle: { [weak self] in self?.windowHandle ?? 0 }), log: log)
        screen.windowHidden(!isSeen)
        agentScreen = screen
        return screen
    }

    private func startSuggestedTask(_ prompt: String, from session: SessionRecord) {
        model.composerDrafts.home.takeSuggestedPrompt(prompt, project: model.projects.project(for: session),
                                                      harness: session.harness)
        showHome()
        newTask?.focus()
    }

    private func startTask(about reference: String) {
        model.composerDrafts.home.takeReference(reference)
        showHome()
        newTask?.focus()
    }

    private func makeHostFrame() {
        for height in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star)] {
            let row = RowDefinition()
            row.height = height
            hostFrame.rowDefinitions.append(row)
        }
        hostFrame.children.append(hostPicker.view)
        try? Grid.setRow(hostContent, 1)
        hostFrame.children.append(hostContent)
        hostPicker.onPick = { [weak self] host in self?.showNewTask(on: host) }
    }

    private func followPicker(chosen: DesktopHostID) {
        pickerGeneration += 1
        pickerChosen = chosen
        let generation = pickerGeneration
        let hosts = withObservationTracking {
            MultiHostSidebarProjection.layout(
                local: MultiHostSidebarProjection.LocalHost(name: "", os: .windows, layout: SidebarProjection.Layout(),
                                                            sessions: []),
                remotes: directory.sidebarHosts).newTaskHosts
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.pickerGeneration else { return }
                self.followPicker(chosen: chosen)
            }
        }
        hostPicker.show(hosts, chosen: chosen)
        hostPicker.view.visibility = hosts.count > 1 ? .visible : .collapsed
    }

    private func stopPicker() {
        pickerGeneration += 1
        pickerChosen = nil
        hostPicker.view.visibility = .collapsed
    }

    private func showNewTask(on host: DesktopHostID) {
        switch host {
        case .local: showHome()
        case let .remote(hostID): showRemoteNewTask(hostID)
        }
    }

    private func showRemoteNewTask(_ hostID: String, folder: URL? = nil) {
        guard let detail = hostDetail(hostID) else { return }
        log.write("new task host: \(detail.model.name)")
        follow(.home)
        detail.showNewTask(projectID: folder.flatMap { detail.model.sidebar.projectIDs[$0.standardizedFileURL] })
        presentRemote(hostID, detail: detail)
        sidebar?.choose(nil)
    }

    private func showRemoteTask(_ hostID: String, id: UUID) {
        guard directory.model(for: hostID) != nil else { return }
        follow(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: id)))
        guard model.splits.activeSplit == nil else { return showSplit() }
        guard let detail = hostDetail(hostID) else { return }
        detail.choose(session: id)
        presentRemote(hostID, detail: detail)
        sidebar?.choose(.remoteTask(hostID, id))
        log.write("inline remote: \(detail.model.name)")
    }

    private func follow(_ item: WindowItem) {
        if model.splits.selection != item { model.splits.activate(item) }
        shownItem = model.splits.selection
    }

    private func presentRemote(_ hostID: String, detail: RemoteHostDetail) {
        leaveHome()
        if let shownHost, shownHost != hostID { hostDetails[shownHost]?.hide() }
        shownHost = hostID
        setBody(hostFrame, content: detail.view)
        shown = .remote
        detail.show()
    }

    private func leaveRemote() {
        guard let hostID = shownHost else { return }
        shownHost = nil
        hostDetails[hostID]?.hide()
        stopPicker()
    }

    private func remoteUpdated(_ hostID: String, _ shown: RemoteHostDetail.Shown) {
        guard shownHost == hostID, let hostModel = hostDetails[hostID]?.model else { return }
        header?.show(shown.session, actions: hostTaskActions(hostID),
                     host: TaskHeader.Host(name: hostModel.name, connection: shown.connection),
                     panel: hostDetails[hostID]?.panel, rail: hostDetails[hostID]?.railFrame)
        if shown.selection == .newTask {
            if pickerChosen != .remote(hostID) { followPicker(chosen: .remote(hostID)) }
        } else {
            stopPicker()
        }
        switch shown.selection {
        case let .task(taskID):
            let id = RemoteSidebarMirror.sessionID(for: taskID)
            follow(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: id)))
            guard model.splits.activeSplit == nil else { return showSplit() }
            sidebar?.choose(.remoteTask(hostID, id))
        default:
            follow(.home)
            sidebar?.choose(nil)
        }
    }

    private func hostDetail(_ hostID: String) -> RemoteHostDetail? {
        if let detail = hostDetails[hostID] { return detail }
        guard let hostModel = directory.model(for: hostID) else { return nil }
        let detail = makeHostDetail(hostModel)
        detail.onUpdate = { [weak self] shown in self?.remoteUpdated(hostID, shown) }
        hostDetails[hostID] = detail
        return detail
    }

    private func makeHostDetail(_ hostModel: RemoteHostModel) -> RemoteHostDetail {
        let hostID = hostModel.id
        let detail = RemoteHostDetail(model: hostModel, directory: directory, drafts: drafts(for: hostModel), log: log,
                                      followsModel: false, window: activity,
                                      windowHandle: { [weak self] in self?.windowHandle ?? 0 })
        detail.drag = drag
        detail.onUnpaired = { [weak self] in
            Task { @MainActor in self?.forgetHost(hostID) }
        }
        detail.openInNewTab = { [weak self] in
            self?.openInNewTab(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: $0)))
        }
        return detail
    }

    private func drafts(for hostModel: RemoteHostModel) -> RemoteComposerDrafts {
        if let drafts = hostDrafts[hostModel.id] { return drafts }
        let drafts = RemoteComposerDrafts()
        drafts.restore(from: hostModel.cacheFolder)
        hostDrafts[hostModel.id] = drafts
        return drafts
    }

    private func hostTaskActions(_ hostID: String) -> TaskActions? {
        if let actions = hostActions[hostID] { return actions }
        guard let hostModel = directory.openModels.first(where: { $0.id == hostID }) else { return nil }
        let actions = TaskActions(source: .remote(hostModel), log: log, host: { [weak self] in self?.root },
                                  windowHandle: { [weak self] in self?.windowHandle ?? 0 })
        actions.manageAccounts = { [weak self] in
            self?.openHost(hostID)
            self?.hostWindows[hostID]?.showAccounts(of: $0)
        }
        actions.openInNewTab = { [weak self] in self?.openInNewTab(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: $0))) }
        actions.openInSplitView = { [weak self] in self?.openInSplitView(RemoteTaskRef(hostID: hostID, taskID: $0)) }
        actions.canOpenInSplitView = { [weak self] in
            self?.canOpenInSplitView(RemoteTaskRef(hostID: hostID, taskID: $0)) ?? false
        }
        hostActions[hostID] = actions
        return actions
    }

    private func confirmRemoval(of hostID: String) {
        guard let saved = directory.host(hostID) else { return }
        let dialog = ContentDialog()
        dialog.title = L10n.format("Remove %@?", saved.name)
        dialog.content = L10n.string("Its window closes and this computer forgets it. When it can be reached now, it forgets this computer too; otherwise remove this computer in its Settings › Remote.")
        dialog.primaryButtonText = L10n.string("Remove")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.xamlRoot = root.xamlRoot
        Task { [weak self] in
            guard let result = try? await dialog.showAsync()?.get(), result == .primary, let self else { return }
            self.log.write("remote host removed: \(saved.name)")
            self.forgetHost(hostID)
            await self.directory.forget(hostID)
        }
    }

    private func forgetHost(_ hostID: String) {
        hostDrafts[hostID]?.stopSaving()
        hostWindows[hostID]?.close()
        panes.endGuests { if case let .remote(ref) = $0 { ref.hostID == hostID } else { false } }
        model.splits.removeRemoteHost(hostID)
        remoteTitles = remoteTitles.filter { $0.key.hostID != hostID }
        if shownHost == hostID {
            shownItem = nil
            showItem(model.splits.selection)
        }
        hostDetails[hostID]?.forget()
        hostDetails[hostID] = nil
        hostDrafts[hostID] = nil
        hostActions[hostID] = nil
    }

    private func showNewTask(in folder: URL) {
        guard let project = model.projects.project(containingRoot: folder) else { return }
        model.composerDrafts.home.choose(project)
        showHome()
    }

    private func askForTaskFolder() -> URL? {
        WindowsFolderPicker.chooseFolder(window: windowHandle, title: L10n.string("Choose project"))?.standardizedFileURL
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
        guard model.splits.activeSplit == nil else { return showSplit() }
        leaveHome()
        header?.show(nil)
        let surface = panes.showTask(id)
        setBody(surface.view)
        shown = .task
        shownItem = model.splits.selection
        sidebar?.choose(.task(id))
        surface.show(id)
    }

    private var selectedSession: SessionRecord? {
        model.store.selectedSessionID.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private lazy var surfaceWindow = TaskSurfacePane.Window(
        root: { [weak self] in self?.root },
        handle: { [weak self] in self?.windowHandle ?? 0 },
        actions: { [weak self] in self?.actions },
        openTask: { [weak self] in self?.show(.task($0)) },
        openSchedule: { [weak self] in self?.showSchedule($0) },
        manageConnectors: { [weak self] adding in
            self?.showSettings()
            self?.settings?.revealConnectors(adding: adding)
        },
        askForFolder: { [weak self] in self?.askForTaskFolder() },
        startSuggestedTask: { [weak self] in self?.startSuggestedTask($0, from: $1) },
        openSettings: { [weak self] destination in
            self?.showSettings()
            self?.settings?.open(destination)
        })

    private func makeSurface() -> TaskSurfacePane {
        let surface = TaskSurfacePane(model: model, conversations: conversations, signIn: signIn, log: log, window: surfaceWindow)
        surface.onShow = { [weak self, weak surface] session in
            guard let self, let surface else { return }
            self.surfaceShowed(session, on: surface)
        }
        surface.drag = drag
        return surface
    }

    private func makeHeader() -> TaskHeader {
        TaskHeader(actions: actions) { [model] in model.resourceMonitor.servers(of: $0) }
    }

    private func surfaceShowed(_ session: SessionRecord?, on surface: TaskSurfacePane) {
        let paneHeader = panes.header(of: surface)
        paneHeader?.show(session, actions: actions, panel: surface.sidePanel, rail: surface.rail)
        guard surface === panes.current else { return }
        if session == nil, shown == .task {
            Task { @MainActor [weak self] in
                guard let self, self.shown == .task, self.selectedSession == nil else { return }
                self.showHome()
            }
        }
        if session != pullRequestSession {
            pullRequestSession = session
            model.pullRequests.show(model.pullRequestTargets())
        }
        guard paneHeader == nil else { return }
        if shown == .task {
            header?.show(session, actions: actions, panel: surface.sidePanel, rail: surface.rail)
        } else if shown != .remote {
            header?.show(nil)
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
        model.mailbox.setVisible(false, window: windowID)
        if isShowingCalendar { calendar?.hide() }
        newTask?.isInTray = true
        saveWindowState()
    }

    func setSeen(_ isSeen: Bool) {
        self.isSeen = isSeen
        activity.note(isSeen: isSeen)
        pauseUnseen()
    }

    private func pauseUnseen() {
        agentScreen?.windowHidden(!isSeen)
        panes.setPaused(!isSeen || !showsTasks)
        homeWorkspace?.setPaused(!isSeen || !showsHomeWorkspace)
    }

    var dialogOwner: FrameworkElement { root }

    func hideForQuit() {
        saveBeforeQuit()
        for hostWindow in Array(hostWindows.values) { hostWindow.close() }
        TaskResourceWindow.close()
        try? window.appWindow?.hide()
    }

    func saveBeforeQuit() {
        guard !hasSavedForQuit else { return }
        hasSavedForQuit = true
        model.recordWorkForRestart(trigger: updater?.downloaded == nil ? .quit : .update)
        model.mailbox.putWritingAside()
        directory.persistNow()
        saveWindowState()
        NativeSurfaceResourceRegistry.shared.stopAll()
    }

    func saveWindowState() {
        placement.save()
        for drafts in hostDrafts.values { drafts.save() }
        model.persistBeforeQuit()
    }

    private func confirmConnectorSignIn(_ confirmation: ConnectorSignInConfirmation) async -> Bool {
        model.bringForwardFromMenuBar()
        let message = TextBlock()
        message.text = confirmation.message
        message.textWrapping = .wrap
        let dialog = ContentDialog()
        dialog.title = confirmation.title
        dialog.content = message
        dialog.primaryButtonText = L10n.string("Continue")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.xamlRoot = root.xamlRoot
        dialog.requestedTheme = root.actualTheme
        log.write("connector sign-in confirmation: \(confirmation.signInHost)")
        guard let result = try? await dialog.showAsync()?.get() else { return false }
        return result == .primary
    }

    func cameForward() {
        if shown == .task, let id = surface.sessionID, !model.isSessionVisible(id) {
            Task { @MainActor [weak self] in
                guard let self, self.shown == .task, self.surface.sessionID == id,
                      self.model.splits.focusedSessionID == id else { return }
                await self.model.store.markRead(id: id)
            }
        }
        model.setShowsTasks(showsTasks, inWindow: windowID)
        if isShowingMail { model.mailbox.setVisible(true, window: windowID) }
        if isShowingCalendar { calendar?.show() }
        newTask?.isInTray = false
    }

    private func followPairedHosts() {
        hostsGeneration += 1
        let generation = hostsGeneration
        let paired = withObservationTracking {
            Set(directory.hosts.map(\.id))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.hostsGeneration else { return }
                self.followPairedHosts()
            }
        }
        let known = Set(hostDetails.keys).union(hostDrafts.keys).union(hostActions.keys).union(hostWindows.keys)
            .union(model.splits.tabs.compactMap { $0.remoteTask?.hostID })
            .union(model.splits.splits.flatMap(\.remoteTasks).map(\.hostID))
        for hostID in known.subtracting(paired) { forgetHost(hostID) }
    }

    private func followRevealRequests() {
        _ = withObservationTracking { model.taskSurfaceRevealRequest } onChange: { [weak self] in
            Task { @MainActor in self?.revealRequested() }
        }
    }

    private func followReviewRequests() {
        let request = withObservationTracking { model.pendingCodexReview } onChange: { [weak self] in
            Task { @MainActor in self?.followReviewRequests() }
        }
        guard let request, request.id != shownReviewID else { return }
        shownReviewID = request.id
        actions.review(request)
    }

    private func revealRequested() {
        followRevealRequests()
        shownItem = nil
        showItem(model.splits.selection)
    }

    func close() {
        for hostWindow in Array(hostWindows.values) { hostWindow.close() }
        TaskResourceWindow.close()
        try? window.close()
    }

    func receive(_ link: URL) {
        model.bringForwardFromMenuBar()
        if RemoteAccountClient.isSignInCallback(link) {
            let accepted = model.remoteControl?.receiveSignInCallback(link) ?? false
            log.write("yardlet account callback: \(accepted ? "accepted" : "ignored")")
            showSettings()
            settings?.show(.remote)
        } else if link.host?.lowercased() == "pair" {
            showSettings()
            settings?.connect(link: link)
        }
    }

    private func makeArchived() -> ArchivedTasksPane {
        let pane = ArchivedTasksPane(model: model, log: log)
        pane.onUnarchived = { [weak self] id in self?.show(.task(id)) }
        archived = pane
        return pane
    }

    private func makeSchedules() -> SchedulesPane {
        let pane = SchedulesPane(source: .local(model, log: log), log: log)
        pane.onOpenTask = { [weak self] id in self?.show(.task(id)) }
        schedules = pane
        return pane
    }

    private func makeSettings() -> SettingsPane {
        let pane = SettingsPane(model: model, directory: directory, signIn: signIn, updater: updater, log: log,
                                windowHandle: { [weak self] in self?.windowHandle ?? 0 }) { [weak self] in
            self?.newTask?.chosenHarness
        }
        pane.onOpenHost = { [weak self] hostID in self?.openHost(hostID) }
        pane.onRemoveHost = { [weak self] hostID in self?.forgetHost(hostID) }
        pane.onTrayPreferenceChange = { [weak self] in self?.onTrayPreferenceChange() }
        pane.onOfferUpdate = { [weak self] in self?.onOfferUpdate() }
        pane.onRestart = { [weak self] in self?.onRestart() }
        settings = pane
        return pane
    }

    private func openHost(_ hostID: String) {
        if let open = hostWindows[hostID] {
            open.bringForward()
            return
        }
        guard let hostModel = directory.model(for: hostID) else { return }
        let hostWindow = RemoteHostWindow(model: hostModel, directory: directory, drafts: drafts(for: hostModel), log: log)
        hostWindow.onClose = { [weak self] in self?.hostWindows[hostID] = nil }
        hostWindow.onOpenLocalSettings = { [weak self] in
            self?.model.bringForwardFromMenuBar()
            self?.showSettings()
        }
        hostWindow.onConnectAnother = { [weak self] in
            self?.model.bringForwardFromMenuBar()
            self?.showSettings(connecting: true)
        }
        hostWindow.onRemove = { [weak self] in
            self?.hostWindows[hostID] = nil
            self?.forgetHost(hostID)
        }
        hostWindows[hostID] = hostWindow
        hostWindow.open()
    }
}
