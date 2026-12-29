struct CalendarBlockSteps: Equatable {
    static let atOnce = 20
    static let costOfNew = 3

    private var room: Int

    init(isWhole: Bool = false) {
        room = isWhole ? .max : Self.atOnce * Self.costOfNew
    }

    var hasRoom: Bool { room > 0 }

    mutating func take(isNew: Bool) {
        guard room != .max else { return }
        room -= isNew ? Self.costOfNew : 1
    }
}

struct SpareParts<Kind: Hashable, Part> {
    private var parts: [Kind: [Part]] = [:]
    let limit: Int

    init(limit: Int) { self.limit = limit }

    mutating func take(_ kind: Kind) -> Part? { parts[kind]?.popLast() }

    mutating func give(_ part: Part, _ kind: Kind) -> Bool {
        guard parts[kind, default: []].count < limit else { return false }
        parts[kind, default: []].append(part)
        return true
    }
}
