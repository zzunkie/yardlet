import Foundation

struct BotStoredPending: Equatable, Sendable {
    var createdAt: Date
    var snapshot: BotDefinitionSnapshot
    var rollbackOf: Int?
}

extension BotStateStore {
    @discardableResult
    func applyRevision(_ snapshot: BotDefinitionSnapshot, botID: String, summary: String) throws -> BotDefinitionRevision {
        try locked {
            try requireBot(botID)
            let created = now()
            try database.run("""
                INSERT INTO definition_revisions (bot_id, created_at, summary, definition_text, instructions, content_hash)
                VALUES (?, ?, ?, ?, ?, ?);
                """, [.text(botID), BotSQLValue(created), .text(summary), .text(snapshot.definitionText),
                      .text(snapshot.instructions), .text(snapshot.contentHash)])
            let id = try database.scalar("SELECT last_insert_rowid();").int ?? 0
            try database.run("UPDATE bots SET active_revision_id = ? WHERE bot_id = ?;", [BotSQLValue(id), .text(botID)])
            try database.run("DELETE FROM definition_pending WHERE bot_id = ?;", [.text(botID)])
            return BotDefinitionRevision(id: id, botID: botID, createdAt: created, summary: summary, snapshot: snapshot)
        }
    }

    func activeRevision(botID: String) throws -> BotDefinitionRevision? {
        try lock.withLock {
            try revisionRows("""
                SELECT r.id, r.bot_id, r.created_at, r.summary, r.definition_text, r.instructions
                FROM definition_revisions r JOIN bots b ON b.active_revision_id = r.id WHERE b.bot_id = ?;
                """, botID).first
        }
    }

    func revisions(botID: String) throws -> [BotDefinitionRevision] {
        try lock.withLock {
            try revisionRows("""
                SELECT id, bot_id, created_at, summary, definition_text, instructions
                FROM definition_revisions WHERE bot_id = ? ORDER BY id;
                """, botID)
        }
    }

    func revision(_ id: Int, botID: String) throws -> BotDefinitionRevision? {
        try revisions(botID: botID).first { $0.id == id }
    }

    private func revisionRows(_ sql: String, _ botID: String) throws -> [BotDefinitionRevision] {
        try database.rows(sql, [.text(botID)]).map { row in
            BotDefinitionRevision(id: row[0].int ?? 0, botID: row[1].text ?? botID, createdAt: row[2].date ?? .distantPast,
                                  summary: row[3].text ?? "",
                                  snapshot: BotDefinitionSnapshot(definitionText: row[4].text ?? "", instructions: row[5].text ?? ""))
        }
    }

    func stagePending(_ snapshot: BotDefinitionSnapshot, botID: String, rollbackOf: Int? = nil) throws {
        try locked {
            try requireBot(botID)
            if try database.scalar("SELECT content_hash FROM definition_pending WHERE bot_id = ?;", [.text(botID)]).text
                == snapshot.contentHash { return }
            try database.run("DELETE FROM definition_pending WHERE bot_id = ?;", [.text(botID)])
            try database.run("""
                INSERT INTO definition_pending (bot_id, created_at, definition_text, instructions, content_hash, rollback_of)
                VALUES (?, ?, ?, ?, ?, ?);
                """, [.text(botID), BotSQLValue(now()), .text(snapshot.definitionText), .text(snapshot.instructions),
                      .text(snapshot.contentHash), BotSQLValue(rollbackOf)])
        }
    }

    func pending(botID: String) throws -> BotStoredPending? {
        try lock.withLock {
            try database.rows("""
                SELECT created_at, definition_text, instructions, rollback_of FROM definition_pending WHERE bot_id = ?;
                """, [.text(botID)]).first.map { row in
                BotStoredPending(createdAt: row[0].date ?? .distantPast,
                                 snapshot: BotDefinitionSnapshot(definitionText: row[1].text ?? "", instructions: row[2].text ?? ""),
                                 rollbackOf: row[3].int)
            }
        }
    }

    func clearPending(botID: String) throws {
        try locked { try database.run("DELETE FROM definition_pending WHERE bot_id = ?;", [.text(botID)]) }
    }
}
