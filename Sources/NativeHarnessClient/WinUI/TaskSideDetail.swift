import Foundation
import WinUI

enum TaskSideDetail: Equatable {
    case subtask(activityID: String, title: String)
    case panel(TaskPanelDetail)
}

@MainActor
protocol TaskSideDetailPane: AnyObject {
    var view: Grid { get }
    func close()
}

extension ChildConversationPane: TaskSideDetailPane {}
extension TaskOutputPane: TaskSideDetailPane {}
