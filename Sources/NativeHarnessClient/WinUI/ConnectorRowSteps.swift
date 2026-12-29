struct ConnectorRowSteps: Equatable {
    static let atOnce = 10

    private(set) var limit = ConnectorRegistryList.step
    private var made = ConnectorRowSteps.atOnce

    func shown(of count: Int) -> Int { min(count, made) }

    func isGrowing(to count: Int) -> Bool { made < min(limit, count) }

    func hidesSome(of count: Int) -> Bool { limit < count }

    mutating func grow() { made = min(limit, made + Self.atOnce) }

    mutating func showMore() {
        limit += ConnectorRegistryList.step
        grow()
    }

    mutating func reach(_ row: Int) { limit = max(limit, row + 1) }

    mutating func hold(_ row: Int) {
        reach(row)
        made = max(made, row + 1)
    }
}
