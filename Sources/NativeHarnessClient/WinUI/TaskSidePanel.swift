import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class TaskSidePanel {
    enum Mode: Equatable {
        case review, files
        case detail(TaskSideDetail)

        var isDetail: Bool {
            if case .detail = self { true } else { false }
        }

        var word: String {
            switch self {
            case .review: "review"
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
    var terminal: TaskTerminalPanel? {
        didSet {
            terminal?.onState = { [weak self] in self?.apply() }
            terminal?.isBesidePanel = { [weak self] in self?.state.mode != nil }
        }
    }
    var makeDetail: (@MainActor (TaskSideDetail, Target, _ onClose: @escaping @MainActor () -> Void) -> (any TaskSideDetailPane)?)?
    private let host: RemoteHostModel?
    private let log: QAEventLog
    private let separator = Border()
    private let slot = Border()
    private let conversationColumn = ColumnDefinition()
    private var target: Target?
    private var modes: [String: Mode] = [:]
    private var lastModes: [String: Mode] = [:]
    private var behindDetail: [String: Mode] = [:]
    private var offeredByHost: [Mode] = []
    private var content: Content?
    private var generation = 0
    private(set) var state = State()

    @MainActor private enum Content {
        case review(DiffReviewPane)
        case files(WorkspaceFilesPane)
        case detail(any TaskSideDetailPane)

        func stop() {
            switch self {
            case let .review(pane): pane.stop()
            case let .files(pane): pane.stop()
            case let .detail(pane): pane.close()
            }
        }

        var element: UIElement {
            switch self {
            case let .review(pane): pane.view
            case let .files(pane): pane.view
            case let .detail(pane): pane.view
            }
        }
    }

    init(conversation: UIElement, host: RemoteHostModel? = nil, log: QAEventLog) {
        self.host = host
        self.log = log
        conversationColumn.width = SidebarStyle.star
        view.columnDefinitions.append(conversationColumn)
        SidebarStyle.columns(view, [SidebarStyle.auto, SidebarStyle.auto])
        view.children.append(conversation)
        separator.width = 1
        separator.background = WindowsTheme.separator.brush
        try? Grid.setColumn(separator, 1)
        view.children.append(separator)
        try? Grid.setColumn(slot, 2)
        view.children.append(slot)
        separator.visibility = .collapsed
        slot.visibility = .collapsed
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fit() }
    }

    func show(_ target: Target?) {
        guard target != self.target else { return }
        self.target = target
        if case .remote = target { followHost() } else { generation += 1 }
        apply()
    }

    func toggle(_ mode: Mode) {
        guard let target, state.offered.contains(mode) else { return }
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

    func closeAll() {
        guard let target, state.mode != nil else { return }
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
        case .local: [.review, .files]
        case .remote: offeredByHost
        case nil: []
        }
        let wanted = target.flatMap { modes[$0.key] }.flatMap { $0.isDetail || offered.contains($0) ? $0 : nil }
        let next = State(offered: offered, mode: wanted, isTerminalShown: target == nil ? nil : terminal?.isShown)
        let changedContent = next.mode != state.mode || placedTarget != target
        if changedContent { place(next.mode) }
        if let target, let mode = next.mode, !mode.isDetail { lastModes[target.key] = mode }
        if next != state {
            state = next
            onState()
        }
    }

    private var placedTarget: Target?

    private func place(_ mode: Mode?) {
        content?.stop()
        content = nil
        slot.child = nil
        placedTarget = target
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
            content = .files(WorkspaceFilesPane(source: .local(workspace: workspace), log: log, onClose: close))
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
    }

    private func fit() {
        guard slot.visibility == .visible else {
            conversationColumn.width = SidebarStyle.star
            return
        }
        let width = view.actualWidth
        guard width > 0 else { return }
        let layout = TaskSidePanelLayout(width: width)
        slot.width = layout.panel
        conversationColumn.width = layout.conversationShown ? SidebarStyle.star : SidebarStyle.pixels(0)
        separator.visibility = layout.conversationShown ? .visible : .collapsed
    }
}

private struct TaskSidePanelLayout: Equatable {
    static let preferredShare = 0.45
    static let minimumPanel: Double = 300
    static let maximumPanel: Double = 560
    static let minimumConversation: Double = 340

    let panel: Double
    let conversationShown: Bool

    init(width: Double) {
        let preferred = min(Self.maximumPanel, max(Self.minimumPanel, width * Self.preferredShare))
        if width - preferred - 1 >= Self.minimumConversation {
            panel = preferred
            conversationShown = true
        } else if width - Self.minimumPanel - 1 >= Self.minimumConversation {
            panel = width - Self.minimumConversation - 1
            conversationShown = true
        } else {
            panel = max(0, width)
            conversationShown = false
        }
    }
}
