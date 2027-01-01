import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class TaskSidePanel {
    typealias Navigation = TaskSurfaceNavigationProjection

    enum Mode: Equatable {
        case review, browser, files, sideChat, terminal, launcher
        case file(String)
        case task(UUID)
        case detail(TaskSideDetail)

        static let sideChatTab = "sideChat"

        init?(tab id: String?) {
            switch id {
            case "diff": self = .review
            case "files": self = .files
            case Self.sideChatTab: self = .sideChat
            case Navigation.terminalID: self = .terminal
            case Navigation.launcherID: self = .launcher
            default:
                if let path = Navigation.filePath(inTab: id) {
                    self = .file(path)
                } else if Navigation.browserKey(inTab: id) != nil {
                    self = .browser
                } else if let task = id.flatMap(Navigation.taskID(inTab:)) {
                    self = .task(task)
                } else {
                    return nil
                }
            }
        }

        var isDetail: Bool {
            if case .detail = self { true } else { false }
        }

        var takesLong: Bool {
            switch self {
            case .file, .review: true
            default: false
            }
        }

        var word: String {
            switch self {
            case .review: "review"
            case .browser: "browser"
            case .files: "files"
            case .file: "file"
            case .task: "task"
            case .sideChat: "side chat"
            case .terminal: "terminal"
            case .launcher: "new tab"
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

    var view: Grid { frame.view }
    var onState: @MainActor () -> Void = {}
    var onLeave: @MainActor () -> Void = {}
    private var returnsToMessage = false
    var terminal: TaskTerminalPanel? {
        get { terminalPanel.flatMap { $0.isOffered ? $0 : nil } }
        set {
            terminalPanel = newValue
            newValue?.onState = { [weak self] in self?.apply() }
            newValue?.isBesidePanel = { [weak self] in self?.state.mode != nil }
        }
    }
    private var terminalPanel: TaskTerminalPanel?
    var sideChat: (@MainActor () -> SideChatPane?)?
    var tasks: SidePanelTasks?
    var isPaused = false {
        didSet { if isPaused != oldValue { placed?.setPaused(isPaused) } }
    }
    var isOnScreen = true {
        didSet { if isOnScreen != oldValue, case let .browser(panel) = placed { panel.isResting = !isOnScreen } }
    }
    private let dragOwner = UUID()
    var makeDetail: (@MainActor (TaskSideDetail, Target) -> (any TaskSideDetailPane)?)?
    private let host: RemoteHostModel?
    private let workspaces: TaskWorkspaceStore?
    private let log: QAEventLog
    var attachElement: @MainActor (UUID, BrowserComment) -> Void = { _, _ in }
    var taskTitle: @MainActor (UUID) -> String = { _ in "" }
    var lastTurn: @MainActor (UUID) -> ReviewLastTurn = { _ in .notOffered }
    var reviewChanged: @MainActor (UUID) -> Void = { _ in }
    var fileRewind: @MainActor (UUID) -> TaskFileRewindActions? = { _ in nil }
    var reviewNotes: @MainActor (UUID) -> DiffLinesView.Notes? = { _ in nil }
    var fileTasks: @MainActor (UUID) -> FileTaskServices? = { _ in nil }
    var codexChanges: @MainActor (UUID) -> (@MainActor () -> [CodexChangeHandoff])? = { _ in nil }
    private var remoteReviews: [String: DiffReviewPreferences] = [:]
    private let frame: SidePanelFrame
    private let strip = SidePanelStrip(.panel)
    private let addMenu = MenuFlyout()
    private var choiceKeyboard: KeyboardPromise?
    private let body = Grid()
    private let backRow = SidePanelParts.backRow()
    private let slot = Border()
    private let hostSizes = TaskWorkspaceSizeStore()
    private var hostLayouts: [String: TaskWorkspaceState] = [:]
    private var target: Target?
    private var offeredByHost: [Mode] = []
    private var hostPages = HostPages()
    private var pageReads = 0
    private var newPageKeyboard: KeyboardPromise?
    private var placed: Content?
    private var placing: Task<Void, Never>?
    private var content: Content? {
        placeNow()
        return placed
    }
    private var generation = 0
    private var workspaceReads = 0
    private var stripReads = 0
    private var isBrowserElsewhere = false
    private var placedElsewhere = false
    private var shownExpansion: Bool?
    private(set) var state = State()

    private struct HostPages: Equatable {
        var taskID: String?
        var tabs: [WorkSurfaceTab] = []
        var watched: String?
        var refusal: String?
    }

    @MainActor private enum Content {
        case review(DiffReviewPane)
        case files(WorkspaceFilesPane)
        case browser(BrowserPanel)
        case hostBrowser(RemoteBrowserPane)
        case browserElsewhere(BrowserElsewherePane)
        case sideChat(SideChatPane)
        case terminal(TaskTerminalPanel)
        case launcher(SidePanelLauncherPane)
        case task(SidePanelTaskPane)
        case detail(any TaskSideDetailPane)

        func stop() {
            switch self {
            case let .review(pane): pane.stop()
            case let .files(pane): pane.stop()
            case let .browser(panel): panel.stop()
            case let .hostBrowser(pane): pane.stop()
            case .browserElsewhere, .terminal: break
            case let .sideChat(pane): pane.show(nil)
            case let .launcher(pane): pane.stop()
            case let .task(pane): pane.show(nil)
            case let .detail(pane): pane.close()
            }
        }

        func setPaused(_ paused: Bool) {
            if case let .detail(pane) = self { pane.setPaused(paused) }
        }

        var actions: [FrameworkElement] {
            switch self {
            case let .review(pane): pane.headerActions
            case let .files(pane): pane.headerActions
            case let .task(pane): pane.headerActions
            case let .detail(pane): pane.headerActions
            case let .hostBrowser(pane): pane.headerActions
            case let .browser(panel): panel.headerActions
            case .browserElsewhere, .sideChat, .terminal, .launcher: []
            }
        }

        var element: UIElement {
            switch self {
            case let .review(pane): pane.view
            case let .files(pane): pane.view
            case let .browser(panel): panel.view
            case let .hostBrowser(pane): pane.view
            case let .browserElsewhere(pane): pane.view
            case let .sideChat(pane): pane.view
            case let .terminal(panel): panel.sideView
            case let .launcher(pane): pane.view
            case let .task(pane): pane.view
            case let .detail(pane): pane.view
            }
        }
    }

    init(conversation: FrameworkElement, host: RemoteHostModel? = nil, workspaces: TaskWorkspaceStore? = nil, log: QAEventLog) {
        self.host = host
        self.workspaces = workspaces
        self.log = log
        frame = SidePanelFrame(beside: conversation)
        frame.preferences = { [weak self] in self?.preferences ?? TaskWorkspacePreferences() }
        frame.keep = { [weak self] in self?.preferences = $0 }
        frame.onClose = { [weak self] in self?.closeAll() }
        frame.onEnter = { [weak self] in self?.strip.focusShown() }
        frame.onPlace = { [weak self] in self?.backRow.view.visibility = $0 == .inPlace ? .visible : .collapsed }
        for (row, part) in ([backRow.view, strip.view, slot] as [FrameworkElement]).enumerated() {
            let definition = RowDefinition()
            definition.height = row == 2 ? SidebarStyle.star : SidebarStyle.auto
            body.rowDefinitions.append(definition)
            try? Grid.setRow(part, Int32(row))
            body.children.append(part)
        }
        backRow.button.click.addHandler { [weak self] _, _ in self?.closeAll() }
        strip.closePanel = { [weak self] in self?.closeAll() }
        WindowsShortcutPreferences.follow { [weak self] in
            guard let self else { return false }
            self.strip.describeEnd(WindowsShortcut.toggleSidePanel.named(L10n.string("Hide side panel")))
            return true
        }
        strip.toggleExpansion = { [weak self] in self?.toggleExpansion() }
        strip.perform = { [weak self] action, id in self?.perform(action, on: id) }
        addMenu.opening.addHandler { [weak self] _, _ in
            self?.fillAddMenu()
            self?.findNewRepository()
        }
        addMenu.closed.addHandler { [weak self] _, _ in
            Task { @MainActor in self?.giveChoiceKeyboard() }
        }
        strip.offer(addMenu)
    }

    func offerDrags(_ drag: TaskDrag) {
        strip.offer(drag, owner: dragOwner)
        drag.add(.init(
            tabs: { [weak self] root in self.flatMap { $0.state.mode == nil ? nil : $0.strip.dropStrip(in: root) } },
            move: { [weak self] in self?.moveTab($0, before: $1) },
            close: { [weak self] in self?.closeTabs([$0]) }), of: dragOwner)
    }

    private func moveTab(_ id: String, before: String?) {
        guard panels.trailingTabs.contains(id) else { return }
        panels = Navigation.movingTab(id, before: before, in: panels)
        select(id)
    }

    var keepsRail: @MainActor () -> Bool {
        get { frame.keepsRail }
        set { frame.keepsRail = newValue }
    }

    var onCover: @MainActor (Double) -> Void {
        get { frame.onCover }
        set { frame.onCover = newValue }
    }

    var isDragged: Bool { frame.isDragged }

    var onDragEnd: @MainActor () -> Void {
        get { frame.onDragEnd }
        set { frame.onDragEnd = newValue }
    }

    var wouldCoverTyping: Bool { state.mode == nil && frame.wouldCoverTyping }

    func fit() {
        frame.fit()
    }

    func takePage() {
        if case let .browser(panel) = placed { panel.takePage() }
    }

    func show(_ target: Target?) {
        guard target != self.target else { return }
        self.target = target
        if case .remote = target { followHost() } else { generation += 1 }
        newPageKeyboard = nil
        followHostPages()
        followWorkspace()
        apply()
        listHostPages()
    }

    private var panels: Navigation.PanelState {
        get { layout?.panels ?? Navigation.PanelState() }
        set { layout?.setPanels(newValue) }
    }

    private var layout: TaskWorkspaceState? {
        guard case let .remote(taskID) = target else { return localWorkspace }
        return hostLayout(taskID)
    }

    func hostLayout(_ taskID: String) -> TaskWorkspaceState {
        if let layout = hostLayouts[taskID] { return layout }
        let layout = TaskWorkspaceState(sizes: hostSizes)
        hostLayouts[taskID] = layout
        return layout
    }

    func toggle(_ mode: Mode) {
        guard state.offered.contains(mode) else { return }
        if state.mode == mode { closeAll() } else { show(mode) }
    }

    private func show(_ mode: Mode) {
        if mode == .browser, hostTaskID != nil {
            if let latest = Navigation.latestBrowserTab(in: panels) { select(latest) } else { openHostPage() }
            return
        }
        let tab: String? = switch mode {
        case .review: "diff"
        case .files: "files"
        case .sideChat: Mode.sideChatTab
        case .terminal: Navigation.terminalID
        case .launcher: Navigation.launcherID
        case .browser: Navigation.latestBrowserTab(in: panels) ?? Navigation.browserTabID(UUID())
        case let .file(path): Navigation.fileTabID(path)
        case let .task(id): Navigation.taskTabID(id)
        case .detail: nil
        }
        if let tab { select(tab) }
        if mode == .sideChat { startSideChat() }
    }

    private func select(_ id: String) {
        panels = Navigation.showing(id, in: panels)
        endDetail()
        apply()
        log.write("side panel: \(state.mode?.word ?? "closed")")
        switch content {
        case let .task(pane): pane.takeKeyboard()
        case let .terminal(panel): panel.shownInSidePanel()
        case let .browser(panel): panel.takeNewAddress()
        default: break
        }
    }

    func canOpenTask(_ id: UUID) -> Bool {
        panelTask(id) != nil
    }

    func openTask(_ id: UUID) {
        guard canOpenTask(id) else { return WindowsBeep.refuse() }
        select(Navigation.taskTabID(id))
    }

    private func panelTask(_ id: UUID) -> SessionRecord? {
        guard case let .local(owner, _, _) = target, owner != id, localWorkspace != nil else { return nil }
        return tasks?.record(id)
    }

    func openSideChat() {
        if state.mode == .sideChat { startSideChat() } else { toggle(.sideChat) }
    }

    private func startSideChat() {
        if case let .sideChat(pane) = content { pane.open() }
    }

    func toggle() {
        guard target != nil, !state.offered.isEmpty else { return }
        guard state.mode == nil else { return closeAll() }
        select(Self.reopenedTab(in: panels) { mode(of: $0) != nil })
        if case let .launcher(pane) = content { _ = pane.focus() }
        listHostPages()
    }

    nonisolated static func reopenedTab(in panels: Navigation.PanelState, canShow: (String) -> Bool) -> String {
        var panels = panels
        panels.trailingTabs.removeAll { !canShow($0) }
        return Navigation.reopenedTrailingTab(in: panels)
    }

    func openFile(_ url: URL) {
        guard case let .local(_, folder, _) = target else { return }
        let asked = target, keyboard = WindowKeyboard.promise()
        fileOpening?.cancel()
        fileOpening = WorkspaceFilePlace.find(url, in: folder) { [weak self] place in
            guard let self, self.target == asked else { return }
            self.openFile(url, at: place, in: folder, keyboard)
        }
    }

    private func openFile(_ url: URL, at place: WorkspaceFilePlace, in folder: URL, _ keyboard: KeyboardPromise) {
        guard let workspace = localWorkspace else { return }
        if case let .folder(shown) = place {
            WindowsFileExplorer.open(shown)
            return
        }
        LocalRefusals.shared.clear(.opening)
        guard workspace.openFileTab(place, in: folder) else {
            log.write("files: not opened \(QAEventLog.masked(url.lastPathComponent))")
            return WindowsBeep.refuse(place, of: url)
        }
        log.write("files: opening \(QAEventLog.masked(url.lastPathComponent))")
        endDetail()
        apply()
        if case let .files(pane) = content { pane.takeKeyboard(keyboard) }
    }

    func openHostFile(_ location: WorkspaceFileLocation) {
        guard case let .remote(taskID) = target, let host, host.offersTaskFiles else { return WindowsBeep.refuse() }
        guard state.offered.contains(.files) else {
            log.write("files: opening a copy of \(QAEventLog.masked(URL(filePath: location.relativePath).lastPathComponent))")
            return host.openCopy(of: location.relativePath, taskID: taskID, in: .itsApp, doors: .thisPC)
        }
        show(.files)
        guard case let .files(pane) = content else { return }
        pane.open(location)
        pane.takeKeyboard()
    }

    private var filesPane: WorkspaceFilesPane? {
        if case let .files(pane) = content { pane } else { nil }
    }

    var saveFile: (@MainActor () -> Void)? {
        guard let pane = filesPane, pane.canSave else { return nil }
        return { pane.save() }
    }

    var closeFile: (@MainActor () -> Void)? {
        guard frame.hasKeyboard, case .file = state.mode, let id = panels.trailingSurfaceID else { return nil }
        return { [weak self] in self?.closeTabs([id]) }
    }

    func openFind() -> Bool {
        if let filesPane { return filesPane.openFind() }
        guard frame.isSearched else { return false }
        let isOpen = switch content {
        case let .sideChat(pane): pane.beside.openFind()
        case let .task(pane): pane.beside.openFind()
        case let .detail(pane): pane.searched?.openFind() ?? false
        default: false
        }
        return isOpen || frame.hidesConversation
    }

    func findNext(backward: Bool) -> Bool {
        if let filesPane { return filesPane.findNext(backward: backward) }
        guard frame.isSearched else { return false }
        let searched: ConversationTimeline? = switch content {
        case let .sideChat(pane): pane.beside.searched
        case let .task(pane): pane.beside.searched
        case let .detail(pane): pane.searched
        default: nil
        }
        guard let searched, searched.isSearchable else { return frame.hidesConversation }
        _ = searched.findNext(backward: backward)
        return true
    }

    func openHostChanges(_ path: String) {
        guard case let .remote(taskID) = target, let host, state.offered.contains(.review) else { return WindowsBeep.refuse() }
        show(.review)
        guard case let .review(pane) = content else { return }
        pane.select(path)
        Task { [weak pane] in
            let reader = RemoteGitDiffReading(model: host, taskID: taskID)
            guard let found = try? await RemoteReviewFileTarget.read(path: path, reader: reader) else { return }
            pane?.select(found.path, insteadOf: path, in: URL(filePath: found.repository))
        }
    }

    private var hostTaskID: String? {
        if case let .remote(taskID) = target { taskID } else { nil }
    }

    private func openHostPage() {
        guard let taskID = hostTaskID, let host else { return WindowsBeep.refuse() }
        guard host.browser.canControlTabs else {
            host.commandError = L10n.format("Update Yardlet on %@ to open addresses in its browser.", host.name)
            return
        }
        newPageKeyboard = WindowKeyboard.promise()
        host.browser.refusal = nil
        host.browser.newSurfaceTab(taskID: taskID)
    }

    private func listHostPages() {
        guard let taskID = hostTaskID, let shown = panels.trailingSurfaceID, Navigation.browserKey(inTab: shown) == nil else { return }
        host?.browser.listTabs(of: taskID)
    }

    private func followHostPages() {
        pageReads += 1
        let read = pageReads
        guard let host, let taskID = hostTaskID else { return hostPages = HostPages() }
        let before = hostPages
        hostPages = withObservationTracking {
            HostPages(taskID: taskID, tabs: host.browser.surfaceTabs(for: taskID), watched: host.browser.watchedSurface(in: taskID),
                      refusal: host.browser.taskID == taskID ? host.browser.refusal : nil)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.pageReads == read else { return }
                self.followHostPages()
                self.apply()
            }
        }
        if hostPages.taskID != before.taskID || hostPages.tabs.map(\.id) != before.tabs.map(\.id) {
            let next = host.browser.panels(panels, holdingTabsOf: taskID)
            if next != panels { panels = next }
        }
        if let refusal = hostPages.refusal, refusal != before.refusal {
            newPageKeyboard = nil
            if state.mode != .browser { host.commandError = refusal }
        }
        guard let watched = hostPages.watched, watched != before.watched, panels.trailingSurfaceID != watched else { return }
        panels = Navigation.showing(watched, in: panels)
        endDetail()
        log.write("side panel: browser of \(QAEventLog.masked(host.name))")
    }

    func perform(_ command: BrowserPanelCommand) {
        let pages = panels.trailingTabs.filter { Navigation.browserKey(inTab: $0) != nil }
        guard let taskID = hostTaskID, let shown = panels.trailingSurfaceID, let index = pages.firstIndex(of: shown) else { return }
        switch command {
        case .newTab: openHostPage()
        case .closeTab: host?.browser.closeSurfaceTab(shown, taskID: taskID)
        case .nextTab: select(pages[(index + 1) % pages.count])
        case .previousTab: select(pages[(index + pages.count - 1) % pages.count])
        case let .selectTab(number):
            let wanted = number == 9 ? pages.count - 1 : number - 1
            if pages.indices.contains(wanted) { select(pages[wanted]) }
        default: break
        }
    }

    func openPage(_ url: URL) {
        showPage(url) { $0.openBrowserPage(url) }
    }

    func openServer(_ server: TaskServerPort) {
        showPage(server.url) { $0.showServer(server) }
    }

    private func showPage(_ url: URL, in open: (TaskWorkspaceState) -> Bool) {
        if !AppBrowser.isAvailable, WindowsBrowser.openLink(url) { return }
        guard let workspace = browserWorkspace, open(workspace) else {
            WindowsBrowser.openLink(url)
            return
        }
        showedPage()
    }

    private func showedPage() {
        endDetail()
        apply()
        if case let .browser(panel) = content { panel.takeKeyboard() }
    }

    func closeAll() {
        guard target != nil, state.mode != nil else { return }
        panels = Navigation.hidingTrailing(panels)
        endDetail()
        log.write("side panel: closed")
        apply()
    }

    func open(_ detail: TaskSideDetail) {
        guard let layout, makeDetail != nil else { return }
        layout.showSideDetail(detail)
        log.write("side panel: \(Mode.detail(detail).word)")
        apply()
    }

    func close() {
        guard state.mode?.isDetail == true else { return closeAll() }
        closeTabs([TaskPanelDetail.surfaceID])
    }

    func returnToConversation() {
        returnsToMessage = true
        defer { returnsToMessage = false }
        if terminal?.isShown == true { terminal?.toggle() }
        closeAll()
    }

    func closeForMessage() {
        returnsToMessage = true
        defer { returnsToMessage = false }
        closeAll()
    }

    func takesKeyboard(after change: () -> Void, toMessage: Bool = false, orElse leave: (() -> Void)? = nil) {
        let before = state.mode
        change()
        guard state.mode == nil || state.mode != before else { return }
        if toMessage || !focusShown() { (leave ?? onLeave)() }
    }

    func leaveKeyboard() {
        if !focusShown(movesInside: false) { onLeave() }
    }

    func focusShown(movesInside: Bool = true) -> Bool {
        guard !returnsToMessage else { return false }
        if mode(of: panels.trailingSurfaceID) != state.mode { apply() }
        guard state.mode != nil else {
            guard TaskFocusTarget.visibleContent(in: panels) == .terminal, let terminal, terminal.isShown else { return false }
            terminal.focus()
            return true
        }
        if !movesInside, hasKeyboard { return true }
        try? view.updateLayout()
        if !focusContent() { strip.focusShown() }
        return true
    }

    private func focusContent() -> Bool {
        switch content {
        case let .review(pane): return pane.takeKeyboard()
        case let .files(pane): pane.takeListKeyboard()
        case let .browser(panel): panel.focusAddress()
        case let .hostBrowser(pane): return pane.takeAddress()
        case let .sideChat(pane): pane.takeKeyboard()
        case let .terminal(panel): panel.focus()
        case let .launcher(pane): return pane.focus()
        case let .task(pane): pane.takeKeyboard()
        case .browserElsewhere, .detail, nil: return false
        }
        return true
    }

    private func endDetail() {
        if layout?.sideDetail != nil { layout?.closePanelDetail() }
    }

    private func closeTabs(_ ids: [String]) {
        guard target != nil else { return }
        DraftTyping.keepAll()
        let isHost = hostTaskID != nil
        if let host, let taskID = hostTaskID {
            host.browser.closeSurfaceTabs(ids, taskID: taskID) { [weak host] in host?.commandError = $0 }
        }
        let tabs = ids.filter { $0 != TaskPanelDetail.surfaceID && !(isHost && Navigation.browserKey(inTab: $0) != nil) }
        if !tabs.isEmpty {
            if tabs.contains(Mode.sideChatTab) { log.write("side chat: closed") }
            if tabs.contains(Navigation.terminalID) { terminal?.willLeaveSidePanel() }
            if let workspace = localWorkspace {
                workspace.closeSidePanelTabs(tabs)
            } else {
                panels = Navigation.closingTrailingTabs(tabs, in: panels)
            }
        }
        if ids.contains(TaskPanelDetail.surfaceID) { layout?.closePanelDetail() }
        apply()
    }

    func forgetAll() {
        hostLayouts = [:]
        remoteReviews = [:]
        show(nil)
    }

    private var localWorkspace: TaskWorkspaceState? {
        guard case let .local(id, _, _) = target else { return nil }
        return workspaces?.state(for: id)
    }

    private var browserWorkspace: TaskWorkspaceState? {
        localWorkspace.flatMap { $0.browserClient == nil ? nil : $0 }
    }

    private func followWorkspace() {
        workspaceReads += 1
        let read = workspaceReads
        guard let workspace = layout else { return }
        isBrowserElsewhere = withObservationTracking {
            _ = workspace.panels
            _ = workspace.sideDetail
            _ = workspace.hasRepository
            _ = workspace.isPanelExpanded
            return workspace.isBrowserPoppedOut
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.workspaceReads == read else { return }
                self.followWorkspace()
                self.apply()
            }
        }
    }

    private func followHost() {
        generation += 1
        let current = generation
        guard let host else { return }
        offeredByHost = withObservationTracking {
            let capabilities = DesktopHostCapabilities.remote(host)
            return (capabilities.offersReviewPanel ? [Mode.review] : []) + (capabilities.offersBrowserPanel ? [.browser] : [])
                + (capabilities.offersFilesPanel ? [.files] : [])
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.followHost()
                self.apply()
            }
        }
    }

    private var isHome: Bool {
        if case .local(TaskWorkspaceStore.draftID, _, _) = target { true } else { false }
    }

    private var offeredHere: [Mode] {
        var offers: [Mode] = isHome ? [] : [.review]
        if browserWorkspace != nil { offers.append(.browser) }
        offers.append(.files)
        if sideChat != nil, localWorkspace != nil { offers.append(.sideChat) }
        return offers
    }

    private func mode(of id: String?) -> Mode? {
        if id == TaskPanelDetail.surfaceID { return layout?.sideDetail.map(Mode.detail) }
        guard let mode = Mode(tab: id) else { return nil }
        return switch mode {
        case .detail: mode
        case .launcher: offered.isEmpty ? nil : mode
        case .file: localWorkspace == nil ? nil : mode
        case let .task(task): canOpenTask(task) ? mode : nil
        case .terminal: terminal == nil ? nil : mode
        default: offered.contains(mode) ? mode : nil
        }
    }

    private var offered: [Mode] {
        switch target {
        case .local: offeredHere
        case .remote: offeredByHost
        case nil: []
        }
    }

    private func apply() {
        if localWorkspace != nil, let gone = tasks?.goneTab(in: panels) { return closeTabs([gone]) }
        let wanted = mode(of: panels.trailingSurfaceID)
        let next = State(offered: offered, mode: wanted, isTerminalShown: target == nil ? nil : terminal?.isShown)
        let opens = state.mode == nil && next.mode != nil
        let changedContent = next.mode != state.mode || placedTarget != target
            || next.mode == .browser && placedElsewhere != isBrowserElsewhere
        let changed = next != state
        let movesKeyboard = changedContent && next.mode != nil && placedTarget == target && hasKeyboard
        state = next
        if changedContent { place(next.mode) }
        showHostPage()
        if next.mode == nil, preferences.isExpanded { preferences.isExpanded = false }
        showExpansion()
        followStrip()
        if movesKeyboard { strip.focusShown() }
        if opens { findRepository() }
        if changed { onState() }
    }

    private func showHostPage() {
        guard case let .hostBrowser(pane) = placed, let shown = panels.trailingSurfaceID else { return }
        pane.show(shown)
        guard let newPageKeyboard, hostPages.watched == shown, let tab = host?.browser.watchedTab else { return }
        self.newPageKeyboard = nil
        if BrowserTabAddress.isBlank(tab.url),
           WindowKeyboard.keeps(newPageKeyboard, in: view, later: { [weak pane] in
               if WindowKeyboard.holds(newPageKeyboard) { pane?.takeKeyboard() }
           }) { pane.takeKeyboard() }
    }

    private var hasKeyboard: Bool {
        if case let .browser(panel) = placed, panel.hasPageKeyboard || panel.hasControlKeyboard { return true }
        return frame.hasKeyboard
    }

    private func toggleExpansion() {
        preferences.isExpanded.toggle()
        log.write("side panel: \(preferences.isExpanded ? "expanded" : "beside the conversation")")
        showExpansion()
    }

    private func showExpansion() {
        let isExpanded = preferences.isExpanded
        guard state.mode != nil, isExpanded != shownExpansion else { return }
        shownExpansion = isExpanded
        strip.show(isExpanded: isExpanded)
        frame.fit()
    }

    private func findNewRepository() {
        guard localWorkspace?.hasRepository == false else { return }
        findRepository { [weak self] in
            guard let self, self.addMenu.isOpen, let review = self.choices.first(where: { $0.id == "diff" }) else { return }
            self.addMenu.items.append(self.addItem(review))
            DesignMenus.dress(self.addMenu, of: .titleBar)
        }
    }

    private func findRepository(found: (@MainActor () -> Void)? = nil) {
        guard !isHome, case let .local(_, folder, roots) = target, let workspace = localWorkspace else { return }
        Task { [weak workspace] in
            let git = GitDiffService()
            guard let repositories = try? await git.repositories(containing: [folder] + roots) else { return }
            var offersReview = !repositories.isEmpty
            if !offersReview {
                do {
                    _ = try await git.repositoryRoot(workspaceURL: folder)
                } catch GitDiffServiceError.anotherOwner, GitDiffServiceError.gitMissing {
                    offersReview = true
                } catch {}
            }
            workspace?.hasRepository = offersReview
            if offersReview { found?() }
        }
    }

    private func followStrip() {
        stripReads += 1
        let read = stripReads
        guard state.mode != nil else { return }
        let items = withObservationTracking {
            stripItems()
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.stripReads == read else { return }
                if self.mode(of: self.panels.trailingSurfaceID) == self.state.mode { self.followStrip() } else { self.apply() }
            }
        }
        strip.show(items)
    }

    private func stripItems() -> [SidePanelStrip.Item] {
        let panels = panels, workspace = localWorkspace, shown = panels.trailingSurfaceID
        let paths = workspace?.openFilePaths ?? []
        let pages = Dictionary(hostPages.tabs.map { ($0.id, $0) }) { first, _ in first }
        var items = panels.trailingTabs.compactMap { id -> SidePanelStrip.Item? in
            guard let mode = mode(of: id) else { return nil }
            if case let .task(task) = mode {
                return panelTask(task).map { .init(tab: TaskSidePanelTabs.taskTab($0), isShown: id == shown) }
            }
            if let page = pages[id] { return .init(tab: page, isShown: id == shown) }
            if let workspace, let page = BrowserTabCommands.item(id, isShown: id == shown, in: workspace) { return page }
            return TaskSidePanelTabs.tab(id, filePaths: paths, browserTabs: nil, simulator: nil, fileSymbol: { _ in "doc.text" })
                .map { SidePanelStrip.Item(tab: $0, isShown: id == shown) }
        }
        switch state.mode {
        case let .detail(detail):
            items.append(.init(tab: WorkSurfaceTab(id: TaskPanelDetail.surfaceID, title: detail.title, systemName: detail.symbol),
                               isShown: true))
        case .launcher:
            items.append(.init(tab: WorkSurfaceTab(id: Navigation.launcherID, title: L10n.string("New tab"), systemName: "plus"),
                               isShown: true))
        default: break
        }
        return items
    }

    private func perform(_ action: SidePanelStrip.Action, on id: String) {
        switch action {
        case .show:
            if id != panels.trailingSurfaceID { select(id) }
            takeChoiceKeyboard()
        case .close: closeTabs([id])
        case .closeOthers: closeTabs(Navigation.otherTabs(than: id, in: panels))
        case .closeToTheRight: closeTabs(Navigation.tabs(rightOf: id, in: panels))
        case let .page(action, key):
            guard let workspace = browserWorkspace else { return }
            guard BrowserTabCommands.perform(action, on: key, in: workspace) else { return refuseTab() }
            if action == .newToTheRight || action == .duplicate { showedPage() }
        case .rename, .restart: break
        }
    }

    private func refuseTab() {
        if case let .browser(panel) = content { panel.refuseTab() } else { WindowsBeep.refuse() }
    }

    private var choices: [WorkSurfaceTab] {
        var offersReview = localWorkspace?.hasRepository
        if offersReview == false, case let .local(id, _, _) = target, lastTurn(id).diff != nil { offersReview = true }
        let offered = offered
        let choices = TaskSidePanelTabs.choices(canOpenSideChat: offered.contains(.sideChat), offersReview: offersReview,
                                                offersSimulator: false) { id in
            switch id {
            case "diff": WindowsShortcut.surfaceReview.keys
            case "terminal": WindowsShortcut.toggleTerminal.keys
            case "browser": WindowsShortcut.surfaceBrowser.keys
            default: nil
            }
        }
        return choices.filter { choice in
            switch choice.id {
            case "diff": offered.contains(.review)
            case "terminal": terminal != nil
            case "browser": offered.contains(.browser) && (hostTaskID == nil || host?.browser.canControlTabs == true)
            case "files": offered.contains(.files)
            default: choice.isAvailable
            }
        }
    }

    private func openChoice(_ id: String) {
        switch id {
        case "terminal":
            if state.mode == .launcher, TerminalLocation.current() == .bottom { closeTabs([Navigation.launcherID]) }
            if terminal?.isShown == false { terminal?.toggle() } else { terminal?.focus() }
        case "browser" where hostTaskID != nil:
            if state.mode == .launcher { closeTabs([Navigation.launcherID]) }
            openHostPage()
        case "browser":
            guard browserWorkspace?.openBrowserTab() != nil else { return refuseTab() }
            showedPage()
        case Mode.sideChatTab:
            show(.sideChat)
            takeChoiceKeyboard()
        default:
            select(id)
            takeChoiceKeyboard()
        }
    }

    private func takeChoiceKeyboard() {
        choiceKeyboard = WindowKeyboard.promise()
        giveChoiceKeyboard()
    }

    private func giveChoiceKeyboard() {
        guard !addMenu.isOpen, WindowKeyboard.keeps(choiceKeyboard, in: view, later: { [weak self] in
            self?.giveChoiceKeyboard()
        }) else { return }
        switch content {
        case .browser, .hostBrowser, .browserElsewhere, .terminal, .detail, nil: return
        case .review, .files, .sideChat, .launcher, .task: break
        }
        try? view.updateLayout()
        _ = focusContent()
    }

    private func addItem(_ choice: WorkSurfaceTab) -> MenuFlyoutItem {
        let item = TaskActions.item(choice.title) { [weak self] in self?.openChoice(choice.id) }
        let icon = FontIcon()
        icon.glyph = SidePanelTabGlyphs.glyph(choice.systemName)
        item.icon = icon
        return item
    }

    private func fillAddMenu() {
        defer { DesignMenus.dress(addMenu, of: .titleBar) }
        addMenu.items.clear()
        for choice in choices { addMenu.items.append(addItem(choice)) }
        let tasks = taskChoices(limit: SidePanelLauncherList.menuCount)
        guard !tasks.isEmpty else { return }
        let submenu = MenuFlyoutSubItem()
        submenu.text = L10n.string("Tasks")
        for task in tasks {
            let item = TaskActions.item(task.title) { [weak self] in self?.openChoice(task.id) }
            item.icon = task.harness.flatMap { HarnessIcon.element(for: $0, size: 16) }
            submenu.items.append(item)
        }
        submenu.items.append(MenuFlyoutSeparator())
        submenu.items.append(TaskActions.item(L10n.string("All Tasks…")) { [weak self] in self?.showAllTasks() })
        addMenu.items.append(MenuFlyoutSeparator())
        addMenu.items.append(submenu)
    }

    private func showAllTasks() {
        openChoice(Navigation.launcherID)
        Task { @MainActor [weak self] in
            if case let .launcher(pane) = self?.content { pane.focus() }
        }
    }

    private func taskChoices(limit: Int? = nil) -> [WorkSurfaceTab] {
        guard case let .local(id, _, _) = target, localWorkspace != nil else { return [] }
        return tasks?.tabs(besides: id, limit: limit) ?? []
    }

    private func launcher() -> SidePanelLauncherPane {
        SidePanelLauncherPane(read: { [weak self] in
            guard let self else { return .init() }
            _ = ShownPreferences.shared.suggestsPages
            let workspace = self.browserWorkspace
            let pages = workspace.map {
                TaskSidePanelTabs.visitedPageTabs($0.browserTabs, icons: $0.browserClient?.addressHistory,
                                                  limit: SidePanelLauncherList.pageCount)
            }
            return .init(choices: self.choices, pages: pages ?? [], tasks: self.taskChoices())
        }, open: { [weak self] in self?.openChoice($0) }, openPage: { [weak self] address in
            guard let url = URL(string: address) else { return }
            self?.openPage(url)
        }, removePage: { [weak self] in self?.localWorkspace?.browserTabs.removeVisited($0) })
    }

    var windowHandle: @MainActor () -> UInt64 = { 0 }
    var isInFront: @MainActor () -> Bool = { true }
    private var placedTarget: Target?
    private var fileOpening: Task<Void, Never>?
    private var fileReading: Task<Void, Never>?

    private func place(_ mode: Mode?) {
        let hadKeyboard = frame.hasKeyboard, staysInTask = placedTarget == target
        defer { if hadKeyboard, mode == nil { if staysInTask { leaveKeyboard() } else if !WindowKeyboard.isLeftAlone(windowHandle()) { onLeave() } } }
        placed?.stop()
        placed = nil
        placing?.cancel()
        placing = nil
        fileReading?.cancel()
        fileReading = nil
        slot.child = nil
        strip.show(actions: [])
        strip.show(status: nil)
        placedTarget = target
        placedElsewhere = isBrowserElsewhere
        guard let mode, let target else { return frame.show(nil) }
        guard staysInTask || !mode.takesLong else {
            if !frame.isShown { frame.show(body) }
            placing = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(8))
                if !Task.isCancelled { self?.placeNow() }
            }
            return
        }
        fill(with: mode, of: target)
    }

    private func placeNow() {
        guard let placing else { return }
        placing.cancel()
        self.placing = nil
        if let mode = state.mode, let target { fill(with: mode, of: target) }
    }

    private func fill(with mode: Mode, of target: Target) {
        var content: Content?
        switch (mode, target) {
        case let (.review, .local(_, workspace, roots)):
            content = reviewContent(.local(workspace: workspace, additionalRoots: roots), of: target)
        case let (.files, .local(_, folder, _)):
            guard let files = localWorkspace?.files else { break }
            let source = WorkspaceFilesPane.Source.explorer(workspace: folder, files) { [weak self] in self?.openFile($0) }
            content = .files(WorkspaceFilesPane(source: source, log: log, openPage: pageOpener))
        case let (.file(path), .local(id, folder, _)):
            guard let reader = reader(of: path, in: folder) else { break }
            let source = WorkspaceFilesPane.Source.file(workspace: folder, reader, open: { [weak self] in self?.openFile($0) },
                                                        list: { [weak self] in self?.select("files") })
            content = .files(WorkspaceFilesPane(source: source, log: log, openPage: pageOpener, fileTasks: fileTasks(id)))
        case let (.browser, .local(id, _, _)):
            content = browserContent(id)
        case (.launcher, _):
            content = .launcher(launcher())
        case let (.sideChat, .local(id, _, _)):
            if let pane = sideChat?() {
                pane.show(id)
                content = .sideChat(pane)
            }
        case (.terminal, _):
            content = terminal.map { .terminal($0) }
        case let (.task(id), .local):
            if let pane = tasks?.pane() {
                pane.show(id)
                content = .task(pane)
            }
        case let (.browser, .remote(taskID)):
            content = host.map { .hostBrowser(RemoteBrowserPane(model: $0, taskID: taskID, log: log)) }
        case (.sideChat, .remote), (.file, .remote), (.task, .remote):
            break
        case let (.detail(detail), target):
            content = makeDetail?(detail, target).map { .detail($0) }
        case let (.review, .remote(taskID)):
            content = host.map { reviewContent(.remote($0, taskID: taskID), of: target) }
        case let (.files, .remote(taskID)):
            content = host.map { .files(WorkspaceFilesPane(source: .remote($0, taskID: taskID), log: log)) }
        }
        placed = content
        if isPaused { content?.setPaused(true) }
        strip.show(actions: content?.actions ?? [])
        slot.child = content?.element ?? (fileReading == nil ? nil : FilePreviews.loading())
        if !frame.isShown { frame.show(body) }
        if case let .browser(panel) = content {
            panel.windowHandle = windowHandle
            panel.isResting = !isOnScreen
            panel.start()
        } else if case let .hostBrowser(pane) = content {
            pane.windowHandle = windowHandle
            pane.performOnTabs = { [weak self] in self?.perform($0) }
            pane.start()
        }
    }

    private func reader(of path: String, in folder: URL) -> WorkspaceFilesState? {
        guard let tabs = localWorkspace?.fileTabs else { return nil }
        let url = WorkspaceFileLocation.url(for: path, in: folder), asked = target
        guard !tabs.hasReader(for: path, in: folder), !WorkspaceFilePlace.isQuick(url, in: folder) else {
            return tabs.reader(for: path, in: folder)
        }
        fileReading = Task { [weak self] in
            let place = await WorkspaceFilePlace.read(url, in: folder)
            guard let self, !Task.isCancelled, self.target == asked, self.state.mode == .file(path) else { return }
            _ = tabs.reader(for: path, at: place, in: folder)
            self.place(.file(path))
        }
        return nil
    }

    private func reviewContext(_ target: Target) -> DiffReviewPane.Context {
        guard case let .local(id, _, _) = target else {
            return DiffReviewPane.Context(review: remoteReviews[target.key] ?? DiffReviewPreferences(),
                                          keep: { [weak self] in self?.remoteReviews[target.key] = $0 },
                                          openHostFile: hostFileOpener)
        }
        let workspace = workspaces?.state(for: id), pane = Foundation.UUID()
        return DiffReviewPane.Context(review: workspace?.review ?? DiffReviewPreferences(),
                                      keep: { if workspace?.review != $0 { workspace?.review = $0 } },
                                      kept: { workspace?.review },
                                      lastTurn: { [lastTurn] in lastTurn(id) },
                                      openFile: { [weak self] in self?.openFile($0) }, notes: reviewNotes(id),
                                      openPage: pageOpener, changed: { [reviewChanged] in reviewChanged(id) },
                                      fileRewind: { [fileRewind] in fileRewind(id) },
                                      fileTasks: fileTasks(id), codexChanges: codexChanges(id),
                                      unsaved: workspace?.openUnsavedReviewComments(in: pane) ?? UnsavedReviewComments(),
                                      keepUnsaved: { workspace?.keepUnsavedReviewComments($0, of: pane, isClosing: $1) })
    }

    private var hostFileOpener: (@MainActor (WorkspaceFileLocation) -> Void)? {
        guard host?.offersTaskFiles == true else { return nil }
        return { [weak self] in self?.openHostFile($0) }
    }

    private var pageOpener: (@MainActor (URL) -> Void)? {
        guard browserWorkspace != nil else { return nil }
        return { [weak self] in self?.openPage($0) }
    }

    private func attachment(to id: UUID) -> (@MainActor (BrowserComment) -> Void)? {
        guard !isHome else { return nil }
        return { [attachElement] in attachElement(id, $0) }
    }

    private func reviewContent(_ source: DiffReviewPane.Source, of target: Target) -> Content {
        let pane = DiffReviewPane(source: source, context: reviewContext(target), log: log)
        pane.onState = { [weak self] in self?.strip.show(status: $0, isAlert: $1) }
        return .review(pane)
    }

    private func browserContent(_ id: UUID) -> Content? {
        guard let workspace = browserWorkspace, let client = workspace.browserClient else { return nil }
        if isBrowserElsewhere {
            return .browserElsewhere(BrowserElsewherePane(show: { BrowserWindows.shared.show(id) },
                                                          dock: { BrowserWindows.shared.dock(id) }))
        }
        let attach = attachment(to: id)
        let panel = BrowserPanel(session: id, workspace: workspace, client: client, log: log, attach: attach)
        panel.isInFront = isInFront
        panel.onState = { [weak self] in self?.strip.show(status: $0, isAlert: $1) }
        panel.moveOut = { [weak self] in
            guard let self else { return }
            BrowserWindows.shared.open(BrowserWindowRequest(
                session: id, title: self.taskTitle(id), workspace: workspace, client: client, log: self.log, attach: attach,
                source: self.windowHandle()))
        }
        return .browser(panel)
    }

    private var preferences: TaskWorkspacePreferences {
        get { layout?.layout ?? TaskWorkspacePreferences() }
        set { layout?.layout = newValue }
    }
}
