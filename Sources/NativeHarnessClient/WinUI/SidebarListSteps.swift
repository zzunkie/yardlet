struct SidebarListSteps: Equatable {
    private(set) var removals: [Int]
    private(set) var insertions: [Int]

    init<Row>(from old: [Row], to new: [Row], by isSame: (Row, Row) -> Bool) {
        let difference = new.difference(from: old, by: isSame)
        removals = difference.removals.map(Self.offset).sorted(by: >)
        insertions = difference.insertions.map(Self.offset).sorted()
    }

    private static func offset<Row>(of change: CollectionDifference<Row>.Change) -> Int {
        switch change {
        case let .insert(offset, _, _), let .remove(offset, _, _): offset
        }
    }
}
