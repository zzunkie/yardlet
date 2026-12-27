import Foundation

enum CodexTurnProgressProjection {
    enum CompletedDuration: Equatable {
        case seconds(Int64)
        case minutes(Int64)
        case hours(Int64)
    }

    static func elapsedSeconds(startedAt: Date, now: Date) -> Int64 {
        max(0, Int64(saturating: now.timeIntervalSince(startedAt).rounded(.down)))
    }

    static func finishedTitle(status: CodexTurnStatus, duration: CompletedDuration?) -> String {
        let stopped = status == .interrupted
        switch duration {
        case let .seconds(value)?:
            return stopped
                ? L10n.counted(Int(value), "You stopped after %lld second", "You stopped after %lld seconds")
                : L10n.counted(Int(value), "Worked for %lld second", "Worked for %lld seconds")
        case let .minutes(value)?:
            return stopped
                ? L10n.counted(Int(value), "You stopped after %lld minute", "You stopped after %lld minutes")
                : L10n.counted(Int(value), "Worked for %lld minute", "Worked for %lld minutes")
        case let .hours(value)?:
            return stopped
                ? L10n.counted(Int(value), "You stopped after %lld hour", "You stopped after %lld hours")
                : L10n.counted(Int(value), "Worked for %lld hour", "Worked for %lld hours")
        case nil:
            switch status {
            case .inProgress: return L10n.string("In progress")
            case .completed: return L10n.string("Completed")
            case .interrupted: return L10n.string("Stopped")
            case .failed: return L10n.string("Failed")
            case .unknown: return L10n.string("Unknown")
            }
        }
    }

    static func showsThinking(status: CodexTurnStatus, hasAgentOutput: Bool) -> Bool {
        guard case .inProgress = status else { return false }
        return !hasAgentOutput
    }

    static func completedDuration(
        durationMilliseconds: Int64?,
        startedAt: Date?,
        completedAt: Date?
    ) -> CompletedDuration? {
        let milliseconds: Int64?
        if let durationMilliseconds, durationMilliseconds >= 0 {
            milliseconds = durationMilliseconds
        } else if let startedAt, let completedAt, completedAt >= startedAt {
            milliseconds = Int64(saturating: completedAt.timeIntervalSince(startedAt) * 1_000)
        } else {
            milliseconds = nil
        }

        guard let milliseconds else { return nil }
        let seconds = milliseconds == 0 ? 0 : max(1, milliseconds / 1_000)
        if seconds < 60 {
            return .seconds(seconds)
        }
        if seconds < 3_600 {
            return .minutes(max(1, seconds / 60))
        }
        return .hours(max(1, seconds / 3_600))
    }
}
