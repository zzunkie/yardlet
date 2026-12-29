struct TerminalSizePace {
    static let pause = Duration.milliseconds(80)
    static let longScrollback = 1_000

    private var changedAt: ContinuousClock.Instant?

    func waits(from columns: Int, to next: Int, scrollback: Int, now: ContinuousClock.Instant = .now) -> Bool {
        guard columns != next, scrollback > Self.longScrollback, let changedAt else { return false }
        return now - changedAt < Self.pause
    }

    mutating func changed(at now: ContinuousClock.Instant = .now) { changedAt = now }
}
