import Foundation

enum PlacedRows {
    static func last(of count: Int, above line: Double, top: (Int) -> Double?) -> Int? {
        var low = 0, high = count, found: Int?
        while low < high {
            let middle = (low + high) / 2
            var row = middle, place = top(middle)
            while place == nil, row > low {
                row -= 1
                place = top(row)
            }
            if let place, place > line {
                high = row
            } else {
                if place != nil { found = row }
                low = middle + 1
            }
        }
        return found
    }
}

struct ReadingPlace<Line> {
    private struct Ask {
        let from: Double
        let target: Double
        let isAnimated: Bool

        func explains(_ offset: Double, of height: Double) -> Bool {
            if isReached(at: offset, of: height) { return true }
            return isAnimated && offset >= min(from, target) - 1 && offset <= max(from, target) + 1
        }

        func isReached(at offset: Double, of height: Double) -> Bool {
            abs(offset - target) <= 1 || abs(offset - min(target, height)) <= 1
        }

        func stood(at offset: Double, of height: Double) -> Ask {
            isAnimated && isReached(at: offset, of: height) ? Ask(from: target, target: target, isAnimated: false) : self
        }
    }

    private var rest = ConversationEndRest()
    private(set) var line: Line?
    private(set) var isMoving = false
    private var isRefitting = false
    private var readerActed = false
    private var asks: [Ask] = []
    private var seen: Double?
    private var beforeShorter: Double?
    private var readersEnd: Double?
    private var lookedAt: Double?
    private var stillLooks = 0
    private var repeats = 0
    private(set) var followsEnd: Bool
    private static var mostRepeats: Int { 4 }

    init(followsEnd: Bool = true) {
        self.followsEnd = followsEnd
    }

    var isResting: Bool { followsEnd && rest.isResting }
    var yieldsEnd: Bool { isMoving && isResting && readersEnd != nil }
    var needsLine: Bool { line == nil && !isResting && !isRefitting }

    func needsLine(at offset: Double, of height: Double) -> Bool {
        needsLine && asks.last?.isReached(at: offset, of: height) ?? true
    }

    mutating func begins() {
        line = nil
        seen = nil
        readersEnd = nil
        isMoving = false
    }

    mutating func stopsMoving() { isMoving = false }

    mutating func keeps(_ line: Line?) {
        if needsLine { self.line = line }
    }

    mutating func returns(to line: Line) {
        self.line = line
        leavesEnd()
    }

    mutating func forgetsLine() {
        line = nil
    }

    mutating func refits() {
        isRefitting = true
        readerActed = false
        repeats = 0
    }

    mutating func rests() {
        line = nil
        readersEnd = nil
        rest.scrolls(to: 0, of: 0)
    }

    mutating func follows(end: Bool) {
        guard followsEnd != end else { return }
        followsEnd = end
        leavesEnd()
    }

    mutating func leavesEnd() {
        readersEnd = nil
        rest.stands(at: 0, of: .infinity, byReader: true)
    }

    mutating func readerActs() {
        asks = []
        readerActed = true
    }

    mutating func readerStands(at offset: Double, of height: Double) {
        readerStands(at: offset, withEnd: height)
    }

    private mutating func readerStands(at offset: Double, withEnd end: Double) {
        asks = []
        beforeShorter = nil
        line = nil
        repeats = 0
        seen = offset
        rest.stands(at: offset, of: end, byReader: true)
        readersEnd = isResting ? end : nil
    }

    mutating func stands(at offset: Double, of height: Double, isMoving: Bool? = nil) -> Bool {
        let end = self.isMoving ? min(height, readersEnd ?? height) : height
        let isLaidOutAnew = isRefitting && isResting && !readerActed && !self.isMoving && isMoving != true
        if let isMoving { self.isMoving = isMoving }
        guard let before = seen else {
            seen = offset
            return false
        }
        guard abs(offset - before) > 1 else { return false }
        seen = offset
        if before > height + 0.5, offset >= height - 1 {
            beforeShorter = max(before, beforeShorter ?? 0)
            return false
        }
        if let beforeShorter, abs(offset - min(beforeShorter, height)) <= 1 { return false }
        if asks.contains(where: { $0.explains(offset, of: height) }) {
            if isMoving == false { asks = asks.map { $0.stood(at: offset, of: height) } }
            return false
        }
        if isLaidOutAnew { return false }
        readerStands(at: offset, withEnd: end)
        return true
    }

    mutating func standsStill(at offset: Double, of height: Double) {
        guard line == nil, asks.isEmpty, !isRefitting else { return }
        rest.stands(at: offset, of: height, byReader: false)
    }

    mutating func goes(to offset: Double, from now: Double, of height: Double, isAnimated: Bool = false) -> Double? {
        line = nil
        readersEnd = nil
        repeats = 0
        rest.scrolls(to: min(offset, height), of: height)
        return ask(for: min(offset, height), from: now, beyond: 0.5, isAnimated: isAnimated)
    }

    mutating func holds(at place: Double, from now: Double, of height: Double) -> Double? {
        guard line != nil, !isResting else { return nil }
        repeats = 0
        return ask(for: min(max(0, place), height), from: now, beyond: 1)
    }

    mutating func looks(at offset: Double, of height: Double, placeOf: (Line) -> Double?) -> Double? {
        guard !isMoving else { return nil }
        if isUnderway(at: offset, of: height) {
            stillLooks = offset == lookedAt ? stillLooks + 1 : 0
            lookedAt = offset
            if stillLooks >= 3 { readerStands(at: offset, of: height) }
            return nil
        }
        isRefitting = false
        if !isResting, let line {
            guard let place = placeOf(line) else {
                self.line = nil
                return nil
            }
            if place <= height - 0.5 { return askAgain(for: max(0, place), from: offset, beyond: 1) }
            self.line = nil
            rest.scrolls(to: height, of: height)
        }
        guard isResting else { return nil }
        if let readersEnd, height <= readersEnd + 0.5 { return nil }
        readersEnd = nil
        return askAgain(for: height, from: offset, beyond: 0.5)
    }

    mutating func refused() {
        if !asks.isEmpty { asks.removeLast() }
    }

    mutating func quiets() {
        if !isMoving { asks = [] }
        beforeShorter = nil
        lookedAt = nil
        stillLooks = 0
        isRefitting = false
    }

    func isUnderway(at offset: Double, of height: Double) -> Bool {
        guard let ask = asks.last, ask.isAnimated else { return false }
        return abs(offset - min(ask.target, height)) > 1
    }

    private mutating func askAgain(for target: Double, from now: Double, beyond least: Double) -> Double? {
        guard repeats < Self.mostRepeats else { return nil }
        let target = ask(for: target, from: now, beyond: least)
        if target != nil { repeats += 1 }
        return target
    }

    private mutating func ask(for target: Double, from now: Double, beyond least: Double, isAnimated: Bool = false) -> Double? {
        if seen == nil { seen = now }
        let isAskedElsewhere = asks.last.map { abs($0.target - target) > 0.5 } ?? false
        guard isAskedElsewhere || abs(target - now) > least else { return nil }
        asks = asks.suffix(3) + [Ask(from: now, target: target, isAnimated: isAnimated)]
        return target
    }
}
