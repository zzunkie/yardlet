import CSQLite
import Foundation

struct ConversationArchiveMigrationReport: Equatable, Sendable {
    let taskCount: Int
    let itemCount: Int
    let reindexedToolCalls: Int
}

enum ConversationArchiveMigrationError: Error, Equatable {
    case sqlite(Int32, String)
    case mismatch(String)
    case notStaged
    case stillWriting
    case noRoom(neededBytes: Int64, freeBytes: Int64)
}

struct ConversationArchiveUpgradeWaits: Sendable {
    var forTheMove: TimeInterval = 10
    var beforeAnotherTry: TimeInterval = 600
    var freeSpace: @Sendable (URL) -> Int64? = { StateFile.freeSpace(at: $0) }

    func rest(afterCopies copies: Int) -> TimeInterval {
        beforeAnotherTry * Double(1 << min(max(copies - 1, 0), 5))
    }
}

struct ConversationArchiveMigration {
    static let stagingMark = ".upgrading"
    static let copiesAtOnce: Int64 = 3
    private static let sidecars = ["-journal", "-wal", "-shm"]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    let path: String
    let stagingPath: String
    private let waits: ConversationArchiveUpgradeWaits

    init(path: String, waits: ConversationArchiveUpgradeWaits = ConversationArchiveUpgradeWaits()) {
        self.path = path
        self.waits = waits
        self.stagingPath = "\(path)\(Self.stagingMark)-\(UUID().uuidString)"
    }

    func run(whenItBegins: (_ bytes: Int64) -> Void = { _ in }) throws -> ConversationArchiveMigrationReport {
        var hold: Link? = try holdOldFile()
        defer { hold?.close() }
        do {
            removeLeftovers()
            let bytes = try Self.size(of: path) ?? 0
            try checkRoom(for: bytes)
            whenItBegins(bytes)
            let report = try stage()
            try verify()
            hold?.close()
            hold = nil
            try swap()
            return report
        } catch {
            discardStaging()
            throw error
        }
    }

    func discardStaging() {
        for suffix in Self.sidecars + [""] {
            try? StateFile.remove(URL(filePath: stagingPath + suffix))
        }
    }

    private func holdOldFile() throws -> Link {
        let link = try Link(path: path, staging: nil, busyMilliseconds: 2_000)
        do {
            let checkpoint = try link.integers("PRAGMA main.wal_checkpoint(TRUNCATE);")
            guard checkpoint.count == 3, checkpoint[0] == 0, checkpoint[1] == -1 || checkpoint[1] == checkpoint[2] else {
                throw ConversationArchiveMigrationError.stillWriting
            }
            try link.exec("BEGIN IMMEDIATE;")
            guard try Self.size(of: path + "-wal") ?? 0 == 0 else { throw ConversationArchiveMigrationError.stillWriting }
            return link
        } catch let ConversationArchiveMigrationError.sqlite(code, _) where code == SQLITE_BUSY || code == SQLITE_LOCKED {
            link.close()
            throw ConversationArchiveMigrationError.stillWriting
        } catch {
            link.close()
            throw error
        }
    }

    private func checkRoom(for bytes: Int64) throws {
        guard let free = waits.freeSpace(URL(filePath: path).deletingLastPathComponent()), free > 0 else { return }
        let needed = bytes * Self.copiesAtOnce
        guard free < needed else { return }
        throw ConversationArchiveMigrationError.noRoom(neededBytes: needed, freeBytes: free)
    }

    private func removeLeftovers() {
        let file = URL(filePath: path)
        let folder = file.deletingLastPathComponent()
        let mark = file.lastPathComponent + Self.stagingMark
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix(mark) {
            try? StateFile.remove(folder.appending(path: name))
        }
    }

    static func canPass(_ error: any Error) -> Bool {
        switch error as? ConversationArchiveMigrationError {
        case .stillWriting, .noRoom: true
        case let .sqlite(code, _): [SQLITE_BUSY, SQLITE_LOCKED, SQLITE_CANTOPEN, SQLITE_READONLY, SQLITE_IOERR, SQLITE_PERM].contains(code)
        case .mismatch, .notStaged: false
        case nil: true
        }
    }

    static func size(of path: String) throws -> Int64? {
        let file = URL(filePath: path)
        guard StateFile.exists(file) else { return nil }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        if let size = attributes[.size] as? NSNumber { return size.int64Value }
        if let size = attributes[.size] as? Int { return Int64(size) }
        throw ConversationArchiveMigrationError.stillWriting
    }

    func stage() throws -> ConversationArchiveMigrationReport {
        discardStaging()
        let link = try Link(path: path, staging: stagingPath)
        defer { link.close() }
        try link.exec(ConversationArchiveSchema.create(in: "next"))
        try listIndexedItems(link)
        try link.exec("BEGIN;")
        do {
            try link.exec("""
                INSERT INTO next.archive_tasks (
                    task_id, harness, provider_session_id, enrolled_reason, created_at, updated_at,
                    min_order_key, max_order_key, item_count
                )
                SELECT task_id, harness, provider_session_id, enrolled_reason, created_at, updated_at,
                    min_order_key, max_order_key, item_count
                FROM main.archive_tasks ORDER BY created_at, task_id;
                INSERT INTO next.archive_items (
                    seq, task_id, item_key, version, order_key, kind, timestamp, is_final,
                    content_hash, payload_json, searchable_text, searchable_norm
                )
                SELECT seq, task_id, item_key, version, order_key, kind, timestamp, is_final, content_hash, payload_json, NULL, ''
                FROM main.archive_items WHERE kind = 'reasoning' ORDER BY seq;
                """)
            let reindexed = try copyItems(link)
            try link.exec("""
                INSERT INTO next.archive_ngrams (gram, task_ref, item_seq)
                SELECT g.gram, t.id, g.item_seq
                FROM main.archive_ngrams g
                JOIN temp.indexed_items i ON i.seq = g.item_seq
                JOIN next.archive_tasks t ON t.task_id = g.task_id;
                UPDATE next.sqlite_sequence
                SET seq = MAX(seq, COALESCE((SELECT seq FROM main.sqlite_sequence WHERE name = 'archive_items'), 0))
                WHERE name = 'archive_items';
                INSERT INTO next.sqlite_sequence (name, seq)
                SELECT name, seq FROM main.sqlite_sequence
                WHERE name = 'archive_items' AND NOT EXISTS (SELECT 1 FROM next.sqlite_sequence WHERE name = 'archive_items');
                """)
            try link.exec("COMMIT;")
            try link.exec("VACUUM next;")
            return ConversationArchiveMigrationReport(
                taskCount: try link.count("SELECT COUNT(*) FROM main.archive_tasks;"),
                itemCount: try link.count("SELECT COUNT(*) FROM main.archive_items;"),
                reindexedToolCalls: reindexed
            )
        } catch {
            try? link.exec("ROLLBACK;")
            throw error
        }
    }

    private func listIndexedItems(_ link: Link) throws {
        try link.exec("""
            CREATE TEMP TABLE indexed_items (seq INTEGER PRIMARY KEY);
            INSERT INTO temp.indexed_items (seq)
            SELECT seq FROM main.archive_items WHERE kind NOT IN (\(ConversationArchiveSchema.unindexedKinds)) ORDER BY seq;
            """)
    }

    private func copyItems(_ link: Link) throws -> Int {
        var refs: [String: Int64] = [:]
        let tasks = try link.prepare("SELECT task_id, id FROM next.archive_tasks;")
        defer { sqlite3_finalize(tasks) }
        while try link.step(tasks) { refs[Link.text(tasks, 0)] = sqlite3_column_int64(tasks, 1) }

        let read = try link.prepare("""
            SELECT seq, task_id, item_key, version, order_key, kind, timestamp, is_final, content_hash, payload_json,
                searchable_text, searchable_norm
            FROM main.archive_items WHERE kind <> 'reasoning' ORDER BY seq;
            """)
        defer { sqlite3_finalize(read) }
        let insert = try link.prepare("""
            INSERT INTO next.archive_items (
                seq, task_id, item_key, version, order_key, kind, timestamp, is_final,
                content_hash, payload_json, searchable_text, searchable_norm
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """)
        defer { sqlite3_finalize(insert) }
        let gram = try link.prepare("INSERT OR IGNORE INTO next.archive_ngrams (gram, task_ref, item_seq) VALUES (?, ?, ?);")
        defer { sqlite3_finalize(gram) }

        let decoder = JSONDecoder()
        var count = 0
        while try link.step(read) {
            sqlite3_reset(insert)
            for column in Int32(0)..<10 {
                sqlite3_bind_value(insert, column + 1, sqlite3_column_value(read, column))
            }
            let kind = ConversationArchiveItemKind(rawValue: Link.text(read, 5))
            let payload = try? decoder.decode(ConversationArchivePayload.self, from: Data(Link.text(read, 9).utf8))
            let isTool = kind == .toolCall
            var text = Link.text(read, 10)
            var norm = Link.text(read, 11)
            if isTool, let payload {
                text = ConversationArchiveIndexing.toolCallText(payload)
                norm = ConversationArchiveSearchTokenizer.normalize(text)
            }
            let stored = if let payload, let kind { ConversationArchiveIndexing.storedText(text, kind: kind, payload: payload) } else { text }
            if let stored { sqlite3_bind_text(insert, 11, stored, -1, Self.transient) } else { sqlite3_bind_null(insert, 11) }
            sqlite3_bind_text(insert, 12, norm, -1, Self.transient)
            try link.done(insert)
            guard isTool else { continue }
            count += 1

            let seq = sqlite3_column_int64(read, 0)
            guard let ref = refs[Link.text(read, 1)] else { continue }
            for value in ConversationArchiveSearchTokenizer.bigrams(of: norm) {
                sqlite3_reset(gram)
                sqlite3_bind_text(gram, 1, value, -1, Self.transient)
                sqlite3_bind_int64(gram, 2, ref)
                sqlite3_bind_int64(gram, 3, seq)
                try link.done(gram)
            }
        }
        return count
    }

    func verify() throws {
        let link = try Link(path: path, staging: stagingPath)
        defer { link.close() }
        try listIndexedItems(link)
        let unindexed = ConversationArchiveSchema.unindexedKinds
        let checks: [(String, String)] = [
            ("task count", """
                SELECT (SELECT COUNT(*) FROM main.archive_tasks) - (SELECT COUNT(*) FROM next.archive_tasks);
                """),
            ("tasks", """
                SELECT COUNT(*) FROM main.archive_tasks o LEFT JOIN next.archive_tasks n ON n.task_id = o.task_id
                WHERE n.task_id IS NULL OR n.harness IS NOT o.harness OR n.provider_session_id IS NOT o.provider_session_id
                    OR n.enrolled_reason IS NOT o.enrolled_reason OR n.created_at IS NOT o.created_at
                    OR n.updated_at IS NOT o.updated_at OR n.min_order_key IS NOT o.min_order_key
                    OR n.max_order_key IS NOT o.max_order_key OR n.item_count IS NOT o.item_count;
                """),
            ("item count", """
                SELECT (SELECT COUNT(*) FROM main.archive_items) - (SELECT COUNT(*) FROM next.archive_items);
                """),
            ("items", """
                SELECT COUNT(*) FROM main.archive_items o LEFT JOIN next.archive_items n ON n.seq = o.seq
                WHERE n.seq IS NULL OR n.task_id IS NOT o.task_id OR n.item_key IS NOT o.item_key
                    OR n.version IS NOT o.version OR n.order_key IS NOT o.order_key OR n.kind IS NOT o.kind
                    OR n.timestamp IS NOT o.timestamp OR n.is_final IS NOT o.is_final
                    OR n.content_hash IS NOT o.content_hash OR n.payload_json IS NOT o.payload_json
                    OR (o.kind NOT IN (\(unindexed)) AND (n.searchable_norm IS NOT o.searchable_norm
                        OR (n.searchable_text IS NOT NULL AND n.searchable_text IS NOT o.searchable_text)))
                    OR (o.kind = 'reasoning' AND (n.searchable_text IS NOT NULL OR n.searchable_norm <> ''));
                """),
            ("index", """
                SELECT (SELECT COUNT(*) FROM main.archive_ngrams g
                        JOIN temp.indexed_items i ON i.seq = g.item_seq
                        JOIN main.archive_tasks t ON t.task_id = g.task_id)
                     - (SELECT COUNT(*) FROM next.archive_ngrams g
                        JOIN temp.indexed_items i ON i.seq = g.item_seq);
                """),
            ("sequence", """
                SELECT COALESCE((SELECT seq FROM main.sqlite_sequence WHERE name = 'archive_items'), 0)
                     > COALESCE((SELECT seq FROM next.sqlite_sequence WHERE name = 'archive_items'), 0);
                """)
        ]
        for (name, sql) in checks where try link.count(sql) != 0 {
            throw ConversationArchiveMigrationError.mismatch(name)
        }
        let derived = try link.prepare("""
            SELECT o.kind, o.payload_json, o.searchable_text
            FROM main.archive_items o JOIN next.archive_items n ON n.seq = o.seq
            WHERE n.searchable_text IS NULL AND o.kind NOT IN (\(unindexed));
            """)
        defer { sqlite3_finalize(derived) }
        let decoder = JSONDecoder()
        while try link.step(derived) {
            guard let kind = ConversationArchiveItemKind(rawValue: Link.text(derived, 0)),
                  let payload = try? decoder.decode(ConversationArchivePayload.self, from: Data(Link.text(derived, 1).utf8)),
                  ConversationArchiveIndexing.derivedText(kind: kind, payload: payload) == Link.text(derived, 2) else {
                throw ConversationArchiveMigrationError.mismatch("text")
            }
        }
        let check = try link.prepare("PRAGMA next.quick_check(1);")
        defer { sqlite3_finalize(check) }
        guard try link.step(check), Link.text(check, 0) == "ok" else {
            throw ConversationArchiveMigrationError.mismatch("quick check")
        }
        try link.exec("PRAGMA next.user_version = \(ConversationArchiveSchema.version);")
    }

    func swap() throws {
        guard StateFile.exists(URL(filePath: stagingPath)) else { throw ConversationArchiveMigrationError.notStaged }
        let staged = try Link(path: stagingPath, staging: nil)
        let version = try staged.count("PRAGMA user_version;")
        staged.close()
        guard version == ConversationArchiveSchema.version else { throw ConversationArchiveMigrationError.notStaged }
        let last = Date().addingTimeInterval(waits.forTheMove)
        while true {
            guard !StateFile.exists(URL(filePath: path + "-journal")),
                  try Self.size(of: path + "-wal") ?? 0 == 0 else {
                throw ConversationArchiveMigrationError.stillWriting
            }
            do {
                try StateFile.move(URL(filePath: stagingPath), onto: URL(filePath: path))
                break
            } catch where Date() < last {
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
        for suffix in ["-wal", "-shm"] { try? StateFile.remove(URL(filePath: path + suffix)) }
        for suffix in Self.sidecars { try? StateFile.remove(URL(filePath: stagingPath + suffix)) }
    }

    private final class Link {
        private var handle: OpaquePointer?

        init(path: String, staging: String?, busyMilliseconds: Int = 5_000) throws {
            let code = sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
            guard code == SQLITE_OK else {
                let error = failure()
                close()
                throw error
            }
            do {
                try exec("PRAGMA busy_timeout = \(busyMilliseconds);")
                if let staging { try attach(staging) }
            } catch {
                close()
                throw error
            }
        }

        private func attach(_ staging: String) throws {
            let attach = try prepare("ATTACH DATABASE ? AS next;")
            defer { sqlite3_finalize(attach) }
            sqlite3_bind_text(attach, 1, staging, -1, ConversationArchiveMigration.transient)
            try done(attach)
        }

        func close() {
            sqlite3_close(handle)
            handle = nil
        }

        func exec(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
        }

        func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure() }
            return statement
        }

        func step(_ statement: OpaquePointer) throws -> Bool {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw failure()
            }
        }

        func done(_ statement: OpaquePointer) throws {
            guard sqlite3_step(statement) == SQLITE_DONE else { throw failure() }
        }

        func count(_ sql: String) throws -> Int {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            return try step(statement) ? Int(sqlite3_column_int64(statement, 0)) : 0
        }

        func integers(_ sql: String) throws -> [Int64] {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            guard try step(statement) else { return [] }
            return (0..<sqlite3_column_count(statement)).map { sqlite3_column_int64(statement, $0) }
        }

        static func text(_ statement: OpaquePointer, _ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }

        private func failure() -> ConversationArchiveMigrationError {
            let message = handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite failed"
            return .sqlite(handle.map { sqlite3_errcode($0) & 0xFF } ?? SQLITE_CANTOPEN, message)
        }
    }
}
