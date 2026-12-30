import Foundation

extension BotStateStore {
    private static let memoryColumns = """
        id, scope, workspace_id, bot_id, origin_bot_id, text, normalized_key, provenance, created_at, updated_at,
        source_task_id, source_position, status, revision
        """

    @discardableResult
    func remember(_ text: String, scope: BotMemoryScope, botID: String, provenance: BotMemoryProvenance,
                  source: BotSourceRef? = nil, batchID: String? = nil, overridingForgotten: Bool = false) throws -> BotMemory {
        try locked {
            try requireBot(botID)
            guard let workspaceID = try database.scalar("SELECT workspace_id FROM bots WHERE bot_id = ?;", [.text(botID)]).text
            else { throw BotStateStoreError.unknownBot(botID) }
            let key = BotMemoryText.normalizedKey(text)
            let owner: String? = scope == .currentState ? botID : nil
            let status: BotMemoryStatus = provenance == .external ? .pendingConfirmation : .active
            if let existing = try memoryRows("""
                WHERE workspace_id = ? AND scope = ? AND bot_id IS ? AND normalized_key = ?
                ORDER BY status = 'forgotten' DESC LIMIT 1
                """, [.text(workspaceID), .text(scope.rawValue), BotSQLValue(owner), .text(key)]).first {
                guard existing.status == .forgotten else { return existing }
                guard overridingForgotten, provenance == .person else { throw BotStateStoreError.forgotten(existing.id) }
                return try changeMemory(existing, batchID: batchID) {
                    $0.text = text
                    $0.provenance = provenance
                    $0.status = status
                    $0.source = source
                }
            }
            let created = now()
            var memory = BotMemory(id: UUID().uuidString, scope: scope, workspaceID: workspaceID, botID: owner,
                                   originBotID: scope == .aboutMe ? botID : nil, text: text, normalizedKey: key,
                                   provenance: provenance, createdAt: created, updatedAt: created, source: source,
                                   status: status, revision: try bump("memory"))
            try database.run("INSERT INTO memories (\(Self.memoryColumns)) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
                             values(memory))
            try recordPrior(nil, of: memory.id, batchID: batchID)
            memory.revision = try database.scalar("SELECT revision FROM memories WHERE id = ?;", [.text(memory.id)]).int ?? 0
            return memory
        }
    }

    @discardableResult
    func updateMemory(_ id: String, text: String, batchID: String? = nil) throws -> BotMemory {
        try locked {
            let memory = try existingMemory(id)
            let key = BotMemoryText.normalizedKey(text)
            if key != memory.normalizedKey, try database.scalar("""
                SELECT 1 FROM memories WHERE workspace_id = ? AND scope = ? AND bot_id IS ? AND normalized_key = ?
                AND status = 'forgotten' AND id != ?;
                """, [.text(memory.workspaceID), .text(memory.scope.rawValue), BotSQLValue(memory.botID), .text(key),
                      .text(id)]).int == 1 {
                throw BotStateStoreError.forgotten(id)
            }
            return try changeMemory(memory, batchID: batchID) { $0.text = text }
        }
    }

    @discardableResult
    func forgetMemory(_ id: String, batchID: String? = nil) throws -> BotMemory {
        try locked { try changeMemory(try existingMemory(id), batchID: batchID) { $0.status = .forgotten } }
    }

    @discardableResult
    func confirmMemory(_ id: String) throws -> BotMemory {
        try locked { try changeMemory(try existingMemory(id), batchID: nil) { $0.status = .active } }
    }

    func undoLastMemoryChange(_ id: String) throws {
        try locked {
            let revision = try database.scalar("""
                SELECT MAX(id) FROM memory_revisions WHERE memory_id = ? AND undone = 0;
                """, [.text(id)]).int
            guard let revision else { throw BotStateStoreError.notFound(id) }
            try undo(revisions: [revision])
        }
    }

    func undoMemoryBatch(_ batchID: String) throws {
        try locked { try undoBatch(batchID) }
    }

    func undoBatch(_ batchID: String) throws {
        let ids = try database.rows("""
            SELECT id FROM memory_revisions WHERE batch_id = ? AND undone = 0 ORDER BY id DESC;
            """, [.text(batchID)]).compactMap { $0[0].int }
        try undo(revisions: ids)
    }

    func memories(forBot botID: String, includingForgotten: Bool = false) throws -> [BotMemory] {
        try lock.withLock {
            guard let workspaceID = try database.scalar("SELECT workspace_id FROM bots WHERE bot_id = ?;", [.text(botID)]).text
            else { throw BotStateStoreError.unknownBot(botID) }
            return try memoryRows("""
                WHERE ((scope = 'aboutMe' AND workspace_id = ?) OR (scope = 'currentState' AND bot_id = ?))
                AND (? OR status != 'forgotten') ORDER BY scope, created_at, id
                """, [.text(workspaceID), .text(botID), .int(includingForgotten ? 1 : 0)])
        }
    }

    func memory(_ id: String) throws -> BotMemory? {
        try lock.withLock { try memoryRows("WHERE id = ?", [.text(id)]).first }
    }

    func memoryRevision() throws -> Int {
        try lock.withLock { try database.scalar("SELECT value FROM counters WHERE name = 'memory';").int ?? 0 }
    }

    private func existingMemory(_ id: String) throws -> BotMemory {
        guard let memory = try memoryRows("WHERE id = ?", [.text(id)]).first else { throw BotStateStoreError.notFound(id) }
        return memory
    }

    private func changeMemory(_ memory: BotMemory, batchID: String?, _ change: (inout BotMemory) -> Void) throws -> BotMemory {
        var updated = memory
        change(&updated)
        updated.normalizedKey = BotMemoryText.normalizedKey(updated.text)
        updated.updatedAt = now()
        updated.revision = try bump("memory")
        try recordPrior(memory, of: memory.id, batchID: batchID)
        if memory.status != .pendingConfirmation, updated.status != .forgotten,
           updated.text != memory.text || updated.status != memory.status {
            try resendWholeMemory(to: memory)
        }
        try database.run("""
            UPDATE memories SET text = ?, normalized_key = ?, provenance = ?, updated_at = ?, source_task_id = ?,
            source_position = ?, status = ?, revision = ? WHERE id = ?;
            """, [.text(updated.text), .text(updated.normalizedKey), .text(updated.provenance.rawValue),
                  BotSQLValue(updated.updatedAt), BotSQLValue(updated.source?.taskID), BotSQLValue(updated.source?.position),
                  .text(updated.status.rawValue), BotSQLValue(updated.revision), .text(updated.id)])
        return updated
    }

    private func resendWholeMemory(to memory: BotMemory) throws {
        try database.run("""
            UPDATE bots SET memory_resend_revision = ? WHERE (? = 'aboutMe' AND workspace_id = ?) OR bot_id = ?;
            """, [BotSQLValue(try bump("memory")), .text(memory.scope.rawValue), .text(memory.workspaceID),
                  BotSQLValue(memory.botID)])
    }

    private func recordPrior(_ prior: BotMemory?, of id: String, batchID: String?) throws {
        try database.run("""
            INSERT INTO memory_revisions (memory_id, batch_id, recorded_at, prior_exists, prior_text,
            prior_normalized_key, prior_provenance, prior_status) VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """, [.text(id), BotSQLValue(batchID), BotSQLValue(now()), .int(prior == nil ? 0 : 1), BotSQLValue(prior?.text),
                  BotSQLValue(prior?.normalizedKey), BotSQLValue(prior?.provenance.rawValue), BotSQLValue(prior?.status.rawValue)])
    }

    private func undo(revisions: [Int]) throws {
        for revision in revisions {
            guard let row = try database.rows("""
                SELECT memory_id, prior_exists, prior_text, prior_normalized_key, prior_provenance, prior_status
                FROM memory_revisions WHERE id = ? AND undone = 0;
                """, [BotSQLValue(revision)]).first, let memoryID = row[0].text else { continue }
            let later = try database.scalar("""
                SELECT COUNT(*) FROM memory_revisions WHERE memory_id = ? AND id > ? AND undone = 0;
                """, [.text(memoryID), BotSQLValue(revision)]).int ?? 0
            guard later == 0 else {
                try database.run("UPDATE memory_revisions SET undone = 1 WHERE id = ?;", [BotSQLValue(revision)])
                continue
            }
            if let current = try memoryRows("WHERE id = ?", [.text(memoryID)]).first,
               current.status != .pendingConfirmation {
                try resendWholeMemory(to: current)
            }
            if row[1].int == 0 {
                _ = try bump("memory")
                try database.run("DELETE FROM memories WHERE id = ?;", [.text(memoryID)])
                continue
            }
            try database.run("""
                UPDATE memories SET text = ?, normalized_key = ?, provenance = ?, status = ?, updated_at = ?, revision = ?
                WHERE id = ?;
                """, [row[2], row[3], row[4], row[5], BotSQLValue(now()), BotSQLValue(try bump("memory")), .text(memoryID)])
            try database.run("UPDATE memory_revisions SET undone = 1 WHERE id = ?;", [BotSQLValue(revision)])
        }
    }

    private func memoryRows(_ clause: String, _ values: [BotSQLValue]) throws -> [BotMemory] {
        try database.rows("SELECT \(Self.memoryColumns) FROM memories \(clause);", values).map { row in
            BotMemory(id: row[0].text ?? "", scope: BotMemoryScope(rawValue: row[1].text ?? "") ?? .currentState,
                      workspaceID: row[2].text ?? "", botID: row[3].text, originBotID: row[4].text, text: row[5].text ?? "",
                      normalizedKey: row[6].text ?? "",
                      provenance: BotMemoryProvenance(rawValue: row[7].text ?? "") ?? .botInference,
                      createdAt: row[8].date ?? .distantPast, updatedAt: row[9].date ?? .distantPast,
                      source: row[10].text.map { BotSourceRef(taskID: $0, position: row[11].int) },
                      status: BotMemoryStatus(rawValue: row[12].text ?? "") ?? .active, revision: row[13].int ?? 0)
        }
    }

    private func values(_ memory: BotMemory) -> [BotSQLValue] {
        [.text(memory.id), .text(memory.scope.rawValue), .text(memory.workspaceID), BotSQLValue(memory.botID),
         BotSQLValue(memory.originBotID), .text(memory.text), .text(memory.normalizedKey), .text(memory.provenance.rawValue),
         BotSQLValue(memory.createdAt), BotSQLValue(memory.updatedAt), BotSQLValue(memory.source?.taskID),
         BotSQLValue(memory.source?.position), .text(memory.status.rawValue), BotSQLValue(memory.revision)]
    }
}
