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

    var symbol: String { isOutput ? "terminal" : "bubble.left.and.bubble.right" }

    private var isOutput: Bool {
        switch self {
        case .panel(.claudeTaskOutput), .panel(.codexTerminal): true
        default: false
        }
    }
}

@MainActor
protocol TaskSideDetailPane: AnyObject {
    var view: Grid { get }
    var headerActions: [FrameworkElement] { get }
    func close()
}

extension ChildConversationPane: TaskSideDetailPane {}
extension TaskOutputPane: TaskSideDetailPane {}
