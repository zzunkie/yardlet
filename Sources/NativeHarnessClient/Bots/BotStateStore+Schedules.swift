import Foundation

struct BotScheduleState: Equatable, Sendable {
    var botID: String
    var key: String
    var scanFloor: Date
    var lastSlot: Date?
    var consecutiveFailures = 0
    var paused = false
}

struct BotScheduleRun: Equatable, Sendable, Identifiable {
    var id: String
    var botID: String
    var key: String
    var slot: Date
    var claimedAt: Date
    var deliveredAt: Date?
    var attempts = 0
    var abandoned = false
}

extension BotStateStore {
    func scheduleState(botID: String, key: String) throws -> BotScheduleState {
        try locked {
            try requireBot(botID)
            try database.run("""
                INSERT OR IGNORE INTO schedule_states (bot_id, schedule_key, scan_floor) VALUES (?, ?, ?);
                """, [.text(botID), .text(key), BotSQLValue(now())])
            return try stateRow(botID: botID, key: key) ?? BotScheduleState(botID: botID, key: key, scanFloor: now())
        }
    }

    func forgetSchedules(botID: String, keeping keys: Set<String>) throws {
        try locked {
            let stored = try database.rows("SELECT schedule_key FROM schedule_states WHERE bot_id = ?;", [.text(botID)])
                .compactMap { $0[0].text }
            for key in stored where !keys.contains(key) {
                try database.run("DELETE FROM schedule_states WHERE bot_id = ? AND schedule_key = ?;", [.text(botID), .text(key)])
                try database.run("UPDATE schedule_runs SET abandoned = 1 WHERE bot_id = ? AND schedule_key = ? AND delivered_at IS NULL;",
                                 [.text(botID), .text(key)])
            }
        }
    }

    func claimScheduleRun(botID: String, key: String, slot: Date) throws -> BotScheduleRun? {
        try locked {
            guard let state = try stateRow(botID: botID, key: key), !state.paused,
                  state.lastSlot.map({ $0 < slot }) ?? true else { return nil }
            let run = BotScheduleRun(id: UUID().uuidString, botID: botID, key: key, slot: slot, claimedAt: now())
            guard try database.run("""
                INSERT OR IGNORE INTO schedule_runs (id, bot_id, schedule_key, slot, claimed_at) VALUES (?, ?, ?, ?, ?);
                """, [.text(run.id), .text(botID), .text(key), BotSQLValue(slot), BotSQLValue(run.claimedAt)]) == 1 else {
                return nil
            }
            try database.run("UPDATE schedule_states SET last_slot = ? WHERE bot_id = ? AND schedule_key = ?;",
                             [BotSQLValue(slot), .text(botID), .text(key)])
            return run
        }
    }

    func skipScheduleSlot(botID: String, key: String, slot: Date) throws {
        try locked {
            try database.run("""
                UPDATE schedule_states SET last_slot = ? WHERE bot_id = ? AND schedule_key = ? AND (last_slot IS NULL OR last_slot < ?);
                """, [BotSQLValue(slot), .text(botID), .text(key), BotSQLValue(slot)])
        }
    }

    func scheduleRun(_ id: String) throws -> BotScheduleRun? {
        try lock.withLock { try runRows("WHERE id = ?", [.text(id)]).first }
    }

    func unsettledScheduleRuns() throws -> [BotScheduleRun] {
        try lock.withLock {
            try runRows("""
                WHERE delivered_at IS NULL AND abandoned = 0 AND EXISTS (SELECT 1 FROM schedule_states s
                WHERE s.bot_id = schedule_runs.bot_id AND s.schedule_key = schedule_runs.schedule_key AND s.paused = 0)
                ORDER BY slot, claimed_at
                """, [])
        }
    }

    @discardableResult
    func settleScheduleRun(_ id: String, succeeded: Bool) throws -> BotScheduleState? {
        try locked {
            guard var run = try runRows("WHERE id = ?", [.text(id)]).first, run.deliveredAt == nil, !run.abandoned else {
                return nil
            }
            if succeeded { run.deliveredAt = now() } else { run.attempts += 1 }
            run.abandoned = !succeeded && run.attempts >= BotLimits.failuresBeforePause
            try database.run("UPDATE schedule_runs SET delivered_at = ?, attempts = ?, abandoned = ? WHERE id = ?;",
                             [BotSQLValue(run.deliveredAt), BotSQLValue(run.attempts), .int(run.abandoned ? 1 : 0), .text(id)])
            try database.run("""
                UPDATE schedule_states SET consecutive_failures = CASE WHEN ? THEN 0 ELSE consecutive_failures + 1 END
                WHERE bot_id = ? AND schedule_key = ?;
                """, [.int(succeeded ? 1 : 0), .text(run.botID), .text(run.key)])
            try database.run("""
                UPDATE schedule_states SET paused = 1 WHERE bot_id = ? AND schedule_key = ? AND consecutive_failures >= ?;
                """, [.text(run.botID), .text(run.key), BotSQLValue(BotLimits.failuresBeforePause)])
            return try stateRow(botID: run.botID, key: run.key)
        }
    }

    func resumeSchedule(botID: String, key: String) throws {
        try locked {
            try database.run("""
                UPDATE schedule_states SET paused = 0, consecutive_failures = 0, scan_floor = ? WHERE bot_id = ? AND schedule_key = ?;
                """, [BotSQLValue(now()), .text(botID), .text(key)])
        }
    }

    private func stateRow(botID: String, key: String) throws -> BotScheduleState? {
        try database.rows("""
            SELECT scan_floor, last_slot, consecutive_failures, paused FROM schedule_states WHERE bot_id = ? AND schedule_key = ?;
            """, [.text(botID), .text(key)]).first.map { row in
            BotScheduleState(botID: botID, key: key, scanFloor: row[0].date ?? .distantPast, lastSlot: row[1].date,
                             consecutiveFailures: row[2].int ?? 0, paused: row[3].int == 1)
        }
    }

    private func runRows(_ clause: String, _ values: [BotSQLValue]) throws -> [BotScheduleRun] {
        try database.rows("""
            SELECT id, bot_id, schedule_key, slot, claimed_at, delivered_at, attempts, abandoned FROM schedule_runs \(clause);
            """, values).map { row in
            BotScheduleRun(id: row[0].text ?? "", botID: row[1].text ?? "", key: row[2].text ?? "",
                           slot: row[3].date ?? .distantPast, claimedAt: row[4].date ?? .distantPast, deliveredAt: row[5].date,
                           attempts: row[6].int ?? 0, abandoned: row[7].int == 1)
        }
    }
}
