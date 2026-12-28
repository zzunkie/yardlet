import Foundation

enum ApprovalWaitSend: Equatable, Sendable {
    case declinesAndSteers
    case declinesAndDeliversNextStep
    case declinesAndStopsTurn
    case mustAnswerFirst

    init?(policy: FollowUpPolicy, declinedByMessage: [Bool]) {
        guard !declinedByMessage.isEmpty else { return nil }
        guard declinedByMessage.contains(true) else {
            self = .mustAnswerFirst
            return
        }
        self = switch policy {
        case .codex: .declinesAndSteers
        case .claudeCode, .antigravity: .declinesAndDeliversNextStep
        case .afterTurn: .declinesAndStopsTurn
        }
    }

    var stopsTurn: Bool { self == .declinesAndStopsTurn }
}
