import Foundation

struct ConversationOpening: Equatable {
    struct Page: Equatable {
        var isSeen = true
        var isStill = true
        var isPressed = false
    }

    enum Step: Equatable {
        case draw
        case join
        case wait
        case stop
    }

    private(set) var first: String?
    private(set) var reached: String?

    var isUnderway: Bool { first != nil }

    mutating func begin(with rows: [String]) {
        end()
        guard rows.count > 1 else { return }
        first = rows.last
        reached = rows.last
    }

    mutating func end() { self = Self() }

    mutating func follow(_ rows: [String]) {
        guard let first, let reached else { return }
        guard let start = Self.place(of: first, in: rows), let edge = Self.place(of: reached, in: rows),
              start <= edge, edge > 0 else { return end() }
        self.first = rows[start]
        self.reached = rows[edge]
    }

    func drawn(of rows: [String]) -> ArraySlice<String> { rows[start(in: rows)...] }

    func hidden(in rows: [String]) -> ArraySlice<String> {
        guard let edge = reached.flatMap(rows.firstIndex(of:)) else { return [] }
        return rows[min(start(in: rows), edge)..<edge]
    }

    mutating func widen(in rows: [String], joining: Bool = false) -> Bool {
        let start = start(in: rows)
        guard isUnderway, start > 0 else { return false }
        first = rows[start - 1]
        if joining { join(in: rows) }
        return true
    }

    mutating func join(in rows: [String]) {
        reached = first
        if start(in: rows) == 0 { end() }
    }

    func next(in rows: [String], on page: Page) -> Step {
        guard isUnderway, page.isSeen else { return .stop }
        guard page.isStill else { return .wait }
        if start(in: rows) > 0 { return .draw }
        return page.isPressed ? .wait : .join
    }

    static func fills(_ room: Double, of viewport: Double) -> Bool { room >= viewport / 2 }

    static func nearsTop(_ offset: Double, of viewport: Double) -> Bool { offset < viewport / 4 }

    private func start(in rows: [String]) -> Int { first.flatMap(rows.firstIndex(of:)) ?? 0 }

    private static func place(of id: String, in rows: [String]) -> Int? {
        if let same = rows.firstIndex(of: id) { return same }
        let turn = ConversationTurnRows.turnID(ofPart: id) ?? id
        return rows.firstIndex { (ConversationTurnRows.turnID(ofPart: $0) ?? $0) == turn }
    }
}

struct ConversationOpeningTimes: Equatable {
    struct Mark: Equatable {
        let milliseconds: Int
        let turns: Int
    }

    let began: ContinuousClock.Instant
    var isKept = false
    var first: Mark?

    func mark(turns: Int, at now: ContinuousClock.Instant = .now) -> Mark {
        let passed = began.duration(to: now).components
        return Mark(milliseconds: Int(passed.seconds) * 1000 + Int(passed.attoseconds / 1_000_000_000_000_000), turns: turns)
    }

    func line(last: Mark, isLeft: Bool = false) -> String {
        let first = first.map { "last answer after \($0.milliseconds) ms with \($0.turns) turns" } ?? "no answer"
        let end = "\(isLeft ? "left" : "all") after \(last.milliseconds) ms with \(last.turns) turns"
        return "conversation drawn: \(first), \(end)\(isKept ? ", kept" : "")"
    }
}
