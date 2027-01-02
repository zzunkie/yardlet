struct MailUnreadChange {
    private(set) var count = 0
    private(set) var lowered = 0

    mutating func add(_ delta: Int) {
        count += delta
        lowered += max(0, -delta)
    }

    mutating func remove(_ delta: Int) {
        count -= delta
        lowered -= max(0, -delta)
    }
}

struct MailUnreadHeld {
    private var lowered = 0
    private var absorbed = 0

    mutating func count(_ shown: Int, after change: MailUnreadChange) -> Int {
        let counted = shown - absorbed + change.count
        lowered += change.lowered
        absorbed = max(min(absorbed, lowered), -counted)
        return counted + absorbed
    }
}
