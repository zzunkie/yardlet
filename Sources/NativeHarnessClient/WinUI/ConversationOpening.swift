import Foundation

struct ConversationOpening: Equatable {
    struct Page: Equatable {
        var isSeen = true
        var isStill = true
        var isPressed = false
        var needsMoreBelow = false
    }

    enum Step: Equatable {
        case draw
        case lower
        case join
        case wait
        case stop
    }

    private(set) var first: String?
    private(set) var reached: String?
    private(set) var last: String?

    static let rowsAbove = 5
    static let nearby = 3
    static let mostAtOnce = 30
    private static let shortestRow: Double = 40

    var isUnderway: Bool { first != nil }
    var isCut: Bool { last != nil }

    mutating func begin(with rows: [String]) {
        end()
        guard rows.count > 1 else { return }
        first = rows.last
        reached = rows.last
    }

    mutating func begin(at row: String, in rows: [String]) {
        end()
        guard let place = rows.firstIndex(of: row) else { return }
        if place > 0 {
            first = row
            reached = row
        }
        cut(after: row, in: rows)
    }

    mutating func cut(after row: String, in rows: [String]) {
        last = row == rows.last || !rows.contains(row) ? nil : row
    }

    mutating func end() { self = Self() }

    mutating func finish() {
        first = nil
        reached = nil
    }

    mutating func follow(_ rows: [String], from old: [String] = []) {
        if let last { cut(after: Self.edge(last, in: rows, from: old) ?? last, in: rows) }
        guard let first, let reached else { return }
        guard let start = Self.place(of: first, in: rows), let edge = Self.place(of: reached, in: rows),
              start <= edge, edge > 0 else { return finish() }
        self.first = rows[start]
        self.reached = rows[edge]
    }

    func isLost(in rows: [String]) -> Bool { last.map { Self.place(of: $0, in: rows) == nil } ?? false }

    func drawn(of rows: [String]) -> ArraySlice<String> {
        let start = start(in: rows), end = last.flatMap(rows.firstIndex(of:)).map { $0 + 1 } ?? rows.count
        return rows[start..<max(start, end)]
    }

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

    mutating func raise(to row: String, in rows: [String]) {
        guard isUnderway, let place = rows.firstIndex(of: row), place < start(in: rows) else { return }
        first = row
        join(in: rows)
    }

    mutating func raise(in rows: [String], by count: Int) -> Bool {
        let start = start(in: rows)
        guard isUnderway, start > 0 else { return false }
        raise(to: rows[max(0, start - max(count, 1))], in: rows)
        return true
    }

    mutating func lower(in rows: [String], by count: Int = 1) -> Bool {
        guard let place = last.flatMap(rows.firstIndex(of:)), place + 1 < rows.count else { return false }
        cut(after: rows[min(place + max(count, 1), rows.count - 1)], in: rows)
        return true
    }

    static func more(missing: Double, edgeRow: Double, added: Int) -> Int {
        let wanted = Int((missing / max(edgeRow, shortestRow)).rounded(.up))
        return max(min(wanted, added, mostAtOnce - added), 1)
    }

    mutating func join(in rows: [String]) {
        reached = first
        if start(in: rows) == 0 { finish() }
    }

    func next(in rows: [String], on page: Page) -> Step {
        guard page.isSeen else { return .stop }
        if isCut, page.needsMoreBelow { return .lower }
        guard isUnderway else { return .stop }
        guard page.isStill else { return .wait }
        if start(in: rows) > 0 { return .draw }
        return page.isPressed ? .wait : .join
    }

    static func fills(_ room: Double, of viewport: Double) -> Bool { room >= viewport / 2 }

    static func nearsTop(_ offset: Double, of viewport: Double) -> Bool { offset < viewport / 4 }

    static func needsMoreBelow(_ offset: Double, of height: Double, viewport: Double) -> Bool {
        viewport >= 60 && height - offset < viewport * 2
    }

    static func marked(_ turns: Int, last: Int?) -> Int {
        last.map { min(turns, $0 + 1 + ConversationTurnWindow.step) } ?? turns
    }

    private static func edge(_ last: String, in rows: [String], from old: [String]) -> String? {
        let turn = turn(of: last)
        let wasWhole = old.firstIndex(of: last).map { $0 + 1 == old.count || self.turn(of: old[$0 + 1]) != turn } ?? false
        if !wasWhole, rows.contains(last) { return last }
        return rows.last { self.turn(of: $0) == turn }
    }

    private static func turn(of row: String) -> String { ConversationTurnRows.turnID(ofPart: row) ?? row }

    private func start(in rows: [String]) -> Int { first.flatMap(rows.firstIndex(of:)) ?? 0 }

    private static func place(of id: String, in rows: [String]) -> Int? {
        if let same = rows.firstIndex(of: id) { return same }
        let turn = turn(of: id)
        return rows.firstIndex { self.turn(of: $0) == turn }
    }
}

struct ConversationLeap: Equatable {
    let turnCount: Int
    let isNear: Bool

    init(to target: Int, of count: Int, drawn: ClosedRange<Int>?) {
        isNear = drawn.map { target >= $0.lowerBound - ConversationOpening.nearby
            && target <= $0.upperBound + ConversationOpening.nearby } ?? false
        turnCount = count - (isNear ? target : max(0, target - ConversationOpening.rowsAbove))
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
