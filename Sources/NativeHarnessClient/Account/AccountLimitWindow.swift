import Foundation
import YardletRemote

struct AccountLimitWindow: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let remainingPercent: Double?
    let resetsAt: Date?
    let evidence: UsageEvidenceKind
}

extension AccountLimitWindow {
    func hasReset(since checkedAt: Date?, now: Date = Date()) -> Bool {
        guard let resetsAt, let checkedAt else { return false }
        return resetsAt > checkedAt && resetsAt <= now
    }

    init(metric: AccountUsageMetric) {
        self.init(id: metric.id, name: metric.label,
                  remainingPercent: metric.usedFraction.map { Self.remaining(usedPercent: $0 * 100) },
                  resetsAt: metric.resetsAt, evidence: metric.evidence)
    }

    static func windows(_ snapshot: CodexRateLimitSnapshot,
                        words: CodexStatusProjection.Words = CodexStatusProjection.Words()) -> [AccountLimitWindow] {
        let bucket = snapshot.limitID ?? "codex"
        return [("primary", snapshot.primary), ("secondary", snapshot.secondary)]
            .compactMap { key, window in window.map { (key, $0) } }
            .filter { ($0.1.windowDurationMinutes ?? 0) > 0 }
            .sorted { ($0.1.windowDurationMinutes ?? 0) < ($1.1.windowDurationMinutes ?? 0) }
            .map { key, window in
                AccountLimitWindow(
                    id: "\(bucket):\(key)",
                    name: CodexStatusProjection.windowLabel(minutes: window.windowDurationMinutes, words: words),
                    remainingPercent: remaining(usedPercent: window.usedPercent),
                    resetsAt: window.resetsAt.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                    evidence: .exactQuota)
            }
    }

    static func windows(reportedBy limit: HarnessRateLimit) -> [AccountLimitWindow] {
        limit.measuredWindows.compactMap { reading -> (minutes: Double, reading: HarnessRateLimit.WindowUsage)? in
            reading.window.minutes.map { ($0, reading) }
        }
        .sorted { left, right in
            if left.minutes != right.minutes { return left.minutes < right.minutes }
            if (left.reading.model == nil) != (right.reading.model == nil) { return left.reading.model == nil }
            return (left.reading.model ?? "") < (right.reading.model ?? "")
        }
        .map { minutes, reading in
            AccountLimitWindow(
                id: "\(reading.window.rawValue):\(reading.model ?? "")",
                name: accountName(minutes: minutes, model: reading.model),
                remainingPercent: remaining(usedPercent: reading.usedFraction * 100),
                resetsAt: reading.resetsAt, evidence: .exactQuota)
        }
    }

    static func accountName(minutes: Double, model: String?) -> String {
        let window = HarnessAccountBroker.usageWindowLabel(minutes: minutes, fallback: L10n.string("Usage"))
        return model.map { "\($0) · \(window)" } ?? window
    }

    var remaining: UsageLimitRemaining? { remainingPercent.map(UsageLimitRemaining.init(remainingPercent:)) }

    var remainingText: String { remaining?.text ?? "—" }

    var remainingFraction: Double? { remaining?.fraction }

    var isLow: Bool { remaining?.isLow ?? false }

    var usedPercent: Double? {
        remainingPercent.map { min(max(100 - $0, 0), 100) }
    }

    var wholeUsedPercent: Int? {
        usedPercent.map { Self.wholeUsedPercent(ofShare: $0 / 100) }
    }

    static func wholeUsedPercent(ofShare used: Double) -> Int {
        guard used < 1 else { return 100 }
        return min(max(Int(saturating: (used * 100).rounded()), 0), 99)
    }

    var isNearlySpent: Bool { (remainingPercent ?? 100) <= 10 }

    private static func remaining(usedPercent: Double) -> Double {
        guard usedPercent.isFinite else { return 0 }
        return min(max(100 - usedPercent, 0), 100)
    }
}

extension HarnessRateLimit {
    var measuredWindows: [WindowUsage] {
        var readings = windows
        if let window, let used = usedFraction ?? (status == .rejected ? 1 : nil) {
            let reading = WindowUsage(window: window, model: model, usedFraction: used, resetsAt: resetsAt)
            if let index = readings.firstIndex(where: { $0.window == window && $0.model == model }) {
                readings[index] = reading
            } else {
                readings.append(reading)
            }
        }
        return readings
    }
}

extension HarnessRateLimit.Window {
    var minutes: Double? {
        switch self {
        case .session: 300
        case .weekly, .model: 10_080
        case .overage: nil
        }
    }
}
