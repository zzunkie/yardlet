import CSQLite
import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsConversationArchiveUpgradeTests: XCTestCase {
    private let taskID = Foundation.UUID()
    private var folder = FileManager.default.temporaryDirectory
    private var file: URL { folder.appending(path: "conversation-archive.sqlite3") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appending(path: "yardlet 옮김 \(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try makeOldArchive()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeOldArchive() throws {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path(percentEncoded: false), &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        func run(_ sql: String) { XCTAssertEqual(sqlite3_exec(database, sql, nil, nil, nil), SQLITE_OK, sql) }
        run("""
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
            CREATE TABLE archive_ngrams (
                gram TEXT NOT NULL, task_id TEXT NOT NULL, item_seq INTEGER NOT NULL, PRIMARY KEY (gram, task_id, item_seq)
            ) WITHOUT ROWID;
            PRAGMA user_version = 1;
            INSERT INTO archive_tasks VALUES ('\(taskID.uuidString)', 'claude-code', NULL, 'started', 1, 2, 1, 2, 2);
            """)
        for (place, kind, words) in [(1, "userMessage", "송장 정리"), (2, "assistantMessage", "정리했습니다")] {
            let norm = ConversationArchiveSearchTokenizer.normalize(words)
            run("""
                INSERT INTO archive_items (task_id, item_key, order_key, kind, timestamp, content_hash, payload_json, searchable_text, searchable_norm)
                VALUES ('\(taskID.uuidString)', 'k\(place)', \(place), '\(kind)', \(place), 'h\(place)', '{"text":"\(words)"}', '\(words)', '\(norm)');
                """)
            for pair in ConversationArchiveSearchTokenizer.bigrams(of: norm) {
                run("INSERT INTO archive_ngrams VALUES ('\(pair)', '\(taskID.uuidString)', \(place));")
            }
        }
    }

    private func holdAgainstRenaming() throws -> HANDLE {
        let handle = file.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE), nil, DWORD(OPEN_EXISTING), 0, nil)
        }
        return try XCTUnwrap(handle == INVALID_HANDLE_VALUE ? nil : handle)
    }

    private func texts(_ store: SQLiteConversationArchiveStore) async throws -> [String?] {
        try await store.loadItems(for: taskID).map(\.payload.text)
    }

    private var namesBeside: [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.nativePath)) ?? []).filter { $0.contains("upgrading") }
    }

    func testAnOldArchiveIsUpgradedAndFoundIn() async throws {
        let store = SQLiteConversationArchiveStore(databaseURL: file)
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        let hits = try await store.search(ConversationArchiveSearchQuery(query: "송장", scope: .task(taskID)))
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(namesBeside, [])
        await store.close()
    }

    func testTheUpgradeWaitsForAProgramThatHoldsTheOldFileForAMoment() async throws {
        let holder = UInt(bitPattern: try holdAgainstRenaming())
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { CloseHandle(HANDLE(bitPattern: holder)) }
        let store = SQLiteConversationArchiveStore(databaseURL: file, upgradeWaits: ConversationArchiveUpgradeWaits(forTheMove: 30))
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        XCTAssertEqual(namesBeside, [])
        await store.close()
    }

    func testAnUpgradeThatWasHeldUpIsTriedAgain() async throws {
        let holder = try holdAgainstRenaming()
        let store = SQLiteConversationArchiveStore(
            databaseURL: file, upgradeWaits: ConversationArchiveUpgradeWaits(forTheMove: 0, beforeAnotherTry: 0))
        let before = try? await texts(store)
        XCTAssertNil(before)
        XCTAssertEqual(namesBeside, [])
        CloseHandle(holder)
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        await store.close()
    }

    func testAnUpgradeRestsBeforeItTriesAgain() async throws {
        let holder = try holdAgainstRenaming()
        let store = SQLiteConversationArchiveStore(databaseURL: file, upgradeWaits: ConversationArchiveUpgradeWaits(forTheMove: 0))
        let before = try? await texts(store)
        XCTAssertNil(before)
        CloseHandle(holder)
        let after = try? await texts(store)
        XCTAssertNil(after)
        let next = SQLiteConversationArchiveStore(databaseURL: file)
        let kept = try await texts(next)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        await next.close()
    }

    func testAnArchiveThatCannotBeUpgradedSaysThatItIsNotOpen() async throws {
        let holder = try holdAgainstRenaming()
        defer { CloseHandle(holder) }
        let store = SQLiteConversationArchiveStore(databaseURL: file, upgradeWaits: ConversationArchiveUpgradeWaits(forTheMove: 0))
        for _ in 0..<2 {
            do {
                _ = try await store.taskMetadata(for: taskID)
                XCTFail("The archive is held")
            } catch ConversationArchiveStoreError.openFailed {}
        }
        XCTAssertFalse(store.isUpgrading)
    }

    func testTheArchiveSaysThatItIsBeingUpgraded() async throws {
        let holder = try holdAgainstRenaming()
        let store = SQLiteConversationArchiveStore(databaseURL: file, upgradeWaits: ConversationArchiveUpgradeWaits(forTheMove: 60))
        XCTAssertFalse(store.isUpgrading)
        let taskID = taskID
        let reading = Task { try await store.loadItems(for: taskID).count }
        let last = ContinuousClock.now + .seconds(30)
        while !store.isUpgrading, ContinuousClock.now < last { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(store.isUpgrading)
        CloseHandle(holder)
        let count = try await reading.value
        XCTAssertEqual(count, 2)
        XCTAssertFalse(store.isUpgrading)
        await store.close()
    }

    func testAnUpgradeWithoutRoomIsPutOffUntilThereIsSome() async throws {
        let space = Space(free: 1)
        let store = SQLiteConversationArchiveStore(
            databaseURL: file,
            upgradeWaits: ConversationArchiveUpgradeWaits(beforeAnotherTry: 0, freeSpace: { _ in space.free }),
            log: { space.append($0) })
        let before = try? await texts(store)
        XCTAssertNil(before)
        XCTAssertEqual(namesBeside, [])
        XCTAssertEqual(space.lines.count, 1)
        XCTAssertTrue(space.lines.allSatisfy { $0.contains("put off") && !$0.contains(folder.lastPathComponent) })
        space.free = .max
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        await store.close()
    }

    func testAnUpgradeGoesOnWhenTheFreeSpaceIsNotKnown() async throws {
        let store = SQLiteConversationArchiveStore(
            databaseURL: file, upgradeWaits: ConversationArchiveUpgradeWaits(freeSpace: { _ in nil }))
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        await store.close()
    }

    func testWindowsTellsTheFreeSpaceOfAFolder() {
        XCTAssertGreaterThan(StateFile.freeSpace(at: folder) ?? 0, 0)
    }

    private func makeTheCopyUnequal() {
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path(percentEncoded: false), &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        XCTAssertEqual(sqlite3_exec(database, "UPDATE archive_items SET searchable_norm = 'ab' || char(0) || 'cd' WHERE seq = 1;",
                                    nil, nil, nil), SQLITE_OK)
    }

    private func triesToUpgrade(as version: String?) async -> Bool {
        let log = Space(free: 0)
        let store = SQLiteConversationArchiveStore(databaseURL: file, appVersion: version, log: { log.append($0) })
        let kept = try? await texts(store)
        XCTAssertNil(kept)
        await store.close()
        return log.lines.contains { $0.contains("upgrading") }
    }

    func testAnUnequalCopyIsMadeAgainOnlyByAnotherVersion() async throws {
        makeTheCopyUnequal()
        let attempts = [await triesToUpgrade(as: "1"), await triesToUpgrade(as: "1"), await triesToUpgrade(as: "2"),
                        await triesToUpgrade(as: "2"), await triesToUpgrade(as: nil)]
        XCTAssertEqual(attempts, [true, false, true, false, true])
        let kept = try XCTUnwrap(ConversationArchiveUpgradeFailure.kept(beside: file))
        XCTAssertEqual(kept.appVersion, "2")
        XCTAssertEqual(kept.reason, "items")
        XCTAssertFalse(kept.holdsBack("2", bytes: kept.bytes * 2))
        XCTAssertTrue(kept.holdsBack("2", bytes: kept.bytes))
    }

    func testAnUpgradeThatWorksForgetsTheEarlierFailure() async throws {
        ConversationArchiveUpgradeFailure(appVersion: "1", reason: "items", bytes: 1).keep(beside: file)
        let store = SQLiteConversationArchiveStore(databaseURL: file, appVersion: "1")
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        XCTAssertNil(ConversationArchiveUpgradeFailure.kept(beside: file))
        await store.close()
    }

    func testADamagedNoteOfAFailureIsPassedOver() async throws {
        try Data("{\"half".utf8).write(to: ConversationArchiveUpgradeFailure.file(beside: file))
        let store = SQLiteConversationArchiveStore(databaseURL: file, appVersion: "1")
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        await store.close()
    }

    private var note: URL { ConversationArchiveDeletions(beside: file).file }

    private func noted() async throws -> [String] {
        await StateFileWriter.shared.flushed()
        guard StateFile.exists(note) else { return [] }
        return try JSONDecoder().decode([String].self, from: Data(contentsOf: note))
    }

    private func heldCoordinator() async -> ConversationArchiveCoordinator {
        await ConversationArchiveCoordinator(store: SQLiteConversationArchiveStore(
            databaseURL: file, upgradeWaits: ConversationArchiveUpgradeWaits(forTheMove: 0)))
    }

    func testATaskDeletedWhileTheArchiveIsHeldIsDeletedAtTheNextStart() async throws {
        let holder = try holdAgainstRenaming()
        let coordinator = await heldCoordinator()
        await coordinator.deleteTask(taskID)
        await coordinator.close(within: .seconds(30))
        let waiting = try await noted()
        XCTAssertEqual(waiting, [taskID.uuidString])
        CloseHandle(holder)
        let next = SQLiteConversationArchiveStore(databaseURL: file)
        let kept = try await texts(next)
        XCTAssertEqual(kept, [])
        let left = try await noted()
        XCTAssertEqual(left, [])
        XCTAssertFalse(StateFile.exists(note))
        await next.close()
    }

    func testADeletionThatFailsInAnOpenArchiveIsTriedOnceMore() async throws {
        let first = SQLiteConversationArchiveStore(databaseURL: file)
        _ = try await texts(first)
        await first.close()
        var database: OpaquePointer?
        XCTAssertEqual(sqlite3_open(file.path(percentEncoded: false), &database), SQLITE_OK)
        defer { sqlite3_close(database) }
        sqlite3_busy_timeout(database, 5_000)
        XCTAssertEqual(sqlite3_exec(database, "CREATE TRIGGER stay BEFORE DELETE ON archive_tasks BEGIN SELECT RAISE(ABORT, 'no'); END;",
                                    nil, nil, nil), SQLITE_OK)
        try JSONEncoder().encode([taskID.uuidString]).write(to: note)
        let store = SQLiteConversationArchiveStore(databaseURL: file, upgradeWaits: ConversationArchiveUpgradeWaits(beforeAnotherTry: 3))
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        XCTAssertEqual(sqlite3_exec(database, "DROP TRIGGER stay;", nil, nil, nil), SQLITE_OK)
        let end = ContinuousClock.now + .seconds(20)
        var left = kept
        while !left.isEmpty, ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(100))
            left = try await texts(store)
        }
        XCTAssertEqual(left, [])
        let waiting = try await noted()
        XCTAssertEqual(waiting, [])
        await store.close()
    }

    func testATaskThatComesBackIsNotDeletedAtTheNextStart() async throws {
        let other = Foundation.UUID()
        try JSONEncoder().encode([taskID.uuidString, other.uuidString]).write(to: note)
        let holder = try holdAgainstRenaming()
        let coordinator = await heldCoordinator()
        await coordinator.enroll(ConversationArchiveTaskIdentity(
            taskID: taskID, harness: HarnessKind.claudeCode.rawValue, enrolledReason: .opened))
        await coordinator.close(within: .seconds(30))
        let waiting = try await noted()
        XCTAssertEqual(waiting, [other.uuidString])
        CloseHandle(holder)
        let next = SQLiteConversationArchiveStore(databaseURL: file)
        let kept = try await texts(next)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        let left = try await noted()
        XCTAssertEqual(left, [])
        await next.close()
    }

    func testADamagedListOfDeletionsIsPassedOver() async throws {
        try Data("[\"half".utf8).write(to: note)
        let store = SQLiteConversationArchiveStore(databaseURL: file)
        let kept = try await texts(store)
        XCTAssertEqual(kept, ["송장 정리", "정리했습니다"])
        let left = try await noted()
        XCTAssertEqual(left, [])
        await store.close()
    }

    func testEachCopyMadeInVainDoublesTheRestBeforeTheNext() {
        let waits = ConversationArchiveUpgradeWaits()
        XCTAssertEqual([0, 1, 2, 3, 6, 40].map { waits.rest(afterCopies: $0) / 60 }, [10, 10, 20, 40, 320, 320])
    }

    func testOnlyAHeldFileMayPass() {
        XCTAssertTrue(ConversationArchiveMigration.canPass(ConversationArchiveMigrationError.stillWriting))
        XCTAssertTrue(ConversationArchiveMigration.canPass(ConversationArchiveMigrationError.sqlite(SQLITE_BUSY, "")))
        XCTAssertFalse(ConversationArchiveMigration.canPass(ConversationArchiveMigrationError.sqlite(SQLITE_FULL, "")))
        XCTAssertFalse(ConversationArchiveMigration.canPass(ConversationArchiveMigrationError.mismatch("items")))
        XCTAssertTrue(ConversationArchiveMigration.canPass(CocoaError(.fileWriteNoPermission)))
    }
}

private final class Space: @unchecked Sendable {
    private let lock = NSLock()
    private var bytes: Int64
    private var logged: [String] = []

    init(free: Int64) { bytes = free }

    var free: Int64 {
        get { lock.withLock { bytes } }
        set { lock.withLock { bytes = newValue } }
    }
    var lines: [String] { lock.withLock { logged } }
    func append(_ line: String) { lock.withLock { logged.append(line) } }
}
