import Foundation

struct RemoteRetryPace: Sendable {
    static let freshInterval: TimeInterval = 30

    private var failures = 0
    private var freshAt: TimeInterval?

    mutating func delayAfterFailure(_ backoff: [TimeInterval]) -> TimeInterval {
        let delay = backoff.isEmpty ? 0 : backoff[min(failures, backoff.count - 1)]
        failures += 1
        return delay
    }

    mutating func startOver() { failures = 0 }

    mutating func startOver(at now: TimeInterval) {
        failures = 0
        freshAt = now
    }

    mutating func networkMoved(at now: TimeInterval, nextTry: TimeInterval?) -> TimeInterval? {
        let earliest = max(now, freshAt.map { $0 + Self.freshInterval } ?? now)
        if let nextTry, nextTry <= earliest { return nil }
        startOver(at: earliest)
        return earliest - now
    }
}

struct RemoteUnderWay: Sendable {
    static let quietTime: TimeInterval = 1
    static let longestWait: TimeInterval = 300

    private var ids: Set<String> = []
    private var answeredAt: TimeInterval?

    mutating func sent(_ id: String, _ request: RemoteRequest) {
        if !request.isTerminalTraffic, !request.isTabTraffic { ids.insert(id) }
    }

    mutating func answered(_ id: String, at now: TimeInterval) {
        if ids.remove(id) != nil { answeredAt = now }
    }

    func allowsMove(at now: TimeInterval, waitingSince since: TimeInterval) -> Bool {
        if now - since >= Self.longestWait { return true }
        return ids.isEmpty && answeredAt.map { now - $0 >= Self.quietTime } ?? true
    }
}
