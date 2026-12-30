import Foundation

extension BotStateStore {
    private static let firingColumns = "id, promise_id, bot_id, slot, claimed_at, delivered_at, attempts, abandoned"

    func claimPromiseFiring(_ promiseID: String, slot: Date) throws -> BotPromiseFiring? {
        try locked {
            guard let promise = try promiseRows("WHERE id = ?", [.text(promiseID)]).first, promise.status == .open,
                  promise.lastSlot.map({ $0 < slot }) ?? true else { return nil }
            let firing = BotPromiseFiring(id: UUID().uuidString, promiseID: promiseID, botID: promise.botID, slot: slot,
                                          claimedAt: now())
            let inserted = try database.run("""
                INSERT OR IGNORE INTO promise_firings (id, promise_id, bot_id, slot, claimed_at) VALUES (?, ?, ?, ?, ?);
                """, [.text(firing.id), .text(promiseID), .text(promise.botID), BotSQLValue(slot),
                      BotSQLValue(firing.claimedAt)])
            guard inserted == 1 else { return nil }
            try database.run("UPDATE promises SET last_slot = ? WHERE id = ?;", [BotSQLValue(slot), .text(promiseID)])
            return firing
        }
    }

    func expirePromise(_ promiseID: String, slot: Date, outcome: String) throws {
        try locked {
            guard let promise = try promiseRows("WHERE id = ?", [.text(promiseID)]).first, promise.status == .open,
                  promise.lastSlot.map({ $0 < slot }) ?? true else { return }
            _ = try changePromise(promiseID) {
                $0.lastSlot = slot
                $0.lastOutcome = outcome
                if case .once = $0.trigger { $0.status = .completed }
            }
        }
    }

    func promiseFiring(_ id: String) throws -> BotPromiseFiring? {
        try lock.withLock { try firingRows("WHERE id = ?", [.text(id)]).first }
    }

    func unsettledPromiseFirings(botID: String? = nil) throws -> [BotPromiseFiring] {
        try lock.withLock {
            try firingRows("""
                WHERE delivered_at IS NULL AND abandoned = 0 AND (? IS NULL OR bot_id = ?)
                AND promise_id IN (SELECT id FROM promises WHERE status = 'open')
                ORDER BY slot, claimed_at
                """, [BotSQLValue(botID), BotSQLValue(botID)])
        }
    }

    @discardableResult
    func settlePromiseFiring(_ id: String, succeeded: Bool, outcome: String,
                             source: BotSourceRef? = nil) throws -> BotPromiseFiring? {
        try locked {
            guard var firing = try firingRows("WHERE id = ?", [.text(id)]).first,
                  firing.deliveredAt == nil, !firing.abandoned else { return nil }
            if succeeded {
                firing.deliveredAt = now()
            } else {
                firing.attempts += 1
                firing.abandoned = firing.attempts >= BotLimits.failuresBeforePause
            }
            try database.run("UPDATE promise_firings SET delivered_at = ?, attempts = ?, abandoned = ? WHERE id = ?;",
                             [BotSQLValue(firing.deliveredAt), BotSQLValue(firing.attempts), .int(firing.abandoned ? 1 : 0),
                              .text(id)])
            let promise = try changePromiseAfterFiring(firing.promiseID, succeeded: succeeded, outcome: outcome)
            if succeeded {
                try insertActivity(botID: firing.botID, kind: BotActivityKind.promiseKept, summary: promise.title,
                                   targetRef: promise.id, idempotencyKey: "promise-firing-" + id, source: source)
            }
            return firing
        }
    }

    private func firingRows(_ clause: String, _ values: [BotSQLValue]) throws -> [BotPromiseFiring] {
        try database.rows("SELECT \(Self.firingColumns) FROM promise_firings \(clause);", values).map { row in
            BotPromiseFiring(id: row[0].text ?? "", promiseID: row[1].text ?? "", botID: row[2].text ?? "",
                             slot: row[3].date ?? .distantPast, claimedAt: row[4].date ?? .distantPast,
                             deliveredAt: row[5].date, attempts: row[6].int ?? 0, abandoned: row[7].int == 1)
        }
    }
}

enum BotActivityKind {
    static let promiseMade = "promise.made"
    static let promiseCancelled = "promise.cancelled"
    static let promiseKept = "promise.kept"
    static let promisePaused = "promise.paused"
    static let checkedNothing = "checked.nothing"
    static let digestUnopened = "digest.unopened"
    static let blocked = "work.blocked"
    static let memoryTidied = "memory.tidied"
    static let memoryTidyUndone = "memory.tidy.undone"
    static let scheduleRan = "schedule.ran"
    static let eventWoke = "event.woke"
}
