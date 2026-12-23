import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class TaskSidePanel {
    enum Mode: Equatable {
        case review, browser, files, sideChat
        case detail(TaskSideDetail)

        init?(shownIn panels: TaskSurfaceNavigationProjection.PanelState) {
            if TaskSurfaceNavigationProjection.browserKey(inTab: panels.trailingSurfaceID) != nil {
                self = .browser
            } else if panels.trailingSurfaceID == Self.sideChatTab {
                self = .sideChat
            } else {
                return nil
            }
        }

        static let sideChatTab = "sideChat"

        static func closingSideChat(
            in panels: TaskSurfaceNavigationProjection.PanelState
        ) -> TaskSurfaceNavigationProjection.PanelState {
            TaskSurfaceNavigationProjection.hidingTrailing(
                TaskSurfaceNavigationProjection.closingTrailingTab(sideChatTab, in: panels))
        }

        var isInWorkspace: Bool { self == .browser || self == .sideChat }

        var isDetail: Bool {
            if case .detail = self { true } else { false }
        }

        var word: String {
            switch self {
            case .review: "review"
            case .browser: "browser"
            case .files: "files"
            case .sideChat: "side chat"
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
    var sideChat: (@MainActor () -> SideChatPane?)?
    var makeDetail: (@MainActor (TaskSideDetail, Target, _ onClose: @escaping @MainActor () -> Void) -> (any TaskSideDetailPane)?)?
    private let host: RemoteHostModel?
    private let workspaces: TaskWorkspaceStore?
    private let log: QAEventLog
    var keepsRail: @MainActor () -> Bool = { false }
    var attachElement: @MainActor (UUID, BrowserComment) -> Void = { _, _ in }
    var taskTitle: @MainActor (UUID) -> String = { _ in "" }
    var lastTurn: @MainActor (UUID) -> ReviewLastTurn = { _ in .notOffered }
    var reviewNotes: @MainActor (UUID) -> DiffLinesView.Notes? = { _ in nil }
    var fileTasks: @MainActor (UUID) -> FileTaskServices? = { _ in nil }
    private var remoteReviews: [String: DiffReviewPreferences] = [:]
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
    private var workspaceReads = 0
    private var shownInWorkspace: Mode?
    private var isBrowserElsewhere = false
    private var placedElsewhere = false
    private(set) var state = State()

    @MainActor private enum Content {
        case review(DiffReviewPane)
        case files(WorkspaceFilesPane)
        case browser(BrowserPanel)
        case browserElsewhere(BrowserElsewherePane)
        case sideChat(SideChatPane)
        case detail(any TaskSideDetailPane)

        func stop() {
            switch self {
            case let .review(pane): pane.stop()
            case let .files(pane): pane.stop()
            case let .browser(panel): panel.stop()
            case .browserElsewhere: break
            case let .sideChat(pane): pane.show(nil)
            case let .detail(pane): pane.close()
            }
        }

        var element: UIElement {
            switch self {
            case let .review(pane): pane.view
            case let .files(pane): pane.view
            case let .browser(panel): panel.view
            case let .browserElsewhere(pane): pane.view
            case let .sideChat(pane): pane.view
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
        shownInWorkspace = nil
        followWorkspace()
        apply()
    }

    func toggle(_ mode: Mode) {
        guard let target, state.offered.contains(mode) else { return }
        let opens = state.mode != mode
        showInWorkspace(opens && mode.isInWorkspace ? mode : nil)
        behindDetail[target.key] = nil
        modes[target.key] = opens ? mode : nil
        log.write("side panel: \(opens ? mode.word : "closed")")
        apply()
        if opens { startSideChat() }
    }

    func openSideChat() {
        if state.mode == .sideChat { startSideChat() } else { toggle(.sideChat) }
    }

    private func startSideChat() {
        if case let .sideChat(pane) = content { pane.open() }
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
        followWorkspace()
        apply()
        if case let .browser(panel) = content { panel.takeKeyboard() }
    }

    func closeAll() {
        guard let target, state.mode != nil else { return }
        showInWorkspace(nil)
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
        if state.mode == .sideChat { endSideChat(target) } else if state.mode == .browser { showInWorkspace(nil) }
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

    private var localWorkspace: TaskWorkspaceState? {
        guard case let .local(id, _, _) = target else { return nil }
        return workspaces?.state(for: id)
    }

    private var browserWorkspace: TaskWorkspaceState? {
        localWorkspace.flatMap { $0.browserClient == nil ? nil : $0 }
    }

    private func showInWorkspace(_ mode: Mode?) {
        guard let workspace = localWorkspace, mode != nil || shownInWorkspace != nil else { return }
        let panels = workspace.panels
        let tab: String? = switch mode {
        case .sideChat: Mode.sideChatTab
        case .browser: TaskSurfaceNavigationProjection.latestBrowserTab(in: panels)
            ?? TaskSurfaceNavigationProjection.browserTabID(UUID())
        default: nil
        }
        workspace.setPanels(tab.map { TaskSurfaceNavigationProjection.showing($0, in: panels) }
            ?? TaskSurfaceNavigationProjection.hidingTrailing(panels))
        shownInWorkspace = mode
    }

    private func endSideChat(_ target: Target) {
        guard let workspace = localWorkspace else { return }
        shownInWorkspace = nil
        lastModes[target.key] = nil
        workspace.setPanels(Mode.closingSideChat(in: workspace.panels))
        log.write("side chat: closed")
    }

    private func followWorkspace() {
        workspaceReads += 1
        let read = workspaceReads
        guard let target, let workspace = localWorkspace else { return }
        let (shown, isElsewhere) = withObservationTracking {
            (Mode(shownIn: workspace.panels), workspace.isBrowserPoppedOut)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.workspaceReads == read else { return }
                self.followWorkspace()
                self.apply()
            }
        }
        shownInWorkspace = shown
        isBrowserElsewhere = isElsewhere
        let mode = modes[target.key]
        if mode?.isDetail == true {
            if shown != nil || behindDetail[target.key]?.isInWorkspace == true { behindDetail[target.key] = shown }
        } else if shown != nil || mode?.isInWorkspace == true {
            modes[target.key] = shown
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

    private var offeredHere: [Mode] {
        var offers: [Mode] = [.review]
        if browserWorkspace != nil { offers.append(.browser) }
        offers.append(.files)
        if sideChat != nil, localWorkspace != nil { offers.append(.sideChat) }
        return offers
    }

    private func apply() {
        let offered: [Mode] = switch target {
        case .local: offeredHere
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
        defer { if hadKeyboard, mode?.isInWorkspace != true { onLeave() } }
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
            content = .review(DiffReviewPane(source: .local(workspace: workspace, additionalRoots: roots),
                                             context: reviewContext(target), log: log, onClose: close))
        case let (.files, .local(id, workspace, _)):
            var openPage: (@MainActor (URL) -> Void)?
            if browserWorkspace != nil { openPage = { [weak self] in self?.openPage($0) } }
            content = .files(WorkspaceFilesPane(source: .local(workspace: workspace), log: log, openPage: openPage,
                                                fileTasks: fileTasks(id), onClose: close))
        case let (.browser, .local(id, _, _)):
            content = browserContent(id, onClose: close)
        case let (.sideChat, .local(id, _, _)):
            if let pane = sideChat?() {
                pane.onClose = close
                pane.show(id)
                content = .sideChat(pane)
            }
        case (.browser, .remote), (.sideChat, .remote):
            break
        case let (.detail(detail), target):
            content = makeDetail?(detail, target, close).map { .detail($0) }
        case let (.review, .remote(taskID)):
            content = host.map {
                .review(DiffReviewPane(source: .remote($0, taskID: taskID), context: reviewContext(target), log: log,
                                       onClose: close))
            }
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

    private func reviewContext(_ target: Target) -> DiffReviewPane.Context {
        guard case let .local(id, _, _) = target else {
            return DiffReviewPane.Context(review: remoteReviews[target.key] ?? DiffReviewPreferences(),
                                          keep: { [weak self] in self?.remoteReviews[target.key] = $0 })
        }
        let workspace = workspaces?.state(for: id)
        var openPage: (@MainActor (URL) -> Void)?
        if browserWorkspace != nil { openPage = { [weak self] in self?.openPage($0) } }
        return DiffReviewPane.Context(review: workspace?.review ?? DiffReviewPreferences(),
                                      keep: { workspace?.review = $0 },
                                      lastTurn: { [lastTurn] in lastTurn(id) },
                                      openFile: { [weak self] in self?.openFile($0) }, notes: reviewNotes(id),
                                      openPage: openPage, fileTasks: fileTasks(id))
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
