import Foundation
import Observation
import UWP
import WinUI
import YardletRemote

@MainActor
final class TaskSidePanel {
    enum Mode: Equatable {
        case review, files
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
    }

    let view = Grid()
    var onState: @MainActor () -> Void = {}
    private let host: RemoteHostModel?
    private let log: QAEventLog
    private let separator = Border()
    private let slot = Border()
    private let conversationColumn = ColumnDefinition()
    private var target: Target?
    private var modes: [String: Mode] = [:]
    private var offeredByHost: [Mode] = []
    private var content: Content?
    private var generation = 0
    private(set) var state = State()

    @MainActor private enum Content {
        case review(DiffReviewPane)
        case files(WorkspaceFilesPane)

        func stop() {
            switch self {
            case let .review(pane): pane.stop()
            case let .files(pane): pane.stop()
            }
        }

        var element: UIElement {
            switch self {
            case let .review(pane): pane.view
            case let .files(pane): pane.view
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
        modes[target.key] = state.mode == mode ? nil : mode
        log.write("side panel: \(state.mode == mode ? "closed" : mode == .review ? "review" : "files")")
        apply()
    }

    func close() {
        guard let target else { return }
        modes[target.key] = nil
        apply()
    }

    func forgetAll() {
        modes = [:]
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
        let wanted = target.flatMap { modes[$0.key] }.flatMap { offered.contains($0) ? $0 : nil }
        let next = State(offered: offered, mode: wanted)
        let changedContent = next.mode != state.mode || placedKey != target?.key
        if changedContent { place(next.mode) }
        if next != state {
            state = next
            onState()
        }
    }

    private var placedKey: String?

    private func place(_ mode: Mode?) {
        content?.stop()
        content = nil
        slot.child = nil
        placedKey = target?.key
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
