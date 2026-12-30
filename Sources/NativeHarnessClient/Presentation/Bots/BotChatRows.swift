import Foundation

struct BotChatRow: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case person(String)
        case bot(String)
        case remembered(BotMemory)
        case promised(BotPromise)
        case action(BotActivity)
        case notSent(BotOutboxItem)
        case failed(String)
    }

    var id: String
    var date: Date
    var kind: Kind
    var position: Int?

    var isNote: Bool {
        switch kind {
        case .remembered, .promised, .action: true
        case .person, .bot, .notSent, .failed: false
        }
    }
}

enum BotChatRows {
    static let shownActivityKinds: Set<String> = [
        BotActivityKind.memoryTidied, BotActivityKind.promisePaused, BotActivityKind.blocked,
        BotActivityKind.digestUnopened
    ]

    static func shows(_ activity: BotActivity) -> Bool {
        shownActivityKinds.contains(activity.kind) || activity.kind.hasPrefix("sent.")
    }

    static func build(items: [ConversationArchiveItem], memories: [BotMemory], promises: [BotPromise],
                      activity: [BotActivity], outbox: [BotOutboxItem], conversation: String,
                      failure: (date: Date, message: String)? = nil) -> [BotChatRow] {
        var rows: [BotChatRow] = []
        for item in items {
            guard let text = item.payload.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                continue
            }
            switch item.kind {
            case .userMessage:
                guard let said = personText(text) else { continue }
                rows.append(BotChatRow(id: "item-\(item.sequence)", date: item.timestamp, kind: .person(said),
                                       position: item.position))
            case .assistantMessage:
                guard text != BotProactive.quietReply else { continue }
                rows.append(BotChatRow(id: "item-\(item.sequence)", date: item.timestamp, kind: .bot(text),
                                       position: item.position))
            default:
                continue
            }
        }
        for memory in memories where memory.status != .forgotten && memory.source?.taskID == conversation {
            rows.append(BotChatRow(id: "memory-" + memory.id, date: memory.createdAt, kind: .remembered(memory),
                                   position: memory.source?.position))
        }
        for promise in promises where promise.source?.taskID == conversation {
            rows.append(BotChatRow(id: "promise-" + promise.id, date: promise.createdAt, kind: .promised(promise),
                                   position: promise.source?.position))
        }
        for entry in activity where shows(entry) {
            rows.append(BotChatRow(id: "activity-" + entry.id, date: entry.timestamp, kind: .action(entry),
                                   position: entry.source?.position))
        }
        for item in outbox {
            rows.append(BotChatRow(id: "outbox-" + item.id, date: item.date, kind: .notSent(item)))
        }
        if let failure {
            rows.append(BotChatRow(id: "failure", date: failure.date, kind: .failed(failure.message)))
        }
        return rows.enumerated().sorted { left, right in
            left.element.date == right.element.date ? left.offset < right.offset : left.element.date < right.element.date
        }.map(\.element)
    }

    static func personText(_ text: String) -> String? {
        let message = YardletContextEnvelope.parse(text)?.message ?? text
        guard TaskMessage.parse(message) == nil else { return nil }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func startsNewDay(_ row: BotChatRow, after previous: BotChatRow?, calendar: Calendar = .autoupdatingCurrent)
        -> Bool {
        guard let previous else { return true }
        return !calendar.isDate(row.date, inSameDayAs: previous.date)
    }
}

struct BotOutboxItem: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var botID: String
    var text: String
    var date: Date
}

struct BotOutbox: Sendable {
    let url: URL?
    private(set) var items: [BotOutboxItem] = []

    init(url: URL?) {
        self.url = url
        if let url, let data = try? Data(contentsOf: url),
           let saved = try? JSONDecoder().decode([BotOutboxItem].self, from: data) {
            items = saved
        }
    }

    func items(for botID: String) -> [BotOutboxItem] { items.filter { $0.botID == botID } }

    mutating func add(_ item: BotOutboxItem) {
        items.append(item)
        save()
    }

    mutating func take(for botID: String) -> [BotOutboxItem] {
        let taken = items(for: botID)
        guard !taken.isEmpty else { return [] }
        items.removeAll { $0.botID == botID }
        save()
        return taken
    }

    mutating func remove(botID: String) {
        _ = take(for: botID)
    }

    private func save() {
        guard let url else { return }
        if items.isEmpty {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(items).write(to: url, options: .atomic)
    }
}
