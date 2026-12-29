struct ConnectorRowSteps: Equatable {
    static let atOnce = 10

    private let step: Int
    private let pass: Int
    private(set) var limit: Int
    private var made: Int

    init(step: Int = ConnectorRegistryList.step, atOnce: Int = ConnectorRowSteps.atOnce) {
        self.step = step
        pass = atOnce
        limit = step
        made = min(step, atOnce)
    }

    func shown(of count: Int) -> Int { min(count, made) }

    func isGrowing(to count: Int) -> Bool { made < min(limit, count) }

    func next(of count: Int) -> Int { min(step, max(0, count - limit)) }

    func hidesSome(of count: Int) -> Bool { limit < count }

    mutating func grow() { made = min(limit, made + pass) }

    mutating func showMore() {
        limit += step
        grow()
    }

    mutating func reach(_ row: Int) { limit = max(limit, row + 1) }

    mutating func hold(_ row: Int) {
        reach(row)
        made = max(made, row + 1)
    }
}
