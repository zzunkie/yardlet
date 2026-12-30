import Foundation

struct BotTurnMark: Equatable, Sendable {
    var botID: String
    var taskID: String
    var position: Int?
    var kind: BotWork.Kind
    var tainted: Bool
    var at: Date
}

struct BotUsageTotals: Equatable, Sendable {
    var turns = 0
    var inputTokens = 0
    var outputTokens = 0
    var costUSD: Double?

    var tokens: Int { inputTokens + outputTokens }
}

struct BotUsageWeek: Equatable, Sendable {
    var since: Date
    var categories: [BotUsageCategory: BotUsageTotals]

    var total: BotUsageTotals {
        categories.values.reduce(into: BotUsageTotals()) { sum, part in
            sum.turns += part.turns
            sum.inputTokens += part.inputTokens
            sum.outputTokens += part.outputTokens
            if let cost = part.costUSD { sum.costUSD = (sum.costUSD ?? 0) + cost }
        }
    }

    func share(of category: BotUsageCategory) -> Double {
        let total = total
        let part = categories[category] ?? BotUsageTotals()
        if total.tokens > 0 { return Double(part.tokens) / Double(total.tokens) }
        return total.turns > 0 ? Double(part.turns) / Double(total.turns) : 0
    }
}

extension BotStateStore {
    func recordTurn(_ mark: BotTurnMark, usage: BotTurnUsage?, category: BotUsageCategory) throws {
        try locked {
            try requireBot(mark.botID)
            try database.run("""
                INSERT INTO turn_marks (bot_id, task_id, position, kind, tainted, at) VALUES (?, ?, ?, ?, ?, ?);
                """, [.text(mark.botID), .text(mark.taskID), BotSQLValue(mark.position), .text(mark.kind.rawValue),
                      .int(mark.tainted ? 1 : 0), BotSQLValue(mark.at)])
            try insertUsage(botID: mark.botID, category: category, usage: usage, at: mark.at)
        }
    }

    func recordUsage(botID: String, category: BotUsageCategory, usage: BotTurnUsage?) throws {
        try locked {
            try requireBot(botID)
            try insertUsage(botID: botID, category: category, usage: usage, at: now())
        }
    }

    func turnMarks(botID: String, after: Date?, through: Date? = nil) throws -> [BotTurnMark] {
        try lock.withLock {
            try database.rows("""
                SELECT bot_id, task_id, position, kind, tainted, at FROM turn_marks
                WHERE bot_id = ? AND at > ? AND at <= ? ORDER BY at, id;
                """, [.text(botID), BotSQLValue(after ?? .distantPast), BotSQLValue(through ?? .distantFuture)]).map { row in
                BotTurnMark(botID: row[0].text ?? botID, taskID: row[1].text ?? "", position: row[2].int,
                            kind: BotWork.Kind(rawValue: row[3].text ?? "") ?? .person, tainted: row[4].int == 1,
                            at: row[5].date ?? .distantPast)
            }
        }
    }

    func weeklyUsage(botID: String) throws -> BotUsageWeek {
        let since = now().addingTimeInterval(-BotLimits.usageWindow)
        return try lock.withLock {
            var categories: [BotUsageCategory: BotUsageTotals] = [:]
            for row in try database.rows("""
                SELECT category, COUNT(*), SUM(input_tokens), SUM(output_tokens), SUM(cost), COUNT(cost) FROM usage_records
                WHERE bot_id = ? AND at >= ? GROUP BY category;
                """, [.text(botID), BotSQLValue(since)]) {
                guard let category = row[0].text.flatMap(BotUsageCategory.init(rawValue:)) else { continue }
                categories[category] = BotUsageTotals(turns: row[1].int ?? 0, inputTokens: row[2].int ?? 0,
                                                      outputTokens: row[3].int ?? 0,
                                                      costUSD: (row[5].int ?? 0) > 0 ? row[4].double : nil)
            }
            return BotUsageWeek(since: since, categories: categories)
        }
    }

    @discardableResult
    func recordActivityOnce(botID: String, kind: String, summary: String, targetRef: String? = nil,
                            idempotencyKey: String) throws -> BotActivity? {
        try locked {
            try requireBot(botID)
            guard try database.scalar("SELECT 1 FROM activity WHERE bot_id = ? AND idempotency_key = ?;",
                                      [.text(botID), .text(idempotencyKey)]).int != 1 else { return nil }
            return try insertActivity(botID: botID, kind: kind, summary: summary, targetRef: targetRef,
                                      idempotencyKey: idempotencyKey)
        }
    }

    func recordDigest(botID: String, source: String, title: String) throws {
        try locked {
            try requireBot(botID)
            try database.run("INSERT INTO digests (bot_id, source, title, delivered_at) VALUES (?, ?, ?, ?);",
                             [.text(botID), .text(source), .text(title), BotSQLValue(now())])
        }
    }

    func markConversationRead(botID: String, at time: Date? = nil) throws {
        try locked {
            try requireBot(botID)
            try database.run("""
                INSERT INTO conversation_reads (bot_id, read_at) VALUES (?, ?)
                ON CONFLICT(bot_id) DO UPDATE SET read_at = MAX(read_at, excluded.read_at);
                """, [.text(botID), BotSQLValue(time ?? now())])
        }
    }

    func unopenedDigests(botID: String, olderThan window: TimeInterval) throws -> [(source: String, title: String)] {
        try lock.withLock {
            let read = try database.scalar("SELECT read_at FROM conversation_reads WHERE bot_id = ?;", [.text(botID)]).date
            let cutoff = now().addingTimeInterval(-window)
            return try database.rows("""
                SELECT source, MAX(title), MIN(delivered_at) FROM digests WHERE bot_id = ? AND delivered_at > ?
                GROUP BY source HAVING MIN(delivered_at) <= ? ORDER BY source;
                """, [.text(botID), BotSQLValue(read ?? .distantPast), BotSQLValue(cutoff)]).compactMap { row in
                row[0].text.map { ($0, row[1].text ?? "") }
            }
        }
    }

    private func insertUsage(botID: String, category: BotUsageCategory, usage: BotTurnUsage?, at time: Date) throws {
        try database.run("""
            INSERT INTO usage_records (bot_id, at, category, input_tokens, output_tokens, cost) VALUES (?, ?, ?, ?, ?, ?);
            """, [.text(botID), BotSQLValue(time), .text(category.rawValue), BotSQLValue(usage?.inputTokens ?? 0),
                  BotSQLValue(usage?.outputTokens ?? 0), usage?.costUSD.map(BotSQLValue.double) ?? .null])
    }
}
