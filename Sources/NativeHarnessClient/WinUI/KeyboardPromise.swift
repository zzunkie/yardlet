import WinSDK

struct PersonPresses {
    private static let silent: Set<Int32> = [
        VK_SHIFT, VK_CONTROL, VK_MENU, VK_LSHIFT, VK_RSHIFT, VK_LCONTROL, VK_RCONTROL, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN,
        VK_CAPITAL, VK_NUMLOCK, VK_SCROLL, VK_HANGUL,
    ]

    private(set) var count = 0
    private var pointer = SecondPress()
    private var chord: (key: Int32, time: ContinuousClock.Instant)?
    private var last: (key: Int32, time: ContinuousClock.Instant)?

    mutating func took(_ key: Int32, isHeld: Bool, isChord: Bool = false, at time: ContinuousClock.Instant = .now,
                       within pause: Duration) {
        guard !isHeld, !Self.silent.contains(key) else { return }
        last = (key, time)
        if isChord, let chord, chord.key == key, time - chord.time < pause { return }
        chord = isChord ? (key, time) : nil
        count += 1
    }

    mutating func pressed(x: Int32, y: Int32, at time: ContinuousClock.Instant = .now, within pause: Duration) {
        last = nil
        guard pointer.takes(x: x, y: y, at: time, within: pause) else { return }
        chord = nil
        count += 1
    }

    func justTook(_ key: Int32, at time: ContinuousClock.Instant = .now, within pause: Duration) -> Bool {
        last.map { $0.key == key && time - $0.time < pause } ?? false
    }
}

struct KeyboardPromise: Equatable {
    private let count: Int
    private let isInPage: Bool

    init(after presses: PersonPresses, inPage: Bool) {
        count = presses.count
        isInPage = inPage
    }

    func holds(after presses: PersonPresses, inPage: Bool) -> Bool {
        presses.count == count && (isInPage || !inPage)
    }
}

struct DialogBeginning {
    private static let settling = Duration.seconds(1)
    private static let most = 3
    private(set) var promise: KeyboardPromise?
    private var time: ContinuousClock.Instant?
    private var returns = 0

    mutating func began(_ promise: KeyboardPromise, at time: ContinuousClock.Instant = .now) {
        self.promise = promise
        self.time = time
    }

    mutating func takesBack(at now: ContinuousClock.Instant = .now) -> Bool {
        guard returns < Self.most, let time, now - time < Self.settling else { return false }
        returns += 1
        return true
    }
}

struct KeyboardWish {
    private(set) var later: (@MainActor () -> Void)?
    private(set) var givesPage = false

    mutating func comes(_ later: (@MainActor () -> Void)?) {
        if let later { self.later = later } else { givesPage = true }
    }

    mutating func returns(_ later: @escaping @MainActor () -> Void) {
        if self.later == nil { self.later = later }
    }
}

struct KeyboardAsks {
    enum Standing {
        case none, holds, void
    }

    private var open: [Int: KeyboardPromise] = [:]
    private var last = 0

    mutating func begin(_ promise: KeyboardPromise) -> Int {
        last += 1
        open[last] = promise
        return last
    }

    mutating func end(_ id: Int) { open[id] = nil }

    func standing(after presses: PersonPresses, inPage: Bool) -> Standing {
        if open.isEmpty { return .none }
        return open.values.contains { $0.holds(after: presses, inPage: inPage) } ? .holds : .void
    }
}
