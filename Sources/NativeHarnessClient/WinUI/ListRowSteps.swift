struct ListRowSteps: Equatable {
    static let step = 60

    private(set) var limit = ListRowSteps.step
    private(set) var startsAtEnd = false

    func hidesSome(of count: Int) -> Bool { limit < count }

    static func holdsAll<ID: Hashable>(_ rows: [ID], made: Set<ID>) -> Bool { made.isSuperset(of: rows) }

    mutating func showMore() { limit += Self.step }

    mutating func reach(_ row: Int) { limit = max(limit, row + 1) }

    mutating func reachEnd(of count: Int) {
        reach(count - 1)
        startsAtEnd = true
    }

    mutating func keep<ID: Hashable>(_ made: Set<ID>, chosen: ID? = nil, in rows: [ID]) {
        if let last = rows.lastIndex(where: { made.contains($0) || $0 == chosen }) { reach(last) }
    }

    mutating func keepNearby<ID: Hashable>(_ made: Set<ID>, chosen: ID?, in rows: [ID]) {
        keep(made, chosen: chosen, in: Array(rows.prefix(limit + Self.step)))
    }

    static func nearest(to chosen: Int?, of count: Int) -> [Int] {
        let chosen = chosen ?? 0
        return (0..<count).sorted { (abs($0 - chosen), $0) < (abs($1 - chosen), $1) }
    }

    mutating func pass<ID: Hashable>(_ rows: [ID], made: Set<ID>, atOnce: Int) -> [ID] {
        let next = Self.pass(rows, made: made, atOnce: atOnce, fromEnd: startsAtEnd)
        if next.count == rows.count { startsAtEnd = false }
        return next
    }

    static func pass<ID: Hashable>(_ rows: [ID], made: Set<ID>, atOnce: Int, fromEnd: Bool = false) -> [ID] {
        let missing = rows.filter { !made.contains($0) }
        guard missing.count > atOnce else { return rows }
        let next = made.union(fromEnd ? missing.suffix(atOnce) : missing.prefix(atOnce))
        return rows.filter(next.contains)
    }
}
