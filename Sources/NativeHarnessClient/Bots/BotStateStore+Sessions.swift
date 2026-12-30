import Foundation

extension BotStateStore {
    private static let linkColumns = """
        bot_id, task_id, harness_id, account_id, session_id, last_delivered_definition_revision,
        last_delivered_memory_revision, updated_at, last_delivered_promise_revision, needs_full_delivery, retired_at,
        read_private
        """

    func linkSession(_ link: BotSessionLink) throws {
        try locked {
            try requireBot(link.botID)
            if link.isCurrent {
                try database.run("UPDATE session_links SET retired_at = ? WHERE bot_id = ? AND task_id != ? AND retired_at IS NULL;",
                                 [BotSQLValue(now()), .text(link.botID), .text(link.taskID)])
            }
            try database.run("DELETE FROM session_links WHERE bot_id = ? AND task_id = ?;", [.text(link.botID), .text(link.taskID)])
            try database.run("INSERT INTO session_links (\(Self.linkColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
                             [.text(link.botID), .text(link.taskID), .text(link.harnessID), BotSQLValue(link.accountID),
                              BotSQLValue(link.sessionID), BotSQLValue(link.lastDeliveredDefinitionRevision),
                              BotSQLValue(link.lastDeliveredMemoryRevision), BotSQLValue(now()),
                              BotSQLValue(link.lastDeliveredPromiseRevision), .int(link.needsFullDelivery ? 1 : 0),
                              BotSQLValue(link.retiredAt), .int(link.readPrivate ? 1 : 0)])
        }
    }

    func markDelivered(botID: String, taskID: String, definitionRevision: Int?, memoryRevision: Int?,
                       promiseRevision: Int? = nil, full: Bool = false) throws {
        try locked {
            let changed = try database.run("""
                UPDATE session_links SET
                    last_delivered_definition_revision = COALESCE(?, last_delivered_definition_revision),
                    last_delivered_memory_revision = COALESCE(?, last_delivered_memory_revision),
                    last_delivered_promise_revision = COALESCE(?, last_delivered_promise_revision),
                    needs_full_delivery = CASE WHEN ? THEN 0 ELSE needs_full_delivery END,
                    updated_at = ?
                WHERE bot_id = ? AND task_id = ?;
                """, [BotSQLValue(definitionRevision), BotSQLValue(memoryRevision), BotSQLValue(promiseRevision),
                      .int(full ? 1 : 0), BotSQLValue(now()), .text(botID), .text(taskID)])
            if changed == 0 { throw BotStateStoreError.notFound(taskID) }
        }
    }

    func markNeedsFullDelivery(botID: String, taskID: String) throws {
        try locked {
            let changed = try database.run("UPDATE session_links SET needs_full_delivery = 1, updated_at = ? WHERE bot_id = ? AND task_id = ?;",
                                           [BotSQLValue(now()), .text(botID), .text(taskID)])
            if changed == 0 { throw BotStateStoreError.notFound(taskID) }
        }
    }

    func markReadPrivate(botID: String, taskID: String) throws {
        try locked {
            let changed = try database.run("UPDATE session_links SET read_private = 1 WHERE bot_id = ? AND task_id = ?;",
                                           [.text(botID), .text(taskID)])
            if changed == 0 { throw BotStateStoreError.notFound(taskID) }
        }
    }

    func sessionLinks(botID: String) throws -> [BotSessionLink] {
        try lock.withLock {
            try linkRows("WHERE bot_id = ? ORDER BY updated_at, task_id", [.text(botID)])
        }
    }

    func currentSession(botID: String) throws -> BotSessionLink? {
        try lock.withLock {
            try linkRows("WHERE bot_id = ? AND retired_at IS NULL ORDER BY updated_at DESC LIMIT 1", [.text(botID)]).first
        }
    }

    func promiseRevision() throws -> Int {
        try lock.withLock { try database.scalar("SELECT value FROM counters WHERE name = 'promise';").int ?? 0 }
    }

    func confirmVendor(_ vendor: String, botID: String) throws {
        try locked {
            try requireBot(botID)
            try database.run("INSERT OR IGNORE INTO vendor_consents (bot_id, vendor, confirmed_at) VALUES (?, ?, ?);",
                             [.text(botID), .text(vendor), BotSQLValue(now())])
        }
    }

    func confirmedVendors(botID: String) throws -> Set<String> {
        try lock.withLock {
            Set(try database.rows("SELECT vendor FROM vendor_consents WHERE bot_id = ?;", [.text(botID)]).compactMap { $0[0].text })
        }
    }

    private func linkRows(_ clause: String, _ values: [BotSQLValue]) throws -> [BotSessionLink] {
        try database.rows("""
            SELECT \(Self.linkColumns), (SELECT memory_resend_revision FROM bots WHERE bots.bot_id = session_links.bot_id)
            FROM session_links \(clause);
            """, values).map { row in
            BotSessionLink(botID: row[0].text ?? "", taskID: row[1].text ?? "", harnessID: row[2].text ?? "",
                           accountID: row[3].text, sessionID: row[4].text, lastDeliveredDefinitionRevision: row[5].int,
                           lastDeliveredMemoryRevision: row[6].int, lastDeliveredPromiseRevision: row[8].int,
                           needsFullDelivery: row[9].int != 0 || (row[12].int ?? 0) > (row[6].int ?? 0), retiredAt: row[10].date,
                           updatedAt: row[7].date ?? .distantPast, readPrivate: row[11].int != 0)
        }
    }
}
