import Foundation

enum SidebarNewAction: Equatable {
    case task, mail, note

    static func shown(in section: ShellSection, canWriteMail: Bool) -> Self {
        switch section {
        case .tasks, .calendar: .task
        case .mail: canWriteMail ? .mail : .task
        case .notes: .note
        }
    }

    var title: String {
        switch self {
        case .task: L10n.string("New task")
        case .mail: L10n.string("New message")
        case .note: L10n.string("New note")
        }
    }
}
