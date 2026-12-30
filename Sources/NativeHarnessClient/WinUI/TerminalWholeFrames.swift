import Foundation

struct TerminalWholeFrames {
    static let longest = Duration.milliseconds(100)

    private var since: ContinuousClock.Instant?

    mutating func waits(isOpen: Bool, now: ContinuousClock.Instant) -> Bool {
        guard isOpen else {
            since = nil
            return false
        }
        let began = since ?? now
        let waits = now - began < Self.longest
        since = waits ? began : nil
        return waits
    }
}
