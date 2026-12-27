import Foundation

enum TurnEndCause: String, Sendable, CaseIterable {
    case providerStatus = "provider-status"
    case providerError = "provider-error"
    case streamEnded = "stream-ended"
    case notStarted = "not-started"
    case continuationEnded = "continuation-ended"

    var followUps: TurnFollowUps {
        switch self {
        case .providerStatus: .all
        case .providerError: [.unreadMark, .approvalNotifications, .notification, .toolChanges]
        case .streamEnded, .notStarted, .continuationEnded:
            [.unreadMark, .approvalNotifications, .notification, .toolChanges, .accountMove, .contextLimit, .shellOutput,
             .dueConnectionResumes]
        }
    }
}

struct TurnFollowUps: OptionSet, Sendable {
    let rawValue: Int

    static let browserPreview = TurnFollowUps(rawValue: 1 << 0)
    static let sessionJobs = TurnFollowUps(rawValue: 1 << 1)
    static let connectionResume = TurnFollowUps(rawValue: 1 << 2)
    static let unreadMark = TurnFollowUps(rawValue: 1 << 3)
    static let routingEvaluation = TurnFollowUps(rawValue: 1 << 4)
    static let approvalNotifications = TurnFollowUps(rawValue: 1 << 5)
    static let notification = TurnFollowUps(rawValue: 1 << 6)
    static let queue = TurnFollowUps(rawValue: 1 << 7)
    static let autoFix = TurnFollowUps(rawValue: 1 << 8)
    static let toolChanges = TurnFollowUps(rawValue: 1 << 9)
    static let accountMove = TurnFollowUps(rawValue: 1 << 10)
    static let contextLimit = TurnFollowUps(rawValue: 1 << 11)
    static let shellOutput = TurnFollowUps(rawValue: 1 << 12)
    static let dueConnectionResumes = TurnFollowUps(rawValue: 1 << 13)
    static let idleCompaction = TurnFollowUps(rawValue: 1 << 14)

    static let all = TurnFollowUps(rawValue: (1 << 15) - 1)
}
