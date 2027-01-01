import Foundation
import Observation

struct TranscriptReadingBookmark: Codable, Equatable {
    var anchorID: String?
    var fraction: Double = 0
    var followsLatest = true
}

@MainActor @Observable
final class TranscriptReadingPosition {
    var bookmark = TranscriptReadingBookmark() {
        didSet { if bookmark != oldValue { onChange?() } }
    }
    @ObservationIgnored var onChange: (() -> Void)?
}

struct TaskWorkspacePreferences: Codable, Equatable {
    var panelWidth: Double = TaskWorkspaceSizes.defaultPanelWidth
    var terminalHeight: Double = TaskWorkspaceSizes.defaultTerminalHeight
    var isExpanded = false
    var panelWidthRatio: Double?
}

struct TaskWorkspaceSizes: Codable, Equatable {
    static let defaultPanelWidth: Double = 420
    static let defaultTerminalHeight: Double = 280
    static let earlierDefaultTerminalHeight: Double = 240
    static let minimumTerminalHeight: Double = 160
    static let terminalClosingHeight: Double = 80
    static var minimumConversationWidth: Double {
        NewDesign.shows(.windowRoom) ? Double(NarrowWindowLayout.conversationMinimum) : 560
    }

    var panelWidth: Double = defaultPanelWidth
    var terminalHeight: Double = defaultTerminalHeight
    var panelWidthRatio: Double?

    var clamped: Self {
        Self(panelWidth: panelWidth.isFinite ? min(max(300, panelWidth), 1600) : Self.defaultPanelWidth,
             terminalHeight: terminalHeight.isFinite
                ? min(max(Self.minimumTerminalHeight, terminalHeight), 1000) : Self.defaultTerminalHeight,
             panelWidthRatio: panelWidthRatio.flatMap { $0.isFinite ? min(max(0, $0), 1) : nil })
    }

    static func terminalHeight(_ preferred: Double, available: Double, isBesidePanel: Bool, interfaceScale: Double = 1) -> Double {
        let room = max(0, available - 6)
        let readingHeight = (isBesidePanel ? 320 : 280) * interfaceScale
        let upperMinimum = min(readingHeight, max(0, room - minimumTerminalHeight))
        return min(max(minimumTerminalHeight, preferred), room - upperMinimum)
    }

    init(carriedBy layout: TaskWorkspacePreferences) {
        self.init(panelWidth: layout.panelWidth,
                  terminalHeight: layout.terminalHeight == Self.earlierDefaultTerminalHeight
                    ? Self.defaultTerminalHeight : layout.terminalHeight,
                  panelWidthRatio: layout.panelWidthRatio)
    }

    init(panelWidth: Double = defaultPanelWidth, terminalHeight: Double = defaultTerminalHeight,
         panelWidthRatio: Double? = nil) {
        self.panelWidth = panelWidth
        self.terminalHeight = terminalHeight
        self.panelWidthRatio = panelWidthRatio
    }
}

@MainActor @Observable
final class TaskWorkspaceSizeStore {
    private(set) var sizes: TaskWorkspaceSizes
    @ObservationIgnored var onChange: (() -> Void)?

    init(_ sizes: TaskWorkspaceSizes = .init()) {
        self.sizes = sizes.clamped
    }

    func update(_ change: (inout TaskWorkspaceSizes) -> Void) {
        var next = sizes
        change(&next)
        next = next.clamped
        guard next != sizes else { return }
        sizes = next
        onChange?()
    }
}

struct TaskWorkspaceSnapshot: Codable, Equatable {
    var version = 1
    var panels = TaskSurfaceNavigationProjection.PanelState()
    var layout = TaskWorkspacePreferences()
    var transcript = TranscriptReadingBookmark()
    var codex = TranscriptReadingBookmark()
    var review: DiffReviewPreferences?
    var files: WorkspaceFilePreferences?
    var browser: BrowserPreviewPreferences?
    var railFolds: SessionRailFolds?
    var showsSessionRail: Bool?
    var panelsRevision: Int?
    var simulators: [UUID: SimulatorDeviceIdentity]?
    var simulator: SimulatorDeviceIdentity?
    var unsavedReviewComments: UnsavedReviewComments?

    static let launcherPanelsRevision = 2
    static let legacySimulatorTabKey = UUID(uuidString: "53494D55-4C41-5400-8000-000000000001")!
    static let browserTabsPanelsRevision = 3

    static let fileTabsPanelsRevision = 4

    var migrated: Self {
        var next = self
        let legacySimulator = TaskSurfaceNavigationProjection.simulatorChoiceID
        if next.simulator != nil || next.panels.trailingTabs.contains(legacySimulator)
            || next.panels.trailingSurfaceID == legacySimulator {
            let key = Self.legacySimulatorTabKey
            let hasLegacyTab = next.panels.trailingTabs.contains(legacySimulator)
                || next.panels.trailingSurfaceID == legacySimulator
            next.panels = TaskSurfaceNavigationProjection.replacingLegacySimulatorTab(in: next.panels, key: key)
            if hasLegacyTab, let device = next.simulator, next.simulators?[key] == nil {
                var map = next.simulators ?? [:]
                map[key] = device
                next.simulators = map
            }
            next.simulator = nil
        }
        if panelsRevision == nil, panels.trailingTabs == ["diff"] {
            next.panels.trailingTabs = []
            next.panels.recentTrailingTabs = []
            if next.panels.trailingSurfaceID == "diff" {
                next.panels.trailingSurfaceID = TaskSurfaceNavigationProjection.launcherID
            }
        }
        if (panelsRevision ?? 0) < Self.browserTabsPanelsRevision, next.browser?.pages == nil {
            let legacyID = TaskSurfaceNavigationProjection.browserChoiceID
            if next.panels.trailingTabs.contains(legacyID) || next.panels.trailingSurfaceID == legacyID {
                let saved = next.browser ?? .init()
                let (pages, fronted) = saved.legacyPages
                next.panels = TaskSurfaceNavigationProjection.expandingLegacyBrowserTab(
                    in: next.panels, keys: pages.map(\.key), fronted: fronted)
                next.browser = BrowserPreviewPreferences(address: saved.address, tabs: saved.tabs,
                                                         selectedTab: saved.selectedTab, pages: pages)
            }
        }
        if (panelsRevision ?? 0) < Self.fileTabsPanelsRevision, let path = files?.selectedPath, !path.isEmpty,
           next.panels.trailingSurfaceID == "files" || next.panels.trailingTabs.contains("files") {
            let file = TaskSurfaceNavigationProjection.fileTabID(path)
            let index = next.panels.trailingTabs.firstIndex(of: "files") ?? next.panels.trailingTabs.endIndex
            if !next.panels.trailingTabs.contains("files") { next.panels.trailingTabs.append("files") }
            next.panels.trailingTabs.insert(file, at: index + 1)
            next.panels.recentTrailingTabs = next.panels.recentTrailingTabs.map { $0 == "files" ? file : $0 }
            if next.panels.trailingSurfaceID == "files" { next.panels.trailingSurfaceID = file }
            next.files?.selectedPath = nil
        }
        return next
    }
}

extension TaskWorkspaceSnapshot {
    init(from decoder: any Decoder) throws {
        let saved = try decoder.container(keyedBy: CodingKeys.self)
        func part<Value: Decodable>(_ key: CodingKeys) -> Value? { try? saved.decode(Value.self, forKey: key) }
        self.init()
        version = try saved.decode(Int.self, forKey: .version)
        panels = part(.panels) ?? panels
        layout = part(.layout) ?? layout
        transcript = part(.transcript) ?? transcript
        codex = part(.codex) ?? codex
        review = part(.review)
        files = part(.files)
        browser = part(.browser)
        railFolds = part(.railFolds)
        showsSessionRail = part(.showsSessionRail)
        panelsRevision = part(.panelsRevision)
        simulators = part(.simulators)
        simulator = part(.simulator)
        unsavedReviewComments = part(.unsavedReviewComments)
    }
}

@MainActor
enum TerminalTabTitle {
    static func defaultTitle(of shell: NativeTerminalSession) -> String {
        let folder = shell.workspaceURL.isFileURL ? shell.workspaceURL.lastPathComponent : L10n.string("Terminal")
        return shell.number > 1 ? "\(folder) \(shell.number)" : folder
    }

    static func titles(for shells: [NativeTerminalSession]) -> [ObjectIdentifier: String] {
        Dictionary(shells.map { (ObjectIdentifier($0), $0.name ?? defaultTitle(of: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    static func tabID(_ shell: NativeTerminalSession) -> String {
        "terminal:" + shell.id.uuidString
    }
}

struct TerminalCommandRequest: Equatable, Identifiable, Sendable {
    let id: UUID
    let command: String

    init(id: UUID = UUID(), command: String) {
        self.id = id
        self.command = command
    }
}

enum TaskWorkspaceSelection: Codable, Equatable {
    case home
    case task(UUID)
}

@MainActor @Observable
final class TaskWorkspaceState {
    private(set) var panels: TaskSurfaceNavigationProjection.PanelState
    let sizes: TaskWorkspaceSizeStore
    private var isExpanded: Bool { didSet { if isExpanded != oldValue { onChange?() } } }
    var layout: TaskWorkspacePreferences {
        get {
            TaskWorkspacePreferences(panelWidth: sizes.sizes.panelWidth, terminalHeight: sizes.sizes.terminalHeight,
                                     isExpanded: isExpanded, panelWidthRatio: sizes.sizes.panelWidthRatio)
        }
        set {
            sizes.update {
                $0.panelWidth = newValue.panelWidth
                $0.terminalHeight = newValue.terminalHeight
                $0.panelWidthRatio = newValue.panelWidthRatio
            }
            isExpanded = newValue.isExpanded
        }
    }
    var isPanelExpanded: Bool { isExpanded }
    var review: DiffReviewPreferences { didSet { if review != oldValue { onChange?() } } }
    @ObservationIgnored private var heldReviewComments = UnsavedReviewComments()
    @ObservationIgnored private var openReviewComments: [(pane: UUID, comments: UnsavedReviewComments)] = []
    var sideChatSessionID: UUID?
    var railFolds: SessionRailFolds { didSet { if railFolds != oldValue { onChange?() } } }
    var showsSessionRail: Bool? { didSet { if showsSessionRail != oldValue { onChange?() } } }
    var simulators: [UUID: SimulatorDeviceIdentity] { didSet { if simulators != oldValue { onChange?() } } }
    private(set) var panelDetail: TaskPanelDetail?
    private(set) var panelSubtask: TaskPanelSubtask?
    var hasRepository: Bool?
    @ObservationIgnored private var panelDetailReturnID: String?
    let transcript = TranscriptReadingPosition()
    let codex = TranscriptReadingPosition()
    @ObservationIgnored private var subtaskReadings: [String: TranscriptReadingPosition] = [:]
    let keyboardFocus = TaskKeyboardFocus()
    let conversationFind = ConversationFindModel()
    @ObservationIgnored let conversationRender = ConversationRenderState()
    private(set) var fileTabs: TaskFileTabs
    var files: WorkspaceFilesState { fileTabs.explorer }
    private(set) var browserTabs: TaskBrowserTabs
    @ObservationIgnored var browserLink: BrowserPanelLink?
    var isBrowserPoppedOut = false
    var browserClient: BrowserHostClient? { browserLink?.client }
    var terminalStartRequested = false
    @ObservationIgnored private var terminalTabs: [NativeTerminalSession] = []
    @ObservationIgnored var terminalFactory: ((URL, ShellLaunchEnvironment, UUID?) -> NativeTerminalSession)?
    @ObservationIgnored private var shownTerminalTab: NativeTerminalSession?
    @ObservationIgnored private var splitTerminalTab: NativeTerminalSession?
    private(set) var terminalRevision = 0
    var terminalHandoff: TerminalCommandRequest?
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored var onSideChatClose: (() -> Void)?
    @ObservationIgnored var onSimulatorTabsClose: (([UUID]) -> Void)?

    init(snapshot: TaskWorkspaceSnapshot = .init(), sizes: TaskWorkspaceSizeStore? = nil, restoring: Bool = false) {
        panels = snapshot.panels
        self.sizes = sizes ?? TaskWorkspaceSizeStore(TaskWorkspaceSizes(carriedBy: snapshot.layout))
        isExpanded = snapshot.layout.isExpanded
        review = snapshot.review ?? .init()
        railFolds = snapshot.railFolds ?? SessionRailFolds()
        showsSessionRail = snapshot.showsSessionRail
        simulators = snapshot.simulators ?? [:]
        heldReviewComments = snapshot.unsavedReviewComments ?? .init()
        fileTabs = TaskFileTabs(preferences: snapshot.files ?? .init())
        browserTabs = TaskBrowserTabs(pages: snapshot.browser?.pages ?? [], visited: snapshot.browser?.visited ?? [])
        if let shown = panels.trailingSurfaceID, !TaskSurfaceNavigationProjection.isTab(shown),
           ![TaskSurfaceNavigationProjection.sidePanelToggleID, TaskSurfaceNavigationProjection.launcherID].contains(shown) {
            panels.trailingSurfaceID = nil
        }
        panels = TaskSurfaceNavigationProjection.reconciled(panels)
        if restoring {
            let blankBrowserTabs = panels.trailingTabs.filter {
                TaskSurfaceNavigationProjection.browserKey(inTab: $0).map { browserTabs.tab($0)?.address.isEmpty ?? true } ?? false
            }
            let addressedBrowserTabs = panels.trailingTabs.contains {
                TaskSurfaceNavigationProjection.browserKey(inTab: $0).map { !(browserTabs.tab($0)?.address.isEmpty ?? true) } ?? false
            }
            let removedBlanks: [String]
            if addressedBrowserTabs {
                removedBlanks = blankBrowserTabs
            } else if blankBrowserTabs.count > 1 {
                let kept = panels.trailingSurfaceID.flatMap { blankBrowserTabs.contains($0) ? $0 : nil }
                    ?? blankBrowserTabs[0]
                removedBlanks = blankBrowserTabs.filter { $0 != kept }
            } else {
                removedBlanks = []
            }
            if !removedBlanks.isEmpty {
                let keys = removedBlanks.compactMap { TaskSurfaceNavigationProjection.browserKey(inTab: $0) }
                panels = TaskSurfaceNavigationProjection.closingTrailingTabs(removedBlanks, in: panels)
                browserTabs.remove(keys)
            }
            let excessFiles = panels.trailingTabs.filter { TaskSurfaceNavigationProjection.filePath(inTab: $0) != nil }
                .dropFirst(TaskSurfaceNavigationProjection.maxTabsPerKind)
            if !excessFiles.isEmpty {
                panels = TaskSurfaceNavigationProjection.closingTrailingTabs(Array(excessFiles), in: panels)
            }
            let excessBrowser = panels.trailingTabs.filter { TaskSurfaceNavigationProjection.browserKey(inTab: $0) != nil }
                .dropFirst(TaskSurfaceNavigationProjection.maxTabsPerKind)
            if !excessBrowser.isEmpty {
                let keys = excessBrowser.compactMap { TaskSurfaceNavigationProjection.browserKey(inTab: $0) }
                panels = TaskSurfaceNavigationProjection.closingTrailingTabs(Array(excessBrowser), in: panels)
                browserTabs.remove(keys)
            }
        }
        transcript.bookmark = snapshot.transcript
        codex.bookmark = snapshot.codex
        transcript.onChange = { [weak self] in self?.onChange?() }
        codex.onChange = { [weak self] in self?.onChange?() }
        files.onChange = { [weak self] in self?.onChange?() }
        browserTabs.onChange = { [weak self] in self?.onChange?() }
    }

    func terminal(in folder: URL, launch: ShellLaunchEnvironment, taskID: UUID?) -> NativeTerminalSession {
        if let shownTerminalTab { return shownTerminalTab }
        let session = makeTerminal(in: folder, launch: launch, taskID: taskID)
        terminalTabs = [session]
        shownTerminalTab = session
        return session
    }

    var terminals: [NativeTerminalSession] { terminalTabs }

    var shownTerminal: NativeTerminalSession? { shownTerminalTab }

    var splitTerminal: NativeTerminalSession? {
        guard let splitTerminalTab, splitTerminalTab !== shownTerminalTab,
              terminalTabs.contains(where: { $0 === splitTerminalTab }) else { return nil }
        return splitTerminalTab
    }

    func splitTerminal(in folder: URL, launch: ShellLaunchEnvironment, taskID: UUID?) {
        let session = makeTerminal(in: folder, launch: launch, taskID: taskID)
        session.focusesWhenShown = true
        terminalTabs.append(session)
        splitTerminalTab = session
        terminalStartRequested = true
        terminalRevision += 1
    }

    func unsplitTerminal() {
        guard splitTerminalTab != nil else { return }
        splitTerminalTab = nil
        terminalRevision += 1
    }

    @discardableResult
    func openTerminalTab(in folder: URL, launch: ShellLaunchEnvironment, taskID: UUID?, allowsClipboard: Bool = true) -> NativeTerminalSession {
        let session = makeTerminal(in: folder, launch: launch, taskID: taskID)
        if !allowsClipboard { session.disableClipboardAccess() }
        terminalTabs.append(session)
        shownTerminalTab = session
        terminalStartRequested = true
        terminalRevision += 1
        return session
    }

    func showTerminalTab(_ session: NativeTerminalSession) {
        guard session !== shownTerminalTab, terminalTabs.contains(where: { $0 === session }) else { return }
        if session === splitTerminalTab { splitTerminalTab = shownTerminalTab }
        shownTerminalTab = session
        terminalRevision += 1
    }

    @discardableResult
    func closeTerminalTabs(_ sessions: [NativeTerminalSession]) -> Bool {
        for session in sessions where terminalTabs.contains(where: { $0 === session }) { session.end() }
        return !terminalTabs.isEmpty
    }

    func restartTerminal(in folder: URL, launch: ShellLaunchEnvironment, taskID: UUID?) {
        let session = makeTerminal(in: folder, launch: launch, taskID: taskID)
        if let old = shownTerminalTab, let index = terminalTabs.firstIndex(where: { $0 === old }) {
            session.name = old.name
            session.number = old.number
            terminalTabs[index] = session
            old.onEnd = nil
            old.end()
        } else {
            terminalTabs.append(session)
        }
        shownTerminalTab = session
        terminalStartRequested = true
        terminalRevision += 1
    }

    func endTerminal() {
        let tabs = terminalTabs
        terminalTabs = []
        shownTerminalTab = nil
        splitTerminalTab = nil
        for tab in tabs {
            tab.onEnd = nil
            tab.end()
        }
    }

    private func makeTerminal(in folder: URL, launch: ShellLaunchEnvironment, taskID: UUID?) -> NativeTerminalSession {
        let session = terminalFactory?(folder, launch, taskID)
            ?? NativeTerminalSession(workspaceURL: folder, launch: launch, taskID: taskID)
        let taken = Set(terminalTabs.map(\.number))
        session.number = (1...).first { !taken.contains($0) }!
        adoptTerminal(session)
        return session
    }

    private func adoptTerminal(_ session: NativeTerminalSession) {
        session.onEnd = { [weak self, weak session] in
            guard let self, let session else { return }
            self.terminalEnded(session)
        }
    }

    private func terminalEnded(_ session: NativeTerminalSession) {
        guard let index = terminalTabs.firstIndex(where: { $0 === session }) else { return }
        terminalTabs.remove(at: index)
        if shownTerminalTab === session {
            shownTerminalTab = terminalTabs.isEmpty ? nil : terminalTabs[min(index, terminalTabs.count - 1)]
        }
        if splitTerminalTab === session || splitTerminalTab === shownTerminalTab { splitTerminalTab = nil }
        terminalRevision += 1
    }

    func takeOver(from draft: TaskWorkspaceState, taskID: UUID) {
        let startRequested = draft.terminalStartRequested
        setPanels(draft.panels)
        terminalStartRequested = startRequested
        isExpanded = draft.isExpanded

        let fileTabs = draft.fileTabs
        let browserTabs = draft.browserTabs
        draft.replace(fileTabs: TaskFileTabs(), browserTabs: TaskBrowserTabs())
        replace(fileTabs: fileTabs, browserTabs: browserTabs)

        let shells = draft.terminalTabs.filter { !$0.hasEnded }
        if !shells.isEmpty {
            endTerminal()
            for shell in shells {
                shell.move(toTask: taskID)
                adoptTerminal(shell)
            }
            terminalTabs = shells
            shownTerminalTab = shells.first { $0 === draft.shownTerminalTab } ?? shells[0]
            splitTerminalTab = draft.splitTerminal
        }
        draft.terminalTabs = []
        draft.shownTerminalTab = nil
        draft.splitTerminalTab = nil
        terminalRevision += 1
        draft.terminalRevision += 1

        draft.setPanels(.init())
        draft.isExpanded = false
        draft.terminalHandoff = nil
        onChange?()
        draft.onChange?()
    }

    private func replace(fileTabs: TaskFileTabs, browserTabs: TaskBrowserTabs) {
        self.files.onChange = nil
        self.browserTabs.onChange = nil
        self.fileTabs = fileTabs
        self.browserTabs = browserTabs
        files.onChange = { [weak self] in self?.onChange?() }
        browserTabs.onChange = { [weak self] in self?.onChange?() }
    }

    var unsavedReviewComments: UnsavedReviewComments {
        var all = heldReviewComments
        for open in openReviewComments { all.add(open.comments) }
        return all
    }

    func openUnsavedReviewComments(in pane: UUID) -> UnsavedReviewComments {
        let comments = heldReviewComments.takeAll()
        openReviewComments.append((pane, comments))
        return comments
    }

    func keepUnsavedReviewComments(_ comments: UnsavedReviewComments, of pane: UUID, isClosing: Bool = false) {
        guard isClosing || openReviewComments.first(where: { $0.pane == pane })?.comments != comments else { return }
        let before = unsavedReviewComments
        openReviewComments.removeAll { $0.pane == pane }
        if isClosing { heldReviewComments.add(comments) } else { openReviewComments.append((pane, comments)) }
        if unsavedReviewComments != before { onChange?() }
    }

    var snapshot: TaskWorkspaceSnapshot {
        let unsavedComments = unsavedReviewComments
        let browserKeys = TaskSurfaceNavigationProjection.browserKeys(in: panels)
        let latestBrowser = TaskSurfaceNavigationProjection.browserKey(
            inTab: TaskSurfaceNavigationProjection.latestBrowserTab(in: panels))
        return TaskWorkspaceSnapshot(panels: panels, layout: layout,
                                     transcript: transcript.bookmark, codex: codex.bookmark,
                                     review: review == .init() ? nil : review,
                                     files: files.preferences == .init() ? nil : files.preferences,
                                     browser: browserTabs.preferences(order: browserKeys, latest: latestBrowser),
                                     railFolds: railFolds.isDefault ? nil : railFolds,
                                     showsSessionRail: showsSessionRail,
                                     panelsRevision: TaskWorkspaceSnapshot.fileTabsPanelsRevision,
                                     simulators: simulators.isEmpty ? nil : simulators,
                                     unsavedReviewComments: unsavedComments.isEmpty ? nil : unsavedComments)
    }

    func setPanels(_ value: TaskSurfaceNavigationProjection.PanelState) {
        let value = TaskSurfaceNavigationProjection.reconciled(value)
        guard value != panels else { return }
        if value.showsTerminal && !panels.showsTerminal { terminalStartRequested = true }
        if !value.showsTerminal {
            terminalStartRequested = false
            terminalHandoff = nil
        }
        let closesSideChat = panels.trailingTabs.contains("sideChat") && !value.trailingTabs.contains("sideChat")
        let closedSimulators = TaskSurfaceNavigationProjection.simulatorKeys(in: panels)
            .filter { !value.trailingTabs.contains(TaskSurfaceNavigationProjection.simulatorTabID($0)) }
        fileTabs.releaseClosedReaders(in: value)
        panels = value
        onChange?()
        if closesSideChat { onSideChatClose?() }
        if !closedSimulators.isEmpty {
            onSimulatorTabsClose?(closedSimulators)
            for key in closedSimulators where simulators[key] != nil { simulators[key] = nil }
        }
        frontShownBrowserTab()
    }

    func handOffToTerminal(_ command: String, in folder: URL, launch: ShellLaunchEnvironment, taskID: UUID?) {
        if let shown = shownTerminalTab, shown.isRunningProgram {
            if let idle = terminalTabs.first(where: { $0 !== shown && $0.isAtPrompt }) {
                showTerminalTab(idle)
            } else {
                openTerminalTab(in: folder, launch: launch, taskID: taskID)
            }
        }
        terminalHandoff = TerminalCommandRequest(command: command)
        terminalStartRequested = true
    }

    #if os(Windows)
    func isWaitingToRun(_ handoff: TerminalCommandRequest) -> Bool {
        guard let latest = terminalHandoff else { return false }
        return latest.id == handoff.id || latest.command != handoff.command
    }
    #endif

    func finishTerminalHandoff(_ id: TerminalCommandRequest.ID) {
        if terminalHandoff?.id == id { terminalHandoff = nil }
    }

    func leaveTerminal() {
        if terminalStartRequested { terminalStartRequested = false }
        if terminalHandoff != nil { terminalHandoff = nil }
    }

    func showsBeside(_ taskID: UUID) -> Bool {
        guard let shown = panels.trailingSurfaceID else { return false }
        return shown == "sideChat" ? sideChatSessionID == taskID
            : TaskSurfaceNavigationProjection.taskID(inTab: shown) == taskID
    }

    func showPanelDetail(_ detail: TaskPanelDetail) {
        coverPanel(with: detail, subtask: nil)
    }

    func showPanelSubtask(_ subtask: TaskPanelSubtask) {
        coverPanel(with: nil, subtask: subtask)
    }

    private func coverPanel(with detail: TaskPanelDetail?, subtask: TaskPanelSubtask?) {
        let shown = panels.trailingSurfaceID
        if shown != TaskPanelDetail.surfaceID, shown != "subtask" { panelDetailReturnID = shown }
        panelDetail = detail
        panelSubtask = subtask
        var next = panels
        next.trailingSurfaceID = TaskPanelDetail.surfaceID
        setPanels(next)
    }

    func closePanelDetail() {
        let returnID = panelDetailReturnID.flatMap {
            panels.trailingTabs.contains($0) || $0 == TaskSurfaceNavigationProjection.launcherID ? $0 : nil
        }
        panelDetailReturnID = nil
        panelDetail = nil
        panelSubtask = nil
        guard panels.trailingSurfaceID == TaskPanelDetail.surfaceID else { return }
        var next = panels
        next.trailingSurfaceID = returnID
        setPanels(next)
    }

    func subtaskReading(for key: String) -> TranscriptReadingPosition {
        if let value = subtaskReadings[key] { return value }
        let value = TranscriptReadingPosition()
        subtaskReadings[key] = value
        return value
    }
}

@MainActor
protocol TaskWorkspaceRepository {
    func load(for id: UUID) -> TaskWorkspaceSnapshot?
    func save(_ snapshot: TaskWorkspaceSnapshot, for id: UUID)
    func remove(for id: UUID)
    func loadSelection() -> TaskWorkspaceSelection?
    func saveSelection(_ selection: TaskWorkspaceSelection)
    func loadSizes() -> TaskWorkspaceSizes?
    func saveSizes(_ sizes: TaskWorkspaceSizes)
}

@MainActor
final class InMemoryTaskWorkspaceRepository: TaskWorkspaceRepository {
    var snapshots: [UUID: TaskWorkspaceSnapshot] = [:]
    var selection: TaskWorkspaceSelection?
    var sizes: TaskWorkspaceSizes?
    func load(for id: UUID) -> TaskWorkspaceSnapshot? { snapshots[id] }
    func save(_ snapshot: TaskWorkspaceSnapshot, for id: UUID) { snapshots[id] = snapshot }
    func remove(for id: UUID) { snapshots.removeValue(forKey: id) }
    func loadSelection() -> TaskWorkspaceSelection? { selection }
    func saveSelection(_ selection: TaskWorkspaceSelection) { self.selection = selection }
    func loadSizes() -> TaskWorkspaceSizes? { sizes }
    func saveSizes(_ sizes: TaskWorkspaceSizes) { self.sizes = sizes }
}

struct UserDefaultsTaskWorkspaceRepository: TaskWorkspaceRepository {
    let defaults: UserDefaults
    private let prefix = "Yardlet.taskWorkspace."
    func load(for id: UUID) -> TaskWorkspaceSnapshot? {
        guard let data = defaults.data(forKey: prefix + id.uuidString),
              let snapshot = try? JSONDecoder().decode(TaskWorkspaceSnapshot.self, from: data),
              snapshot.version == 1 else { return nil }
        return snapshot
    }
    func save(_ snapshot: TaskWorkspaceSnapshot, for id: UUID) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: prefix + id.uuidString)
    }
    func remove(for id: UUID) { defaults.removeObject(forKey: prefix + id.uuidString) }
    func loadSelection() -> TaskWorkspaceSelection? {
        guard let data = defaults.data(forKey: prefix + "selection") else { return nil }
        return try? JSONDecoder().decode(TaskWorkspaceSelection.self, from: data)
    }
    func saveSelection(_ selection: TaskWorkspaceSelection) {
        guard let data = try? JSONEncoder().encode(selection) else { return }
        defaults.set(data, forKey: prefix + "selection")
    }
    func loadSizes() -> TaskWorkspaceSizes? {
        guard let data = defaults.data(forKey: prefix + "sizes") else { return nil }
        return try? JSONDecoder().decode(TaskWorkspaceSizes.self, from: data)
    }
    func saveSizes(_ sizes: TaskWorkspaceSizes) {
        guard let data = try? JSONEncoder().encode(sizes) else { return }
        defaults.set(data, forKey: prefix + "sizes")
    }
}

@MainActor
final class TaskWorkspaceStore {
    private let repository: any TaskWorkspaceRepository
    private var states: [UUID: TaskWorkspaceState] = [:]
    private var dirtyIDs = Set<UUID>()
    private var pendingSave: Task<Void, Never>?
    let sizes: TaskWorkspaceSizeStore
    private var sizesKnown: Bool
    private var sizesDirty = false
    var onSideChatClose: ((UUID) -> Void)?
    var onSimulatorTabsClose: ((UUID, [UUID]) -> Void)?
    var panelWouldCoverTyping: @MainActor (UUID) -> Bool = { _ in false }
    var placeLeftIn: @MainActor (UUID) -> String? = { _ in nil }

    let browserClient: @MainActor () -> BrowserHostClient?

    init(repository: any TaskWorkspaceRepository = InMemoryTaskWorkspaceRepository(),
         browserClient: @escaping @MainActor () -> BrowserHostClient? = { nil }) {
        self.repository = repository
        self.browserClient = browserClient
        let saved = repository.loadSizes()
        sizes = TaskWorkspaceSizeStore(saved ?? .init())
        sizesKnown = saved != nil
        sizes.onChange = { [weak self] in self?.sizesChanged() }
    }

    func loadedState(for id: UUID) -> TaskWorkspaceState? {
        states[id]
    }

    func placesLeft(in id: UUID) -> [String] {
        let bookmark = state(for: id).transcript.bookmark
        return (bookmark.followsLatest ? [] : [bookmark.anchorID ?? ""]) + [placeLeftIn(id)].compactMap(\.self)
    }

    var poppedOutBrowserIDs: Set<UUID> { Set(states.filter { $0.value.isBrowserPoppedOut }.keys) }

    func hasFolderBoundState(for id: UUID) -> Bool {
        let files: WorkspaceFilePreferences?
        if let state = states[id] {
            if !state.terminals.isEmpty || state.sideChatSessionID != nil || state.files.hasSaves { return true }
            files = state.files.preferences
        } else {
            files = repository.load(for: id)?.files
        }
        return files?.selectedPath != nil || files?.drafts?.isEmpty == false || files?.bookmarks.isEmpty == false
    }

    func hasUnsavedFiles(for id: UUID) -> Bool {
        if let state = states[id] { return state.files.hasSaves || state.files.preferences.drafts?.isEmpty == false }
        return repository.load(for: id)?.files?.drafts?.isEmpty == false
    }

    func savedSessionRailSwitch(for id: UUID) -> Bool? {
        if let state = states[id] { return state.showsSessionRail }
        return repository.load(for: id)?.showsSessionRail
    }

    func state(for id: UUID, initialSurface: String? = nil) -> TaskWorkspaceState {
        if let state = states[id] { return state }
        let loaded = repository.load(for: id)
        let saved = loaded?.migrated
        if !sizesKnown, let saved {
            let carried = TaskWorkspaceSizes(carriedBy: saved.layout).clamped
            if carried != TaskWorkspaceSizes() { sizes.update { $0 = carried } }
        }
        let state = TaskWorkspaceState(snapshot: saved ?? .init(
            panels: TaskSurfaceNavigationProjection.initialPanelState(surfaceID: initialSurface)
        ), sizes: sizes, restoring: saved != nil)
        if saved == nil, initialSurface != nil { state.terminalStartRequested = state.panels.showsTerminal }
        state.onChange = { [weak self] in self?.changed(id) }
        state.onSideChatClose = { [weak self] in self?.onSideChatClose?(id) }
        state.onSimulatorTabsClose = { [weak self] keys in self?.onSimulatorTabsClose?(id, keys) }
        states[id] = state
        if let client = browserClient() { state.attachBrowser(client, session: id) }
        if let loaded, loaded != saved { changed(id) }
        return state
    }

    static let draftID = UUID(uuidString: "6E657754-6173-4B00-8000-000000000001")!

    var draft: TaskWorkspaceState { state(for: Self.draftID) }

    static let mailID = UUID(uuidString: "6D61696C-426F-7800-8000-000000000001")!

    var mail: TaskWorkspaceState { state(for: Self.mailID) }

    func simulatorAttachments(of id: UUID) -> [UUID: SimulatorDeviceIdentity] {
        if let state = states[id] { return state.simulators }
        return repository.load(for: id)?.migrated.simulators ?? [:]
    }

    func handOffDraft(to taskID: UUID) {
        guard taskID != Self.draftID else { return }
        state(for: taskID).takeOver(from: draft, taskID: taskID)
    }

    func rememberSelection(_ id: UUID?) {
        repository.saveSelection(id.map(TaskWorkspaceSelection.task) ?? .home)
    }

    func restoreSelection(in store: SessionStore) {
        switch repository.loadSelection() {
        case .home: store.selectedSessionID = nil
        case .task(let id) where store.sessions.contains(where: { $0.id == id }): store.selectedSessionID = id
        default: break
        }
    }

    func setAside(_ id: UUID) {
        let snapshot = states[id]?.snapshot ?? repository.load(for: id)
        let kept = hasUnsavedFiles(for: id) || snapshot?.unsavedReviewComments != nil ? snapshot : nil
        remove(for: id)
        if let kept { repository.save(kept, for: id) }
    }

    func remove(for id: UUID) {
        if let state = states.removeValue(forKey: id) {
            state.onChange = nil
            state.endTerminal()
            state.detachBrowser()
            state.browserTabs.terminateForApplicationShutdown()
        }
        browserClient()?.closeTabs(forSession: id)
        dirtyIDs.remove(id)
        repository.remove(for: id)
    }

    func persistNow() {
        pendingSave?.cancel()
        pendingSave = nil
        for id in dirtyIDs {
            if let state = states[id] { repository.save(state.snapshot, for: id) }
        }
        dirtyIDs.removeAll()
        if sizesDirty {
            repository.saveSizes(sizes.sizes)
            sizesDirty = false
        }
    }

    private func changed(_ id: UUID) {
        guard id != Self.mailID else { return }
        dirtyIDs.insert(id)
        scheduleSave()
    }

    private func sizesChanged() {
        sizesKnown = true
        sizesDirty = true
        scheduleSave()
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.persistNow()
        }
    }
}

struct TaskPanelSubtask: Equatable, Sendable {
    var activityID: String
    var title: String
}

enum TaskPanelDetail: Equatable, Sendable {
    case agentRun(UUID, title: String)
    case codexThread(String, title: String)
    case antigravitySubagent(String, title: String)
    case claudeTaskOutput(activityID: String, title: String)
    case codexTerminal(processID: String, itemID: String, title: String)

    static let surfaceID = "detail"

    var title: String {
        switch self {
        case let .agentRun(_, title), let .codexThread(_, title), let .antigravitySubagent(_, title),
             let .claudeTaskOutput(_, title), let .codexTerminal(_, _, title): title
        }
    }
}
