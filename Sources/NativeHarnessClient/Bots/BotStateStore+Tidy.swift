import Foundation

struct BotMemoryTidyRun: Equatable, Sendable, Identifiable {
    var id: String
    var botID: String
    var ranAt: Date
    var through: Date
    var added = 0
    var updated = 0
    var removed = 0
    var refused = 0
    var failure: String?
    var undoneAt: Date?

    var changed: Int { added + updated + removed }
}

extension BotStateStore {
    func lastTidyThrough(botID: String) throws -> Date? {
        try lock.withLock {
            try database.scalar("SELECT MAX(through) FROM memory_tidies WHERE bot_id = ?;", [.text(botID)]).date
        }
    }

    func tidyFailuresInARow(botID: String) throws -> Int {
        try lock.withLock {
            let lastSuccess = try database.scalar("""
                SELECT MAX(ran_at) FROM memory_tidies WHERE bot_id = ? AND failure IS NULL;
                """, [.text(botID)]).date
            return try database.scalar("""
                SELECT COUNT(*) FROM memory_tidies WHERE bot_id = ? AND failure IS NOT NULL AND ran_at > ?;
                """, [.text(botID), BotSQLValue(lastSuccess ?? .distantPast)]).int ?? 0
        }
    }

    func linesAddedByTidy(botID: String, since start: Date) throws -> Int {
        try lock.withLock {
            try database.scalar("""
                SELECT COALESCE(SUM(added), 0) FROM memory_tidies WHERE bot_id = ? AND ran_at >= ? AND undone_at IS NULL;
                """, [.text(botID), BotSQLValue(start)]).int ?? 0
        }
    }

    func recordTidy(_ run: BotMemoryTidyRun) throws {
        try locked {
            try requireBot(run.botID)
            try database.run("""
                INSERT INTO memory_tidies (id, bot_id, ran_at, through, added, updated, removed, refused, failure)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """, [.text(run.id), .text(run.botID), BotSQLValue(run.ranAt), BotSQLValue(run.through),
                      BotSQLValue(run.added), BotSQLValue(run.updated), BotSQLValue(run.removed), BotSQLValue(run.refused),
                      BotSQLValue(run.failure)])
            if run.failure == nil, run.changed > 0 {
                try insertActivity(botID: run.botID, kind: BotActivityKind.memoryTidied, summary: Self.tidySummary(run),
                                   targetRef: run.id, idempotencyKey: "memory-tidy-" + run.id)
            }
        }
    }

    func tidyRun(_ id: String) throws -> BotMemoryTidyRun? {
        try lock.withLock { try tidyRows(id) }
    }

    private func tidyRows(_ id: String) throws -> BotMemoryTidyRun? {
        try database.rows("""
            SELECT id, bot_id, ran_at, through, added, updated, removed, refused, failure, undone_at FROM memory_tidies
            WHERE id = ?;
            """, [.text(id)]).first.map { row in
            BotMemoryTidyRun(id: row[0].text ?? id, botID: row[1].text ?? "", ranAt: row[2].date ?? .distantPast,
                             through: row[3].date ?? .distantPast, added: row[4].int ?? 0, updated: row[5].int ?? 0,
                             removed: row[6].int ?? 0, refused: row[7].int ?? 0, failure: row[8].text, undoneAt: row[9].date)
        }
    }

    func undoTidy(_ id: String) throws -> BotMemoryTidyRun? {
        let undone: Bool = try locked {
            guard let run = try tidyRows(id), run.undoneAt == nil else { return false }
            let addedKeys = try database.rows("""
                SELECT COALESCE((SELECT later.prior_normalized_key FROM memory_revisions later
                    WHERE later.memory_id = r.memory_id AND later.id > r.id ORDER BY later.id LIMIT 1), m.normalized_key)
                FROM memory_revisions r JOIN memories m ON m.id = r.memory_id
                WHERE r.batch_id = ? AND r.prior_exists = 0 AND r.undone = 0;
                """, [.text(id)]).compactMap { $0[0].text }
            try undoBatch(id)
            for key in addedKeys {
                try database.run("INSERT OR IGNORE INTO tidy_refusals (bot_id, normalized_key, recorded_at) VALUES (?, ?, ?);",
                                 [.text(run.botID), .text(key), BotSQLValue(now())])
            }
            try database.run("UPDATE memory_tidies SET undone_at = ? WHERE id = ?;", [BotSQLValue(now()), .text(id)])
            try insertActivity(botID: run.botID, kind: BotActivityKind.memoryTidyUndone, summary: Self.tidySummary(run),
                               targetRef: id, idempotencyKey: "memory-tidy-undone-" + id)
            return true
        }
        return undone ? try tidyRun(id) : nil
    }

    func tidyRefusals(botID: String) throws -> Set<String> {
        try lock.withLock {
            Set(try database.rows("SELECT normalized_key FROM tidy_refusals WHERE bot_id = ?;", [.text(botID)])
                .compactMap { $0[0].text })
        }
    }

    static func tidySummary(_ run: BotMemoryTidyRun) -> String {
        "Tidied \(run.changed) \(run.changed == 1 ? "line" : "lines"): \(run.added) added, \(run.updated) changed, "
            + "\(run.removed) removed"
    }
}
