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
    private var actions: TaskActions?
    private var header: TaskHeader?
    private var chrome: WindowChrome?
    private let tabRow = WindowTabRow()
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
    private let timeline = ConversationTimeline(answersFromComposer: true)
    private let composer: TaskComposer
    private var projectionCaches: [SessionRecord.ID: ConversationProjectionCache] = [:]
    private var preparedSessionIDs: Set<SessionRecord.ID> = []
    private var conversationGeneration = 0
    private let pace = RedrawPace()
    private var shownSessionID: SessionRecord.ID?
    private var pullRequestSession: SessionRecord?
    private var loggedAnswer: String?
    private let taskPane = Grid()
    private let railChips = ComposerOptionChips()
    private let agentControls = TaskAgentControls()
    private lazy var railFeed = RailFeed(model: model, controls: agentControls)
    private lazy var railPane = RailPane(
        preferences: model.sessionRailPreferences, workspaces: model.taskWorkspaces, log: log
    ) { [weak self, railChips] reading in self?.railActions(reading) ?? RailActions(chips: railChips) }
    private lazy var rail = RailFrame(conversation: taskPane, pane: railPane, feed: railFeed,
                                      workspaces: model.taskWorkspaces, log: log)
    private lazy var localPanel = TaskSidePanel(conversation: rail.view, log: log)
    private var newTask: NewTaskPane?
    private let signIn: HarnessSignIn
    private var importPane: ImportConversationPane?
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
    private let updater: WindowsUpdater?
    private enum Shown { case task, newTask, remote, other }
    private var shown = Shown.task {
        didSet {
            model.setShowsTasks(shown == .task, inWindow: windowID)
            rail.setPaused(shown != .task)
            if shown != oldValue { followTabs() }
        }
    }
    private let windowID = UUID()
    var onTrayPreferenceChange: () -> Void = {}

    init(model: AppModel, directory: RemoteHostDirectory, updater: WindowsUpdater? = nil) {
        self.model = model
        self.directory = directory
        self.updater = updater
        signIn = HarnessSignIn(model: model)
        composer = TaskComposer(model: model, log: QAEventLog.shared)
    }

    func open() {
        model.setShowsTasks(true, inWindow: windowID)
        placement.restore()
        window.closed.addHandler { [weak self] _, _ in self?.saveBeforeQuit() }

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
        aboveComposer.children.append(composer.accountMoveView)
        aboveComposer.children.append(composer.statusView)
        try? Grid.setRow(aboveComposer, 1)
        grid.children.append(aboveComposer)
        try? Grid.setRow(composer.view, 2)
        grid.children.append(composer.view)
        composer.windowHandle = { [weak self] in self?.windowHandle ?? 0 }
        let newTask = NewTaskPane(model: model, log: log, signIn: signIn) { [weak self] in self?.windowHandle ?? 0 }
        newTask.onStarted = { [weak self] in self?.showSelectedTask() }
        newTask.onOpenTask = { [weak self] id in self?.show(.task(id)) }
        newTask.onOpenSchedule = { [weak self] id in self?.showSchedule(id) }
        newTask.onImportConversation = { [weak self] in
            guard let self else { return }
            self.importPane?.present(over: self.root.xamlRoot)
        }
        newTask.reply = NewTaskHomeReplyPane(
            model: model, log: log, signIn: signIn,
            presentation: { [weak self] session in self?.presentation(of: session) },
            answer: { [weak self] request, response, session in self?.answer(request, response, in: session) },
            askForFolder: { [weak self] in self?.askForTaskFolder() })
        self.newTask = newTask
        timeline.respond = { [weak self] request, response in self?.answer(request, response) }
        timeline.retry = { [weak self] turnID in self?.retry(turnID) }
        timeline.restoreRequest = { [weak self] draft in self?.restoreRequest(draft) }
        timeline.editMessage = { [weak self] turn in self?.editMessage(turn) }
        timeline.answerQuestion = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: false) }
        timeline.answerQuestionWhileWorking = { [weak self] _, answer in self?.answerQuestion(answer, whileWorking: true) }
        timeline.signIn = signIn
        timeline.loadEarlier = { [weak self] in
            guard let self, let session = self.selectedSession else { return }
            Task { await self.model.readEarlierConversation(of: session) }
        }
        timeline.loadMoreItems = { [weak self] turnID in
            guard let self, let session = self.selectedSession else { return }
            Task { await self.model.loadMoreCodexItems(for: session, turnID: turnID) }
        }
        let importPane = ImportConversationPane(model: model, log: log) { [weak self] in self?.windowHandle ?? 0 }
        importPane.onImported = { [weak self] in self?.showSelectedTask() }
        self.importPane = importPane

        let actions = TaskActions(source: .local(model), log: log, host: { [weak self] in self?.root },
                                  windowHandle: { [weak self] in self?.windowHandle ?? 0 })
        self.actions = actions
        let hosts = SidebarHostSource(
            directory: directory, localName: ProcessInfo.processInfo.environment["COMPUTERNAME"] ?? "Windows",
            actions: { [weak self] hostID in self?.hostTaskActions(hostID) })
        let sidebar = TaskSidebar(source: .local(model), actions: actions, account: accountSource(), hosts: hosts)
        sidebar.onChoose = { [weak self] place in self?.show(place) }
        actions.onNewNestedTask = { [weak self] session in
            guard let self else { return }
            self.model.startNestedDraft(under: session)
            self.showHome()
        }
        actions.onMovedToProject = { [weak sidebar] project in sidebar?.expand(project) }
        actions.openInNewTab = { [weak self] in self?.openInNewTab(.session($0)) }
        actions.onBackToConversation = { [weak self] id in
            guard let self else { return }
            self.show(.task(id))
            self.localPanel.close()
            self.composer.focus()
        }
        sidebar.onNewTaskInProject = { [weak self] folder in self?.showNewTask(in: folder) }
        sidebar.onAddProject = { [weak self] in self?.addProject() }
        sidebar.hostEvents = SidebarHostEvents(
            newTask: { [weak self] host in self?.showNewTask(on: host) },
            newTaskInProject: { [weak self] hostID, folder in self?.showRemoteNewTask(hostID, folder: folder) },
            openWindow: { [weak self] hostID in self?.openHost(hostID) },
            remove: { [weak self] hostID in self?.confirmRemoval(of: hostID) },
            settings: { [weak self] in self?.showSettings() },
            connectAnother: { [weak self] in self?.showSettings(connecting: true) })
        self.sidebar = sidebar
        makeHostFrame()
        let header = TaskHeader(actions: actions)
        self.header = header
        let chrome = WindowChrome(header: header.view) { [weak self, weak header] in
            self?.showsTabs == true ? self?.tabRow.interactive ?? [] : header?.interactive ?? []
        }
        self.chrome = chrome
        connectTabs()
        connectRail()
        chrome.body.child = localPanel.view
        chrome.footer.child = notices.view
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
        keys.newTab = { [weak self] in self?.showHome() }
        keys.closeTab = { [weak self] in self?.closeTab() }
        keys.reopenClosedTab = { [weak self] in self?.reopenClosedTab() }
        keys.selectTab = { [weak self] in self?.selectTab(offset: $0) }
        keys.newTask = { [weak self] in self?.showHome() }
        keys.openModelMenu = { [weak self] in
            guard let self else { return }
            switch self.shown {
            case .task: self.composer.openModelMenu()
            case .newTask: self.newTask?.openModelMenu()
            case .remote, .other: break
            }
        }
        keys.openSettings = { [weak self] in self?.showSettings() }
        keys.toggleRail = { [weak self] in
            guard let self, self.shown == .task else { return }
            self.rail.toggle()
        }
        keys.openPalette = { [weak self] focused in self?.showPalette(from: focused) }
        keys.isCovered = { [weak self] in self?.palette.isShown == true }
        keys.findOnPage = { [weak self] in
            guard let self else { return false }
            if let settings = self.settings, settings.view.isLoaded {
                settings.focusSearch()
                return true
            }
            switch self.shown {
            case .task: return self.timeline.openFind { [weak self] in self?.composer.focus() }
            case .remote: return self.shownHost.flatMap { self.hostDetails[$0] }?.openFind() ?? false
            case .newTask, .other: return false
            }
        }
        keys.findNext = { [weak self] backward in
            guard let self else { return false }
            switch self.shown {
            case .task: return self.timeline.findNext(backward: backward)
            case .remote: return self.shownHost.flatMap { self.hostDetails[$0] }?.findNext(backward: backward) ?? false
            case .newTask, .other: return false
            }
        }
        composer.onManageConnectors = { [weak self] adding in
            self?.showSettings()
            self?.settings?.revealConnectors(adding: adding)
        }
        composer.onShowHarnessSettings = { [weak self] id, section in self?.actions?.showHarnessSettings(id, section: section) }
        composer.onRename = { [weak self] id in self?.actions?.rename(id) }
        composer.onBranch = { [weak self] id, point in
            guard let actions = self?.actions else { return }
            Task { await actions.branch(id, at: point) }
        }
        timeline.showHarnessSettings = { [weak self] in
            guard let self, let id = self.selectedSession?.id else { return }
            self.actions?.showHarnessSettings(id)
        }
        keys.install(on: root)
        self.keys = keys
        WindowsAgentToolService.shared.confirmsSignIn = { [weak self] in await self?.confirmConnectorSignIn($0) ?? false }
        chrome.frame(window, title: YardletProduct.name, sidebar: sidebar.view, content: root)
        window.activated.addHandler { [weak self] _, args in
            guard let self else { return }
            self.model.pullRequests.setApplicationActive(args?.windowActivationState != .deactivated)
            self.composer.refreshFolder()
            if args?.windowActivationState != .deactivated { self.railFeed.refresh() }
            SidebarBlink.shared.refresh()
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
            let reads = shown != .task || shownSessionID != id
            leaveRemote()
            stopPicker()
            newTask?.hide()
            setBody(localPanel.view)
            shown = .task
            choose(id)
            if reads { Task { await model.store.markRead(id: id) } }
        case let .remoteTask(hostID, id):
            showRemoteTask(hostID, id: id)
        case .settings:
            leaveRemote()
            stopPicker()
            newTask?.hide()
            let pane = settings ?? makeSettings()
            showOther(pane.view)
            pane.show()
            log.write("showing settings")
        case .archived:
            leaveRemote()
            stopPicker()
            newTask?.hide()
            let pane = archived ?? makeArchived()
            showOther(pane.view)
            pane.show()
            log.write("showing archived tasks")
        case .schedules:
            leaveRemote()
            stopPicker()
            newTask?.hide()
            let pane = schedules ?? makeSchedules()
            showOther(pane.view)
            pane.show()
            log.write("showing scheduled tasks")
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
        case .split:
            if let id = model.splits.focusedSessionID { show(.task(id)) } else { showHome() }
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
        let (drawing, isShown, selection) = withObservationTracking { readTabs() } onChange: { [weak self] in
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
        if let shownItem, selection != shownItem { showItem(selection) }
    }

    private var isShowingTab: Bool { shown != .other && model.splits.selection != .home }

    private func readTabs() -> (drawing: WindowTabRow.Drawing, isShown: Bool, selection: WindowItem) {
        let splits = model.splits, selection = splits.selection, isShowingTab = isShowingTab
        guard !model.isRestoringIndex, splits.showsTabStrip(isShowingTab: isShowingTab) else {
            return (WindowTabRow.Drawing(), false, selection)
        }
        for ref in splits.tabs.compactMap(\.remoteTask) {
            let sessions = directory.sidebarHost(ref.hostID)?.sidebar.sessions
            if let session = sessions?.first(where: { $0.id == ref.taskID }) { remoteTitles[ref] = session }
        }
        let tabs = WindowTabProjection.tabs(
            splits.tabs, sessions: model.store.sessions, splits: splits.splits, details: model.taskAttentionDetails,
            shellBusy: model.shellBusySessionIDs, pinned: splits.pinnedTabs, remoteTasks: remoteTitles)
        return (WindowTabRow.Drawing(tabs: tabs, selection: isShowingTab ? selection : nil,
                                     canReopenClosed: splits.canReopenClosedTab), true, selection)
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

    private func showHome() {
        guard let newTask else { return }
        leaveRemote()
        model.splits.showNewTask()
        shownItem = .home
        header?.show(nil)
        if directory.hosts.isEmpty {
            stopPicker()
            setBody(newTask.view)
        } else {
            setBody(hostFrame, content: newTask.view)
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
                usageToday: model.tokenUsage.todayLine,
                checksForUpdates: true, refreshing: model.isFollowingSessionLists
            ).offering { destination in
                switch destination {
                case .taskResourceUsage, .importFromOtherApps: false
                case .checkForUpdates: updater != nil
                default: true
                }
            }
        }, checkUsage: { [model] in await model.checkUsageAccounts() },
        onSelect: { [weak self] in self?.open($0) })
    }

    private func open(_ destination: SidebarAccountMenu.Destination) {
        switch destination {
        case .settings: showSettings()
        case let .settingsSection(section):
            showSettings()
            settings?.show(section)
        case .usage, .addAccount, .accountUsage:
            showSettings()
            settings?.revealAccounts(of: destination.harness, adding: destination == .addAccount)
        case .archivedTasks: showArchived()
        case .importConversation: importPane?.present(over: root.xamlRoot)
        case .refreshFromOtherApps: Task { await model.followSessionListsNow() }
        case .checkForUpdates:
            showSettings()
            settings?.checkForUpdates()
        case .taskResourceUsage, .importFromOtherApps, .installUpdate, .updateWaiting, .cancelUpdateWait: break
        }
    }

    private func showSettings(connecting: Bool = false) {
        sidebar?.choose(.settings)
        show(.settings)
        if connecting { settings?.revealConnect() }
    }

    private func showPalette(from focused: Control?) {
        guard let actions, let splitter else { return }
        var commands = CommandPaletteCommands(source: .local(model), actions: actions, splitter: splitter,
                                              showTask: { [weak self] id in self?.show(.task(id)) })
        commands.shown = shown == .task ? selectedSession : nil
        commands.panel = localPanel
        commands.rail = shown == .task ? rail : nil
        commands.newTask = { [weak self] in self?.showHome() }
        commands.showArchived = { [weak self] in self?.showArchived() }
        commands.importConversation = { [weak self] in
            guard let self else { return }
            self.importPane?.present(over: self.root.xamlRoot)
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
        let open = shown == .remote ? sidebar?.chosen : nil
        return directory.sidebarHosts.flatMap { host in
            host.sidebar.sessions.filter { open != .remoteTask(host.id, $0.id) }.map { session in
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
        chrome?.body.child = element
        if let content, placedContent !== content {
            hostContent.child = content
            placedContent = content
        }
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
        guard let detail = hostDetail(hostID) else { return }
        let hostModel = detail.model
        follow(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: id)))
        let taskID = hostModel.tasks.first { RemoteSidebarMirror.sessionID(for: $0.id) == id }?.id ?? id.uuidString
        detail.choose(.task(taskID))
        presentRemote(hostID, detail: detail)
        sidebar?.choose(.remoteTask(hostID, id))
        log.write("inline remote: \(hostModel.name)")
    }

    private func follow(_ item: WindowItem) {
        if model.splits.selection != item { model.splits.activate(item) }
        shownItem = model.splits.selection
    }

    private func presentRemote(_ hostID: String, detail: RemoteHostDetail) {
        newTask?.hide()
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
                     panel: hostDetails[hostID]?.panel)
        if shown.selection == .newTask {
            if pickerChosen != .remote(hostID) { followPicker(chosen: .remote(hostID)) }
        } else {
            stopPicker()
        }
        switch shown.selection {
        case let .task(taskID):
            let id = RemoteSidebarMirror.sessionID(for: taskID)
            follow(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: id)))
            sidebar?.choose(.remoteTask(hostID, id))
        default:
            follow(.home)
            sidebar?.choose(nil)
        }
    }

    private func hostDetail(_ hostID: String) -> RemoteHostDetail? {
        if let detail = hostDetails[hostID] { return detail }
        guard let hostModel = directory.model(for: hostID) else { return nil }
        let detail = RemoteHostDetail(model: hostModel, directory: directory, drafts: drafts(for: hostModel), log: log,
                                      followsModel: false, windowHandle: { [weak self] in self?.windowHandle ?? 0 })
        detail.onUnpaired = { [weak self] in
            Task { @MainActor in self?.forgetHost(hostID) }
        }
        detail.onUpdate = { [weak self] shown in self?.remoteUpdated(hostID, shown) }
        hostDetails[hostID] = detail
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
        actions.openInNewTab = { [weak self] in self?.openInNewTab(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: $0))) }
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
        shownItem = model.splits.selection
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
        pace.draw { drawConversation() }
    }

    private func drawConversation() {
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
                self.pace.drawSoon { [weak self] in self?.showConversation() }
            }
        }
        if session == nil, shown == .task {
            Task { @MainActor [weak self] in
                guard let self, self.shown == .task, self.selectedSession == nil else { return }
                self.showHome()
            }
        }
        localPanel.show(session.map {
            .local(id: $0.id, workspace: $0.workspaceURL, additionalRoots: $0.additionalRootURLs)
        })
        if session != pullRequestSession {
            pullRequestSession = session
            model.pullRequests.show(model.pullRequestTargets())
        }
        if shown == .task {
            header?.show(session, actions: actions, panel: localPanel, rail: rail)
        } else if shown != .remote {
            header?.show(nil)
        }
        if session?.id != shownSessionID {
            shownSessionID = session?.id
            if let session { log.write("showing: \(session.title)") }
            composer.show(session?.id)
            timeline.suggestions = session.map { session in
                model.taskSuggestionActions(for: session, askForFolder: { [weak self] in self?.askForTaskFolder() },
                                            openTask: { [weak self] in self?.model.revealTask($0) })
            }
            timeline.agents = session.map(agentActions)
            railFeed.suggestions = timeline.suggestions
            rail.show(session?.id)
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

    private func connectRail() {
        rail.isPanelOpen = { [weak self] in self?.localPanel.state.mode != nil }
        let details = TaskDetailPanes(model: model, controls: agentControls) { [weak self] request, response, session in
            self?.answer(request, response, in: session)
        }
        localPanel.makeDetail = { detail, target, onClose in
            guard case let .local(id, _, _) = target else { return nil }
            return details.make(detail, in: id, onClose: onClose)
        }
        railFeed.onRead = { [weak self] in self?.railPane.show($0) }
        railChips.host = { [weak self] in self?.root }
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
            guard let self, self.localPanel.state.mode != .review else { return }
            self.localPanel.toggle(.review)
        }
        if TaskAccountSwitch.supports(session.harness) {
            actions.chooseAccount = { [weak self] in self?.actions?.chooseAccount(session.id) }
        }
        actions.chooseOption = { [weak self] id, value, apply in self?.composer.choose(id, value, apply) }
        actions.compact = composer.compact(reading.options)
        actions.setConnector = { [weak self] id, on in self?.model.connectorCenter?.setConnector(id, on: on, inTask: session.id) }
        actions.signInConnector = { [weak self] in self?.composer.signInConnector($0) }
        actions.manageConnectors = { [weak self] in self?.composer.onManageConnectors?($0) }
        actions.suggestions = timeline.suggestions
        actions.openTask = { [weak self] in self?.show(.task($0)) }
        actions.openDetail = { [weak self] in self?.localPanel.open($0) }
        actions.answers = railAnswers(session)
        actions.openSchedule = { [weak self] in self?.showSchedule($0) }
        actions.pullRequest = pullRequestActions(session)
        connectStops(reading, to: &actions)
        return actions
    }

    private func railAnswers(_ session: SessionRecord) -> RailAnswers {
        let model = model
        let answering: @MainActor (SessionRailAgents.Agent) -> SessionRecord? = { agent in
            guard case let .childTask(id) = agent.kind else { return session }
            return model.store.sessions.first { $0.id == id }
        }
        return RailAnswers(
            respond: { [weak self] agent, request, response in
                if let task = answering(agent) { self?.answer(request, response, in: task) }
            },
            question: { [weak self] agent in
                guard let task = answering(agent) else { return nil }
                let isWorking = task.status == .running || task.status == .waitingForApproval
                    || model.codexPresentationBySessionID[task.id]?.activeTurnID != nil
                guard isWorking || (model.composerDrafts.tasks.draft(for: task.id).editState == nil
                    && model.followUps.queue(for: task.id).isEmpty) else { return nil }
                return { self?.answerQuestion($0, whileWorking: isWorking, in: task) }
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
        dialog.xamlRoot = root.xamlRoot
        dialog.requestedTheme = root.actualTheme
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
            self?.localPanel.open(.subtask(activityID: $0.id, title: $0.title))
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
        actions.openRun = { [weak self] in self?.localPanel.open(.panel(.agentRun($0.id, title: $0.name))) }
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
        dialog.xamlRoot = root.xamlRoot
        dialog.requestedTheme = root.actualTheme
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

    private func presentation(of session: SessionRecord) -> ConversationPresentation {
        let cache = projectionCaches[session.id] ?? ConversationProjectionCache()
        projectionCaches[session.id] = cache
        var presentation = if let state = AppModelRemoteBridge.codexState(of: session, in: model) {
            cache.codex(state, workspaceURL: session.workspaceURL, historySelection: nil)
        } else {
            cache.transcript(model.transcriptBySessionID[session.id] ?? [], harness: session.harness,
                             status: session.status, latestTurnIsComplete: session.completionState == .completed,
                             latestTurnWasCutOff: session.completionState == .interrupted)
        }
        if model.hasEarlierClaudeHistory(session) { presentation.earlier = .providerFile }
        presentation.appendHeldRequests(model.heldRequests(in: session.id))
        return presentation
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
        answerQuestion(answer, whileWorking: whileWorking, in: session)
    }

    private func answerQuestion(_ answer: String, whileWorking: Bool, in session: SessionRecord) {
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
        rail.setPaused(true)
        saveWindowState()
    }

    func saveBeforeQuit() {
        model.recordWorkForRestart(trigger: updater?.downloaded == nil ? .quit : .update)
        saveWindowState()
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
        if shown == .task, let id = shownSessionID, !model.isSessionVisible(id) {
            Task { @MainActor [weak self] in
                guard let self, self.shown == .task, self.shownSessionID == id,
                      self.model.splits.focusedSessionID == id else { return }
                await self.model.store.markRead(id: id)
            }
        }
        model.setShowsTasks(shown == .task, inWindow: windowID)
        rail.setPaused(shown != .task)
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
        actions?.review(request)
    }

    private func revealRequested() {
        followRevealRequests()
        shownItem = nil
        showItem(model.splits.selection)
    }

    func close() {
        for hostWindow in Array(hostWindows.values) { hostWindow.close() }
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
        let pane = SchedulesPane(model: model, log: log)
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
        hostWindow.onRemove = { [weak self] in
            self?.hostWindows[hostID] = nil
            self?.forgetHost(hostID)
        }
        hostWindows[hostID] = hostWindow
        hostWindow.open()
    }
}
