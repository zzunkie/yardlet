import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class TaskSidePanel {
    enum Mode: Equatable {
        case review, browser, files
        case detail(TaskSideDetail)

        var isDetail: Bool {
            if case .detail = self { true } else { false }
        }

        var word: String {
            switch self {
            case .review: "review"
            case .browser: "browser"
            case .files: "files"
            case .detail(.subtask): "child conversation"
            case .detail(.panel(.claudeTaskOutput)), .detail(.panel(.codexTerminal)): "output"
            case .detail(.panel): "agent conversation"
            }
        }
    }

    enum Target: Equatable {
        case local(id: UUID, workspace: URL, additionalRoots: [URL])
        case remote(taskID: String)

        var key: String {
            switch self {
            case let .local(id, _, _): "local:" + id.uuidString
            case let .remote(taskID): "remote:" + taskID
            }
        }
    }

    struct State: Equatable {
        var offered: [Mode] = []
        var mode: Mode?
        var isTerminalShown: Bool?
    }

    let view = Grid()
    var onState: @MainActor () -> Void = {}
    var onLeave: @MainActor () -> Void = {}
    var terminal: TaskTerminalPanel? {
        didSet {
            terminal?.onState = { [weak self] in self?.apply() }
            terminal?.isBesidePanel = { [weak self] in self?.state.mode != nil }
        }
    }
    var makeDetail: (@MainActor (TaskSideDetail, Target, _ onClose: @escaping @MainActor () -> Void) -> (any TaskSideDetailPane)?)?
    private let host: RemoteHostModel?
    private let workspaces: TaskWorkspaceStore?
    private let log: QAEventLog
    var keepsRail: @MainActor () -> Bool = { false }
    var attachElement: @MainActor (UUID, BrowserComment) -> Void = { _, _ in }
    var taskTitle: @MainActor (UUID) -> String = { _ in "" }
    private let grip: SidePanelGrip
    private var separator: Border { grip.view }
    private var remoteLayout = TaskWorkspacePreferences()
    private var layoutBeforeDrag: TaskWorkspacePreferences?
    private let slot = Border()
    private let conversationColumn = ColumnDefinition()
    private var target: Target?
    private var modes: [String: Mode] = [:]
    private var lastModes: [String: Mode] = [:]
    private var behindDetail: [String: Mode] = [:]
    private var offeredByHost: [Mode] = []
    private var content: Content?
    private var hasKeyboard = false
    private var generation = 0
    private var browserReads = 0
    private var isBrowserShown = false
    private var isBrowserElsewhere = false
    private var placedElsewhere = false
    private(set) var state = State()

    @MainActor private enum Content {
        case review(DiffReviewPane)
        case files(WorkspaceFilesPane)
        case browser(BrowserPanel)
        case browserElsewhere(BrowserElsewherePane)
        case detail(any TaskSideDetailPane)

        func stop() {
            switch self {
            case let .review(pane): pane.stop()
            case let .files(pane): pane.stop()
            case let .browser(panel): panel.stop()
            case .browserElsewhere: break
            case let .detail(pane): pane.close()
            }
        }

        var element: UIElement {
            switch self {
            case let .review(pane): pane.view
            case let .files(pane): pane.view
            case let .browser(panel): panel.view
            case let .browserElsewhere(pane): pane.view
            case let .detail(pane): pane.view
            }
        }
    }

    init(conversation: UIElement, host: RemoteHostModel? = nil, workspaces: TaskWorkspaceStore? = nil, log: QAEventLog) {
        self.host = host
        self.workspaces = workspaces
        self.log = log
        grip = SidePanelGrip(in: view)
        conversationColumn.width = SidebarStyle.star
        view.columnDefinitions.append(conversationColumn)
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.auto])
        view.children.append(conversation)
        try? Grid.setColumn(separator, 1)
        view.children.append(separator)
        try? Grid.setColumn(slot, 2)
        view.children.append(slot)
        separator.visibility = .collapsed
        slot.visibility = .collapsed
        slot.gotFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = true }
        slot.lostFocus.addHandler { [weak self] _, _ in self?.hasKeyboard = false }
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
        grip.width = { [weak self] in self?.slot.width ?? 0 }
        grip.onDrag = { [weak self] in self?.dragged(to: $0) }
        grip.onEnd = { [weak self] in self?.layoutBeforeDrag = nil }
        grip.onReset = { [weak self] in
            self?.preferences.panelWidthRatio = nil
            self?.preferences.panelWidth = TaskWorkspaceSizes.defaultPanelWidth
            self?.fit()
        }
    }

    func show(_ target: Target?) {
        guard target != self.target else { return }
        self.target = target
        if case .remote = target { followHost() } else { generation += 1 }
        isBrowserShown = false
        followBrowser()
        apply()
    }

    func toggle(_ mode: Mode) {
        guard let target, state.offered.contains(mode) else { return }
        showBrowser(mode == .browser && state.mode != .browser)
        behindDetail[target.key] = nil
        modes[target.key] = state.mode == mode ? nil : mode
        log.write("side panel: \(state.mode == mode ? "closed" : mode.word)")
        apply()
    }

    func toggle() {
        guard let target else { return }
        guard state.mode == nil else { return closeAll() }
        guard let mode = lastModes[target.key].flatMap({ state.offered.contains($0) ? $0 : nil }) ?? state.offered.first
        else { return }
        toggle(mode)
    }

    func openFile(_ url: URL) {
        guard case let .local(_, workspace, _) = target else { return }
        if let folder = WorkspaceFileLocation.folder(url, in: workspace) {
            WindowsFileExplorer.open(folder)
            return
        }
        if state.mode != .files { toggle(.files) }
        if case let .files(pane) = content { pane.open(url) }
    }

    func openPage(_ url: URL) {
        showPage(url) { $0.openBrowserPage(url) }
    }

    func openServer(_ server: TaskServerPort) {
        showPage(server.url) { $0.showServer(server) }
    }

    private func showPage(_ url: URL, in open: (TaskWorkspaceState) -> Bool) {
        guard let workspace = browserWorkspace, open(workspace) else {
            WindowsBrowser.openLink(url)
            return
        }
        followBrowser()
        apply()
        if case let .browser(panel) = content { panel.takeKeyboard() }
    }

    func closeAll() {
        guard let target, state.mode != nil else { return }
        showBrowser(false)
        behindDetail[target.key] = nil
        modes[target.key] = nil
        log.write("side panel: closed")
        apply()
    }

    func open(_ detail: TaskSideDetail) {
        guard let target, makeDetail != nil else { return }
        if let shown = state.mode, !shown.isDetail { behindDetail[target.key] = shown }
        modes[target.key] = .detail(detail)
        log.write("side panel: \(Mode.detail(detail).word)")
        apply()
    }

    func close() {
        guard let target else { return }
        if state.mode == .browser { showBrowser(false) }
        let behind = behindDetail.removeValue(forKey: target.key)
        modes[target.key] = state.mode?.isDetail == true ? behind : nil
        apply()
    }

    func forgetAll() {
        modes = [:]
        lastModes = [:]
        behindDetail = [:]
        show(nil)
    }

    private var browserWorkspace: TaskWorkspaceState? {
        guard case let .local(id, _, _) = target, let workspace = workspaces?.state(for: id), workspace.browserClient != nil else {
            return nil
        }
        return workspace
    }

    private func showBrowser(_ shows: Bool) {
        guard let workspace = browserWorkspace, shows || isBrowserShown else { return }
        let panels = workspace.panels
        let latest = TaskSurfaceNavigationProjection.latestBrowserTab(in: panels)
        workspace.setPanels(shows
            ? TaskSurfaceNavigationProjection.showing(latest ?? TaskSurfaceNavigationProjection.browserTabID(UUID()), in: panels)
            : TaskSurfaceNavigationProjection.hidingTrailing(panels))
        isBrowserShown = shows
    }

    private func followBrowser() {
        browserReads += 1
        let read = browserReads
        guard let target, let workspace = browserWorkspace else { return }
        let (isShown, isElsewhere) = withObservationTracking {
            (TaskSurfaceNavigationProjection.browserKey(inTab: workspace.panels.trailingSurfaceID) != nil,
             workspace.isBrowserPoppedOut)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.browserReads == read else { return }
                self.followBrowser()
                self.apply()
            }
        }
        isBrowserShown = isShown
        isBrowserElsewhere = isElsewhere
        let mode = modes[target.key]
        if mode?.isDetail == true {
            if isShown || behindDetail[target.key] == .browser { behindDetail[target.key] = isShown ? .browser : nil }
        } else if isShown {
            modes[target.key] = .browser
        } else if mode == .browser {
            modes[target.key] = nil
        }
    }

    private func followHost() {
        generation += 1
        let current = generation
        guard let host else { return }
        offeredByHost = withObservationTracking {
            let capabilities = DesktopHostCapabilities.remote(host)
            return (capabilities.offersReviewPanel ? [Mode.review] : []) + (capabilities.offersFilesPanel ? [.files] : [])
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.followHost()
                self.apply()
            }
        }
    }

    private func apply() {
        let offered: [Mode] = switch target {
        case .local: browserWorkspace == nil ? [.review, .files] : [.review, .browser, .files]
        case .remote: offeredByHost
        case nil: []
        }
        let wanted = target.flatMap { modes[$0.key] }.flatMap { $0.isDetail || offered.contains($0) ? $0 : nil }
        let next = State(offered: offered, mode: wanted, isTerminalShown: target == nil ? nil : terminal?.isShown)
        let changedContent = next.mode != state.mode || placedTarget != target
            || next.mode == .browser && placedElsewhere != isBrowserElsewhere
        if changedContent { place(next.mode) }
        if let target, let mode = next.mode, !mode.isDetail { lastModes[target.key] = mode }
        if next != state {
            state = next
            onState()
        }
    }

    var windowHandle: @MainActor () -> UInt64 = { 0 }
    private var placedTarget: Target?

    private func place(_ mode: Mode?) {
        let hadKeyboard = hasKeyboard
        defer { if hadKeyboard, mode != .browser { onLeave() } }
        content?.stop()
        content = nil
        slot.child = nil
        placedTarget = target
        placedElsewhere = isBrowserElsewhere
        guard let mode, let target else {
            separator.visibility = .collapsed
            slot.visibility = .collapsed
            fit()
            return
        }
        let close: @MainActor () -> Void = { [weak self] in self?.close() }
        switch (mode, target) {
        case let (.review, .local(_, workspace, roots)):
            content = .review(DiffReviewPane(source: .local(workspace: workspace, additionalRoots: roots), log: log,
                                             onClose: close))
        case let (.files, .local(_, workspace, _)):
            var openPage: (@MainActor (URL) -> Void)?
            if browserWorkspace != nil { openPage = { [weak self] in self?.openPage($0) } }
            content = .files(WorkspaceFilesPane(source: .local(workspace: workspace), log: log,
                                                openPage: openPage, onClose: close))
        case let (.browser, .local(id, _, _)):
            content = browserContent(id, onClose: close)
        case (.browser, .remote):
            break
        case let (.detail(detail), target):
            content = makeDetail?(detail, target, close).map { .detail($0) }
        case let (.review, .remote(taskID)):
            content = host.map { .review(DiffReviewPane(source: .remote($0, taskID: taskID), log: log, onClose: close)) }
        case let (.files, .remote(taskID)):
            content = host.map { .files(WorkspaceFilesPane(source: .remote($0, taskID: taskID), log: log, onClose: close)) }
        }
        slot.child = content?.element
        separator.visibility = .visible
        slot.visibility = .visible
        fit()
        if case let .browser(panel) = content {
            panel.windowHandle = windowHandle
            panel.start()
        }
    }

    private func browserContent(_ id: UUID, onClose: @escaping @MainActor () -> Void) -> Content? {
        guard let workspace = browserWorkspace, let client = workspace.browserClient else { return nil }
        if isBrowserElsewhere {
            return .browserElsewhere(BrowserElsewherePane(show: { BrowserWindows.shared.show(id) },
                                                          dock: { BrowserWindows.shared.dock(id) }, onClose: onClose))
        }
        let attach: @MainActor (BrowserComment) -> Void = { [attachElement] in attachElement(id, $0) }
        let panel = BrowserPanel(session: id, workspace: workspace, client: client, log: log, attach: attach, onClose: onClose)
        panel.moveOut = { [weak self] in
            guard let self else { return }
            BrowserWindows.shared.open(BrowserWindowRequest(
                session: id, title: self.taskTitle(id), workspace: workspace, client: client, log: self.log, attach: attach,
                source: self.windowHandle()))
        }
        return .browser(panel)
    }

    private var preferences: TaskWorkspacePreferences {
        get {
            guard case let .local(id, _, _) = target, let workspaces else { return remoteLayout }
            return workspaces.state(for: id).layout
        }
        set {
            guard case let .local(id, _, _) = target, let workspaces else { return remoteLayout = newValue }
            workspaces.state(for: id).layout = newValue
        }
    }

    private func dragged(to width: Double) {
        let before = layoutBeforeDrag ?? preferences
        guard width >= SidePanelWidth.closingWidth else {
            preferences = before
            grip.cancel()
            return closeAll()
        }
        layoutBeforeDrag = before
        let area = view.actualWidth
        let fitting = SidePanelWidth.clamped(width, areaWidth: area)
        var next = preferences
        next.panelWidthRatio = SidePanelWidth.ratio(width: fitting, areaWidth: area)
        next.panelWidth = Double(fitting)
        preferences = next
        fit()
    }

    func fit() {
        guard slot.visibility == .visible else {
            conversationColumn.width = SidebarStyle.star
            return
        }
        let width = view.actualWidth
        guard width > 0 else { return }
        let layout = TaskSidePanelLayout(area: width, height: view.actualHeight, preferences: preferences,
                                         keepsRail: keepsRail())
        grip.isEnabled = layout.isResizable
        slot.width = layout.panel
        conversationColumn.width = layout.conversationShown ? SidebarStyle.star : SidebarStyle.pixels(0)
        separator.visibility = layout.conversationShown ? .visible : .collapsed
    }
}

struct TaskSidePanelLayout: Equatable {
    let panel: Double
    let isResizable: Bool
    let conversationShown: Bool

    init(area: Double, height: Double, preferences: TaskWorkspacePreferences, keepsRail: Bool) {
        isResizable = area >= SidePanelWidth.besideConversation
        conversationShown = area >= SidePanelWidth.conversationInView
        panel = if isResizable {
            Double(SidePanelWidth.resolve(preferences, areaWidth: area, windowHeight: height, keepsRail: keepsRail))
        } else if conversationShown {
            Double(SidePanelWidth.minimum)
        } else {
            max(0, area)
        }
    }
}
