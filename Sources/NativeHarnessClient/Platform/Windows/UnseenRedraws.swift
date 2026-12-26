struct UnseenRedraws {
    private(set) var isPaused = false
    private var hasMissed = false

    mutating func mayDraw() -> Bool {
        if isPaused { hasMissed = true }
        return !isPaused
    }

    mutating func setPaused(_ paused: Bool) -> Bool {
        isPaused = paused
        guard !paused, hasMissed else { return false }
        hasMissed = false
        return true
    }
}
