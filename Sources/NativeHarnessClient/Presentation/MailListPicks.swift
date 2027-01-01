import Foundation

enum MailListClick: Equatable, Sendable {
    case open
    case toggle
    case extend
}

struct MailListPicks: Equatable, Sendable {
    private(set) var isPicking = false
    private(set) var keys: Set<MailThreadKey> = []
    private(set) var anchor: MailThreadKey?

    var isActive: Bool { isPicking || !keys.isEmpty }

    func contains(_ key: MailThreadKey) -> Bool { keys.contains(key) }

    func ordered(in rows: [MailThreadSummary]) -> [MailThreadSummary] {
        keys.isEmpty ? [] : rows.filter { keys.contains($0.id) }
    }

    mutating func start() { isPicking = true }

    mutating func clear() { self = MailListPicks() }

    mutating func toggle(_ key: MailThreadKey, besides open: MailThreadKey? = nil) {
        if !isActive, let open, open != key { keys.insert(open) }
        if keys.remove(key) == nil { keys.insert(key) }
        anchor = isActive ? key : nil
    }

    mutating func extend(to key: MailThreadKey, from open: MailThreadKey?, in rows: [MailThreadSummary]) {
        let start = anchor ?? open ?? key
        guard let end = rows.firstIndex(where: { $0.id == key }) else { return }
        let first = rows.firstIndex { $0.id == start } ?? end
        keys.formUnion(rows[min(first, end)...max(first, end)].map(\.id))
        anchor = rows[first].id
    }

    mutating func takeAll(_ rows: [MailThreadSummary]) {
        keys = Set(rows.map(\.id))
        anchor = rows.first?.id
    }

    mutating func drop(_ gone: some Sequence<MailThreadKey>) {
        guard !keys.isEmpty else { return }
        keys.subtract(gone)
        if let anchor, !keys.contains(anchor) { self.anchor = nil }
        if keys.isEmpty { clear() }
    }

    mutating func keep(_ accounts: Set<UUID>) {
        drop(keys.filter { !accounts.contains($0.accountID) })
    }
}

struct MailListFilter: Equatable, Sendable {
    var unread = false
    var starred = false
    var withFiles = false

    var isActive: Bool { unread || starred || withFiles }

    func admits(_ thread: MailThreadSummary) -> Bool {
        (!unread || thread.isUnread) && (!starred || thread.isStarred) && (!withFiles || thread.hasAttachments)
    }
}
