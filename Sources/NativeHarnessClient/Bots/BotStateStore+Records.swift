import Foundation

extension BotStateStore {
    private static let promiseColumns = """
        id, bot_id, title, task, when_spec, scheduled_task_id, source_task_id, source_position, status,
        consecutive_failures, created_at, updated_at, last_fired_at, last_outcome
        """

    @discardableResult
    func addPromise(botID: String, title: String, task: String, whenSpec: String, scheduledTaskID: String? = nil,
                    source: BotSourceRef? = nil) throws -> BotPromise {
        try locked {
            try requireBot(botID)
            let created = now()
            let promise = BotPromise(id: UUID().uuidString, botID: botID, title: title, task: task, whenSpec: whenSpec,
                                     scheduledTaskID: scheduledTaskID, source: source, createdAt: created, updatedAt: created)
            try database.run("INSERT INTO promises (\(Self.promiseColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
                             values(promise))
            return promise
        }
    }

    @discardableResult
    func updatePromise(_ id: String, _ change: (inout BotPromise) -> Void) throws -> BotPromise {
        try locked {
            guard var promise = try promiseRows("WHERE id = ?", [.text(id)]).first else { throw BotStateStoreError.notFound(id) }
            let original = promise
            change(&promise)
            promise.id = original.id
            promise.botID = original.botID
            promise.createdAt = original.createdAt
            promise.updatedAt = now()
            try database.run("DELETE FROM promises WHERE id = ?;", [.text(id)])
            try database.run("INSERT INTO promises (\(Self.promiseColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
                             values(promise))
            return promise
        }
    }

    @discardableResult
    func recordPromiseFiring(_ id: String, succeeded: Bool, outcome: String) throws -> BotPromise {
        let firedAt = now()
        return try updatePromise(id) { promise in
            promise.lastFiredAt = firedAt
            promise.lastOutcome = outcome
            promise.consecutiveFailures = succeeded ? 0 : promise.consecutiveFailures + 1
            if promise.consecutiveFailures >= BotLimits.failuresBeforePause, promise.status == .open {
                promise.status = .paused
            }
        }
    }

    func promises(botID: String, statuses: Set<BotPromiseStatus>? = nil) throws -> [BotPromise] {
        try lock.withLock {
            try promiseRows("WHERE bot_id = ? ORDER BY created_at, id", [.text(botID)])
                .filter { statuses?.contains($0.status) ?? true }
        }
    }

    private func promiseRows(_ clause: String, _ values: [BotSQLValue]) throws -> [BotPromise] {
        try database.rows("SELECT \(Self.promiseColumns) FROM promises \(clause);", values).map { row in
            BotPromise(id: row[0].text ?? "", botID: row[1].text ?? "", title: row[2].text ?? "", task: row[3].text ?? "",
                       whenSpec: row[4].text ?? "", scheduledTaskID: row[5].text,
                       source: row[6].text.map { BotSourceRef(taskID: $0, position: row[7].int) },
                       status: BotPromiseStatus(rawValue: row[8].text ?? "") ?? .open, consecutiveFailures: row[9].int ?? 0,
                       createdAt: row[10].date ?? .distantPast, updatedAt: row[11].date ?? .distantPast,
                       lastFiredAt: row[12].date, lastOutcome: row[13].text)
        }
    }

    private func values(_ promise: BotPromise) -> [BotSQLValue] {
        [.text(promise.id), .text(promise.botID), .text(promise.title), .text(promise.task), .text(promise.whenSpec),
         BotSQLValue(promise.scheduledTaskID), BotSQLValue(promise.source?.taskID), BotSQLValue(promise.source?.position),
         .text(promise.status.rawValue), BotSQLValue(promise.consecutiveFailures), BotSQLValue(promise.createdAt),
         BotSQLValue(promise.updatedAt), BotSQLValue(promise.lastFiredAt), BotSQLValue(promise.lastOutcome)]
    }

    @discardableResult
    func recordActivity(botID: String, kind: String, summary: String, targetRef: String? = nil,
                        idempotencyKey: String? = nil, source: BotSourceRef? = nil) throws -> BotActivity {
        try locked {
            try requireBot(botID)
            if let idempotencyKey,
               let existing = try activityRows("WHERE bot_id = ? AND idempotency_key = ?", [.text(botID), .text(idempotencyKey)]).first {
                return existing
            }
            let activity = BotActivity(id: UUID().uuidString, botID: botID, timestamp: now(), kind: kind, summary: summary,
                                       targetRef: targetRef, idempotencyKey: idempotencyKey, source: source)
            try database.run("""
                INSERT INTO activity (id, bot_id, timestamp, kind, summary, target_ref, idempotency_key, source_task_id,
                source_position) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """, [.text(activity.id), .text(botID), BotSQLValue(activity.timestamp), .text(kind), .text(summary),
                      BotSQLValue(targetRef), BotSQLValue(idempotencyKey), BotSQLValue(source?.taskID),
                      BotSQLValue(source?.position)])
            return activity
        }
    }

    func activity(botID: String, since: Date? = nil) throws -> [BotActivity] {
        try lock.withLock {
            try activityRows("WHERE bot_id = ? AND timestamp >= ? ORDER BY timestamp, id",
                             [.text(botID), BotSQLValue(since ?? .distantPast)])
        }
    }

    private func activityRows(_ clause: String, _ values: [BotSQLValue]) throws -> [BotActivity] {
        try database.rows("""
            SELECT id, bot_id, timestamp, kind, summary, target_ref, idempotency_key, source_task_id, source_position
            FROM activity \(clause);
            """, values).map { row in
            BotActivity(id: row[0].text ?? "", botID: row[1].text ?? "", timestamp: row[2].date ?? .distantPast,
                        kind: row[3].text ?? "", summary: row[4].text ?? "", targetRef: row[5].text, idempotencyKey: row[6].text,
                        source: row[7].text.map { BotSourceRef(taskID: $0, position: row[8].int) })
        }
    }

    func linkSession(_ link: BotSessionLink) throws {
        try locked {
            try requireBot(link.botID)
            try database.run("DELETE FROM session_links WHERE bot_id = ? AND task_id = ?;", [.text(link.botID), .text(link.taskID)])
            try database.run("""
                INSERT INTO session_links (bot_id, task_id, harness_id, account_id, session_id,
                last_delivered_definition_revision, last_delivered_memory_revision, updated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?);
                """, [.text(link.botID), .text(link.taskID), .text(link.harnessID), BotSQLValue(link.accountID),
                      BotSQLValue(link.sessionID), BotSQLValue(link.lastDeliveredDefinitionRevision),
                      BotSQLValue(link.lastDeliveredMemoryRevision), BotSQLValue(now())])
        }
    }

    func markDelivered(botID: String, taskID: String, definitionRevision: Int?, memoryRevision: Int?) throws {
        try locked {
            let changed = try database.run("""
                UPDATE session_links SET
                    last_delivered_definition_revision = COALESCE(?, last_delivered_definition_revision),
                    last_delivered_memory_revision = COALESCE(?, last_delivered_memory_revision),
                    updated_at = ?
                WHERE bot_id = ? AND task_id = ?;
                """, [BotSQLValue(definitionRevision), BotSQLValue(memoryRevision), BotSQLValue(now()), .text(botID),
                      .text(taskID)])
            if changed == 0 { throw BotStateStoreError.notFound(taskID) }
        }
    }

    func sessionLinks(botID: String) throws -> [BotSessionLink] {
        try lock.withLock {
            try database.rows("""
                SELECT bot_id, task_id, harness_id, account_id, session_id, last_delivered_definition_revision,
                last_delivered_memory_revision, updated_at FROM session_links WHERE bot_id = ? ORDER BY updated_at, task_id;
                """, [.text(botID)]).map { row in
                BotSessionLink(botID: row[0].text ?? "", taskID: row[1].text ?? "", harnessID: row[2].text ?? "",
                               accountID: row[3].text, sessionID: row[4].text, lastDeliveredDefinitionRevision: row[5].int,
                               lastDeliveredMemoryRevision: row[6].int, updatedAt: row[7].date ?? .distantPast)
            }
        }
    }
}
