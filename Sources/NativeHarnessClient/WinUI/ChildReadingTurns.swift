struct ChildReadingTurns: Equatable {
    enum Step: Equatable {
        case start
        case startOver
        case wait
    }

    static let patience = Duration.seconds(5)

    private var began: ContinuousClock.Instant?
    private var asksAgain = false

    mutating func ask(at now: ContinuousClock.Instant, byHand: Bool = false) -> Step {
        guard let began else {
            self.began = now
            return .start
        }
        guard byHand || now - began >= Self.patience else {
            asksAgain = true
            return .wait
        }
        self.began = now
        asksAgain = false
        return .startOver
    }

    mutating func finish() -> Bool {
        defer { (began, asksAgain) = (nil, false) }
        return asksAgain
    }
}
