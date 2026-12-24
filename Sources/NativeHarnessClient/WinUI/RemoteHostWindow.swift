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
    private let root = Grid()
    private let content = Border()
    private let connectionLine = TextBlock()
    private let footer: RemoteHostFooter
    private let drafts: RemoteComposerDrafts
    private var detail: RemoteHostDetail?
    private var sidebar: TaskSidebar?
    private var header: TaskHeader?
    private var chrome: WindowChrome?
    private var splitter: SidebarSplitter?
    private var keys: TaskKeys?
    private lazy var palette = CommandPalettePane(log: log)
    private lazy var placement = WindowPlacement(window: window, key: DesktopWindowPlacement.remoteWindowKey,
                                                 keepsPosition: false)
    private var loggedTaskCount: Int?
    var onClose: (() -> Void)?
    var onRemove: (() -> Void)?
    var onOpenLocalSettings: (() -> Void)?
    var onConnectAnother: (() -> Void)?
    private var activityButton: ActivityButton?

    init(model: RemoteHostModel, directory: RemoteHostDirectory, drafts: RemoteComposerDrafts, log: QAEventLog) {
        self.model = model
        self.directory = directory
        self.drafts = drafts
        self.log = log
        footer = RemoteHostFooter(model: model, directory: directory, log: log)
    }

    func open() {
        placement.restore()
        window.closed.addHandler { [weak self] _, _ in
            guard let self else { return }
            placement.save()
            drafts.save()
            detail?.leaveMail()
            detail?.hide()
            model.unfollowHostSummary()
            onClose?()
            Task { @MainActor in withExtendedLifetime(self) {} }
        }
        let windowHandle: () -> UInt64 = { [weak self] in self?.window.appWindow.id.value ?? 0 }

        let actions = TaskActions(source: .remote(model), log: log, host: { [weak self] in self?.root },
                                  windowHandle: windowHandle)
        actions.manageAccounts = { [weak self] in self?.showAccounts(of: $0) }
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
        sidebar.onNewTaskInProject = { [weak self] folder in self?.showNewTask(in: folder) }
        self.sidebar = sidebar
        let header = TaskHeader(actions: actions)
        self.header = header
        let chrome = WindowChrome(header: header.view) { [weak header] in header?.interactive ?? [] }
        self.chrome = chrome

        let detail = RemoteHostDetail(model: model, directory: directory, drafts: drafts, log: log, followsModel: true,
                                      windowHandle: windowHandle)
        detail.onUnpaired = { [weak self] in self?.splitter?.isAvailable = false }
        detail.onUpdate = { [weak self] shown in
            self?.markSelection(shown)
            self?.header?.show(shown.session, panel: self?.detail?.panel, rail: self?.detail?.railFrame)
        }
        self.detail = detail

        WindowChrome.styleContent(content)
        chrome.body.child = detail.view
        content.child = chrome.surface
        let splitter = SidebarSplitter(root: root, sidebar: sidebar.view, content: content, chrome: chrome)
        self.splitter = splitter
        installKeys(sidebar: sidebar, splitter: splitter, actions: actions)
        let bell = ActivityButton(sidebar: sidebar, splitter: splitter) { [model] in model.attentionBadgeCount > 0 }
        activityButton = bell
        chrome.frame(window, title: model.name, subtitle: connectionLine, sidebar: sidebar.view, sidebarButton: bell.view,
                     content: root, keys: keys)
        window.activated.addHandler { _, _ in SidebarBlink.shared.refresh() }
        QABackground.open(window)
        placement.finishOpening()

        followConnection()
        model.followHostSummary()
        followTasks()
        detail.show()
    }

    func bringForward() {
        QABackground.open(window)
    }

    func close() {
        try? window.close()
    }

    private func installKeys(sidebar: TaskSidebar, splitter: SidebarSplitter, actions: TaskActions) {
        let keys = TaskKeys(source: .remote(model), sidebar: sidebar, splitter: splitter, actions: actions)
        keys.shown = { [weak self] in
            guard let self, let session = self.detail?.shownSession else { return (.home, nil) }
            return (.session(session.id), session)
        }
        keys.activate = { [weak self] item in
            switch item {
            case .home: self?.show(.home)
            case let .session(id): self?.show(.task(id))
            case .split, .personalAgent, .remoteTask: break
            }
        }
        keys.newTask = { [weak self] in self?.show(.home) }
        keys.openSettings = { [weak self] in self?.showSettings() }
        keys.openPalette = { [weak self] focused in self?.showPalette(actions: actions, splitter: splitter, from: focused) }
        keys.panel = { [weak self] in self?.detail?.panel }
        keys.toggleRail = { [weak self] in
            if self?.detail?.shownSession != nil { self?.detail?.railFrame.toggle() }
        }
        keys.isCovered = { [weak self] in self?.palette.isShown == true }
        keys.findOnPage = { [weak self] in self?.detail?.openFind() ?? false }
        keys.findNext = { [weak self] backward in self?.detail?.findNext(backward: backward) ?? false }
        self.keys = keys
    }

    private func showPalette(actions: TaskActions, splitter: SidebarSplitter, from focused: Control?) {
        guard let sidebar else { return }
        var commands = CommandPaletteCommands(source: .remote(model), actions: actions, splitter: splitter,
                                              sidebar: sidebar,
                                              showTask: { [weak self] id in self?.show(.task(id)) })
        commands.shown = detail?.shownSession
        commands.panel = detail?.panel
        commands.rail = detail?.railFrame
        if model.newTask != nil { commands.newTask = { [weak self] in self?.show(.home) } }
        if model.offersHostSettings { commands.showSettings = { [weak self] in self?.showSettings($0) } }
        if model.taskActions { commands.showArchived = { [weak self] in self?.showArchived() } }
        palette.show(.init(commands: commands.items, tasks: commands.tasks), in: root, from: focused)
    }

    func showSettings(_ section: SettingsSection? = nil) {
        guard model.offersHostSettings else { return onOpenLocalSettings?() ?? () }
        detail?.showSettings(section)
    }

    func showArchived() { detail?.show(.archived) }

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
        let connection = withObservationTracking {
            model.connection
        } onChange: { [weak self] in
            Task { @MainActor in self?.followConnection() }
        }
        let line = RemoteConnectionText.line(connection)
        connectionLine.text = line
        log.write("remote connection: \(line)")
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
        detail?.showNewTask(projectID: model.sidebar.projectIDs[folder.standardizedFileURL])
    }

    private func markSelection(_ shown: RemoteHostDetail.Shown) {
        let place: SidebarPlace? = switch (shown.place, shown.selection) {
        case (.mail?, _): .mail
        case (.calendar?, _): .calendar
        case (.schedules?, _): .schedules
        case (.settings?, _): .settings
        case (.archived?, _): .archived
        case (nil, .newTask): .home
        case let (nil, .task(id)): .task(RemoteSidebarMirror.sessionID(for: id))
        default: nil
        }
        sidebar?.choose(place)
    }
}
