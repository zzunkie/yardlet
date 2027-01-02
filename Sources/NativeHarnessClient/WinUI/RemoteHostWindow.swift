import Foundation
import Observation
import UWP
import WinAppSDK
import WindowsFoundation
import WinUI

@MainActor
final class RemoteHostWindow {
    private let model: RemoteHostModel
    private let directory: RemoteHostDirectory
    private let log: QAEventLog
    private let window = Window()
    private let activity = WindowActivity()
    private let root = Grid()
    private let content = Border()
    private let connectionLine = TextBlock()
    private let footer: RemoteHostFooter
    private let drafts: RemoteComposerDrafts
    private var detail: RemoteHostDetail?
    private var sidebar: TaskSidebar?
    private var column: SidebarColumn?
    private var archive: RemoteHostArchivePane?
    private var taskBesideArchive: String?
    private var header: TaskHeader?
    private var chrome: WindowChrome?
    private var splitter: SidebarSplitter?
    private var keys: TaskKeys?
    private lazy var palette = CommandPalettePane(log: log)
    private let tabs: RemoteHostTabBar
    private let harnessesHere: @MainActor () -> Set<HarnessKind>
    private let refusals = HostRefusals()
    private lazy var refusalNotice = HostRefusalNotice(refusals: refusals, log: log)
    private lazy var drag = TaskDrag(root: root, log: log)
    private lazy var placement = WindowPlacement(window: window, key: DesktopWindowPlacement.remoteWindowKey,
                                                 keepsPosition: false)
    private var loggedTaskCount: Int?
    var onClose: (() -> Void)?
    var onTaskbarChange: @MainActor () -> Void = {}
    var onRemove: (() -> Void)?
    var onOpenLocalSettings: (() -> Void)?
    var onConnectAnother: (() -> Void)?
    var onNewWindow: @MainActor () -> Void = {}
    private var activityButton: ActivityButton?

    init(model: RemoteHostModel, directory: RemoteHostDirectory, drafts: RemoteComposerDrafts,
         harnessesHere: @escaping @MainActor () -> Set<HarnessKind>, log: QAEventLog) {
        self.model = model
        self.directory = directory
        self.drafts = drafts
        self.harnessesHere = harnessesHere
        self.log = log
        footer = RemoteHostFooter(model: model, directory: directory, log: log)
        tabs = RemoteHostTabBar(model: model, log: log)
    }

    func open() {
        placement.restore()
        tabs.row.takeEscape(of: root)
        if let appWindow = window.appWindow {
            appWindow.closing.addHandler { [weak self] _, _ in self?.prepareToClose() }
        }
        window.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            drafts.save()
            detail?.leaveMail()
            detail?.forget()
            archive?.hide()
            model.unfollowHostSummary()
            onClose?()
            Task { @MainActor in withExtendedLifetime(self) {} }
        }
        let handle = window.appWindow.id.value
        let windowHandle: () -> UInt64 = { handle }

        let actions = TaskActions(source: .remote(model), log: log, host: { [weak self] in self?.root },
                                  windowHandle: windowHandle)
        actions.manageAccounts = { [weak self] in self?.showAccounts(of: $0) }
        actions.openInNewTab = { [weak self] in self?.tabs.open(.session($0)) }
        actions.onOpenRemoteTask = { [weak self] in self?.show(.task(RemoteSidebarMirror.sessionID(for: $0))) }
        actions.shownPlace = { [weak self] in self?.detail?.placeWords ?? "" }
        actions.onBackToConversation = { [weak self] in
            self?.show(.task($0))
            self?.detail?.returnToConversation()
        }
        actions.drag = drag
        actions.willAskHost = { [weak self] in self?.refusals.clear() }
        actions.tellRefusal = { [weak self] error in
            guard let self else { return true }
            guard self.detail?.tellsRefusals != true else { return false }
            self.refusals.tell(error, host: self.model.name) { [weak model = self.model] in model?.isConnected == true }
            return true
        }
        footer.onRemove = { [weak self] in
            guard let self else { return }
            let remove = onRemove
            drafts.stopSaving()
            close()
            remove?()
        }
        footer.onOpen = { [weak self] in self?.open($0) }
        footer.onConnectAnother = { [weak self] in self?.onConnectAnother?() }
        let sidebar = TaskSidebar(source: .remote(model), actions: actions, footer: footer.view)
        sidebar.onChoose = { [weak self] place in self?.show(place) }
        sidebar.onPressHome = { [weak self] in
            if let self, self.model.newTask != nil { self.detail?.focus() }
        }
        sidebar.onPressShown = { [weak self] in self?.detail?.focus() }
        sidebar.onNewTaskInProject = { [weak self] folder in self?.showNewTask(in: folder) }
        self.sidebar = sidebar
        let column = SidebarColumn(sidebar)
        self.column = column
        connectDrag(sidebar, actions)
        let header = TaskHeader(actions: actions)
        self.header = header
        let chrome = WindowChrome(header: header.view, leading: tabs.history.view) { [weak header, tabs] in
            tabs.interactive + (tabs.isShown ? [] : header?.interactive ?? [])
        }
        self.chrome = chrome
        connectTabs()

        let detail = RemoteHostDetail(model: model, directory: directory, drafts: drafts, log: log, followsModel: true,
                                      harnessesHere: harnessesHere, window: activity, windowHandle: windowHandle)
        detail.drag = drag
        detail.column = column
        detail.onUnpaired = { [weak self] in
            self?.closeArchive()
            self?.splitter?.isAvailable = false
        }
        detail.openInNewTab = { [weak self] in self?.tabs.open(.session($0)) }
        detail.onUpdate = { [weak self] shown in
            self?.markSelection(shown)
            self?.keepArchive(beside: shown)
            self?.tabs.note(Self.item(shown.selection), isCovered: shown.place != nil,
                            offersForward: shown.place != .mail && shown.place != .calendar)
            self?.header?.show(shown.session, panel: self?.detail?.panel, rail: self?.detail?.railFrame,
                               find: self?.detail?.findDoor)
        }
        self.detail = detail

        WindowChrome.styleContent(content)
        chrome.body.child = detail.view
        chrome.footer.child = refusalNotice.view
        content.child = chrome.surface
        let splitter = SidebarSplitter(root: root, sidebar: column.view, content: content, chrome: chrome)
        self.splitter = splitter
        column.onShow = { [weak splitter] in splitter?.show() }
        installKeys(sidebar: sidebar, splitter: splitter, actions: actions)
        activity.isUncovered = { [weak self] in self.map { WindowsSight.isSeen($0.windowHandle) } ?? true }
        SharedMotion.follow(activity) { [weak self] in self?.windowHandle ?? 0 }
        activity.follow(UUID()) { [weak self] in self?.restUnseen() }
        activity.followSight()
        let bell = ActivityButton(sidebar: sidebar, splitter: splitter) { [model] in model.attentionBadgeCount > 0 }
        activityButton = bell
        footer.take(bell: bell.view)
        let buttons = SidebarTitleButtons(bell: bell.view, splitter: splitter, search: { [weak keys] in keys?.openPalette(nil) },
                                          newTask: { [weak self] in self?.startNewTask() })
        chrome.frame(window, title: model.name, subtitle: connectionLine, sidebar: column.view, buttons: buttons,
                     content: root, keys: keys)
        window.activated.addHandler { [weak self, activity] _, args in
            activity.note(isActive: args?.windowActivationState != .deactivated)
            guard args?.windowActivationState != .deactivated else {
                self?.drag.stop()
                return
            }
            WindowsSight.shared.cameForward()
            self?.refusalNotice.windowCameForward()
            if let self, WindowKeyboard.comesTo(self.windowHandle, by: args?.windowActivationState), !self.palette.isShown,
               WindowDialogs.open(over: self.root.xamlRoot).isEmpty { self.detail?.focus() }
            self?.keys?.windowCameForward(by: args?.windowActivationState)
        }
        window.visibilityChanged.addHandler { [weak self, activity, log] _, args in
            guard let isSeen = args?.visible, isSeen != activity.isSeen else { return }
            log.write("remote window: \(isSeen ? "seen" : "not seen")")
            activity.note(isSeen: isSeen)
            if isSeen { WindowsSight.shared.lookSoon() }
        }
        WindowsHeldTitleBar.follow(handle)?.onTaskbarChange = { [weak self] in self?.onTaskbarChange() }
        QABackground.open(window)
        placement.finishOpening()

        followConnection()
        model.followHostSummary()
        followTasks()
        followNewTask()
        detail.show()
    }

    private func restUnseen() {
        sidebar?.setPaused(!activity.isInView)
        header?.isPaused = !activity.isInView
    }

    private func connectDrag(_ sidebar: TaskSidebar, _ actions: TaskActions) {
        sidebar.takeDrags(drag)
        drag.targets.geometry = { [weak self] in
            guard let self else { return WindowDropGeometry() }
            if self.tabs.isShown { return WindowDropGeometry(windowTabs: self.tabs.row.dropStrip(in: self.root)) }
            guard self.detail?.openSession != nil else { return WindowDropGeometry() }
            return WindowDropGeometry(windowTabs: self.header.flatMap { TaskDrag.titleStrip($0.view, in: self.root) })
        }
        drag.targets.drop = { [weak self, weak actions] subject, place, geometry in
            guard let self, let task = subject.task else { return }
            switch place {
            case let .window(.windowTabs(index)):
                self.tabs.open(.session(task), before: geometry.windowTabs?.id(before: index) as? WindowItem)
            case let .nest(parent, _, _): actions?.nest(task, under: parent)
            case let .project(project): actions?.move(task, to: project)
            case .window, .split, .combine, .newProject, .railCard, .mail: return
            }
        }
    }

    private func connectTabs() {
        tabs.show = { [weak self] in self?.show($0) }
        tabs.leavePlace = { [weak self] in
            guard let self, let detail = self.detail else { return }
            if detail.startedBelow != nil || (self.model.newTask == nil && detail.selection.taskID == nil) {
                return detail.leavePlace()
            }
            self.show(Self.item(detail.selection))
        }
        tabs.onShow = { [weak self] row in
            self?.chrome?.show(tabs: row)
            self?.header?.isBelowTabs = row != nil
        }
        tabs.history.isCovered = { [weak self] in self?.palette.isShown == true }
        tabs.history.onLeave = { [weak self] in
            if let self, !self.palette.isShown, WindowKeyboard.mayMove(in: self.root) { self.detail?.takeKeyboard() }
        }
        tabs.history.takeMouseButtons(on: root)
    }

    private static func item(_ selection: RemoteHostModel.Selection) -> WindowItem {
        if case let .task(id) = selection { .session(RemoteSidebarMirror.sessionID(for: id)) } else { .home }
    }

    private func show(_ item: WindowItem) {
        SidebarRowSteps.forget()
        switch item {
        case .home: show(SidebarPlace.home)
        case let .session(id): show(.task(id))
        case .split, .personalAgent, .remoteTask, .bot, .mail, .calendar, .notes: break
        }
    }

    private func startNewTask() {
        show(SidebarPlace.home)
        detail?.focus()
    }

    func bringForward() {
        palette.close(givesKeyboardBack: false)
        QABackground.open(window)
        WindowsForeground.bring(window.appWindow.id.value)
    }

    func close() {
        prepareToClose()
        try? window.close()
    }

    private func prepareToClose() {
        if windowHandle != 0 {
            WindowsDialogThread.cancel(over: windowHandle)
            WindowDialogs.end(in: windowHandle, over: root.xamlRoot)
        }
        placement.save()
        placement.end()
        chrome?.returnTitleBar()
    }

    var windowHandle: UInt64 { window.appWindow?.id.value ?? 0 }

    func take(_ press: TerminalKeys.Press) -> Bool { keys?.take(press) ?? false }

    private func installKeys(sidebar: TaskSidebar, splitter: SidebarSplitter, actions: TaskActions) {
        let keys = TaskKeys(source: .remote(model), sidebar: sidebar, splitter: splitter, actions: actions)
        keys.shown = { [weak self] in
            guard let self, let session = self.detail?.openSession else { return (.home, nil) }
            return (.session(session.id), session)
        }
        keys.activate = { [weak self] in self?.show($0) }
        keys.newTask = { [weak self] in self?.startNewTask() }
        keys.newWindow = { [weak self] in self?.onNewWindow() }
        keys.newTab = { [weak self, tabs] in
            tabs.newTab()
            self?.detail?.focus()
        }
        keys.closeTab = { [tabs] in tabs.closeShown() }
        keys.reopenClosedTab = { [tabs] in tabs.reopenClosed() }
        keys.canSelectTab = { [tabs] in tabs.isShown }
        keys.selectTab = { [tabs] in tabs.select(by: $0) }
        keys.goBack = { [tabs] in tabs.goBack() }
        keys.goForward = { [tabs] in tabs.goForward() }
        keys.openSettings = { [weak self] in self?.showSettings() }
        keys.openPalette = { [weak self] focused in self?.showPalette(actions: actions, splitter: splitter, from: focused) }
        keys.panel = { [weak self] in self?.detail?.openPanel }
        keys.focusMessage = { [weak self] in self?.detail?.focus() }
        keys.toggleRail = { [weak self] in
            if self?.detail?.openSession != nil { self?.detail?.railFrame.toggle() }
        }
        keys.isCovered = { [weak self] in self?.palette.isShown == true }
        keys.findOnPage = { [weak self] in self?.detail?.openFind() ?? false }
        keys.findNext = { [weak self] backward in self?.detail?.findNext(backward: backward) ?? false }
        self.keys = keys
    }

    private func showPalette(actions: TaskActions, splitter: SidebarSplitter, from focused: Control?) {
        guard let sidebar, directory.host(model.id) != nil else { return }
        var commands = CommandPaletteCommands(source: .remote(model), actions: actions, splitter: splitter,
                                              sidebar: sidebar,
                                              showTask: { [weak self] id in self?.show(.task(id)) })
        commands.shown = detail?.openSession
        commands.panel = detail?.openPanel
        commands.rail = detail?.openRail
        if tabs.canReopenClosed { commands.reopenClosedTab = { [tabs] in tabs.reopenClosed() } }
        if model.newTask != nil { commands.newTask = { [weak self] in self?.startNewTask() } }
        commands.newWindow = { [weak self] in self?.onNewWindow() }
        commands.owner = root
        if model.offersHostSettings { commands.showSettings = { [weak self] in self?.showSettings($0) } }
        if model.taskActions { commands.showArchived = { [weak self] in self?.showArchived() } }
        palette.show(.init(commands: commands.items, tasks: commands.tasks), in: root, from: focused,
                     otherwise: { [weak self] in self?.detail?.focus() })
    }

    func showSettings(_ section: SettingsSection? = nil) {
        guard model.offersHostSettings else { return onOpenLocalSettings?() ?? () }
        detail?.showSettings(section)
    }

    func showArchived() {
        guard model.taskActions, let detail, let column else { return }
        let pane = archive ?? RemoteHostArchivePane(model: model, log: log)
        archive = pane
        pane.list.page.onBack = { [weak self] in self?.closeArchive(returns: true) }
        pane.list.page.onReplaced = { [weak self] in self?.archive?.hide() }
        detail.leavePlace()
        taskBesideArchive = detail.selection.taskID
        pane.show()
        column.show(pane.list.page)
    }

    private func closeArchive(returns: Bool = false) {
        guard let archive else { return }
        column?.close(archive.list.page, returns: returns)
        archive.hide()
    }

    private func keepArchive(beside shown: RemoteHostDetail.Shown) {
        let opensTask = shown.selection.taskID.map { $0 != taskBesideArchive } ?? false
        if shown.place != nil || opensTask { closeArchive() }
    }

    func showAccounts(of harness: HarnessKind?) { detail?.showAccounts(of: harness) }

    private func open(_ destination: SidebarAccountMenu.Destination) {
        switch destination {
        case .archivedTasks: showArchived()
        case let .settingsSection(section): showSettings(section)
        case .usage, .accountUsage: showAccounts(of: destination.harness)
        default: showSettings()
        }
    }

    private func followConnection() {
        let (connection, name) = withObservationTracking {
            (model.shownConnection, model.name)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followConnection() }
        }
        chrome?.rename(name)
        let line = RemoteConnectionText.line(connection)
        connectionLine.text = line
        chrome?.showName()
        log.write("remote connection: \(line)")
    }

    private func followNewTask() {
        chrome?.offer(newTask: withObservationTracking {
            model.newTask != nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.followNewTask() }
        })
    }

    private func followTasks() {
        let count = withObservationTracking {
            model.hasSnapshot ? model.sidebar.sessions.count : nil
        } onChange: { [weak self] in
            Task { @MainActor in self?.followTasks() }
        }
        guard let count, count != loggedTaskCount else { return }
        loggedTaskCount = count
        log.write("remote tasks: \(count)")
    }

    private func show(_ place: SidebarPlace) {
        switch place {
        case .home:
            guard model.newTask != nil else { return }
            detail?.choose(.newTask)
        case let .task(id):
            let taskID = model.tasks.first { RemoteSidebarMirror.sessionID(for: $0.id) == id }?.id ?? id.uuidString
            detail?.choose(.task(taskID))
        case .mail:
            detail?.show(.mail)
        case .calendar:
            detail?.show(.calendar)
        case .schedules:
            detail?.show(.schedules)
        case .settings:
            detail?.showSettings()
        case .archived:
            showArchived()
        case .split, .remoteTask, .personalAgent:
            break
        }
    }

    private func showNewTask(in folder: URL) {
        guard model.newTask != nil else { return }
        detail?.showNewTask(projectID: model.sidebar.projectIDs[folder.standardizedFileURL])
        detail?.focus()
    }

    private func markSelection(_ shown: RemoteHostDetail.Shown) {
        let place: SidebarPlace? = switch (shown.place, shown.selection) {
        case (.mail?, _): .mail
        case (.calendar?, _): .calendar
        case (.schedules?, _): .schedules
        case (.settings?, _): .settings
        case (nil, .newTask): .home
        case let (nil, .task(id)): .task(RemoteSidebarMirror.sessionID(for: id))
        default: nil
        }
        sidebar?.choose(place)
    }
}
