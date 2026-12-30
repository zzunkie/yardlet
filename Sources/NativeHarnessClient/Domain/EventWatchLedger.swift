import Foundation

final class EventWatchLedger: @unchecked Sendable {
    static let fileName = "event-watch.sqlite3"

    struct Watch: Equatable, Sendable {
        var id: String
        var actor: String
        var mark: String?
        var baselined: Bool
        var lastChecked: Date?
        var failures: Int
        var blockedNoticeSent: Bool
    }

    struct Pending: Equatable, Sendable {
        var watchID: String
        var item: EventWatchItem
        var seenAt: Date
    }

    private let lock = NSRecursiveLock()
    private let database: BotSQLite

    init(url: URL?) throws {
        database = try BotSQLite(path: url?.standardizedFileURL.nativePath ?? ":memory:")
        try database.execute("PRAGMA busy_timeout = 5000;")
        if url != nil { try database.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;") }
        try database.execute(Self.schema)
    }

    static func url(in dataRoot: URL) -> URL {
        dataRoot.appending(path: fileName, directoryHint: .notDirectory)
    }

    func close() {
        lock.withLock { database.close() }
    }

    private static let schema = """
        CREATE TABLE IF NOT EXISTS watches (
            id TEXT PRIMARY KEY,
            actor TEXT NOT NULL,
            mark TEXT,
            baselined INTEGER NOT NULL DEFAULT 0,
            last_checked REAL,
            failures INTEGER NOT NULL DEFAULT 0,
            blocked_notice INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS seen (
            watch_id TEXT NOT NULL,
            fingerprint TEXT NOT NULL,
            seen_at REAL NOT NULL,
            state TEXT NOT NULL,
            payload TEXT,
            PRIMARY KEY (watch_id, fingerprint)
        );
        CREATE INDEX IF NOT EXISTS idx_seen_pending ON seen(state, watch_id);
        CREATE TABLE IF NOT EXISTS own_changes (
            actor TEXT NOT NULL,
            reference TEXT NOT NULL,
            recorded_at REAL NOT NULL,
            PRIMARY KEY (actor, reference)
        );
        """

    func watch(_ id: String) throws -> Watch? {
        try lock.withLock {
            try database.rows("""
                SELECT id, actor, mark, baselined, last_checked, failures, blocked_notice FROM watches WHERE id = ?;
                """, [.text(id)]).first.map { row in
                Watch(id: row[0].text ?? id, actor: row[1].text ?? "", mark: row[2].text, baselined: row[3].int == 1,
                      lastChecked: row[4].date, failures: row[5].int ?? 0, blockedNoticeSent: row[6].int == 1)
            }
        }
    }

    func watchIDs(actor: String) throws -> [String] {
        try lock.withLock {
            try database.rows("SELECT id FROM watches WHERE actor = ? ORDER BY id;", [.text(actor)]).compactMap { $0[0].text }
        }
    }

    func remove(watch id: String) throws {
        try write {
            try database.run("DELETE FROM watches WHERE id = ?;", [.text(id)])
            try database.run("DELETE FROM seen WHERE watch_id = ?;", [.text(id)])
        }
    }

    func baseline(_ id: String, actor: String, items: [EventWatchItem], mark: String?, at time: Date) throws {
        try write {
            try ensure(id, actor: actor)
            for item in items {
                try database.run("""
                    INSERT OR IGNORE INTO seen (watch_id, fingerprint, seen_at, state) VALUES (?, ?, ?, 'baseline');
                    """, [.text(id), .text(item.fingerprint), BotSQLValue(time)])
            }
            try database.run("""
                UPDATE watches SET baselined = 1, mark = ?, last_checked = ?, failures = 0, blocked_notice = 0 WHERE id = ?;
                """, [BotSQLValue(mark), BotSQLValue(time), .text(id)])
        }
    }

    @discardableResult
    func record(_ items: [EventWatchItem], for id: String, actor: String, mark: String?, at time: Date,
                limit: Int = EventWatchPolicy.itemsPerCheck) throws -> Int {
        try write {
            try ensure(id, actor: actor)
            let own = try ownReferences(actor: actor)
            var added = 0
            for item in items {
                let refreshed = try database.run("""
                    UPDATE seen SET seen_at = ? WHERE watch_id = ? AND fingerprint = ? AND state != 'pending';
                    """, [BotSQLValue(time), .text(id), .text(item.fingerprint)])
                guard refreshed == 0 else { continue }
                let state = item.references.isDisjoint(with: own) ? "pending" : "own"
                if state == "pending", added >= limit { continue }
                let payload = state == "pending" ? Self.encode(item) : nil
                let inserted = try database.run("""
                    INSERT OR IGNORE INTO seen (watch_id, fingerprint, seen_at, state, payload) VALUES (?, ?, ?, ?, ?);
                    """, [.text(id), .text(item.fingerprint), BotSQLValue(time), .text(state), BotSQLValue(payload)])
                if state == "pending" { added += inserted }
            }
            try database.run("""
                UPDATE watches SET mark = COALESCE(?, mark), last_checked = ?, failures = 0, blocked_notice = 0 WHERE id = ?;
                """, [BotSQLValue(mark), BotSQLValue(time), .text(id)])
            try database.run("DELETE FROM seen WHERE watch_id = ? AND state != 'pending' AND seen_at < ?;",
                             [.text(id), BotSQLValue(time.addingTimeInterval(-EventWatchPolicy.seenRetention))])
            return added
        }
    }

    @discardableResult
    func fail(_ id: String, actor: String, at time: Date, blocks: Bool) throws -> Bool {
        try write {
            try ensure(id, actor: actor)
            let sent = try database.scalar("SELECT blocked_notice FROM watches WHERE id = ?;", [.text(id)]).int == 1
            try database.run("""
                UPDATE watches SET failures = failures + 1, last_checked = ?, blocked_notice = MAX(blocked_notice, ?) WHERE id = ?;
                """, [BotSQLValue(time), .int(blocks ? 1 : 0), .text(id)])
            return blocks && !sent
        }
    }

    func pending(actor: String) throws -> [Pending] {
        try lock.withLock {
            try database.rows("""
                SELECT seen.watch_id, seen.payload, seen.seen_at FROM seen JOIN watches ON watches.id = seen.watch_id
                WHERE watches.actor = ? AND seen.state = 'pending' ORDER BY seen.seen_at, seen.fingerprint;
                """, [.text(actor)]).compactMap { row in
                guard let watchID = row[0].text, let item = row[1].text.flatMap(Self.decode) else { return nil }
                return Pending(watchID: watchID, item: item, seenAt: row[2].date ?? .distantPast)
            }
        }
    }

    func actorsWithPending() throws -> [String] {
        try lock.withLock {
            try database.rows("""
                SELECT DISTINCT watches.actor FROM seen JOIN watches ON watches.id = seen.watch_id
                WHERE seen.state = 'pending' ORDER BY watches.actor;
                """).compactMap { $0[0].text }
        }
    }

    func markWoken(_ entries: [(watchID: String, fingerprint: String)]) throws {
        try write {
            for entry in entries {
                try database.run("""
                    UPDATE seen SET state = 'woken', payload = NULL WHERE watch_id = ? AND fingerprint = ? AND state = 'pending';
                    """, [.text(entry.watchID), .text(entry.fingerprint)])
            }
        }
    }

    func state(of fingerprint: String, in watchID: String) throws -> String? {
        try lock.withLock {
            try database.scalar("SELECT state FROM seen WHERE watch_id = ? AND fingerprint = ?;",
                                [.text(watchID), .text(fingerprint)]).text
        }
    }

    func recordOwnChange(actor: String, reference: String, at time: Date) throws {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reference.isEmpty else { return }
        try write {
            try database.run("INSERT OR IGNORE INTO own_changes (actor, reference, recorded_at) VALUES (?, ?, ?);",
                             [.text(actor), .text(reference), BotSQLValue(time)])
            try database.run("DELETE FROM own_changes WHERE recorded_at < ?;",
                             [BotSQLValue(time.addingTimeInterval(-EventWatchPolicy.seenRetention))])
        }
    }

    func ownReferences(actor: String) throws -> Set<String> {
        try lock.withLock {
            Set(try database.rows("SELECT reference FROM own_changes WHERE actor = ?;", [.text(actor)]).compactMap { $0[0].text })
        }
    }

    private func ensure(_ id: String, actor: String) throws {
        try database.run("INSERT OR IGNORE INTO watches (id, actor) VALUES (?, ?);", [.text(id), .text(actor)])
    }

    private func write<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock { try database.transaction(body) }
    }

    private static func encode(_ item: EventWatchItem) -> String? {
        (try? JSONEncoder().encode(item)).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func decode(_ text: String) -> EventWatchItem? {
        try? JSONDecoder().decode(EventWatchItem.self, from: Data(text.utf8))
    }
}
