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
        case guest(BotCallee)
        case asked(BotCallee, String)
        case incoming(BotParty, String)
    }

    var id: String
    var date: Date
    var kind: Kind
    var position: Int?

    var isNote: Bool {
        switch kind {
        case .remembered, .promised, .action, .asked: true
        case .person, .bot, .notSent, .failed, .guest, .incoming: false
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
                      failure: (date: Date, message: String)? = nil, calls: [BotCall] = [],
                      botID: String? = nil) -> [BotChatRow] {
        var rows: [BotChatRow] = []
        var echoes = echoes(of: calls, botID: botID)
        for item in items {
            guard let text = item.payload.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
                continue
            }
            switch item.kind {
            case .userMessage:
                if let message = incoming(text, calls: calls) {
                    if let index = echoes.firstIndex(where: { $0 == message.key }) {
                        echoes.remove(at: index)
                        continue
                    }
                    rows.append(BotChatRow(id: "item-\(item.sequence)", date: item.timestamp,
                                           kind: .incoming(message.sender, message.body), position: item.position))
                    continue
                }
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
        for call in calls {
            rows += callRows(call, botID: botID)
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

    static func callRows(_ call: BotCall, botID: String?) -> [BotChatRow] {
        let here = botID.map { call.conversation.kind == .bot && call.conversation.id == $0 } ?? true
        guard here else { return [] }
        if let caller = call.caller, !caller.sameParty(call.conversation) { return [] }
        var rows: [BotChatRow] = []
        if call.isFromPerson {
            rows.append(BotChatRow(id: "call-\(call.id)-said", date: call.createdAt, kind: .person(call.text)))
        }
        for (slot, callee) in call.callees.enumerated() {
            let id = "call-\(call.id)-\(callee.round)-\(slot)"
            if !call.isFromPerson {
                rows.append(BotChatRow(id: id + "-asked", date: call.createdAt, kind: .asked(callee, call.text)))
            }
            rows.append(BotChatRow(id: id, date: callee.repliedAt ?? call.createdAt, kind: .guest(callee)))
        }
        return rows
    }

    static func echoes(of calls: [BotCall], botID: String?) -> [String] {
        guard let botID else { return [] }
        return calls.flatMap { call -> [String] in
            if call.caller?.sameParty(.bot(botID, name: "")) == true, call.conversation.id == botID {
                return call.callees.compactMap { callee in callee.reply.map { echoKey(callee.party.id, $0) } }
            }
            return []
        }
    }

    static func echoKey(_ senderID: String, _ body: String) -> String {
        senderID + "\u{0}" + body.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let callSenderPrefix = "call:"

    static func incoming(_ text: String, calls: [BotCall]) -> (sender: BotParty, body: String, key: String)? {
        let message = YardletContextEnvelope.parse(text)?.message ?? text
        guard let parsed = TaskMessage.parse(message), parsed.relation != .itself else { return nil }
        if parsed.senderID.hasPrefix(callSenderPrefix) {
            let id = String(parsed.senderID.dropFirst(callSenderPrefix.count))
            guard let call = calls.first(where: { $0.id == id }) else {
                return (BotParty(kind: .bot, id: parsed.senderID, name: parsed.senderName ?? ""), parsed.body, "")
            }
            return (call.conversation, call.text, "")
        }
        let kind: BotParty.Kind = UUID(uuidString: parsed.senderID) != nil ? .task : .bot
        let sender = BotParty(kind: kind, id: parsed.senderID, name: parsed.senderName ?? "")
        return (sender, parsed.body, echoKey(parsed.senderID, parsed.body))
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

    mutating func remove(ids: Set<String>) {
        guard items.contains(where: { ids.contains($0.id) }) else { return }
        items.removeAll { ids.contains($0.id) }
        save()
    }

    mutating func remove(botID: String) {
        remove(ids: Set(items(for: botID).map(\.id)))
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
