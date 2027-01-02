import Foundation

struct MailRecipientSuggestion: Identifiable, Equatable, Hashable, Sendable {
    var address: MailAddress
    var isContact: Bool = false

    var id: String { address.address.lowercased() }
}

@MainActor
final class MailRecipientDirectory {
    struct Entry: Equatable {
        var address: MailAddress
        var count: Int
        var lastSeen: Date
    }

    private var entriesByAccount: [UUID: [String: Entry]] = [:]
    private(set) var loadedSentAccounts: Set<UUID> = []
    private var loadingSentTasks: [UUID: Task<Void, Never>] = [:]

    var entryCount: Int {
        entriesByAccount.values.reduce(0) { $0 + $1.count }
    }

    func entries(for accountID: UUID) -> [Entry] {
        Array((entriesByAccount[accountID] ?? [:]).values)
    }

    func record(_ addresses: [MailAddress], in accountID: UUID, at date: Date = .distantPast) {
        guard !addresses.isEmpty else { return }
        var table = entriesByAccount.removeValue(forKey: accountID) ?? [:]
        record(addresses, into: &table, at: date)
        if !table.isEmpty { entriesByAccount[accountID] = table }
    }

    func harvest(summaries: [MailThreadSummary]) {
        guard !summaries.isEmpty else { return }
        var activeAccountID: UUID?
        var activeTable: [String: Entry] = [:]
        func flush() {
            if let id = activeAccountID, !activeTable.isEmpty {
                entriesByAccount[id] = activeTable
            }
            activeAccountID = nil
            activeTable = [:]
        }
        for summary in summaries {
            let accountID = summary.id.accountID
            if activeAccountID != accountID {
                flush()
                activeAccountID = accountID
                activeTable = entriesByAccount.removeValue(forKey: accountID) ?? [:]
            }
            record(summary.senders, into: &activeTable, at: summary.date)
            if let recipients = summary.recipients {
                record(recipients, into: &activeTable, at: summary.date)
            }
        }
        flush()
    }

    func harvest(thread: MailThread) {
        let accountID = thread.summary.id.accountID
        var table = entriesByAccount.removeValue(forKey: accountID) ?? [:]
        for message in thread.messages {
            record([message.from], into: &table, at: message.date)
            record(message.to, into: &table, at: message.date)
            record(message.cc, into: &table, at: message.date)
            record(message.replyTo, into: &table, at: message.date)
        }
        if !table.isEmpty { entriesByAccount[accountID] = table }
    }

    private func record(_ addresses: [MailAddress], into table: inout [String: Entry], at date: Date) {
        for raw in addresses {
            let email = raw.address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard email.contains("@"), !email.contains(" ") else { continue }
            let key = email.lowercased()
            let clean = MailAddress(name: raw.name, address: email)
            if var existing = table[key] {
                existing.count += 1
                if date > existing.lastSeen {
                    existing.lastSeen = date
                    if clean.name != nil { existing.address = clean }
                } else if existing.address.name == nil, clean.name != nil {
                    existing.address = clean
                }
                table[key] = existing
            } else {
                table[key] = Entry(address: clean, count: 1, lastSeen: date)
            }
        }
    }

    func markSentLoading(_ accountID: UUID, task: Task<Void, Never>) {
        loadingSentTasks[accountID]?.cancel()
        loadingSentTasks[accountID] = task
    }

    func markSentLoaded(_ accountID: UUID) {
        loadingSentTasks[accountID] = nil
        loadedSentAccounts.insert(accountID)
    }

    func markSentFinishedWithoutLoading(_ accountID: UUID) {
        loadingSentTasks[accountID] = nil
    }

    func needsSentLoad(for accountID: UUID) -> Bool {
        !loadedSentAccounts.contains(accountID) && loadingSentTasks[accountID] == nil
    }

    func forget(accountID: UUID) {
        loadingSentTasks.removeValue(forKey: accountID)?.cancel()
        loadedSentAccounts.remove(accountID)
        entriesByAccount.removeValue(forKey: accountID)
    }

    func forgetAccounts(keeping kept: Set<UUID>) {
        for id in Array(loadingSentTasks.keys) where !kept.contains(id) {
            loadingSentTasks.removeValue(forKey: id)?.cancel()
        }
        loadedSentAccounts.formIntersection(kept)
        entriesByAccount = entriesByAccount.filter { kept.contains($0.key) }
    }

    func clear() {
        for task in loadingSentTasks.values { task.cancel() }
        loadingSentTasks.removeAll()
        loadedSentAccounts.removeAll()
        entriesByAccount.removeAll()
    }

    func suggestions(for query: String, excluding: Set<String> = [], contacts: [MailAddress] = [],
                     limit: Int = 6) -> [MailRecipientSuggestion] {
        let token = Self.currentToken(in: query).lowercased()
        guard !token.isEmpty else { return [] }
        let excluded = Set(excluding.map { $0.lowercased() })

        var merged: [String: (address: MailAddress, count: Int, lastSeen: Date, isContact: Bool)] = [:]
        for table in entriesByAccount.values {
            for (key, entry) in table where !excluded.contains(key) {
                if var current = merged[key] {
                    current.count += entry.count
                    if entry.lastSeen > current.lastSeen {
                        current.lastSeen = entry.lastSeen
                        if entry.address.name != nil { current.address = entry.address }
                    } else if current.address.name == nil, entry.address.name != nil {
                        current.address = entry.address
                    }
                    merged[key] = current
                } else {
                    merged[key] = (entry.address, entry.count, entry.lastSeen, false)
                }
            }
        }
        for contact in contacts {
            let email = contact.address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard email.contains("@"), !email.contains(" ") else { continue }
            let key = email.lowercased()
            guard !excluded.contains(key) else { continue }
            if var current = merged[key] {
                current.isContact = true
                if current.address.name == nil, contact.name != nil { current.address = contact }
                merged[key] = current
            } else {
                merged[key] = (MailAddress(name: contact.name, address: email), 0, .distantPast, true)
            }
        }

        let scored: [(suggestion: MailRecipientSuggestion, score: Int, lastSeen: Date, sortKey: String)] = merged.values.compactMap { item in
            guard let base = Self.matchScore(token: token, address: item.address) else { return nil }
            let frequency = min(item.count * 5, 50)
            let contactBoost = item.isContact ? 15 : 0
            let suggestion = MailRecipientSuggestion(address: item.address, isContact: item.isContact)
            let sortKey = (item.address.name ?? item.address.address).lowercased()
            return (suggestion, base + frequency + contactBoost, item.lastSeen, sortKey)
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                if lhs.lastSeen != rhs.lastSeen { return lhs.lastSeen > rhs.lastSeen }
                return lhs.sortKey < rhs.sortKey
            }
            .prefix(limit)
            .map(\.suggestion)
    }

    static func currentToken(in field: String) -> String {
        let separator = field.lastIndex { $0 == "," || $0 == ";" || $0 == "\n" }
        let tail = separator.map { field[field.index(after: $0)...] } ?? field[...]
        return tail.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func replacingCurrentToken(in field: String, with address: MailAddress) -> String {
        let formatted = MailComposition.formatted(address)
        guard let separator = field.lastIndex(where: { $0 == "," || $0 == ";" || $0 == "\n" }) else {
            return formatted + ", "
        }
        let prefix = field[...separator].trimmingCharacters(in: .whitespaces)
        return prefix + " " + formatted + ", "
    }

    private static func matchScore(token: String, address: MailAddress) -> Int? {
        let email = address.address.lowercased()
        let name = (address.name ?? "").lowercased()
        if !name.isEmpty, name.hasPrefix(token) { return 400 }
        if email.hasPrefix(token) { return 350 }
        if !name.isEmpty, name.split(whereSeparator: { $0.isWhitespace || $0 == "." || $0 == "-" })
            .contains(where: { $0.hasPrefix(token) }) { return 300 }
        if !name.isEmpty, name.contains(token) { return 220 }
        if email.contains(token) { return 200 }
        return nil
    }
}
