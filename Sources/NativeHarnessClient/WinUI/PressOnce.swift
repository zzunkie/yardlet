import WinSDK

struct SecondPress {
    static let reach: Int32 = 12

    private var last: (time: ContinuousClock.Instant, x: Int32, y: Int32)?

    mutating func takes(x: Int32, y: Int32, at time: ContinuousClock.Instant = .now, within pause: Duration) -> Bool {
        if let last, time - last.time < pause, abs(x - last.x) <= Self.reach, abs(y - last.y) <= Self.reach { return false }
        last = (time, x, y)
        return true
    }
}

@MainActor
enum PressOnce {
    private static var second = SecondPress()

    static func act(_ action: @MainActor () -> Void) {
        if takes() { action() }
    }

    @discardableResult
    static func takes() -> Bool {
        var place = POINT()
        GetCursorPos(&place)
        return second.takes(x: Int32(place.x), y: Int32(place.y), within: .milliseconds(Int(GetDoubleClickTime())))
    }
}
