import WinSDK

struct SecondPress {
    static let reach: Int32 = 12

    private var last: (time: ContinuousClock.Instant, x: Int32, y: Int32)?

    func repeats(x: Int32, y: Int32, at time: ContinuousClock.Instant = .now, within pause: Duration) -> Bool {
        guard let last else { return false }
        return time - last.time < pause && abs(x - last.x) <= Self.reach && abs(y - last.y) <= Self.reach
    }

    @discardableResult
    mutating func takes(x: Int32, y: Int32, at time: ContinuousClock.Instant = .now, within pause: Duration) -> Bool {
        guard !repeats(x: x, y: y, at: time, within: pause) else { return false }
        last = (time, x, y)
        return true
    }
}

struct NewPlace {
    private var appeared: ContinuousClock.Instant?

    init(appeared: ContinuousClock.Instant? = nil) { self.appeared = appeared }

    mutating func appear(at time: ContinuousClock.Instant = .now) { appeared = time }

    mutating func wasUsed() { appeared = nil }

    func takes(at time: ContinuousClock.Instant = .now, within pause: Duration) -> Bool {
        appeared.map { time - $0 >= pause } ?? true
    }

    @MainActor var takesPress: Bool { takes(within: PressOnce.pause) }
}

@MainActor
enum PressOnce {
    private static var second = SecondPress()
    private static var unfolding = SecondPress()

    static var pause: Duration { .milliseconds(Int(GetDoubleClickTime())) }

    static func act(_ action: @MainActor () -> Void) {
        if takes() { action() }
    }

    @discardableResult
    static func takes() -> Bool {
        let place = cursor
        return second.takes(x: place.x, y: place.y, within: pause)
    }

    static func unfolds() {
        let place = cursor
        unfolding.takes(x: place.x, y: place.y, within: .zero)
    }

    static var repeatsUnfolding: Bool {
        let place = cursor
        return unfolding.repeats(x: place.x, y: place.y, within: pause)
    }

    private static var cursor: (x: Int32, y: Int32) {
        var place = POINT()
        GetCursorPos(&place)
        return (Int32(place.x), Int32(place.y))
    }
}
