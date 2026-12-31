import Foundation

extension BotStateStore {
    static let callSchema = """
        CREATE TABLE IF NOT EXISTS calls (
            id TEXT PRIMARY KEY,
            conversation_kind TEXT NOT NULL,
            conversation_id TEXT NOT NULL,
            conversation_name TEXT NOT NULL,
            caller_kind TEXT,
            caller_id TEXT,
            caller_name TEXT,
            text TEXT NOT NULL,
            chain_id TEXT NOT NULL,
            created_at REAL NOT NULL,
            owner_read_at REAL
        );
        CREATE INDEX IF NOT EXISTS idx_calls_conversation ON calls(conversation_kind, conversation_id, created_at);
        CREATE TABLE IF NOT EXISTS call_callees (
            call_id TEXT NOT NULL REFERENCES calls(id) ON DELETE CASCADE,
            round INTEGER NOT NULL,
            slot INTEGER NOT NULL,
            kind TEXT NOT NULL,
            target_id TEXT NOT NULL,
            name TEXT NOT NULL,
            status TEXT NOT NULL,
            reply TEXT,
            replied_at REAL,
            PRIMARY KEY (call_id, round, slot)
        );
        CREATE INDEX IF NOT EXISTS idx_call_callees_target ON call_callees(kind, target_id);
        CREATE TABLE IF NOT EXISTS exchange_chains (
            chain_id TEXT PRIMARY KEY,
            count INTEGER NOT NULL,
            paused_at REAL,
            updated_at REAL NOT NULL
        );
        """

    func insertCall(_ call: BotCall) throws {
        try locked {
            try database.run("""
                INSERT INTO calls (id, conversation_kind, conversation_id, conversation_name, caller_kind, caller_id,
                                   caller_name, text, chain_id, created_at, owner_read_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """, [.text(call.id), .text(call.conversation.kind.rawValue), .text(call.conversation.id),
                      .text(call.conversation.name), BotSQLValue(call.caller?.kind.rawValue), BotSQLValue(call.caller?.id),
                      BotSQLValue(call.caller?.name), .text(call.text), .text(call.chainID), BotSQLValue(call.createdAt),
                      BotSQLValue(call.ownerReadAt)])
            var slots: [Int: Int] = [:]
            for callee in call.callees {
                let slot = slots[callee.round, default: 0]
                slots[callee.round] = slot + 1
                try insertCallee(callee, callID: call.id, slot: slot)
            }
        }
    }

    private func insertCallee(_ callee: BotCallee, callID: String, slot: Int) throws {
        try database.run("""
            INSERT INTO call_callees (call_id, round, slot, kind, target_id, name, status, reply, replied_at)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
            """, [.text(callID), BotSQLValue(callee.round), BotSQLValue(slot), .text(callee.party.kind.rawValue),
                  .text(callee.party.id), .text(callee.party.name), .text(callee.status.rawValue),
                  BotSQLValue(callee.reply), BotSQLValue(callee.repliedAt)])
    }

    @discardableResult
    func settleCallee(callID: String, party: BotParty, round: Int = 1, status: BotCalleeStatus,
                      reply: String? = nil, onlyIf current: BotCalleeStatus? = nil) throws -> BotCall? {
        try locked {
            try database.run("""
                UPDATE call_callees SET status = ?, reply = COALESCE(?, reply), replied_at = ?
                WHERE call_id = ? AND round = ? AND kind = ? AND target_id = ? AND status = COALESCE(?, status);
                """, [.text(status.rawValue), BotSQLValue(reply),
                      BotSQLValue(status == .answered || status == .failed ? now() : nil), .text(callID),
                      BotSQLValue(round), .text(party.kind.rawValue), .text(party.id), BotSQLValue(current?.rawValue)])
            return try callRows("WHERE id = ?", [.text(callID)]).first
        }
    }

    func addCallees(_ callees: [BotCallee], toCall callID: String) throws {
        try locked {
            for callee in callees {
                let slot = try database.rows("SELECT COUNT(*) FROM call_callees WHERE call_id = ? AND round = ?;",
                                             [.text(callID), BotSQLValue(callee.round)]).first?[0].int ?? 0
                try insertCallee(callee, callID: callID, slot: slot)
            }
        }
    }

    @discardableResult
    func reopenCallee(callID: String, party: BotParty, round: Int) throws -> BotCall? {
        try locked {
            try database.run("""
                UPDATE call_callees SET status = 'waiting', reply = NULL, replied_at = NULL
                WHERE call_id = ? AND round = ? AND kind = ? AND target_id = ? AND status = 'failed';
                """, [.text(callID), BotSQLValue(round), .text(party.kind.rawValue), .text(party.id)])
            try database.run("UPDATE calls SET owner_read_at = NULL WHERE id = ?;", [.text(callID)])
            return try callRows("WHERE id = ?", [.text(callID)]).first
        }
    }

    @discardableResult
    func stopOpenCallees(callID: String) throws -> BotCall? {
        try locked {
            try database.run("""
                UPDATE call_callees SET status = 'stopped' WHERE call_id = ? AND status IN ('waiting', 'held');
                """, [.text(callID)])
            return try callRows("WHERE id = ?", [.text(callID)]).first
        }
    }

    func deleteCalls(in conversation: BotParty) throws {
        try locked {
            try database.run("DELETE FROM calls WHERE conversation_kind = ? AND conversation_id = ?;",
                             [.text(conversation.kind.rawValue), .text(conversation.id)])
            try database.run("DELETE FROM exchange_chains WHERE chain_id = ?;", [.text(conversation.key)])
        }
    }

    func call(_ id: String) throws -> BotCall? {
        try lock.withLock { try callRows("WHERE id = ?", [.text(id)]).first }
    }

    func calls(in conversation: BotParty) throws -> [BotCall] {
        try lock.withLock {
            try callRows("WHERE conversation_kind = ? AND conversation_id = ? ORDER BY created_at, id",
                         [.text(conversation.kind.rawValue), .text(conversation.id)])
        }
    }

    func calls(answeredBy party: BotParty) throws -> [BotCall] {
        try lock.withLock {
            try callRows("""
                WHERE id IN (SELECT call_id FROM call_callees WHERE kind = ? AND target_id = ?) ORDER BY created_at, id
                """, [.text(party.kind.rawValue), .text(party.id)])
        }
    }

    func unreadCalls(in conversation: BotParty) throws -> [BotCall] {
        try calls(in: conversation).filter { call in
            call.ownerReadAt == nil && call.isFromPerson && !call.callees.contains { $0.status.isOpen }
        }
    }

    func heldCalls(inChain chainID: String) throws -> [BotCall] {
        try lock.withLock {
            try callRows("""
                WHERE chain_id = ? AND id IN (SELECT call_id FROM call_callees WHERE status = 'held') ORDER BY created_at, id
                """, [.text(chainID)])
        }
    }

    func markCallsRead(_ ids: [String]) throws {
        guard !ids.isEmpty else { return }
        try locked {
            for id in ids {
                try database.run("UPDATE calls SET owner_read_at = ? WHERE id = ? AND owner_read_at IS NULL;",
                                 [BotSQLValue(now()), .text(id)])
            }
        }
    }

    func exchangeChain(_ id: String) throws -> BotExchangeChain? {
        try lock.withLock {
            try database.rows("SELECT chain_id, count, paused_at, updated_at FROM exchange_chains WHERE chain_id = ?;",
                              [.text(id)]).first.map { row in
                BotExchangeChain(id: row[0].text ?? id, count: row[1].int ?? 0, pausedAt: row[2].date,
                                 updatedAt: row[3].date ?? .distantPast)
            }
        }
    }

    func claimExchange(_ chainID: String, limit: Int = BotLimits.exchangesWithoutPerson) throws -> BotExchangeClaim {
        try locked {
            let row = try database.rows("SELECT count, paused_at FROM exchange_chains WHERE chain_id = ?;",
                                        [.text(chainID)]).first
            let count = row?[0].int ?? 0
            guard row?[1].date == nil, count < limit else {
                try database.run("""
                    INSERT INTO exchange_chains (chain_id, count, paused_at, updated_at) VALUES (?, ?, ?, ?)
                    ON CONFLICT(chain_id) DO UPDATE SET paused_at = COALESCE(paused_at, excluded.paused_at),
                        updated_at = excluded.updated_at;
                    """, [.text(chainID), BotSQLValue(count), BotSQLValue(now()), BotSQLValue(now())])
                return .paused
            }
            try database.run("""
                INSERT INTO exchange_chains (chain_id, count, paused_at, updated_at) VALUES (?, ?, NULL, ?)
                ON CONFLICT(chain_id) DO UPDATE SET count = excluded.count, updated_at = excluded.updated_at;
                """, [.text(chainID), BotSQLValue(count + 1), BotSQLValue(now())])
            return .allowed(count: count + 1)
        }
    }

    func resetExchanges(_ chainID: String) throws {
        try locked {
            try database.run("""
                INSERT INTO exchange_chains (chain_id, count, paused_at, updated_at) VALUES (?, 0, NULL, ?)
                ON CONFLICT(chain_id) DO UPDATE SET count = 0, paused_at = NULL, updated_at = excluded.updated_at;
                """, [.text(chainID), BotSQLValue(now())])
        }
    }

    func stopHeldCalls(inChain chainID: String) throws -> [BotCall] {
        try locked {
            let held = try callRows("""
                WHERE chain_id = ? AND id IN (SELECT call_id FROM call_callees WHERE status = 'held')
                """, [.text(chainID)])
            try database.run("""
                UPDATE call_callees SET status = 'stopped'
                WHERE status = 'held' AND call_id IN (SELECT id FROM calls WHERE chain_id = ?);
                """, [.text(chainID)])
            return held
        }
    }

    private func callRows(_ clause: String, _ values: [BotSQLValue]) throws -> [BotCall] {
        let calls = try database.rows("""
            SELECT id, conversation_kind, conversation_id, conversation_name, caller_kind, caller_id, caller_name, text,
                   chain_id, created_at, owner_read_at FROM calls \(clause);
            """, values)
        return try calls.compactMap { row in
            guard let id = row[0].text, let kind = row[1].text.flatMap(BotParty.Kind.init(rawValue:)) else { return nil }
            let caller = row[4].text.flatMap(BotParty.Kind.init(rawValue:)).map {
                BotParty(kind: $0, id: row[5].text ?? "", name: row[6].text ?? "")
            }
            let callees = try database.rows("""
                SELECT round, kind, target_id, name, status, reply, replied_at FROM call_callees
                WHERE call_id = ? ORDER BY round, slot;
                """, [.text(id)]).compactMap { callee -> BotCallee? in
                guard let kind = callee[1].text.flatMap(BotParty.Kind.init(rawValue:)) else { return nil }
                return BotCallee(party: BotParty(kind: kind, id: callee[2].text ?? "", name: callee[3].text ?? ""),
                                 round: callee[0].int ?? 1,
                                 status: callee[4].text.flatMap(BotCalleeStatus.init(rawValue:)) ?? .failed,
                                 reply: callee[5].text, repliedAt: callee[6].date, callID: id)
            }
            return BotCall(id: id, conversation: BotParty(kind: kind, id: row[2].text ?? "", name: row[3].text ?? ""),
                           caller: caller, text: row[7].text ?? "", chainID: row[8].text ?? "",
                           createdAt: row[9].date ?? .distantPast, callees: callees, ownerReadAt: row[10].date)
        }
    }
}
