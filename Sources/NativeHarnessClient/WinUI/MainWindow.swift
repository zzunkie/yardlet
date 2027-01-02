import Foundation
import Observation
import UWP
import WinAppSDK
@preconcurrency import WindowsFoundation
import WinUI
import YardletRemote

@MainActor
final class MainWindow {
    let splits: SplitStore
    private let windows: MainWindows
    private let model: AppModel
    private let directory: RemoteHostDirectory
    private let log = QAEventLog.shared
    private let window = Window()
    private let root = Grid()
    private let content = Border()
    private var sidebar: TaskSidebar?
    private var column: SidebarColumn?
    private lazy var actions = TaskActions(source: .local(model), splits: splits, log: log, host: { [weak self] in self?.root },
                                           windowHandle: { [weak self] in self?.windowHandle ?? 0 })
    private var header: TaskHeader?
    private var chrome: WindowChrome?
    private let tabRow = WindowTabRow()
    private let history = HistoryButtons()
    private lazy var drag = TaskDrag(root: root, log: log)
    private var activityButton: ActivityButton?
    private var titleButtons: SidebarTitleButtons?
    private var tabsGeneration = 0
    private var showsTabs = false
    private var shownItem: WindowItem? {
        didSet {
            guard let shownItem else { return }
            shownContent = splitContent
            if let lastItem, lastItem != shownItem, !WindowMailPlace.staysOpen(from: lastItem, to: shownItem) {
                notices.leftPage()
            }
            lastItem = shownItem
        }
    }
    private var lastItem: WindowItem?
    private var shownContent: WindowItem?
    private var isByItself = false
    private var bodyHasKeyboard = false
    private var remoteTitles: [RemoteTaskRef: RemoteTabTask] = [:]
    private var savedRemotes: Set<RemoteTaskRef>
    private let refusals = HostRefusals()
    private lazy var notices = WindowNotices(model: model, refusals: refusals, log: log)
    private var keys: TaskKeys?
    private lazy var palette = CommandPalettePane(log: log)
    private var splitter: SidebarSplitter?
    private var roomReads = 0
    private lazy var placement = WindowPlacement(window: window, key: windows.placementKey(of: splits), keepsPosition: true)
    private let conversations: TaskConversations
    private lazy var panes = SplitTaskPanes(makeSurface: { [unowned self] in self.makeSurface() },
                                            makeHeader: { [unowned self] in self.makeHeader() })
    private var surface: TaskSurfacePane { panes.current }
    private lazy var splitTitle = SplitTitle(menu: actions.splitMenu { [splits] in splits.activeSplit })
    private var newTask: NewTaskPane?
    private var homeWorkspace: HomeWorkspace?
    private let signIn: HarnessSignIn
    private var importPane: ImportConversationPane?
    private var appImport: OtherAppImportPane?
    private var hostDetails: [String: RemoteHostDetail] = [:]
    private var hostActions: [String: TaskActions] = [:]
    private var shownHost: String?
    private let hostPicker = NewTaskHostPicker()
    private var newTaskHost = NewTaskHostChoice()
    private var pickerGeneration = 0
    private var pickerChosen: DesktopHostID?
    private var settings: SettingsPane?
    private var archived: ArchivedTasksPane?
    private let archivedTitle = SidebarStyle.label("", size: SidebarStyle.titleFontSize, color: WindowsTheme.text)
    private var schedules: SchedulesPane?
    private var isShowingSchedules = false
    private var mail: MailPane?
    private var isShowingMail = false
    private var calendar: CalendarPane?
    private var isShowingCalendar = false
    private let showsPlaces = NewDesign.shows(.windowPlaces)
    private var sidebarTabs: WindowSidebarTabs?
    private lazy var mailSync = WindowMailSync(splits, in: model.splitWindows, mailbox: model.mailbox) { [weak self] in
        self?.followedPlace(in: .mail)
    }
    private var notes: NotesPane?
    private(set) var noteBook: NoteBook?
    private var isShowingNotes = false
    private lazy var noteSync = WindowNoteSync(splits, in: model.splitWindows, others: { [weak self] in
        self?.windows.noteBooks ?? []
    }, onFollow: { [weak self] in
        self?.followedPlace(in: .notes)
    })
    private let agents: PersonalAgentsWindowState?
    private var agentScreen: AgentScreen?
    private let agentTitle = AgentTitle()
    private var agentsKey: String?
    private var agentsLoading: Task<Void, Never>?
    private let updater: WindowsUpdater?
    private enum Shown { case task, newTask, remote, agent, place, other }
    private var pagesShown = 0
    private var shown = Shown.task {
        didSet {
            model.setShowsTasks(showsTasks && !isInTray, inWindow: windowID)
            placePages()
            followRoom()
            pauseUnseen()
            sidebarTabs?.show(shown == .place ? SidebarTab(splits.selection.section) : .tasks)
            if shown != oldValue { followTabs() }
        }
    }
    private var isSplitShown = false
    private var shownBody: UIElement?
    private var showsTasks: Bool { shown == .task || (isSplitShown && shown != .other) }
    var showsHomeWorkspace: Bool { shown == .newTask && !isSplitShown }
    private var shownDetail: RemoteHostDetail? {
        guard shown == .remote else { return nil }
        return isSplitShown ? (panes.focusedGuest as? RemotePaneGuest)?.detail : shownHost.flatMap { hostDetails[$0] }
    }
    private var shownPanel: TaskSidePanel? {
        shown == .task ? surface.sidePanel : showsHomeWorkspace ? homeWorkspace?.sidePanel : nil
    }
    private var windowID: UUID { splits.id }
    private let activity = WindowActivity()
    private(set) var isSeen = true
    private(set) var isInTray = false
    private(set) var isEnded = false
    private var isFront: Bool { splits === model.splits }

    init(_ splits: SplitStore, in windows: MainWindows) {
        self.splits = splits
        savedRemotes = Self.remoteTasks(in: splits)
        self.windows = windows
        model = windows.model
        directory = windows.directory
        updater = windows.updater
        signIn = windows.signIn
        conversations = windows.conversations
        agents = Self.makeAgents(windows.model, splits: splits)
    }

    func open(behind above: UInt64? = nil) {
        model.setShowsTasks(true, inWindow: windowID)
        placement.restore()
        window.closed.addHandler { [weak self] _, _ in self?.closed() }

        let newTask = NewTaskPane(model: model, splits: splits, log: log, signIn: signIn) { [weak self] in self?.windowHandle ?? 0 }
        newTask.onStarted = { [weak self] in self?.showStartedTask($0) }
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
        let conversation: @MainActor (TaskComposer.Place) -> TaskConversationPane = {
            [model, conversations, signIn, log, surfaceWindow] place in
            TaskConversationPane(model: model, conversations: conversations, signIn: signIn, log: log, window: surfaceWindow,
                                 place: place)
        }
        newTask.reply = NewTaskHomeReplyPane(model: model, conversation: conversation(.home), log: log)
        self.newTask = newTask
        homeWorkspace = HomeWorkspace(model: model, home: newTask, log: log, window: surfaceWindow) { conversation(.panelTask) }
        homeWorkspace?.sidePanel.offerDrags(drag)
        homeWorkspace?.sidePanel.onDragEnd = { [weak self] in self?.followRoom() }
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
        let agentRows = makeAgentRows()
        let sidebar = TaskSidebar(source: .local(model), splits: splits, actions: actions, account: accountSource(),
                                  hosts: hosts, agents: agentRows, folds: windows.folds)
        sidebar.onChoose = { [weak self] place in
            self?.comeToFront()
            self?.show(place)
        }
        sidebar.onPressHome = { [weak self] in self?.giveHomeKeyboard() }
        sidebar.onPressShown = { [weak self] in self?.giveShownKeyboard() }
        actions.conversations = conversations
        actions.onNewNestedTask = { [weak self] session in
            guard let self else { return }
            self.model.startNestedDraft(under: session)
            self.startNewTask()
        }
        actions.showsPage = { [weak self] in self?.shown == .other || self?.shown == .place }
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
            self.surface.sidePanel.returnToConversation()
            self.surface.composer.focus()
        }
        sidebar.onNewTaskInProject = { [weak self] folder in self?.showNewTask(in: folder) }
        sidebar.onAddProject = { [weak self] in self?.addProject() }
        sidebar.hostEvents = SidebarHostEvents(
            newTask: { [weak self] host in self?.showNewTask(on: host) },
            newTaskInProject: { [weak self] hostID, folder in self?.showRemoteNewTask(hostID, folder: folder) },
            openWindow: { [weak self] hostID in self?.windows.openHost(hostID) },
            openSettings: { [weak self] hostID in self?.windows.openHost(hostID)?.showSettings() },
            openArchived: { [weak self] hostID in self?.windows.openHost(hostID)?.showArchived() },
            remove: { [weak self] hostID in self?.confirmRemoval(of: hostID) },
            settings: { [weak self] in self?.showSettings() },
            connectAnother: { [weak self] in self?.showSettings(connecting: true) })
        self.sidebar = sidebar
        hostPicker.onPick = { [weak self] host in self?.showNewTask(on: host) }
        if showsPlaces, NewDesign.shows(.sidebarTabs) { sidebarTabs = makeSidebarTabs(sidebar) }
        let column = SidebarColumn(sidebar, tabs: sidebarTabs?.row)
        self.column = column
        let header = makeHeader()
        self.header = header
        let titles = Grid()
        titles.children.append(header.view)
        titles.children.append(splitTitle.view)
        titles.children.append(agentTitle.view)
        archivedTitle.fontWeight = UWP.FontWeight(weight: 500)
        archivedTitle.margin = Thickness(left: 12, top: 0, right: 12, bottom: 0)
        archivedTitle.isHitTestVisible = false
        archivedTitle.visibility = .collapsed
        titles.children.append(archivedTitle)
        let chrome = WindowChrome(header: titles, leading: history.view) { [weak self, weak header] in
            guard let self else { return [] }
            let titles = self.showsTabs ? self.tabRow.interactive
                : self.chrome?.isBodyRaised == true ? self.panes.titleInteractive
                : (header?.interactive ?? []) + [self.splitTitle.view] + self.agentTitle.interactive
            return self.history.interactive + titles
        }
        self.chrome = chrome
        KeyboardRest.prepare(chrome.body)
        chrome.body.gotFocus.addHandler { [weak self] _, _ in self?.bodyHasKeyboard = true }
        chrome.body.lostFocus.addHandler { [weak self] _, _ in self?.bodyHasKeyboard = false }
        chrome.onTitleRow = { [weak self] in self?.placePaneHeaders() }
        connectTabs()
        connectPanes()
        connectHistory()
        setBody(surface.view)
        chrome.footer.child = notices.view
        WindowChrome.styleContent(content)
        content.child = chrome.surface
        let splitter = SidebarSplitter(root: root, sidebar: column.view, content: content, chrome: chrome,
                                       followsRoom: NewDesign.shows(.windowRoom))
        self.splitter = splitter
        followRoom()
        column.onShow = { [weak splitter] in splitter?.show() }
        if let agentRows { followPets(in: agentRows, splitter) }
        let keys = TaskKeys(source: .local(model), splits: splits, sidebar: sidebar, splitter: splitter, actions: actions)
        keys.shown = { [weak self] in
            guard let self else { return (.home, nil) }
            let session = self.shown == .task ? self.selectedSession : nil
            if self.showsTasks, let split = self.activeSplit?.split { return (.split(split.id), session) }
            return (session.map { .session($0.id) } ?? .home, session)
        }
        keys.shownRemote = { [weak self] in
            guard let self, self.shown == .remote, let ref = self.splits.shownRemoteTask,
                  self.shownDetail?.openSession?.id == ref.taskID else { return nil }
            return ref
        }
        keys.activate = { [weak self] item in
            SidebarRowSteps.forget()
            switch item {
            case .home: self?.showNewTaskPage()
            case let .session(id): self?.show(.task(id))
            case let .split(id): self?.show(.split(id))
            case let .personalAgent(identity): self?.show(.personalAgent(identity))
            case let .remoteTask(ref): self?.show(.remoteTask(ref.hostID, ref.taskID))
            case .mail: self?.show(.mail)
            case .calendar: self?.show(.calendar)
            case .notes where self?.showsNotes == true: self?.openPlace(.notes, opening: item)
            case .bot, .notes: self?.showNewTaskPage()
            }
        }
        keys.newWindow = { [weak self] in self?.windows.openWindow() }
        keys.newTab = { [weak self] in self?.startNewTask() }
        keys.closeTab = { [weak self] in self?.closeTab() }
        keys.reopenClosedTab = { [weak self] in self?.reopenClosedTab() }
        keys.togglePinTab = { [weak self] in self?.togglePinShownTab() }
        keys.canSelectTab = { [weak self] in self?.showsTabs == true }
        keys.selectTab = { [weak self] in self?.selectTab(offset: $0) }
        keys.panes = TaskKeys.Panes(
            split: { [weak self] in self?.splitPane($0) }, close: { [weak self] in self?.closePane() },
            toggleMaximized: { [weak self] in self?.toggleMaximizedPane() },
            moveFocus: { [weak self] in self?.movePaneFocus($0) })
        keys.panel = { [weak self] in
            guard let self else { return nil }
            return self.shown == .remote ? self.shownDetail?.panel : self.shownPanel
        }
        keys.focusMessage = { [weak self] in self?.focusShownPane() }
        keys.takeStray = { [weak self] in
            guard let self, WindowKeyboard.isLeftAlone(self.windowHandle) else { return { self?.focusShownPane() } }
            return { [weak self] in self?.restKeyboard() }
        }
        keys.goBack = { [weak self] in self?.goBack() }
        keys.goForward = { [weak self] in self?.goForward() }
        keys.newTask = { [weak self] in self?.startNewTask() }
        keys.openModelMenu = { [weak self] in
            guard let self else { return }
            switch self.shown {
            case .task: self.surface.composer.openModelMenu()
            case .newTask: self.newTask?.openModelMenu()
            case .remote, .agent, .place, .other: break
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
                if self.sidebarTabs != nil { self.splitter?.show() }
                mail.focusSearch()
                return true
            }
            if self.isShowingNotes, self.notes?.openFind() == true { return true }
            switch self.shown {
            case .task: return self.surface.openFind()
            case .remote: return self.shownDetail?.openFind() ?? false
            case .newTask: return self.newTask?.openFind() ?? false
            case .other: return self.archived?.openFind() ?? false
            case .agent, .place: return false
            }
        }
        keys.findNext = { [weak self] backward in
            guard let self else { return false }
            if self.isShowingNotes { return self.notes?.findNext(backward: backward) ?? false }
            switch self.shown {
            case .task: return self.surface.timeline.findNext(backward: backward)
            case .remote: return self.shownDetail?.findNext(backward: backward) ?? false
            case .newTask: return self.newTask?.findNext(backward: backward) ?? false
            case .other: return self.archived?.findNext(backward: backward) ?? false
            case .agent, .place: return false
            }
        }
        self.keys = keys
        activity.isUncovered = { [weak self] in self.map { WindowsSight.isSeen($0.windowHandle) } ?? true }
        SharedMotion.follow(activity) { [weak self] in self?.windowHandle ?? 0 }
        WindowsSight.shared.follow(self) { [weak self] in self?.sightChanged() }
        let bell = ActivityButton(sidebar: sidebar, splitter: splitter) { [model] in model.attentionBadgeCount > 0 }
        activityButton = bell
        sidebar.take(bell: bell.view)
        let buttons = SidebarTitleButtons(bell: bell.view, splitter: splitter, search: { [weak keys] in keys?.openPalette(nil) },
                                          newTask: { [weak self] in self?.startNew() })
        titleButtons = buttons
        chrome.frame(window, title: YardletProduct.name, sidebar: column.view, buttons: buttons, content: root, keys: keys)
        splitter.follow(window)
        window.activated.addHandler { [weak self] _, args in
            guard let self, !self.isEnded else { return }
            self.windows.activityChanged(of: self, isActive: args?.windowActivationState != .deactivated)
            self.panes.windowChanged(isActive: args?.windowActivationState != .deactivated)
            self.activity.note(isActive: args?.windowActivationState != .deactivated)
            if args?.windowActivationState == .deactivated { self.drag.stop() }
            if args?.windowActivationState == .deactivated { self.actions.hoverCard?.dismiss() }
            if args?.windowActivationState != .deactivated {
                if WindowKeyboard.comesTo(self.windowHandle, by: args?.windowActivationState), !self.showsDialog {
                    self.giveKeyboard()
                }
                self.keys?.windowCameForward(by: args?.windowActivationState)
                self.settings?.windowBecameActive()
                self.notices.windowCameForward()
                self.signIn.tellWaiting()
                self.agents?.center.windowCameForward()
            }
        }
        if above == nil || QABackground.isOn { QABackground.open(window) }
        if let above {
            WindowKeyboard.comesBehind(windowHandle)
            placement.show(behind: above)
        }
        placement.finishOpening()
    }

    func follow() {
        followRevealRequests()
        followReviewRequests()
        if showsPlaces {
            leaveTurnedOffPlaces()
            mailSync.start()
        }
        followMail()
        followCalendar()
        followAgents()
        followTabs()
        if shown != .other { showItem(splits.selection) }
        followArchiveRequests()
    }

    private func comeToFront() {
        if !isEnded { windows.use(self) }
    }

    private func show(_ place: SidebarPlace) {
        guard !isEnded else { return }
        switch place {
        case .home:
            showHome()
        case let .task(id):
            let reads = shown != .task || surface.sessionID != id
            leaveRemote()
            stopPicker()
            choose(id)
            giveKeyboard()
            if reads { Task { await model.store.markRead(id: id) } }
        case let .split(id):
            leaveRemote()
            stopPicker()
            splits.openInSection(.split(id))
            showItem(splits.selection)
        case let .remoteTask(hostID, id):
            showRemoteTask(hostID, id: id)
            giveKeyboard()
        case .settings:
            closeArchived()
            leaveRemote()
            stopPicker()
            leaveHome()
            let pane = settings ?? makeSettings()
            showOther(pane.view)
            pane.show()
            log.write("showing settings")
        case .archived:
            showArchived()
        case .schedules:
            closeArchived()
            leaveRemote()
            stopPicker()
            leaveHome()
            let pane = schedules ?? makeSchedules()
            showOther(pane.view)
            column?.show(pane.list)
            log.write("showing scheduled tasks")
        case .mail where showsPlaces: openPlace(.mail)
        case .calendar where showsPlaces: openPlace(.calendar)
        case .mail:
            closeArchived()
            leaveRemote()
            stopPicker()
            leaveHome()
            showOther((mail ?? makeMail()).view)
        case .calendar:
            closeArchived()
            leaveRemote()
            stopPicker()
            leaveHome()
            showOther((calendar ?? makeCalendar()).view)
        case let .personalAgent(identity):
            showAgent(identity)
            giveKeyboard()
        }
    }

    private func makeSidebarTabs(_ sidebar: TaskSidebar) -> WindowSidebarTabs {
        WindowSidebarTabs(model: model, sidebar: sidebar, doors: .init(
            choose: { [weak self] in self?.chooseTab($0) },
            shownChanged: { [weak self] in self?.shownTabsChanged() },
            linkChanged: { [weak self] in
                guard let self, self.shown == .place else { return }
                self.byItself { self.followPanes() }
            },
            connect: { [weak self] service in
                self?.showSettings()
                self?.settings?.setUpConnector(service)
            },
            list: { [weak self] in
                switch $0 {
                case .tasks: nil
                case .mail: self?.mail?.listView
                case .calendar: self?.calendar?.listView
                case .notes: self?.notes?.list
                }
            },
            canWriteMail: { [weak self] in self?.mail.map { !$0.window.isLeaving } ?? false },
            newActionChanged: { [weak self] in self?.titleButtons?.newAction = $0 }))
    }

    private func chooseTab(_ tab: SidebarTab) {
        guard !isEnded else { return }
        comeToFront()
        guard tab == .tasks else { return openPlace(tab.section) }
        returnToTasks()
    }

    private func returnToTasks() {
        closeArchived()
        let open = splits.tabs
        let keeping = WindowTabClosing(closing: open, tabs: open, pinned: splits.pinnedTabs, shown: splits.selection)
        splits.showSection(.tasks, fallback: .home)
        if splits.tabs.isEmpty, !open.isEmpty, keeping.putsMailAside { mail?.putAside() }
        showItem(splits.selection)
    }

    private func shownTabsChanged() {
        guard let sidebarTabs, !isEnded else { return }
        if !sidebarTabs.isShown(sidebarTabs.current) { byItself { returnToTasks() } }
        leaveTurnedOffPlaces()
    }

    private func startNew() {
        switch titleButtons?.newAction {
        case .mail: mail?.writeNew()
        case .note: createNote()
        case .task, nil: startNewTask()
        }
    }

    private var listDoors: SidebarListDoors? {
        sidebarTabs.map { _ in
            SidebarListDoors(isShown: { [weak self] in self?.splitter?.isShown == true },
                             restKeyboard: { [weak self] in
                guard let body = self?.chrome?.body else { return }
                KeyboardRest.take(in: body)
            })
        }
    }

    private func openPlace(_ section: ShellSection, opening item: WindowItem? = nil) {
        closeArchived()
        if sidebarTabs != nil { splitter?.show() }
        if let item {
            splits.openInSection(item)
        } else {
            splits.showSection(section, fallback: firstItem(in: section))
        }
        showItem(splits.selection)
    }

    private func firstItem(in section: ShellSection) -> WindowItem {
        switch section {
        case .tasks: return .home
        case .mail: return .mail(mail?.window.selection ?? SidebarTabMemory.stored(in: model.preferences).mailThread)
        case .calendar: return .calendar
        case .notes:
            let pane = notes ?? makeNotes()
            pane.start()
            return .notes(pane.book.selection)
        }
    }

    private func showPlace(_ item: WindowItem) {
        if item.section == .notes { return showNotes() }
        let isCalendar = item == .calendar
        SidebarTabReading.noteOpened(isCalendar ? .calendar : .mail, in: model.preferences)
        leaveRemote()
        stopPicker()
        leaveHome()
        panes.release()
        header?.show(nil)
        if let sidebarTabs, !sidebarTabs.isLinked(isCalendar ? .calendar : .mail) {
            setBody(sidebarTabs.page(for: isCalendar ? .calendar : .mail).view)
        } else {
            let view = isCalendar ? (calendar ?? makeCalendar()).view : (mail ?? makeMail()).view
            mailSync.show()
            setBody(view)
        }
        shownItem = splits.selection
        shown = .place
        sidebar?.choose(isCalendar ? .calendar : .mail)
    }

    private static func staysOpen(from old: WindowItem?, to new: WindowItem) -> Bool {
        WindowMailPlace.staysOpen(from: old, to: new) || WindowNotePlace.staysOpen(from: old, to: new)
    }

    private func followedPlace(in section: ShellSection) {
        let item = splits.selection
        guard shown == .place, item.section == section, Self.staysOpen(from: shownItem, to: item) else { return }
        shownItem = item
    }

    private func leaveTurnedOffPlaces() {
        if sidebarTabs != nil { return splits.keepPlaces(where: WindowPlacesOffered.shown(in: model.preferences).keeps) }
        let offered = WindowPlacesOffered(
            mail: model.mailbox.isEnabled || MailboxPreference.isOn(in: model.preferences),
            calendar: model.calendar.isEnabled || CalendarPreference.isOn(in: model.preferences))
        splits.keepPlaces(where: offered.keeps)
    }

    private func putMailAside(closing items: [WindowItem]) {
        let closing = WindowTabClosing(closing: items, tabs: splits.tabs, pinned: splits.pinnedTabs, shown: splits.selection)
        if closing.putsMailAside { mail?.putAside() }
    }

    private func resumeMail() {
        if shown == .place, splits.selection.section == .mail { mail?.comeBack() }
    }

    private func showOther(_ element: UIElement) {
        pagesShown += 1
        header?.show(nil)
        setBody(element)
        shownItem = nil
        shown = .other
    }

    private var splitContent: WindowItem {
        guard let pane = splits.activeSplit?.focusedPane else { return splits.selection }
        return pane.sessionID.map { .session($0) } ?? pane.agent.map { .personalAgent($0) }
            ?? pane.remote.map { .remoteTask($0) } ?? splits.selection
    }

    private func byItself(_ change: () -> Void) {
        let hadKeyboard = bodyHasKeyboard, wasLeftAlone = WindowKeyboard.isLeftAlone(windowHandle)
        guard WindowKeyboard.standing != .holds, WindowKeyboard.hasBeenUsed, WindowKeyboard.isIn(windowHandle),
              !hadKeyboard || wasLeftAlone || splitContent != shownContent else { return change() }
        if hadKeyboard, let body = chrome?.body { KeyboardRest.take(in: body) }
        WindowKeyboard.leaveAlone(windowHandle)
        isByItself = true
        change()
        isByItself = false
        guard hadKeyboard else { return }
        Task { @MainActor [weak self] in
            if let self, let body = self.chrome?.body, KeyboardRest.has(body) { self.restKeyboard() }
        }
    }

    private func restKeyboard() {
        switch shown {
        case .task: surface.timeline.holdKeyboard()
        case .remote: shownDetail?.holdKeyboard()
        case .newTask, .agent, .place, .other: if let body = chrome?.body { KeyboardRest.take(in: body) }
        }
    }

    private func showItem(_ item: WindowItem) {
        guard !isEnded, item != shownItem else { return }
        switch item {
        case let .session(id): show(.task(id))
        case let .remoteTask(ref) where hostDetail(ref.hostID) != nil: show(.remoteTask(ref.hostID, ref.taskID))
        case .split:
            showSplit()
            giveKeyboard()
        case let .personalAgent(identity) where agents != nil: show(.personalAgent(identity))
        case .mail where showsPlaces, .calendar where showsPlaces, .notes where showsNotes:
            let stays = Self.staysOpen(from: shownItem, to: item)
            showPlace(item)
            if !stays { giveKeyboard() }
        case .mail: show(.mail)
        case .calendar: show(.calendar)
        case .home, .personalAgent, .remoteTask, .bot, .notes: showNewTaskPage()
        }
    }

    private func connectTabs() {
        tabRow.actions = WindowTabRow.Actions(
            select: { [weak self] item in
                guard let self else { return }
                self.comeToFront()
                self.splits.selectTab(item)
                self.showItem(self.splits.selection)
            },
            close: { [weak self] in self?.closeTab($0) },
            closeOthers: { [weak self] in
                WindowKeyboard.ask()()
                self?.closeOtherTabs(than: $0)
            },
            closeToRight: { [weak self] in
                WindowKeyboard.ask()()
                self?.closeTabs(toTheRightOf: $0)
            },
            togglePin: { [weak self] in self?.splits.togglePinTab($0) },
            move: { [weak self] in self?.splits.moveTab($0, before: $1) },
            reopenClosed: { [weak self] in self?.reopenClosedTab() },
            newTab: { [weak self] in
                self?.comeToFront()
                self?.startNewTask()
            },
            splitMenu: { [actions, splits] in actions.splitMenu { splits.activeSplit } })
    }

    private func followTabs() {
        guard !isEnded else { return }
        tabsGeneration += 1
        let generation = tabsGeneration
        let isSeen = activity.isInView
        let (tabs, selection, split) = withObservationTracking {
            (isSeen ? readTabs() : nil, splits.selection, activeSplit)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.tabsGeneration else { return }
                self.followTabs()
            }
        }
        if let gone = tabs?.gone, !gone.isEmpty { return leaveRemoteTasks(gone) }
        if let tabs { show(tabs) }
        if let shownItem, selection != shownItem {
            if typesOnInNewTask || Self.staysOpen(from: shownItem, to: selection) {
                showItem(selection)
            } else {
                byItself { showItem(selection) }
            }
        } else if shownItem != nil, let split, split != panes.drawing {
            if splitContent == shownContent { showSplit() } else { byItself { showSplit() } }
        }
    }

    private struct TabsDrawing {
        var row = WindowTabRow.Drawing()
        var isShown = false
        var splitName: String?
        let history: HistoryButtons.State
        var gone: [RemoteTaskRef] = []
    }

    private func show(_ tabs: TabsDrawing) {
        let isShown = tabs.isShown
        tabRow.show(tabs.row)
        if isShown != showsTabs {
            showsTabs = isShown
            chrome?.show(tabs: isShown ? tabRow.view : nil)
            header?.isBelowTabs = isShown
            agentTitle.isBelowTabs = isShown
            let above = isShown ? TitleBarLook.shown.archivedTitleAbove : 0
            archivedTitle.margin = Thickness(left: 12, top: above, right: 12, bottom: above)
            placePaneHeaders()
            log.write("window tabs: \(isShown ? "\(tabs.row.tabs.count) shown" : "hidden")")
        }
        splitTitle.show(tabs.splitName)
        history.show(tabs.history)
    }

    private static func remoteTasks(in splits: SplitStore) -> Set<RemoteTaskRef> {
        Set(splits.tabs.compactMap(\.remoteTask) + splits.splits.flatMap(\.remoteTasks))
    }

    private func isGone(_ ref: RemoteTaskRef) -> Bool {
        guard !model.isRestoringIndex, remoteTitles[ref] != nil || savedRemotes.contains(ref),
              let host = directory.liveModel(ref.hostID), host.isConnected, host.isListCurrent, !host.tasks.isEmpty else { return false }
        return !host.tasks.contains { RemoteSidebarMirror.sessionID(for: $0.id) == ref.taskID }
    }

    private func leaveRemoteTasks(_ gone: [RemoteTaskRef]) {
        for ref in gone {
            splits.removeRemoteTask(ref)
            remoteTitles[ref] = nil
            savedRemotes.remove(ref)
        }
        log.write("window tabs: \(gone.count) of another computer gone")
        if shown != .other { byItself { showItem(splits.selection) } }
        followTabs()
    }

    private var isShowingTab: Bool { shown != .other && splits.selection != .home }

    private func splitName(_ split: SplitGroup) -> String {
        split.customName ?? split.panes.compactMap { pane in
            pane.sessionID.flatMap { id in model.store.sessions.first { $0.id == id }?.title }
                ?? pane.agent.flatMap { agents?.name(of: $0) } ?? pane.remote.flatMap { remoteTitles[$0]?.session.title }
        }.joined(separator: " + ")
    }

    private var activeSplit: SplitTaskPanes.Drawing? {
        splits.activeSplit.map { SplitTaskPanes.Drawing(split: $0, maximized: splits.maximizedPane?.id) }
    }

    private func readTabs() -> TabsDrawing {
        let splits = splits, selection = splits.selection, isShowingTab = isShowingTab, split = activeSplit
        let history = HistoryButtons.State(canGoBack: shown == .other || splits.canGoBack, canGoForward: splits.canGoForward)
        var gone: [RemoteTaskRef] = []
        for ref in Self.remoteTasks(in: splits) {
            if let sidebar = directory.sidebarHost(ref.hostID)?.sidebar,
               let task = RemoteTabTask(ref.taskID, in: sidebar) { remoteTitles[ref] = task }
            if isGone(ref) { gone.append(ref) }
        }
        guard !model.isRestoringIndex, splits.showsTabStrip(isShowingTab: isShowingTab) else {
            let name = isShowingTab ? split.map { splitName($0.split) } : nil
            return TabsDrawing(splitName: name, history: history, gone: gone)
        }
        let tabs = WindowTabProjection.tabs(
            splits.tabs, sessions: model.store.sessions, splits: splits.splits, details: model.taskAttentionDetails,
            shellBusy: model.shellBusySessionIDs, pinned: splits.pinnedTabs, agentNames: agents?.names ?? [:],
            unreadAgents: Set(model.personalAgentWatch.unread.keys), remoteTasks: remoteTitles, places: placeTitles)
        let row = WindowTabRow.Drawing(tabs: tabs, selection: isShowingTab ? selection : nil,
                                       canReopenClosed: splits.canReopenClosedTab, looks: agentLooks(splits.tabs))
        return TabsDrawing(row: row, isShown: true, history: history, gone: gone)
    }

    private var placeTitles: WindowTabPlaceTitles {
        guard showsPlaces else { return WindowTabPlaceTitles() }
        let mailbox = model.mailbox, thread = mail?.window.thread
        return WindowTabPlaceTitles(mail: { key in
            let subject = thread?.summary.id == key ? thread?.summary.subject : mailbox.subject(of: key)
            return subject.map(MailText.subject)
        }, note: { [noteBook] name in
            noteBook?.notes.first { NoteKey($0.name) == NoteKey(name) }?.title
        })
    }

    private func agentLooks(_ tabs: [WindowItem]) -> [WindowItem: AgentAvatar.Look] {
        tabs.reduce(into: [:]) { looks, tab in looks[tab] = tab.personalAgent.flatMap { agents?.look(of: $0) } }
    }

    private func connectHistory() {
        history.goBack = { [weak self] in self?.goBack() }
        history.goForward = { [weak self] in self?.goForward() }
        history.isCovered = { [weak self] in self?.palette.isShown == true }
        history.onLeave = { [weak self] in
            guard let self, !self.isEnded, !self.palette.isShown, WindowKeyboard.mayMove(in: self.root) else { return }
            if self.shown == .remote { self.shownDetail?.takeKeyboard() } else { self.focusShownPane() }
        }
        history.takeMouseButtons(on: root)
    }

    private func goBack() {
        SidebarRowSteps.forget()
        if shown != .other {
            guard splits.canGoBack else { return }
            splits.goBack()
        }
        followPanes()
    }

    private func goForward() {
        guard splits.canGoForward else { return }
        SidebarRowSteps.forget()
        splits.goForward()
        followPanes()
    }

    private func connectPanes() {
        panes.area.onResize = { [weak self] path, fractions in self?.splits.resize(at: path, fractions: fractions) }
        panes.onFocus = { [weak self] id, givesKeyboard in
            guard let self, self.splits.activeSplit != nil else { return }
            self.splits.focusPane(id)
            self.showSplit()
            if givesKeyboard { self.giveKeyboard() }
        }
        panes.makeGuest = { [weak self] in self?.makeGuest($0) }
        panes.onClose = { [weak self] in self?.closePane($0) }
        panes.onToggleMaximized = { [weak self] id in
            self?.splits.focusPane(id)
            self?.toggleMaximizedPane()
        }
    }

    private func showSplit() {
        guard let drawing = activeSplit, let newTask else { return showNewTaskPage() }
        let focused = drawing.split.focusedPane, before = isSplitShown && shown != .other ? panes.drawing?.split : nil
        leaveRemote()
        stopPicker()
        if focused.isEmpty { newTask.emphasize(.focused) } else { newTask.hide() }
        homeWorkspace?.release()
        header?.show(nil)
        setBody(panes.area.view)
        panes.show(drawing, newTask: newTask.view)
        placePaneHeaders()
        shown = focused.agent != nil ? .agent : focused.remote != nil ? .remote : focused.isEmpty ? .newTask : .task
        shownItem = splits.selection
        sidebar?.choose(focused.agent.map(SidebarPlace.personalAgent)
            ?? focused.remote.map { .remoteTask($0.hostID, $0.taskID) } ?? .split(drawing.split.id))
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
            log.write("pane guest: \(QAEventLog.masked(hostModel.name))")
            let detail = makeHostDetail(hostModel)
            detail.openElsewhere = { [weak self] next, projectID in
                switch next {
                case let .task(taskID): self?.show(.remoteTask(ref.hostID, RemoteSidebarMirror.sessionID(for: taskID)))
                case .newTask: self?.showRemoteNewTask(ref.hostID, projectID: projectID)
                default: break
                }
            }
            return RemotePaneGuest(ref, in: detail) { [weak self] in self?.hostTaskActions(ref.hostID) }
        }
    }

    private func followPanes() {
        shownItem = nil
        showItem(splits.selection)
    }

    private func focusShownPane() {
        switch shown {
        case .task: surface.composer.focus()
        case .newTask: newTask?.focus()
        case .agent: agentScreen?.focus()
        case .remote: shownDetail?.focus()
        case .place:
            if isShowingNotes {
                notes?.focusPage()
            } else if isShowingMail {
                mail?.takeKeyboard()
            } else if isShowingCalendar || sidebarTabs == nil {
                calendar?.focus()
            } else if let sidebarTabs {
                sidebarTabs.page(for: SidebarTab(splits.selection.section)).focus()
            }
        case .other: focusPage()
        }
    }

    private func followRoom() {
        guard !isEnded, let splitter, splitter.followsRoom, shownPanel?.isDragged != true else { return }
        roomReads += 1
        let read = roomReads
        let content = withObservationTracking { readRoom() } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.roomReads == read else { return }
                self.followRoom()
            }
        }
        splitter.follow(content)
    }

    private func readRoom() -> SidebarRoomContent {
        let task = shown == .task ? splits.focusedSessionID : nil
        guard let owner = task ?? (showsHomeWorkspace ? TaskWorkspaceStore.draftID : nil) else { return SidebarRoomContent() }
        let workspace = model.taskWorkspaces.state(for: owner)
        return SidebarRoomContent(wantsInfo: task.map { surface.rail.isWanted(for: $0) } ?? false,
                                  panel: workspace.panels.trailingSurfaceID == nil ? nil : workspace.layout)
    }

    private func focusPage() {
        if let settings, settings.view.isLoaded { return settings.focusSearch() }
        if isShowingMail { mail?.focusSearch() } else if isShowingCalendar {
            calendar?.focus()
        } else if let splitter, splitter.followsRoom, !splitter.isShown, let body = chrome?.body {
            KeyboardRest.take(in: body)
        } else {
            column?.page?.focus()
        }
    }

    private func giveKeyboard() {
        guard !isByItself, sidebarTabs?.keepsKeyboard != true else { return }
        WindowKeyboard.takeAgain(windowHandle)
        Task { @MainActor [weak self] in
            guard let self, !self.isEnded, !self.palette.isShown,
                  self.isSplitShown || [.task, .remote, .place].contains(self.shown),
                  !SidebarRowSteps.holdsKeyboard(in: self.root), WindowKeyboard.mayMove(in: self.root) else { return }
            self.focusShownPane()
        }
    }

    private func giveHomeKeyboard() {
        guard !isEnded, !palette.isShown, shown == .newTask else { return }
        WindowKeyboard.takeAgain(windowHandle)
        if WindowKeyboard.mayMove(in: root) { newTask?.focusShown() }
    }

    private func giveShownKeyboard() {
        guard !isEnded, !palette.isShown, isSplitShown || [.task, .agent, .remote].contains(shown) else { return }
        WindowKeyboard.takeAgain(windowHandle)
        if WindowKeyboard.mayMove(in: root) { focusShownPane() }
    }

    private func canSplit(_ direction: SplitDirection) -> Bool { isShowingTab && splits.canSplit && hasRoom(for: direction) }

    private func hasRoom(for direction: SplitDirection) -> Bool {
        guard let body = chrome?.body else { return false }
        var width = body.actualWidth, height = body.actualHeight
        if let active = activeSplit, active.maximized == nil {
            guard let frame = active.split.root.frames()[active.split.focusedPaneID] else { return false }
            width *= frame.width
            height *= frame.height
        }
        return SplitPaneSizes.canSplit(width: width, height: height, direction)
    }

    private func splitPane(_ direction: SplitDirection) {
        guard canSplit(direction) else {
            guard isShowingTab, splits.canSplit else { return WindowsBeep.refuse() }
            return WindowsBeep.refuse(L10n.string("There is no room for another pane here."), about: .splitting)
        }
        LocalRefusals.shared.clear(.splitting)
        splits.split(direction, pinned: selectedSession?.isPinned ?? false)
        followPanes()
        focusShownPane()
    }

    private func closePane(_ id: UUID? = nil) {
        guard showsTasks, splits.canClosePane else { return }
        splits.closePane(id)
        followPanes()
        focusShownPane()
    }

    private func toggleMaximizedPane() {
        guard showsTasks, splits.activeSplit != nil else { return }
        splits.toggleMaximizedPane()
        followPanes()
        focusShownPane()
    }

    private func movePaneFocus(_ direction: PaneFocusDirection) {
        guard showsTasks, splits.activeSplit != nil else { return }
        splits.moveFocus(direction)
        followPanes()
        focusShownPane()
    }

    private func canOpenInSplitView(_ id: UUID) -> Bool {
        switch splits.selection {
        case .home: true
        case let .session(current): current != id && hasRoom(for: .right)
        case .split: splits.activeSplit?.pane(hosting: id) != nil || hasRoom(for: .right)
        case .personalAgent, .remoteTask: hasRoom(for: .right)
        case .bot, .mail, .calendar, .notes: false
        }
    }

    private func canOpenInSplitView(_ ref: RemoteTaskRef) -> Bool {
        switch splits.selection {
        case .home: true
        case let .remoteTask(current): current != ref && hasRoom(for: .right)
        case .split: splits.activeSplit?.pane(hostingRemote: ref) != nil || hasRoom(for: .right)
        case .session, .personalAgent: hasRoom(for: .right)
        case .bot, .mail, .calendar, .notes: false
        }
    }

    private func openInSplitView(_ ref: RemoteTaskRef) {
        guard canOpenInSplitView(ref) else { return }
        guard splits.openRemoteInSplitView(ref) else { return show(.remoteTask(ref.hostID, ref.taskID)) }
        followPanes()
        focusShownPane()
    }

    private func canOpenAgentInSplitView() -> Bool {
        switch splits.selection {
        case .home, .personalAgent, .remoteTask, .bot, .mail, .calendar, .notes: false
        case .session: hasRoom(for: .right)
        case .split: splits.activeSplit?.agent != nil || hasRoom(for: .right)
        }
    }

    private func openInSplitView(_ agent: PersonalAgentIdentity) {
        guard canOpenAgentInSplitView(), splits.openPersonalAgentInSplitView(agent) else {
            return show(.personalAgent(agent))
        }
        followPanes()
        focusShownPane()
    }

    private func openInSplitView(_ id: UUID) {
        guard canOpenInSplitView(id) else { return }
        guard splits.selection != .home else { return show(.task(id)) }
        guard splits.openInSplitView(id, pinned: selectedSession?.isPinned ?? false) else { return }
        followPanes()
        focusShownPane()
    }

    private func splitCommands() -> SplitCommandItems {
        var commands = SplitCommandItems()
        commands.canSplit = { [weak self] in self?.canSplit($0) ?? false }
        commands.split = { [weak self] in self?.splitPane($0) }
        guard showsTasks, let split = splits.activeSplit else { return commands }
        let actions = actions, splits = splits, members = actions.members(of: split)
        commands.active = split
        commands.name = splitName(split)
        commands.isMaximized = splits.maximizedPane != nil
        commands.close = { [weak self] in self?.closePane() }
        commands.toggleMaximized = { [weak self] in self?.toggleMaximizedPane() }
        commands.moveFocus = { [weak self] in self?.movePaneFocus($0) }
        commands.end = {
            WindowKeyboard.ask()()
            splits.dissolve(split.id)
        }
        commands.rename = { actions.rename(split) }
        commands.togglePinned = { splits.togglePinned(split.id) }
        if !members.isEmpty { commands.archive = { actions.archive(split) } }
        return commands
    }

    private func connectDrag() {
        tabRow.taskDrag = drag
        tabRow.takeEscape(of: root)
        panes.drag = drag
        panes.dragPreview = { [model] id in
            model.store.sessions.first { $0.id == id }.map { .init(title: $0.title, harness: $0.harness) }
        }
        drag.onStart = { [weak self] in self?.actions.hoverCard?.dismiss() }
        drag.targets.geometry = { [weak self] in self?.dropGeometry() ?? WindowDropGeometry() }
        drag.targets.drop = { [weak self] in self?.drop($0, on: $1, in: $2) }
        drag.targets.showsSidebar = { [weak self] in self?.splitter?.isShown ?? true }
        drag.targets.holds = { [model] id in model.store.sessions.contains { $0.id == id } }
        drag.mainWindows = { [weak self] in self?.windows.all.map(\.dropDoor) ?? [] }
    }

    func wouldCoverTyping(in task: UUID) -> Bool { shown == .task && panes.wouldCoverTyping(in: task) }

    var dropDoor: TaskDrag.MainWindowDoor {
        .init(drag: drag, handle: windowHandle) { [weak self] in
            guard let self else { return false }
            return !self.isEnded && !self.isInTray && !self.showsDialog && !self.palette.isShown
                && WindowsSight.takesPointer(self.windowHandle)
        }
    }

    private func dropGeometry() -> WindowDropGeometry {
        var geometry = WindowDropGeometry()
        if showsTabs {
            geometry.windowTabs = tabRow.dropStrip(in: root)
        } else if !isSplitShown, shown == .task || (shown == .remote && shownDetail?.openSession != nil) {
            geometry.windowTabs = header.flatMap { TaskDrag.titleStrip($0.view, in: root) }
        }
        guard shown != .other, shown != .place, splits.selection != .home else { return geometry }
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
            splits.openInOwnTab(task, before: geometry.windowTabs?.id(before: index) as? WindowItem)
        case let .window(.pane(pane, direction)):
            splits.place(task, beside: pane, direction: direction, pinned: selectedSession?.isPinned ?? false)
        case let .window(.swapPane(pane)): splits.swap(task, withPane: pane)
        case .window(.panelTabs), .railCard, .mail: return
        case let .split(id): splits.add(task, to: id)
        case let .combine(target):
            splits.combine(task, with: target, pinned: model.store.sessions.first { $0.id == target }?.isPinned ?? false)
        case let .nest(parent, _, _): return actions.nest(task, under: parent)
        case let .project(project): return actions.move(task, to: project)
        case .newProject: return actions.makeProject(from: task)
        }
        followPanes()
        if WindowKeyboard.mayMove(in: root) { focusShownPane() }
    }

    private func openInNewTab(_ item: WindowItem) {
        splits.openInNewTab(item)
        showItem(splits.selection)
    }

    private func closeTab(_ item: WindowItem? = nil) {
        guard item != nil || splits.canCloseTab(isShowingTab: isShowingTab) else { return }
        closeTabs(about: item ?? splits.selection, closing: { [$0] }, by: { [weak self] in
            guard let self else { return }
            self.splits.closeTab($0)
            if self.shown != .other { self.showItem(self.splits.selection) }
        })
    }

    private func closeOtherTabs(than item: WindowItem) {
        closeTabs(about: item, closing: { [splits] kept in splits.tabs.filter { $0 != kept } },
                  by: { [splits] in splits.closeOtherTabs(than: $0) })
    }

    private func closeTabs(toTheRightOf item: WindowItem) {
        closeTabs(about: item, closing: { [splits] kept in Array(splits.tabs.drop { $0 != kept }.dropFirst()) },
                  by: { [splits] in splits.closeTabs(toTheRightOf: $0) })
    }

    private func closeTabs(about item: WindowItem, closing: @escaping @MainActor (WindowItem) -> [WindowItem],
                           by close: @escaping @MainActor (WindowItem) -> Void) {
        let item = noteSync.saved(item)
        guard WindowNotePlace.leavesAll(closing: closing(item), tabs: splits.tabs, pinned: splits.pinnedTabs),
              !unsavedNotes().isEmpty else {
            putMailAside(closing: closing(item))
            close(item)
            return resumeMail()
        }
        Task { @MainActor [weak self] in
            guard let self, await self.mayCloseNotes(), !self.isEnded else { return }
            let item = self.noteSync.saved(item)
            self.putMailAside(closing: closing(item))
            close(item)
            self.resumeMail()
        }
    }

    private func reopenClosedTab() {
        guard splits.canReopenClosedTab else { return }
        splits.reopenClosedTab()
        showItem(splits.selection)
    }

    private func togglePinShownTab() {
        if let tab = readTabs().row.shownTab { splits.togglePinTab(tab.id) }
    }

    private func selectTab(offset: Int) {
        guard showsTabs else { return }
        SidebarRowSteps.forget()
        splits.selectTab(offset: offset, isShowingTab: isShowingTab)
        showItem(splits.selection)
    }

    private func leaveHome() {
        newTask?.hide()
        homeWorkspace?.rest()
    }

    private func showHome() {
        guard !isEnded, let newTask, let homeWorkspace else { return }
        newTaskHost.choose(.local)
        leaveRemote()
        panes.release()
        splits.showNewTask()
        shownItem = .home
        newTask.emphasize(.alone)
        homeWorkspace.show()
        header?.showHome(homeWorkspace.sidePanel)
        setBody(homeBody(homeWorkspace))
        followPicker(chosen: .local)
        shown = .newTask
        sidebar?.choose(.home)
        newTask.show()
    }

#if DEBUG
    private lazy var designSheet = DesignSheet()
#endif

    private func homeBody(_ home: HomeWorkspace) -> UIElement {
#if DEBUG
        if DesignSheet.isAsked { return designSheet.view }
#endif
        return home.view
    }

    private func showNewTaskPage() {
        guard !isEnded else { return }
        let isPaired = { [directory] hostID in directory.host(hostID) != nil }
        guard let hostID = newTaskHost.otherComputer(isPaired: isPaired), hostDetail(hostID) != nil else { return showHome() }
        showRemoteNewTask(hostID)
    }

    private func startNewTask() {
        showHome()
        newTask?.closeReply()
        newTask?.focus()
    }

    private func showSchedule(_ id: UUID) {
        sidebar?.choose(.schedules)
        show(.schedules)
        schedules?.select(id)
    }

    private func showArchived() {
        guard !isEnded else { return }
        if shown == .other, archived?.reading == nil { followPanes() }
        let pane = archived ?? makeArchived()
        pane.show()
        column?.show(pane.list.page)
        log.write("showing archived tasks")
    }

    private func readArchived() {
        guard let archived, let title = archived.title else { return }
        leaveRemote()
        stopPicker()
        leaveHome()
        showOther(archived.view)
        archivedTitle.text = title
    }

    private func closeArchived(returns: Bool = false) {
        guard let archived else { return }
        column?.close(archived.list.page, returns: returns)
        archived.hide()
    }

    private func accountSource() -> SidebarAccountSource {
        SidebarAccountSource(menu: { [model, updater] in
            SidebarAccountMenu.make(
                settingsSections: SettingsPane.sections(model: model), usage: model.connections.usageLines(),
                usageToday: model.tokenUsage.todayLine, updateIsWaiting: updater?.isWaiting ?? false,
                updateTitle: updater?.requiresConfirmation == true ? updater?.line?.title : nil,
                checksForUpdates: updater?.downloaded == nil, refreshing: model.isFollowingSessionLists
            ).offering { destination in
                switch destination {
                case .checkForUpdates, .installUpdate: updater != nil
                default: true
                }
            }
        }, checkUsage: { [model] in await model.checkUsageAccounts() },
        newWindow: { [weak self] in self?.windows.openWindow() },
        sendFeedback: { [weak self] in
            guard let self else { return }
            let surface: PrivateFeedbackContext.Surface = switch self.shown {
            case .task: .localTask
            case .newTask: .home
            case .remote: .remoteTask
            case .agent, .other: .settings
            case .place: .other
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
        case .taskResourceUsage: windows.showResourceUsage(over: windowHandle)
        case .installUpdate: windows.onOfferUpdate()
        case .updateWaiting: break
        case .cancelUpdateWait: updater?.stopWaiting()
        }
    }

    private func showAccounts(of harness: HarnessKind?, adding: Bool) {
        showSettings()
        settings?.revealAccounts(of: harness, adding: adding)
    }

    func showSettings(connecting: Bool = false) {
        sidebar?.choose(.settings)
        show(.settings)
        if connecting { settings?.revealConnect() } else { settings?.focusSearch() }
    }

    private func showPalette(from focused: Control?) {
        guard let splitter, let sidebar else { return }
        var commands = CommandPaletteCommands(source: .local(model), actions: actions, splitter: splitter,
                                              sidebar: sidebar,
                                              showTask: { [weak self] id in self?.show(.task(id)) })
        commands.shown = shown == .task ? selectedSession : nil
        commands.panel = shown == .remote ? shownDetail?.openPanel : shownPanel
        commands.rail = commands.shown == nil ? shownDetail?.openRail : surface.rail
        commands.splits = splitCommands()
        commands.shownTab = readTabs().row.shownTab
        commands.togglePinTab = { [weak self] in self?.togglePinShownTab() }
        if splits.canReopenClosedTab { commands.reopenClosedTab = { [weak self] in self?.reopenClosedTab() } }
        commands.newTask = { [weak self] in self?.startNewTask() }
        commands.newWindow = { [weak self] in self?.windows.openWindow() }
        commands.addProject = { [weak self] in self?.addProject() }
        commands.showArchived = { [weak self] in self?.showArchived() }
        commands.showResourceUsage = { [weak self] in
            guard let self else { return }
            self.windows.showResourceUsage(over: self.windowHandle)
        }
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
        let notes = { @MainActor [weak self] in self?.paletteNotes() ?? [] }
        palette.show(.init(commands: commands.items, tasks: tasks, notes: notes, settings: { [weak self] query in
            guard let self else { return [] }
            let pane = self.settings ?? self.makeSettings()
            return CommandPaletteItem.settings(pane.found(query, limit: CommandPaletteSelection.settingLimit)) { [weak self] place in
                self?.showSettings()
                self?.settings?.open(place)
            }
        }), in: root, from: focused, otherwise: { [weak self] in self?.focusShownPane() })
    }

    private func hostTasks() -> [(date: Date, item: CommandPaletteItem)] {
        let open = shown == .other ? nil : splits.shownRemoteTask
        return directory.sidebarHosts.flatMap { host in
            host.sidebar.sessions.filter { open != RemoteTaskRef(hostID: host.id, taskID: $0.id) }.map { session in
                (session.updatedAt, CommandPaletteItem(
                    id: "remote-task-\(host.id)-\(session.id)", title: session.title,
                    subtitle: L10n.format("%@ · %@", host.name, host.sidebar.place(of: session)),
                    systemName: "desktopcomputer", isTask: true, harness: session.harness, date: session.updatedAt,
                    action: { [weak self] in self?.show(.remoteTask(host.id, session.id)) }))
            }
        }
    }

    private func setBody(_ element: UIElement) {
        isSplitShown = element === panes.area.view
        if !isSplitShown { panes.leaveGuests() }
        if element !== shownBody {
            panes.keepPlaces()
            shownBody = element
            chrome?.body.child = element
        }
        placePaneHeaders()
        showMail(element === mail?.view)
        showCalendar(element === calendar?.view)
        isShowingNotes = element === notes?.page
        runNotes()
        agentTitle.show(element === agentScreen?.view ? agentScreen : nil)
        showSchedules(element === schedules?.view)
        archivedTitle.visibility = element === archived?.view ? .visible : .collapsed
        if element !== archived?.view { archived?.close() }
        if element !== agentScreen?.view, !panes.holdsAgent || !isSplitShown { agentScreen?.hide() }
    }

    private func placePaneHeaders() {
        guard let chrome else { return }
        chrome.raiseBody(panes.placeHeaders(in: isSplitShown && !showsTabs ? chrome.titleRow : nil))
    }

    private func showMail(_ shows: Bool) {
        guard shows != isShowingMail, let mail else { return }
        isShowingMail = shows
        if shows { mail.show() } else { mail.hide() }
        model.mailbox.setVisible(shows && !isInTray, window: windowID)
    }

    private func followMail() {
        guard !isEnded else { return }
        let (revealed, isOn) = withObservationTracking {
            (model.mailReveal, model.mailbox.isEnabled)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followMail() }
        }
        if let revealed, isFront {
            model.mailReveal = nil
            if showsPlaces {
                let pane = mail ?? makeMail()
                sidebarTabs?.keeper.leaveFolder()
                pane.select(revealed)
                return openPlace(.mail, opening: .mail(revealed))
            }
            sidebar?.choose(.mail)
            show(.mail)
            mail?.select(revealed)
        } else if !isOn, showsPlaces {
            leaveTurnedOffPlaces()
        } else if !isOn, isShowingMail {
            followPanes()
        }
    }

    private func makeMail() -> MailPane {
        let center = model.mailbox
        var newTab: (@MainActor (MailThreadKey) -> Void)?
        if showsPlaces { newTab = { [weak self] thread in self?.openInNewTab(.mail(thread)) } }
        let pane = MailPane(center: center, doors: .init(
            askAgent: { [weak self] thread in
                guard let self, let account = center.account(thread.summary.id.accountID) else { return }
                self.startTask(about: MailText.handoff(thread, account: account, accounts: center.accounts))
            },
            openLink: { [model] in
                if !AppBrowser.isAvailable, WindowsBrowser.openLink($0) { return }
                model.openMailLink($0, elsewhere: { WindowsBrowser.openLink($0) })
            },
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
            windowHandle: { [weak self] in self?.windowHandle ?? 0 },
            isInFront: { [weak self] in self?.isFront ?? false },
            openInNewTab: newTab, sidebar: listDoors), log: log)
        mail = pane
        if showsPlaces { mailSync.use(pane.window) }
        sidebarTabs?.keeper.use(pane.window)
        return pane
    }

    private func showCalendar(_ shows: Bool) {
        guard shows != isShowingCalendar, calendar != nil else { return }
        isShowingCalendar = shows
        runCalendar()
    }

    private var showsNotes: Bool { sidebarTabs != nil && NewDesign.shows(.notes) }

    private func makeNoteBook() -> NoteBook {
        let book = NoteBook(defaults: model.preferences, projectRoots: { [model] in NotesFolderChoice.roots(of: model) })
        noteBook = book
        noteSync.use(book)
        return book
    }

    private func makeNotes() -> NotesPane {
        let agent = NotesAgent(model: model)
        let pane = NotesPane(book: noteBook ?? makeNoteBook(), doors: .init(
            openLink: { [model] in
                if !AppBrowser.isAvailable, WindowsBrowser.openLink($0) { return }
                model.openMailLink($0, elsewhere: { WindowsBrowser.openLink($0) })
            },
            startTask: { [weak self] in self?.startTask(about: $0) },
            agent: { agent.shown },
            reviser: { agent.reviser }), openInNewTab: { [weak self] in self?.openInNewTab(.notes($0)) })
        pane.onOpen = { [weak self] in self?.openNote($0) }
        pane.onNew = { [weak self] in self?.createNote() }
        notes = pane
        return pane
    }

    func saveNotes() { noteSync.save() }

    func rescueNotes(skipping written: inout Set<String>) -> Int { noteSync.rescue(skipping: &written) }

    func unsavedNotes() -> [String] { notes?.unsaved() ?? [] }

    func mayCloseNotes() async -> Bool { await notes?.mayClose(over: root.xamlRoot) ?? true }

    private func showNotes() {
        leaveRemote()
        stopPicker()
        leaveHome()
        panes.release()
        header?.show(nil)
        let pane = notes ?? makeNotes()
        noteSync.show()
        setBody(pane.page)
        shownItem = splits.selection
        shown = .place
        sidebar?.choose(nil)
    }

    private func openNote(_ name: String) {
        openPlace(.notes, opening: .notes(name))
        noteSync.show()
        followedPlace(in: .notes)
    }

    private func createNote() {
        guard showsNotes, !isEnded else { return }
        if !isShowingNotes { openPlace(.notes) }
        noteSync.take { notes?.create() }
    }

    private func paletteNotes() -> [CommandPaletteItem] {
        guard showsNotes, sidebarTabs?.isShown(.notes) == true else { return [] }
        let book = noteBook ?? makeNoteBook()
        if DiskLook.isQuick(book.library.folder) { book.refresh() }
        return CommandPaletteItem.notes(book.notes) { [weak self] in self?.openNote($0) }
    }

    private func runNotes() {
        if isShowingNotes, !isInTray, !isEnded { notes?.start() } else { notes?.stop() }
    }

    private func runCalendar() {
        guard let calendar else { return }
        if isShowingCalendar, activity.isInView, !isInTray, !isEnded { calendar.show() } else { calendar.hide() }
    }

    private func showSchedules(_ shows: Bool) {
        guard shows != isShowingSchedules, let schedules else { return }
        isShowingSchedules = shows
        if shows {
            schedules.show()
        } else {
            schedules.hide()
            column?.close(schedules.list)
        }
    }

    private func leaveSchedules() {
        if let schedules { column?.close(schedules.list, returns: true) }
        if isShowingSchedules { followPanes() }
    }

    private func followCalendar() {
        guard !isEnded else { return }
        let isOn = withObservationTracking { model.calendar.isEnabled } onChange: { [weak self] in
            Task { @MainActor in self?.followCalendar() }
        }
        if !isOn, showsPlaces {
            leaveTurnedOffPlaces()
        } else if !isOn, isShowingCalendar {
            followPanes()
        }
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
            },
            sidebar: listDoors), log: log)
        calendar = pane
        sidebarTabs?.keeper.use(pane.window)
        return pane
    }

    private static func makeAgents(_ model: AppModel, splits: SplitStore) -> PersonalAgentsWindowState? {
#if DEBUG
        if let providers = StandInAgents.providers {
            return PersonalAgentsWindowState(model: model, center: PersonalAgentCenter(), providers: providers, splits: splits)
        }
#endif
        guard !QABackground.isOn else { return nil }
        return PersonalAgentsWindowState(model: model, center: PersonalAgentCenter(
            drafts: .live, preparer: PersonalAgentImagePreparation.live, responses: DotsResponseJournalFiles.live,
            readings: model.personalAgentReadings), splits: splits)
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

    private func followPets(in rows: SidebarAgents, _ splitter: SidebarSplitter) {
        rows.isInView = { [weak self] in
            guard let self, !self.isEnded, self.splitter?.isShown == true, self.sidebar?.showsTasks == true else { return false }
            return self.activity.isActive && self.activity.isInView
        }
        splitter.onApply = { [weak rows] in rows?.fitMotion() }
        activity.follow(UUID()) { [weak rows] in rows?.fitMotion() }
        rows.fitMotion()
    }

    private func showAgentAccounts() {
        showSettings()
        settings?.show(.accounts)
    }

    var agentCenter: ObjectIdentifier? { agents.map { ObjectIdentifier($0.center) } }

    private func followAgents() {
        guard let agents else { return }
        agents.follow(model.personalAgentWatch)
        followAgentSource()
        followAgentReveal()
    }

    private func followAgentSource() {
        guard let agents, !isEnded else { return }
        let key = withObservationTracking { agents.loadKey } onChange: { [weak self] in
            Task { @MainActor in self?.followAgentSource() }
        }
        guard key != agentsKey else { return }
        agentsKey = key
        agentsLoading?.cancel()
        agentsLoading = Task { await agents.load() }
    }

    private func followAgentReveal() {
        guard !isEnded else { return }
        let reveal = withObservationTracking { model.personalAgentReveal } onChange: { [weak self] in
            Task { @MainActor in self?.followAgentReveal() }
        }
        guard let reveal, isFront else { return }
        model.personalAgentReveal = nil
        agents?.choose(account: reveal.accountChoiceID)
        splitter?.show()
        show(.personalAgent(reveal.agent))
    }

    private func showAgent(_ identity: PersonalAgentIdentity) {
        guard let screen = makeAgentScreen() else { return showNewTaskPage() }
        follow(.personalAgent(identity))
        guard splits.activeSplit == nil else { return showSplit() }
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
        screen.windowHidden(!isSeen, isAway: activity.isAway)
        agentScreen = screen
        return screen
    }

    private func startSuggestedTask(_ prompt: String, from session: SessionRecord) {
        model.composerDrafts.home.takeSuggestedPrompt(prompt, project: model.projects.project(for: session),
                                                      harness: session.harness)
        startNewTask()
    }

    private func startTask(about reference: String) {
        model.composerDrafts.home.takeReference(reference)
        startNewTask()
    }

    private func pickerPlace(on host: DesktopHostID) -> NewTaskHostPlace? {
        switch host {
        case .local: newTask?.heroTitle.computer
        case let .remote(hostID): hostDetails[hostID]?.computerPlace
        }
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
        hostPicker.move(to: pickerPlace(on: chosen))
    }

    private func stopPicker() {
        pickerGeneration += 1
        pickerChosen = nil
        hostPicker.hide()
    }

    private func showNewTask(on host: DesktopHostID) {
        switch host {
        case .local: startNewTask()
        case let .remote(hostID): showRemoteNewTask(hostID)
        }
    }

    private func showRemoteNewTask(_ hostID: String, folder: URL? = nil, projectID: String? = nil) {
        guard let detail = hostDetail(hostID) else { return }
        log.write("new task host: \(QAEventLog.masked(detail.model.name))")
        follow(.home)
        detail.showNewTask(projectID: projectID ?? folder.flatMap { detail.model.sidebar.projectIDs[$0.standardizedFileURL] })
        presentRemote(hostID, detail: detail)
        sidebar?.choose(nil)
        detail.focus()
    }

    private lazy var missingHost = MissingPaneGuest(L10n.string("This computer is no longer paired.")).view

    private func showRemoteTask(_ hostID: String, id: UUID) {
        guard directory.model(for: hostID) != nil else {
            leaveRemote()
            stopPicker()
            leaveHome()
            return showOther(missingHost)
        }
        follow(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: id)))
        guard splits.activeSplit == nil else { return showSplit() }
        guard let detail = hostDetail(hostID) else { return }
        detail.choose(session: id)
        presentRemote(hostID, detail: detail)
        sidebar?.choose(.remoteTask(hostID, id))
        log.write("inline remote: \(QAEventLog.masked(detail.model.name))")
    }

    private func follow(_ item: WindowItem) {
        if splits.selection != item { splits.openInSection(item) }
        shownItem = splits.selection
    }

    private func presentRemote(_ hostID: String, detail: RemoteHostDetail) {
        leaveHome()
        if let shownHost, shownHost != hostID { hostDetails[shownHost]?.hide() }
        shownHost = hostID
        setBody(detail.view)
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
        guard shownHost == hostID, hostDetails[hostID] != nil else { return }
        header?.show(shown.session, actions: hostTaskActions(hostID),
                     host: TaskHeader.Host(name: shown.hostName, connection: shown.connection),
                     panel: hostDetails[hostID]?.panel, rail: hostDetails[hostID]?.railFrame,
                     find: hostDetails[hostID]?.findDoor)
        if shown.selection == .newTask {
            newTaskHost.choose(.remote(hostID))
            if pickerChosen == .remote(hostID) {
                hostPicker.move(to: pickerPlace(on: .remote(hostID)))
            } else {
                followPicker(chosen: .remote(hostID))
            }
        } else {
            stopPicker()
        }
        switch shown.selection {
        case let .task(taskID):
            let id = RemoteSidebarMirror.sessionID(for: taskID)
            follow(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: id)))
            guard splits.activeSplit == nil else { return showSplit() }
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
        let detail = RemoteHostDetail(model: hostModel, directory: directory, drafts: windows.drafts(for: hostModel), log: log,
                                      followsModel: false, harnessesHere: { [model] in model.harnessesHere }, window: activity,
                                      windowHandle: { [weak self] in self?.windowHandle ?? 0 })
        detail.drag = drag
        detail.column = column
        detail.onUnpaired = { [weak self] in
            Task { @MainActor in self?.windows.forgetHost(hostID) }
        }
        detail.openInNewTab = { [weak self] in
            self?.openInNewTab(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: $0)))
        }
        detail.openHostWindow = { [weak self] in self?.windows.openHost(hostID) }
        return detail
    }

    private func hostTaskActions(_ hostID: String) -> TaskActions? {
        if let actions = hostActions[hostID] { return actions }
        guard let hostModel = directory.openModels.first(where: { $0.id == hostID }) else { return nil }
        let actions = TaskActions(source: .remote(hostModel), log: log, host: { [weak self] in self?.root },
                                  windowHandle: { [weak self] in self?.windowHandle ?? 0 })
        actions.hoverCard = self.actions.hoverCard
        actions.manageAccounts = { [weak self] in self?.windows.openHost(hostID)?.showAccounts(of: $0) }
        actions.openInNewTab = { [weak self] in self?.openInNewTab(.remoteTask(RemoteTaskRef(hostID: hostID, taskID: $0))) }
        actions.openInSplitView = { [weak self] in self?.openInSplitView(RemoteTaskRef(hostID: hostID, taskID: $0)) }
        actions.canOpenInSplitView = { [weak self] in
            self?.canOpenInSplitView(RemoteTaskRef(hostID: hostID, taskID: $0)) ?? false
        }
        actions.willAskHost = { [weak self] in self?.refusals.clear() }
        actions.tellRefusal = { [weak self, weak hostModel] error in
            guard let self, let hostModel else { return true }
            guard !self.tellsRefusals(of: hostID) else { return false }
            self.refusals.tell(error, host: hostModel.name) { [weak hostModel] in hostModel?.isConnected == true }
            return true
        }
        actions.shownPlace = { [weak self] in
            guard let self else { return "" }
            return "\(self.shown) \(self.pagesShown) \(self.splitContent)"
        }
        actions.onOpenRemoteTask = { [weak self] in
            self?.show(.remoteTask(hostID, RemoteSidebarMirror.sessionID(for: $0)))
        }
        actions.onBackToConversation = { [weak self] in
            self?.show(.remoteTask(hostID, $0))
            self?.shownDetail?.returnToConversation()
        }
        hostActions[hostID] = actions
        return actions
    }

    private func tellsRefusals(of hostID: String) -> Bool {
        if isSplitShown { return panes.remoteDetails.contains { $0.hostID == hostID && $0.tellsRefusals } }
        return shown == .remote && shownHost == hostID && hostDetails[hostID]?.tellsRefusals == true
    }

    private func confirmRemoval(of hostID: String) {
        guard let saved = directory.host(hostID) else { return }
        let dialog = HostRemoval.question(saved.name, over: root.xamlRoot)
        Task { [weak self] in
            guard let result = try? await dialog.showAsync()?.get(), result == .primary, let self else { return }
            self.log.write("remote host removed: \(QAEventLog.masked(saved.name))")
            WindowKeyboard.ask()()
            self.windows.forgetHost(hostID)
            await self.directory.forget(hostID)
        }
    }

    var knownHosts: Set<String> {
        Set(hostDetails.keys).union(hostActions.keys).union(splits.tabs.compactMap { $0.remoteTask?.hostID })
            .union(splits.splits.flatMap(\.remoteTasks).map(\.hostID))
    }

    func forgetHost(_ hostID: String) {
        panes.endGuests { if case let .remote(ref) = $0 { ref.hostID == hostID } else { false } }
        splits.removeRemoteHost(hostID)
        newTaskHost.forget(hostID)
        remoteTitles = remoteTitles.filter { $0.key.hostID != hostID }
        if shownHost == hostID {
            shownItem = nil
            byItself { showItem(splits.selection) }
        }
        hostDetails[hostID]?.forget()
        hostDetails[hostID] = nil
        hostActions[hostID] = nil
    }

    private func showNewTask(in folder: URL) {
        guard let project = model.projects.project(containingRoot: folder) else { return }
        model.composerDrafts.home.choose(project)
        startNewTask()
    }

    private func askForTaskFolder(_ use: @escaping (URL?) -> Void) {
        Task {
            use(await WindowsFolderPicker.chooseFolder(window: windowHandle, title: L10n.string("Choose project"))?.standardizedFileURL)
        }
    }

    private func addProject() {
        Task {
            guard let folder = await WindowsFolderPicker.chooseFolder(window: windowHandle, title: L10n.string("Add project")),
                  !isEnded else { return }
            let root = folder.standardizedFileURL, draft = model.composerDrafts.home
            draft.choose(model.projects.ensureProject(forRoot: root))
            draft.workspaceURL = root
            startNewTask()
        }
    }

    private func choose(_ id: SessionRecord.ID) {
        let pressed = ContinuousClock.now, before = panes.current.isResting ? nil : panes.current.sessionID
        if splits.focusedSessionID != id { splits.openInSection(.session(id)) }
        if isFront, model.store.selectedSessionID != id { model.store.selectedSessionID = id }
        guard splits.activeSplit == nil else { return showSplit() }
        leaveHome()
        header?.show(nil)
        let surface = panes.showTask(id)
        if before != id { surface.timeline.pressed = pressed }
        setBody(surface.view)
        let waits = surface.isPaused
        if waits { surface.show(id) }
        shown = .task
        shownItem = splits.selection
        sidebar?.choose(.task(id))
        if !waits { surface.show(id) }
    }

    private var selectedSession: SessionRecord? {
        splits.focusedSessionID.flatMap { id in model.store.sessions.first { $0.id == id } }
    }

    private lazy var surfaceWindow = TaskSurfacePane.Window(
        splits: splits, isInFront: { [weak self] in self?.isFront ?? false },
        root: { [weak self] in self?.root },
        handle: { [weak self] in self?.windowHandle ?? 0 },
        actions: { [weak self] in self?.actions },
        openTask: { [weak self] id in
            if WindowKeyboard.takesLateReveal() { self?.byItself { self?.show(.task(id)) } } else { self?.show(.task(id)) }
        },
        openSchedule: { [weak self] in self?.showSchedule($0) },
        manageConnectors: { [weak self] adding in
            self?.showSettings()
            self?.settings?.revealConnectors(adding: adding)
        },
        askForFolder: { [weak self] use in self?.askForTaskFolder(use) },
        startSuggestedTask: { [weak self] in self?.startSuggestedTask($0, from: $1) },
        openSettings: { [weak self] destination in
            self?.showSettings()
            self?.settings?.open(destination)
        },
        openAccounts: { [weak self] in self?.showAccounts(of: $0, adding: false) })

    private func makeSurface() -> TaskSurfacePane {
        let surface = TaskSurfacePane(model: model, conversations: conversations, signIn: signIn, log: log, window: surfaceWindow)
        surface.onShow = { [weak self, weak surface] session in
            guard let self, let surface else { return }
            self.surfaceShowed(session, on: surface)
        }
        surface.drag = drag
        surface.sidePanel.onDragEnd = { [weak self] in self?.followRoom() }
        return surface
    }

    private func makeHeader() -> TaskHeader {
        TaskHeader(actions: actions) { [model] in model.resourceMonitor.servers(of: $0) }
    }

    private func surfaceShowed(_ session: SessionRecord?, on surface: TaskSurfacePane) {
        let paneHeader = panes.header(of: surface)
        paneHeader?.show(session, actions: actions, panel: surface.sidePanel, rail: surface.rail,
                         find: surface.timeline.findDoor)
        guard surface === panes.current else { return }
        if session == nil, shown == .task {
            Task { @MainActor [weak self] in
                guard let self, self.shown == .task, self.selectedSession == nil else { return }
                self.showNewTaskPage()
            }
        }
        guard paneHeader == nil else { return }
        if shown == .task {
            header?.show(session, actions: actions, panel: surface.sidePanel, rail: surface.rail,
                         find: surface.timeline.findDoor)
        } else if shown != .remote {
            header?.show(nil)
        }
    }

    private(set) lazy var windowHandle: UInt64 = window.appWindow.id.value

    private func showStartedTask(_ id: SessionRecord.ID) {
        guard shown == .task || shown == .newTask, splits.focusedSessionID == id else { return }
        guard WindowKeyboard.standing == .void else { return show(.task(id)) }
        if typesOnInNewTask { show(.task(id)) } else if shown == .newTask { byItself { show(.task(id)) } }
    }

    private var typesOnInNewTask: Bool { shown == .newTask && bodyHasKeyboard && WindowKeyboard.standing == .void }

    func showSelectedTask() {
        guard let id = splits.focusedSessionID else { return showNewTaskPage() }
        show(.task(id))
    }

    func hiddenToTray() {
        WindowsDialogThread.cancel(over: windowHandle)
        goneToTray()
        windows.saveWindowState()
    }

    func goneToTray() {
        isInTray = true
        model.setShowsTasks(false, inWindow: windowID)
        model.mailbox.setVisible(false, window: windowID)
        runCalendar()
        runNotes()
        newTask?.isInTray = true
    }

    func openSettings(_ destination: SettingsDestination) { surfaceWindow.openSettings(destination) }

    func setSeen(_ isSeen: Bool) {
        let hasChanged = isSeen != self.isSeen
        self.isSeen = isSeen
        activity.note(isSeen: isSeen)
        if isSeen, isInTray { cameForward() }
        if isSeen { model.resourceMonitor.lookNow() }
        pauseUnseen()
        if hasChanged { followTabs() }
        if isSeen { WindowsSight.shared.lookSoon() }
    }

    private func sightChanged() {
        guard !isEnded else { return }
        activity.note(isAway: WindowsSight.shared.isAway)
        pauseUnseen()
        followTabs()
    }

    private func pauseUnseen() {
        let isUnseen = !activity.isInView
        agentScreen?.windowHidden(!isSeen, isAway: activity.isAway)
        sidebar?.setPaused(isUnseen)
        header?.isPaused = isUnseen
        panes.setPaused(isUnseen || !showsTasks)
        homeWorkspace?.setPaused(isUnseen || !showsHomeWorkspace)
        newTask?.reply?.setPaused(isUnseen)
        newTask?.isUnseen = isUnseen
        settings?.setPaused(isUnseen)
        schedules?.setPaused(isUnseen)
        runCalendar()
    }

    var dialogOwner: FrameworkElement { root }

    func take(_ press: TerminalKeys.Press) -> Bool { keys?.take(press) ?? false }

    private func placePages() {
        if !showsTasks { panes.isOnScreen = false }
        homeWorkspace?.isOnScreen = showsHomeWorkspace
        if showsTasks { panes.isOnScreen = true }
    }

    func takePages() {
        panes.takePages()
        homeWorkspace?.takePages()
        if isShowingMail { mail?.takePage() }
    }

    func keepPlaces() { panes.keepPlaces() }

    func savePlacement(as key: String? = nil) {
        if let key { placement.key = key }
        placement.save()
    }

    var stepBeside: Int { placement.stepBeside }

    func hide() { try? window.appWindow?.hide() }

    func close() {
        chrome?.returnTitleBar()
        try? window.close()
    }

    private func closed() {
        if !isEnded { windows.saveBeforeQuit() }
        Task { @MainActor in withExtendedLifetime(self) {} }
    }

    private var openDialogs: [ContentDialog] { WindowDialogs.open(over: root.xamlRoot) }

    var showsDialog: Bool { !openDialogs.isEmpty }

    func closeDialogs() async -> Bool {
        WindowsDialogThread.cancel(over: windowHandle)
        for dialog in openDialogs { try? dialog.hide() }
        for _ in 0..<10 where !openDialogs.isEmpty { try? await Task.sleep(for: .milliseconds(50)) }
        return openDialogs.isEmpty
    }

    var parts: [String: AnyObject] {
        let parts: [String: AnyObject?] = [
            "window": self, "sidebar": sidebar, "panes": panes, "task": surface, "new task": newTask, "header": header,
            "keys": keys, "settings": settings, "chrome": chrome,
        ]
        return parts.compactMapValues(\.self)
    }

    func end() {
        guard !isEnded else { return }
        isEnded = true
        placement.end()
        drag.close()
        tabsGeneration += 1
        WindowsSight.shared.forget(windowHandle)
        model.setShowsTasks(false, inWindow: windowID)
        actions.hoverCard?.dismiss()
        WindowsDialogThread.cancel(over: windowHandle)
        WindowDialogs.end(in: windowHandle, over: root.xamlRoot)
        stopPicker()
        sidebar?.end()
        panes.end()
        newTask?.hide()
        newTask?.reply?.end()
        homeWorkspace?.end()
        for detail in hostDetails.values { detail.forget() }
        if showsPlaces { mailSync.end() }
        noteSync.end()
        sidebarTabs?.end()
        if isShowingMail { mail?.hide() }
        mail?.window.leave(model.mailbox)
        model.mailbox.setVisible(false, window: windowID)
        if isShowingCalendar { calendar?.hide() }
        notes?.stop()
        schedules?.hide()
        archived?.hide()
        header?.show(nil)
        agentScreen?.hide()
        agentsLoading?.cancel()
        if let agents { Task { await agents.center.disconnect() } }
    }

    func confirmConnectorSignIn(_ confirmation: ConnectorSignInConfirmation) async -> Bool? {
        let message = TextBlock()
        WholeWords.show(confirmation.message, in: message)
        message.textWrapping = .wrap
        let dialog = ContentDialog()
        dialog.title = confirmation.title
        dialog.content = message
        dialog.primaryButtonText = L10n.string("Continue")
        dialog.closeButtonText = L10n.string("Cancel")
        dialog.defaultButton = .close
        dialog.place(over: root.xamlRoot)
        dialog.leavesOutQuickPresses()
        guard let operation = try? dialog.showAsync() else { return nil }
        log.write("connector sign-in confirmation: \(QAEventLog.masked(confirmation.signInHost))")
        return (try? await operation.get()) == .primary
    }

    func cameForward() {
        if isInTray, shown == .task, let id = surface.sessionID, !model.isSessionVisible(id) {
            Task { @MainActor [weak self] in
                guard let self, self.shown == .task, self.surface.sessionID == id,
                      self.splits.focusedSessionID == id else { return }
                await self.model.store.markRead(id: id)
            }
        }
        isInTray = false
        model.setShowsTasks(showsTasks, inWindow: windowID)
        if isShowingMail { model.mailbox.setVisible(true, window: windowID) }
        runCalendar()
        runNotes()
        newTask?.isInTray = false
    }

    private func followRevealRequests() {
        _ = withObservationTracking { model.taskSurfaceRevealRequest } onChange: { [weak self] in
            Task { @MainActor in self?.revealRequested() }
        }
    }

    private func followReviewRequests() {
        guard !isEnded else { return }
        let request = withObservationTracking { model.pendingCodexReview } onChange: { [weak self] in
            Task { @MainActor in self?.followReviewRequests() }
        }
        guard let request, isFront, windows.askedReview.takes(request.id) else { return }
        actions.review(request)
    }

    private func revealRequested() {
        guard !isEnded else { return }
        followRevealRequests()
        guard isFront else { return }
        shownItem = nil
        if WindowKeyboard.takesLateReveal() { return byItself { showItem(splits.selection) } }
        palette.close(givesKeyboardBack: false)
        showItem(splits.selection)
    }

    private func followArchiveRequests() {
        guard !isEnded else { return }
        let request = withObservationTracking { model.archivedTasksRevealRequest } onChange: { [weak self] in
            Task { @MainActor in self?.followArchiveRequests() }
        }
        guard isFront, windows.askedArchive.takes(request) else { return }
        showArchived()
    }

    func receive(_ link: URL) {
        if RemoteAccountClient.isSignInCallback(link) {
            let accepted = model.remoteControl?.receiveSignInCallback(link) ?? false
            log.write("yardlet account callback: \(accepted ? "accepted" : "ignored")")
            showSettings()
            if settings?.section != .remote { settings?.show(.yardletAccount) }
        } else if link.host?.lowercased() == "pair" {
            showSettings()
            settings?.connect(link: link)
        }
    }

    private func makeArchived() -> ArchivedTasksPane {
        let pane = ArchivedTasksPane(model: model, log: log)
        pane.onOpen = { [weak self] in self?.readArchived() }
        pane.onGone = { [weak self] in self?.followPanes() }
        pane.onUnarchived = { [weak self] id in
            self?.closeArchived()
            self?.show(.task(id))
        }
        pane.list.page.onBack = { [weak self] in
            let wasReading = self?.archived?.reading != nil
            self?.closeArchived(returns: true)
            if wasReading { self?.followPanes() }
        }
        pane.list.page.onReplaced = { [weak self] in self?.archived?.hide() }
        archived = pane
        return pane
    }

    private func makeSchedules() -> SchedulesPane {
        let pane = SchedulesPane(source: .local(model, log: log), log: log)
        pane.onOpenTask = { [weak self] id in self?.show(.task(id)) }
        pane.list.onBack = { [weak self] in self?.leaveSchedules() }
        pane.setPaused(!activity.isInView)
        schedules = pane
        return pane
    }

    private func makeSettings() -> SettingsPane {
        let pane = SettingsPane(model: model, directory: directory, signIn: signIn, updater: updater, log: log,
                                windowHandle: { [weak self] in self?.windowHandle ?? 0 }) { [weak self] in
            self?.newTask?.chosenHarness
        }
        pane.onOpenHost = { [weak self] hostID in self?.windows.openHost(hostID) }
        pane.onRemoveHost = { [weak self] hostID in self?.windows.forgetHost(hostID) }
        pane.onOfferUpdate = { [weak self] in self?.windows.onOfferUpdate() }
        pane.onRestart = { [weak self] in self?.windows.onRestart() }
        pane.noteBooks = { [weak self] in self?.windows.noteBooks ?? [] }
        pane.setPaused(!activity.isInView)
        settings = pane
        return pane
    }
}
