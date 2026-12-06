import Foundation

enum BrowserMemorySaver {
    enum Level: String, CaseIterable, Identifiable, Sendable {
        case moderate, balanced, maximum

        var id: String { rawValue }

        var title: String {
            switch self {
            case .moderate: L10n.string("Moderate")
            case .balanced: L10n.string("Balanced (recommended)")
            case .maximum: L10n.string("Maximum")
            }
        }

        var detail: String {
            switch self {
            case .moderate: L10n.string("Tabs unused for 6 hours")
            case .balanced: L10n.string("Tabs unused for 4 hours")
            case .maximum: L10n.string("Tabs unused for 2 hours")
            }
        }

        var hiddenBeforeDiscard: Duration {
            switch self {
            case .moderate: .seconds(6 * 3600)
            case .balanced: .seconds(4 * 3600)
            case .maximum: .seconds(2 * 3600)
            }
        }

        var maxRevisits: Int {
            switch self {
            case .moderate: 5
            case .balanced, .maximum: 15
            }
        }
    }

    struct Timing: Equatable, Sendable {
        var hiddenBeforeDiscard: Duration?
        var urgentInterval: Duration = .seconds(5)
        var urgentProtection: Duration = .seconds(10 * 60)
        var unseenAgentTabIdle: Duration = .seconds(10 * 60)
        var backgroundActivityGrace: Duration = .seconds(5)
        var sweepInterval: Duration = .seconds(60)
        var retryAfter: Duration = .seconds(30 * 60)

        func hiddenBeforeDiscard(at level: Level) -> Duration {
            hiddenBeforeDiscard ?? level.hiddenBeforeDiscard
        }
    }

    static let discardsPerSweep = 4
    static let restoreWait: Duration = .seconds(30)

    struct Candidate: Equatable {
        var tab: BrowserTabID
        var hidden: Duration
        var isProtected: Bool
        var isProtectedFromProactive: Bool
        var refusedRecently: Bool
        var revisits = 0
        var inactiveTask = false
        var unseenAgentIdle: Duration?
    }

    static func picks(_ candidates: [Candidate], urgent: Bool, level: Level = .balanced,
                      timing: Timing = Timing()) -> [BrowserTabID] {
        let eligible = candidates.filter { candidate in
            guard !candidate.isProtected, !candidate.refusedRecently else { return false }
            if urgent { return candidate.hidden >= timing.urgentProtection }
            guard !candidate.isProtectedFromProactive else { return false }
            if let idle = candidate.unseenAgentIdle, idle >= timing.unseenAgentTabIdle { return true }
            if candidate.inactiveTask, candidate.hidden >= (timing.hiddenBeforeDiscard ?? .seconds(45 * 60)) { return true }
            return candidate.hidden >= timing.hiddenBeforeDiscard(at: level) && candidate.revisits <= level.maxRevisits
        }
        let order = eligible.sorted { $0.hidden > $1.hidden }.map(\.tab)
        return Array(order.prefix(urgent ? 1 : discardsPerSweep))
    }

    static func canReopen(_ address: String?) -> Bool {
        guard let address, let scheme = URL(string: address)?.scheme?.lowercased() else { return false }
        return ["http", "https", "data", "file"].contains(scheme)
    }
}
