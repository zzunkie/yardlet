import Foundation

struct MailResultChanges {
    private struct Change {
        let id: UUID
        let change: MailThreadChange
        var keys: Set<MailThreadKey>
        var isDone: Bool
    }

    private var found: [MailThreadSummary]
    private var changes: [Change] = []

    init(_ found: [MailThreadSummary]) { self.found = found }

    var rows: [MailThreadSummary] { changes.reduce(found) { Self.applying($1, to: $0) } }

    mutating func add(_ change: MailThreadChange, on keys: [MailThreadKey], isDone: Bool) -> UUID {
        let added = Change(id: UUID(), change: change, keys: Set(keys), isDone: isDone)
        changes.append(added)
        settle()
        return added.id
    }

    mutating func finish(_ id: UUID, besides staying: Set<MailThreadKey>) {
        guard let index = changes.firstIndex(where: { $0.id == id }) else { return }
        changes[index].keys.subtract(staying)
        changes[index].isDone = true
        settle()
    }

    mutating func edit(_ edit: ([MailThreadSummary]) -> [MailThreadSummary]) { found = edit(found) }

    private mutating func settle() {
        while let first = changes.first, first.isDone {
            found = Self.applying(first, to: found)
            changes.removeFirst()
        }
    }

    private static func applying(_ change: Change, to rows: [MailThreadSummary]) -> [MailThreadSummary] {
        guard !change.keys.isEmpty else { return rows }
        return rows.compactMap { row in
            guard change.keys.contains(row.id) else { return row }
            return change.change.movesThread ? nil : change.change.marking(row)
        }
    }
}
