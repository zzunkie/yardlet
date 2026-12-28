import Foundation

struct RemoteSendPace: Sendable {
    private var reading = 0
    private var last: ContinuousClock.Instant?

    mutating func begin() { reading += 1 }

    mutating func end(at now: ContinuousClock.Instant = .now) {
        reading = max(0, reading - 1)
        last = now
    }

    func wait(_ interval: Duration, at now: ContinuousClock.Instant = .now) -> Duration {
        guard reading == 0 else { return interval }
        guard let last else { return .zero }
        return min(interval, max(.zero, last + interval - now))
    }
}
