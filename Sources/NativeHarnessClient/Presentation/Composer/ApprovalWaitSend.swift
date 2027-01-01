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

    var hint: String {
        switch self {
        case .declinesAndSteers:
            L10n.string("Sending denies the waiting request and adds this message to the turn")
        case .declinesAndDeliversNextStep:
            L10n.string("Sending denies the waiting request and gives this message at the next step")
        case .declinesAndStopsTurn:
            L10n.string("Sending denies the waiting request, stops this turn and starts a new one with this message")
        case .mustAnswerFirst:
            L10n.string("This message doesn’t answer the waiting request. Answer it above.")
        }
    }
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
