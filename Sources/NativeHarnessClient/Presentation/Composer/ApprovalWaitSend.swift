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

struct DockedRequestWait: Equatable, Sendable {
    let id: String
    let declinedByMessage: Bool

    init(_ request: ConversationRequest) {
        id = request.id
        declinedByMessage = NotificationApprovalProjection.messageDecline(for: request) != nil
    }
}

extension ApprovalWaitSend {
    init?(harness: HarnessKind, docked: [DockedRequestWait], isBoundForm: (String) -> Bool) {
        guard let policy = FollowUpPolicy(harness: harness) else { return nil }
        self.init(policy: policy, declinedByMessage: docked.map { $0.declinedByMessage || isBoundForm($0.id) })
    }
}
