struct TokenUsageRowSteps: Equatable {
    static let short = 6
    static let step = 60
    static let atOnce = 10

    private(set) var limit = TokenUsageRowSteps.short

    var isLong: Bool { limit > Self.short }

    func next(of count: Int) -> Int { min(Self.step, max(0, count - limit)) }

    mutating func showMore() { limit += Self.step }

    mutating func showLess() { limit = Self.short }

    func shown(of ids: [String], made: Set<String>) -> Int {
        var new = 0
        for (index, id) in ids.prefix(limit).enumerated() where !made.contains(id) {
            if new == Self.atOnce { return index }
            new += 1
        }
        return min(limit, ids.count)
    }
}
