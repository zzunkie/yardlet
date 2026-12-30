import Foundation

enum SleepClock {
    static let noticedSleep: Duration = .seconds(2)
    private static let start = (awake: SuspendingClock.now, always: ContinuousClock.now)

    static func timeAsleep() -> Duration {
        start.always.duration(to: .now) - start.awake.duration(to: .now)
    }
}
