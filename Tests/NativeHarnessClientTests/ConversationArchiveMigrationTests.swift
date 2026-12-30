import CSQLite
import Foundation
import XCTest
@testable import NativeHarnessClient

final class ConversationArchiveMigrationTests: XCTestCase {
    private struct OldRow {
        let taskID: UUID
        let key: String
        let version: Int
        let order: Double
        let kind: ConversationArchiveItemKind
        let isFinal: Bool
        let payload: ConversationArchivePayload
        let searchable: String
    }

    private let firstTask = UUID()
    private let secondTask = UUID()

    private func makeDatabaseURL() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-archive-upgrade-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir.appending(path: "conversation-archive.sqlite3")
    }

    private func oldRows() -> [OldRow] {
        let output = String(repeating: "출력본문 build output line\n", count: 600)
        let tool = ConversationArchiveToolCall(
            callID: "c1", toolName: "bash", arguments: "swift build --product 빌드대상",
            output: ConversationArchiveTruncation.truncateUTF8(output, maxBytes: ConversationArchiveTruncation.maxToolOutputBytes).text,
            outputTruncated: true, originalOutputBytes: output.utf8.count, status: "completed"
        )
        let edit = ConversationArchiveRevision(kind: .edit, affectedItemKey: "u1", previousSequence: 1, detail: "Archived item edited")
        return [
            OldRow(taskID: firstTask, key: "u1", version: 1, order: 1, kind: .userMessage, isFinal: true,
                   payload: ConversationArchivePayload(text: "외주 금액을 정리해 주세요"), searchable: "외주 금액을 정리해 주세요"),
            OldRow(taskID: firstTask, key: "a1", version: 1, order: 2, kind: .assistantMessage, isFinal: true,
                   payload: ConversationArchivePayload(text: "Invoice draft ready"), searchable: "Invoice draft ready"),
            OldRow(taskID: firstTask, key: "r1", version: 1, order: 3, kind: .reasoning, isFinal: true,
                   payload: ConversationArchivePayload(text: "버린생각 plan B"), searchable: "버린생각 plan B"),
            OldRow(taskID: firstTask, key: "t1", version: 1, order: 4, kind: .toolCall, isFinal: true,
                   payload: ConversationArchivePayload(toolCall: tool),
                   searchable: ["bash", tool.arguments ?? "", tool.output ?? ""].joined(separator: "\n")),
            OldRow(taskID: firstTask, key: "revision:1", version: 1, order: 5, kind: .revision, isFinal: true,
                   payload: ConversationArchivePayload(text: "Archived item edited", revision: edit), searchable: "Archived item edited"),
            OldRow(taskID: firstTask, key: "u1", version: 2, order: 6, kind: .userMessage, isFinal: true,
                   payload: ConversationArchivePayload(text: "외주 금액을 다시 정리"), searchable: "외주 금액을 다시 정리"),
            OldRow(taskID: secondTask, key: "a2", version: 1, order: 1, kind: .assistantMessage, isFinal: false,
                   payload: ConversationArchivePayload(text: "Streaming 답변"), searchable: "Streaming 답변")
        ]
    }

    private func makeVersionOneArchive(at url: URL, adding extra: [OldRow] = []) throws {
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(url.path(percentEncoded: false), &db), SQLITE_OK)
        defer { sqlite3_close(db) }
        func exec(_ sql: String) { XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK, sql) }
        exec("""
            PRAGMA journal_mode = WAL;
            CREATE TABLE archive_tasks (
                task_id TEXT PRIMARY KEY, harness TEXT NOT NULL, provider_session_id TEXT, enrolled_reason TEXT NOT NULL,
                created_at REAL NOT NULL, updated_at REAL NOT NULL, min_order_key REAL NOT NULL DEFAULT 0,
                max_order_key REAL NOT NULL DEFAULT 0, item_count INTEGER NOT NULL DEFAULT 0
            );
            CREATE TABLE archive_items (
                seq INTEGER PRIMARY KEY AUTOINCREMENT, task_id TEXT NOT NULL, item_key TEXT NOT NULL,
                version INTEGER NOT NULL DEFAULT 1, order_key REAL NOT NULL, kind TEXT NOT NULL, timestamp REAL NOT NULL,
                is_final INTEGER NOT NULL DEFAULT 1, content_hash TEXT NOT NULL, payload_json TEXT NOT NULL,
                searchable_text TEXT NOT NULL, searchable_norm TEXT NOT NULL,
                FOREIGN KEY (task_id) REFERENCES archive_tasks(task_id) ON DELETE CASCADE
            );
            CREATE UNIQUE INDEX idx_archive_items_task_key_version ON archive_items(task_id, item_key, version);
            CREATE INDEX idx_archive_items_task_order ON archive_items(task_id, order_key, seq);
            CREATE INDEX idx_archive_items_task_seq ON archive_items(task_id, seq);
            CREATE TABLE archive_ngrams (
                gram TEXT NOT NULL, task_id TEXT NOT NULL, item_seq INTEGER NOT NULL,
                PRIMARY KEY (gram, task_id, item_seq)
            ) WITHOUT ROWID;
            PRAGMA user_version = 1;
            """)
        let rows = oldRows() + extra
        for task in [firstTask, secondTask] {
            let count = rows.filter { $0.taskID == task }.count
            exec("""
                INSERT INTO archive_tasks VALUES ('\(task.uuidString)', 'codex', NULL, 'started', 1, 2, 1, \(count), \(count));
                """)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        var insert: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, """
            INSERT INTO archive_items (task_id, item_key, version, order_key, kind, timestamp, is_final, content_hash,
                payload_json, searchable_text, searchable_norm) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """, -1, &insert, nil), SQLITE_OK)
        defer { sqlite3_finalize(insert) }
        var gram: OpaquePointer?
        XCTAssertEqual(sqlite3_prepare_v2(db, "INSERT INTO archive_ngrams VALUES (?, ?, ?);", -1, &gram, nil), SQLITE_OK)
        defer { sqlite3_finalize(gram) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, row) in rows.enumerated() {
            let norm = ConversationArchiveSearchTokenizer.normalize(row.searchable)
            let json = String(decoding: try encoder.encode(row.payload), as: UTF8.self)
            let texts = [row.taskID.uuidString, row.key, "", "", row.kind.rawValue, "", "", "hash\(index)", json, row.searchable, norm]
            sqlite3_reset(insert)
            for (column, text) in texts.enumerated() where ![2, 3, 5, 6].contains(column) {
                sqlite3_bind_text(insert, Int32(column + 1), text, -1, transient)
            }
            sqlite3_bind_int(insert, 3, Int32(row.version))
            sqlite3_bind_double(insert, 4, row.order)
            sqlite3_bind_double(insert, 6, 1_750_000_000 + Double(index))
            sqlite3_bind_int(insert, 7, row.isFinal ? 1 : 0)
            XCTAssertEqual(sqlite3_step(insert), SQLITE_DONE)
            let seq = sqlite3_last_insert_rowid(db)
            guard row.isFinal else { continue }
            for value in ConversationArchiveSearchTokenizer.bigrams(of: norm) {
                sqlite3_reset(gram)
                sqlite3_bind_text(gram, 1, value, -1, transient)
                sqlite3_bind_text(gram, 2, row.taskID.uuidString, -1, transient)
                sqlite3_bind_int64(gram, 3, seq)
                XCTAssertEqual(sqlite3_step(gram), SQLITE_DONE)
            }
        }
    }

    private func query(_ url: URL, _ sql: String) -> [String] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path(percentEncoded: false), &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return [] }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var rows: [String] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { column in
                sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "NULL"
            }.joined(separator: "|"))
        }
        return rows
    }

    private func leftovers(_ url: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path(percentEncoded: false))) ?? []
        return names.filter { $0.hasPrefix(url.lastPathComponent + ConversationArchiveMigration.stagingMark) }
    }

    private func bytes(_ url: URL) -> [String: Data] {
        var files: [String: Data] = [:]
        for suffix in ["", "-wal", "-journal"] {
            files[suffix] = FileManager.default.contents(atPath: url.path(percentEncoded: false) + suffix)
        }
        return files
    }

    private let storedColumns = """
        SELECT seq, task_id, item_key, version, order_key, kind, timestamp, is_final, content_hash, payload_json
        FROM archive_items ORDER BY seq;
        """

    func testUpgradeKeepsEveryItemIndexesOnlyWhatIsSearchedAndKeepsWorking() async throws {
        let url = makeDatabaseURL()
        try makeVersionOneArchive(at: url)
        let before = query(url, storedColumns)
        let keptIndex = query(url, """
            SELECT g.gram, g.item_seq FROM archive_ngrams g JOIN archive_items i ON i.seq = g.item_seq
            WHERE i.kind NOT IN ('toolCall', 'reasoning') ORDER BY 1, 2;
            """)
        let store = SQLiteConversationArchiveStore(databaseURL: url)
        let log = try await store.loadLog(for: firstTask)

        XCTAssertEqual(query(url, "PRAGMA user_version;"), ["2"])
        XCTAssertEqual(query(url, storedColumns), before)
        XCTAssertEqual(query(url, """
            SELECT g.gram, g.item_seq FROM archive_ngrams g JOIN archive_items i ON i.seq = g.item_seq
            WHERE i.kind NOT IN ('toolCall', 'reasoning') ORDER BY 1, 2;
            """), keptIndex)
        XCTAssertEqual(leftovers(url), [])
        XCTAssertEqual(log.map(\.itemKey), ["u1", "a1", "r1", "t1", "revision:1", "u1"])
        XCTAssertEqual(log.last?.version, 2)
        XCTAssertEqual(log[4].payload.revision?.kind, .edit)
        XCTAssertGreaterThan(log[3].payload.toolCall?.output?.utf8.count ?? 0, 8_000)

        for (text, keys) in [("외주", ["u1", "u1"]), ("Invoice", ["a1"]), ("빌드대상", ["t1"]), ("출력본문", []), ("버린생각", [])] {
            let hits = try await store.search(ConversationArchiveSearchQuery(query: text, scope: .allowedTasks([firstTask, secondTask])))
            XCTAssertEqual(hits.map(\.itemKey).sorted(), keys, text)
        }

        let added = ConversationArchiveRecordInput(
            itemKey: "u3", kind: .userMessage, timestamp: Date(), isFinal: true,
            payload: ConversationArchivePayload(text: "새로운 외주 요청"), searchableText: "새로운 외주 요청"
        )
        _ = try await store.syncItems(taskID: firstTask, items: [added], anchorKey: "t1", droppedFromHead: 0,
                                      isFullSnapshot: false, timestamp: Date())
        let newest = try await store.search(ConversationArchiveSearchQuery(query: "새로운", scope: .task(firstTask)))
        XCTAssertEqual(newest.map(\.itemKey), ["u3"])
        XCTAssertGreaterThan(newest.first?.sequence ?? 0, Int64(before.count))

        try await store.deleteTask(firstTask)
        XCTAssertEqual(query(url, "SELECT COUNT(*) FROM archive_ngrams g JOIN archive_items i ON i.seq = g.item_seq;"), ["0"])
        let streaming = try await store.loadItems(for: secondTask)
        XCTAssertEqual(streaming.map(\.isFinal), [false])
        await store.close()
    }

    func testADeletionThatWaitedIsDoneOnceTheArchiveIsUpgraded() async throws {
        let url = makeDatabaseURL()
        try makeVersionOneArchive(at: url)
        let note = ConversationArchiveDeletions(beside: url).file
        try JSONEncoder().encode([firstTask.uuidString, UUID().uuidString]).write(to: note)
        let store = SQLiteConversationArchiveStore(databaseURL: url)
        let deleted = try await store.loadItems(for: firstTask)
        XCTAssertTrue(deleted.isEmpty)
        let kept = try await store.loadItems(for: secondTask)
        XCTAssertEqual(kept.count, 1)
        await StateFileWriter.shared.flushed()
        XCTAssertFalse(StateFile.exists(note))
        await store.close()
    }

    func testAnUpgradeWithoutRoomLeavesTheOldFile() throws {
        let url = makeDatabaseURL()
        try makeVersionOneArchive(at: url)
        let before = query(url, storedColumns)
        let waits = ConversationArchiveUpgradeWaits(freeSpace: { _ in 1 })
        XCTAssertThrowsError(try ConversationArchiveMigration(path: url.path(percentEncoded: false), waits: waits).run()) { error in
            guard case .noRoom(_, 1) = error as? ConversationArchiveMigrationError else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(query(url, "PRAGMA user_version;"), ["1"])
        XCTAssertEqual(query(url, storedColumns), before)
        XCTAssertEqual(leftovers(url), [])
    }

    func testAnUpgradeStoppedHalfwayLeavesTheOldFileAndStartsAgain() async throws {
        let url = makeDatabaseURL()
        try makeVersionOneArchive(at: url)
        let before = query(url, storedColumns)
        let migration = ConversationArchiveMigration(path: url.path(percentEncoded: false))
        _ = try migration.stage()
        XCTAssertEqual(query(url, "PRAGMA user_version;"), ["1"])
        XCTAssertEqual(query(URL(filePath: migration.stagingPath), "PRAGMA user_version;"), ["0"])
        XCTAssertThrowsError(try migration.swap())
        XCTAssertEqual(query(url, storedColumns), before)

        try Data("not a database".utf8).write(to: URL(filePath: migration.stagingPath))
        let store = SQLiteConversationArchiveStore(databaseURL: url)
        let items = try await store.loadItems(for: firstTask)
        XCTAssertEqual(items.count, 6)
        XCTAssertEqual(query(url, "PRAGMA user_version;"), ["2"])
        XCTAssertEqual(query(url, storedColumns), before)
        XCTAssertEqual(leftovers(url), [])
        await store.close()
    }

    func testAMismatchKeepsTheOldFileUntouched() throws {
        let url = makeDatabaseURL()
        try makeVersionOneArchive(at: url)
        let before = query(url, storedColumns)
        let migration = ConversationArchiveMigration(path: url.path(percentEncoded: false))
        _ = try migration.stage()
        _ = query(URL(filePath: migration.stagingPath), "UPDATE archive_items SET payload_json = '{}' WHERE item_key = 't1';")
        XCTAssertThrowsError(try migration.verify()) { error in
            XCTAssertEqual(error as? ConversationArchiveMigrationError, .mismatch("items"))
        }
        XCTAssertThrowsError(try migration.swap())
        migration.discardStaging()
        XCTAssertEqual(query(url, "PRAGMA user_version;"), ["1"])
        XCTAssertEqual(query(url, storedColumns), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: migration.stagingPath))
    }

    func testWritesThatArriveDuringTheUpgradeAreKept() async throws {
        let url = makeDatabaseURL()
        try makeVersionOneArchive(at: url)
        let store = SQLiteConversationArchiveStore(databaseURL: url)
        let firstTask = firstTask, thirdTask = UUID()
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                _ = try await store.search(ConversationArchiveSearchQuery(query: "외주", scope: .task(firstTask)))
            }
            group.addTask {
                try await store.enrollTask(ConversationArchiveTaskIdentity(taskID: thirdTask, harness: "claude", enrolledReason: .started))
                _ = try await store.syncItems(
                    taskID: thirdTask,
                    items: [ConversationArchiveRecordInput(itemKey: "x1", kind: .userMessage, timestamp: Date(), isFinal: true,
                                                           payload: ConversationArchivePayload(text: "동시 기록"), searchableText: "동시 기록")],
                    anchorKey: nil, droppedFromHead: 0, isFullSnapshot: true, timestamp: Date()
                )
            }
            group.addTask {
                _ = try await store.syncItems(
                    taskID: firstTask,
                    items: [ConversationArchiveRecordInput(itemKey: "x2", kind: .assistantMessage, timestamp: Date(), isFinal: true,
                                                           payload: ConversationArchivePayload(text: "동시 답변"), searchableText: "동시 답변")],
                    anchorKey: "t1", droppedFromHead: 0, isFullSnapshot: false, timestamp: Date()
                )
            }
            try await group.waitForAll()
        }
        let hits = try await store.search(ConversationArchiveSearchQuery(query: "동시", scope: .allowedTasks([firstTask, thirdTask])))
        XCTAssertEqual(hits.map(\.itemKey).sorted(), ["x1", "x2"])
        XCTAssertEqual(query(url, "SELECT COUNT(*) FROM archive_items;"), ["9"])
        await store.close()
    }

    func testAWriterOrUnfinishedJournalOrWALStopsTheUpgradeAndLeavesEveryFile() async throws {
        let url = makeDatabaseURL()
        try makeVersionOneArchive(at: url)
        let path = url.path(percentEncoded: false)

        var writer: OpaquePointer?
        XCTAssertEqual(sqlite3_open(path, &writer), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(writer, "BEGIN IMMEDIATE; UPDATE archive_tasks SET harness = 'busy';", nil, nil, nil), SQLITE_OK)
        let held = bytes(url)
        XCTAssertThrowsError(try ConversationArchiveMigration(path: path).run()) { error in
            XCTAssertEqual(error as? ConversationArchiveMigrationError, .stillWriting)
        }
        XCTAssertEqual(bytes(url), held)
        XCTAssertEqual(leftovers(url), [])
        sqlite3_exec(writer, "ROLLBACK;", nil, nil, nil)
        sqlite3_close(writer)

        let before = query(url, storedColumns)
        for (suffix, contents) in [("-journal", Data()), ("-wal", Data("frames".utf8))] {
            let migration = ConversationArchiveMigration(path: path)
            _ = try migration.stage()
            try migration.verify()
            let sidecar = URL(filePath: path + suffix)
            try contents.write(to: sidecar)
            let kept = bytes(url)
            XCTAssertThrowsError(try migration.swap()) { error in
                XCTAssertEqual(error as? ConversationArchiveMigrationError, .stillWriting, suffix)
            }
            XCTAssertEqual(bytes(url), kept, suffix)
            migration.discardStaging()
            try FileManager.default.removeItem(at: sidecar)
        }
        XCTAssertEqual(query(url, "PRAGMA user_version;"), ["1"])
        XCTAssertEqual(query(url, storedColumns), before)
    }

    func testMessagesWhoseIndexedTextIsEmptyOrWrappedUpgradeAndSearchAsBefore() async throws {
        let url = makeDatabaseURL()
        let envelope = YardletContextEnvelope(source: "handoff", sections: [.init(id: "a", title: "Notes", body: "봉투본문 details")])
        let wrapped = envelope.attached(to: "사람말씀 hello")
        try makeVersionOneArchive(at: url, adding: [
            OldRow(taskID: secondTask, key: "e1", version: 1, order: 2, kind: .userMessage, isFinal: true,
                   payload: ConversationArchivePayload(text: envelope.text), searchable: ""),
            OldRow(taskID: secondTask, key: "e2", version: 1, order: 3, kind: .userMessage, isFinal: true,
                   payload: ConversationArchivePayload(text: wrapped), searchable: "사람말씀 hello"),
            OldRow(taskID: secondTask, key: "e3", version: 1, order: 4, kind: .userMessage, isFinal: true,
                   payload: ConversationArchivePayload(text: "  \n "), searchable: ""),
            OldRow(taskID: secondTask, key: "e4", version: 1, order: 5, kind: .assistantMessage, isFinal: true,
                   payload: ConversationArchivePayload(text: "숨은답변"), searchable: "")
        ])
        let before = query(url, storedColumns)
        let store = SQLiteConversationArchiveStore(databaseURL: url)
        let person = try await store.search(ConversationArchiveSearchQuery(query: "사람말씀", scope: .task(secondTask)))
        XCTAssertEqual(person.map(\.itemKey), ["e2"])
        XCTAssertEqual(person.first?.snippet, "사람말씀 hello")
        let body = try await store.search(ConversationArchiveSearchQuery(query: "봉투본문", scope: .task(secondTask)))
        XCTAssertTrue(body.isEmpty)
        let unindexed = try await store.search(ConversationArchiveSearchQuery(query: "숨은답변", scope: .task(secondTask)))
        XCTAssertTrue(unindexed.isEmpty)
        XCTAssertEqual(query(url, "PRAGMA user_version;"), ["2"])
        XCTAssertEqual(query(url, storedColumns), before)
        XCTAssertEqual(query(url, "SELECT item_key, searchable_text FROM archive_items WHERE searchable_text IS NOT NULL;"), ["e4|"])

        let record = ConversationArchiveProjection.record(from: TranscriptEntry(createdAt: Date(), content: .user(text: wrapped)))
        XCTAssertEqual(record.searchableText, "사람말씀 hello")
        XCTAssertNil(record.storedText)
        await store.close()
    }
}
