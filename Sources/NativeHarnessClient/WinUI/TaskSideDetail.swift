import Foundation
import WinUI

enum TaskSideDetail: Equatable {
    case subtask(activityID: String, title: String)
    case panel(TaskPanelDetail)

    var title: String {
        let title = switch self {
        case let .subtask(_, title): title
        case let .panel(detail): detail.title
        }
        return title.isEmpty ? L10n.string(isOutput ? "Background terminal" : "Subagent") : title
    }

    var symbol: String { isOutput ? "terminal" : "person.2" }

    private var isOutput: Bool {
        switch self {
        case .panel(.claudeTaskOutput), .panel(.codexTerminal): true
        default: false
        }
    }
}

extension TaskWorkspaceState {
    var sideDetail: TaskSideDetail? {
        if let panelSubtask { return .subtask(activityID: panelSubtask.activityID, title: panelSubtask.title) }
        return panelDetail.map(TaskSideDetail.panel)
    }

    func showSideDetail(_ detail: TaskSideDetail) {
        switch detail {
        case let .subtask(activityID, title): showPanelSubtask(TaskPanelSubtask(activityID: activityID, title: title))
        case let .panel(detail): showPanelDetail(detail)
        }
    }
}

@MainActor
protocol TaskSideDetailPane: AnyObject {
    var view: Grid { get }
    var headerActions: [FrameworkElement] { get }
    func setPaused(_ paused: Bool)
    func close()
    var searched: ConversationTimeline? { get }
}

extension ChildConversationPane: TaskSideDetailPane {}
extension TaskOutputPane: TaskSideDetailPane {
    var searched: ConversationTimeline? { nil }
}
