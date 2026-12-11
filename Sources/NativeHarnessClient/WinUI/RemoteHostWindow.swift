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
    private let detail = Grid()
    private let body = Border()
    private let banner: RemoteConnectionBanner
    private let pane: RemoteTaskPane
    private let newTask: RemoteNewTaskPane
    private let footer: RemoteHostFooter
    private var sidebar: TaskSidebar?
    private var header: TaskHeader?
    private var chrome: WindowChrome?
    private var splitter: SidebarSplitter?
    private var keys: TaskKeys?
    private lazy var placement = WindowPlacement(window: window, key: DesktopWindowPlacement.remoteWindowKey,
                                                 keepsPosition: false)
    private let drafts = RemoteComposerDrafts()
    private let placeholder = StackPanel()
    private let placeholderText = TextBlock()
    private let placeholderRefusal = TextBlock()
    private var placeholderNewTask = Button()
    private let unpaired = StackPanel()
    private var showing: Showing?
    private enum Showing { case task, newTask, placeholder, unpaired }
    private var loggedTaskCount: Int?
    var onClose: (() -> Void)?

    init(model: RemoteHostModel, directory: RemoteHostDirectory, log: QAEventLog) {
        self.model = model
        self.directory = directory
        self.log = log
        banner = RemoteConnectionBanner(model: model, directory: directory, log: log)
        pane = RemoteTaskPane(model: model, drafts: drafts, log: log)
        newTask = RemoteNewTaskPane(model: model, drafts: drafts, log: log)
        footer = RemoteHostFooter(model: model, directory: directory, log: log)
    }

    func open() {
        placement.restore()
        window.closed.addHandler { [weak self] _, _ in
            self?.placement.save()
            self?.drafts.save()
            self?.onClose?()
        }
        let windowHandle: () -> UInt64 = { [weak self] in self?.window.appWindow.id.value ?? 0 }

        let actions = TaskActions(source: .remote(model), log: log, host: { [weak self] in self?.root },
                                  windowHandle: windowHandle)
        footer.onRemove = { [weak self] in self?.close() }
        let sidebar = TaskSidebar(source: .remote(model), actions: actions, footer: footer.view)
        sidebar.onChoose = { [weak self] place in self?.show(place) }
        sidebar.onNewTaskInProject = { [weak self] folder in self?.showNewTask(in: folder) }
        self.sidebar = sidebar
        let header = TaskHeader(actions: actions)
        self.header = header
        let chrome = WindowChrome(header: header.view) { [weak header] in header?.interactive ?? [] }
        self.chrome = chrome

        for height in [GridLength(value: 0, gridUnitType: .auto), GridLength(value: 1, gridUnitType: .star)] {
            let row = RowDefinition()
            row.height = height
            detail.rowDefinitions.append(row)
        }
        detail.children.append(banner.view)
        try? Grid.setRow(body, 1)
        detail.children.append(body)
        makePlaceholders()
        pane.windowHandle = windowHandle
        newTask.windowHandle = windowHandle
        drafts.restore(from: model.cacheFolder)

        WindowChrome.styleContent(content)
        chrome.body.child = detail
        content.child = chrome.surface
        let splitter = SidebarSplitter(root: root, sidebar: sidebar.view, content: content, chrome: chrome)
        self.splitter = splitter
        installKeys(sidebar: sidebar, splitter: splitter, actions: actions)
        chrome.frame(window, title: model.name, subtitle: connectionLine, sidebar: sidebar.view, content: root)
        window.activated.addHandler { _, _ in SidebarBlink.shared.refresh() }
        try? window.activate()
        placement.finishOpening()

        followConnection()
        followTasks()
        followDetail()
        followHeader()
    }

    func bringForward() {
        try? window.activate()
    }

    func close() {
        try? window.close()
    }

    private func installKeys(sidebar: TaskSidebar, splitter: SidebarSplitter, actions: TaskActions) {
        let keys = TaskKeys(source: .remote(model), sidebar: sidebar, splitter: splitter, actions: actions)
        keys.shown = { [weak self] in
            guard let self, self.showing == .task, let taskID = self.selectedTaskID else { return (.home, nil) }
            let id = RemoteSidebarMirror.sessionID(for: taskID)
            return (.session(id), self.model.sidebar.sessions.first { $0.id == id })
        }
        keys.activate = { [weak self] item in
            switch item {
            case .home: self?.show(.home)
            case let .session(id): self?.show(.task(id))
            case .split, .personalAgent, .remoteTask: break
            }
        }
        keys.newTask = { [weak self] in self?.show(.home) }
        keys.install(on: root)
        self.keys = keys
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
            model.select(.newTask)
        case let .task(id):
            let taskID = model.tasks.first { RemoteSidebarMirror.sessionID(for: $0.id) == id }?.id ?? id.uuidString
            model.select(.task(taskID))
        case .settings:
            break
        }
    }

    private func showNewTask(in folder: URL) {
        guard model.newTask != nil else { return }
        drafts.newTaskProjectID = model.sidebar.projectIDs[folder.standardizedFileURL]
        if showing == .newTask {
            newTask.hide()
            newTask.show()
        } else {
            model.select(.newTask)
        }
    }

    private func markSelection() {
        let place: SidebarPlace? = switch model.selection {
        case .newTask: .home
        case let .task(id): .task(RemoteSidebarMirror.sessionID(for: id))
        default: nil
        }
        sidebar?.choose(place)
    }

    private var selectedTaskID: String? {
        if case let .task(id) = model.selection { id } else { nil }
    }

    private func followHeader() {
        let session = withObservationTracking { () -> SessionRecord? in
            guard directory.host(model.id) != nil, let taskID = selectedTaskID, model.conversations[taskID] != nil
            else { return nil }
            let id = RemoteSidebarMirror.sessionID(for: taskID)
            return model.sidebar.sessions.first { $0.id == id }
        } onChange: { [weak self] in
            Task { @MainActor in self?.followHeader() }
        }
        header?.show(session)
    }

    private func followDetail() {
        let (taskID, isNewTask, isPaired, hasSnapshot, startsTasks, refusal) = withObservationTracking {
            let taskID = selectedTaskID.flatMap { model.conversations[$0] == nil ? nil : $0 }
            return (taskID, model.selection == .newTask, directory.host(model.id) != nil, model.hasSnapshot,
                    model.newTask != nil, model.commandError)
        } onChange: { [weak self] in
            Task { @MainActor in self?.followDetail() }
        }
        guard isPaired else {
            if showing != .unpaired {
                if showing == .newTask { newTask.hide() }
                showing = .unpaired
                splitter?.isAvailable = false
                chrome?.body.child = unpaired
                pane.show(nil)
                log.write("remote unpaired: \(model.name)")
            }
            return
        }
        markSelection()
        if let taskID {
            if showing == .newTask { newTask.hide() }
            if showing != .task {
                showing = .task
                body.child = pane.view
            }
            pane.show(taskID)
        } else if isNewTask {
            pane.show(nil)
            if showing != .newTask {
                showing = .newTask
                body.child = newTask.view
                newTask.show()
            }
        } else {
            pane.show(nil)
            if showing == .newTask { newTask.hide() }
            if showing != .placeholder {
                showing = .placeholder
                body.child = placeholder
            }
            placeholderText.text = hasSnapshot ? L10n.format("Choose a task on %@, or start a new one.", model.name)
                : L10n.format("Connecting to %@…", model.name)
            placeholderNewTask.visibility = hasSnapshot && startsTasks ? .visible : .collapsed
            placeholderRefusal.text = refusal ?? ""
            placeholderRefusal.visibility = (refusal ?? "").isEmpty ? .collapsed : .visible
        }
    }

    private func makePlaceholders() {
        placeholder.spacing = 10
        placeholder.horizontalAlignment = .center
        placeholder.verticalAlignment = .center
        let mark = ConversationStyle.icon("\u{E7F4}", size: 22, brush: WindowsTheme.tertiaryText.brush)
        mark.horizontalAlignment = .center
        placeholder.children.append(mark)
        placeholderText.fontSize = ConversationStyle.calloutSize
        placeholderText.foreground = WindowsTheme.secondaryText.brush
        placeholderText.textAlignment = .center
        placeholder.children.append(placeholderText)
        placeholderNewTask = ConversationStyle.grayButton(L10n.string("New task")) { [weak self] in
            self?.model.select(.newTask)
        }
        placeholderNewTask.fontSize = 12
        placeholderNewTask.padding = Thickness(left: 10, top: 3, right: 10, bottom: 4)
        placeholderNewTask.horizontalAlignment = .center
        placeholderNewTask.visibility = .collapsed
        placeholder.children.append(placeholderNewTask)
        placeholderRefusal.fontSize = 12
        placeholderRefusal.foreground = ComposerParts.orange.brush
        placeholderRefusal.textWrapping = .wrap
        placeholderRefusal.textAlignment = .center
        placeholderRefusal.maxWidth = 420
        placeholderRefusal.visibility = .collapsed
        placeholder.children.append(placeholderRefusal)

        unpaired.spacing = 8
        unpaired.horizontalAlignment = .center
        unpaired.verticalAlignment = .center
        let warning = ConversationStyle.icon(ConversationStyle.Glyph.warning, size: 22, brush: WindowsTheme.tertiaryText.brush)
        warning.horizontalAlignment = .center
        unpaired.children.append(warning)
        let title = ConversationStyle.text(L10n.string("This Mac is no longer paired."), size: ConversationStyle.calloutSize,
                                           semibold: true)
        title.textAlignment = .center
        unpaired.children.append(title)
        let hint = ConversationStyle.text(L10n.string("Pair it again from Settings › Connect to a Mac."),
                                          size: ConversationStyle.captionSize, tone: .secondary)
        hint.textAlignment = .center
        unpaired.children.append(hint)
    }
}
