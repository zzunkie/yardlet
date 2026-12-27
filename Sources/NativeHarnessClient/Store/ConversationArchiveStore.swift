import CSQLite
import Foundation

enum ConversationArchiveStoreError: Error, Equatable, Sendable {
    case openFailed(String)
    case statementFailed(String)
    case invalidRow(String)
    case newerVersion
}

struct ConversationArchiveSyncResult: Equatable, Sendable {
    let insertedCount: Int
    let updatedInFlightCount: Int
    let revisionCount: Int
    let skippedUnchangedCount: Int

    var isEmpty: Bool { insertedCount + updatedInFlightCount + revisionCount + skippedUnchangedCount == 0 }
}

protocol ConversationArchiveStore: Sendable {
    func enrollTask(_ identity: ConversationArchiveTaskIdentity) async throws
    func isTaskEnrolled(_ taskID: UUID) async throws -> Bool
    func syncItems(
        taskID: UUID,
        items: [ConversationArchiveRecordInput],
        anchorKey: String?,
        droppedFromHead: Int,
        isFullSnapshot: Bool,
        timestamp: Date
    ) async throws -> ConversationArchiveSyncResult
    func recordRevision(
        taskID: UUID,
        revision: ConversationArchiveRevision,
        timestamp: Date,
        rewoundToKey: String?
    ) async throws
    func deleteTask(_ taskID: UUID) async throws
    func loadItems(for taskID: UUID, limit: Int?, afterSequence: Int64?) async throws -> [ConversationArchiveItem]
    func loadLog(for taskID: UUID) async throws -> [ConversationArchiveItem]
    func taskMetadata(for taskID: UUID) async throws -> ConversationArchiveTaskMetadata?
    func search(_ query: ConversationArchiveSearchQuery) async throws -> [ConversationArchiveSearchHit]
    func flush()
    func flushed() async
    func close() async
    func release(_ taskID: UUID) async
}

extension ConversationArchiveStore {
    func loadItems(for taskID: UUID) async throws -> [ConversationArchiveItem] {
        try await loadItems(for: taskID, limit: nil, afterSequence: nil)
    }

    func close() async { await flushed() }

    func release(_ taskID: UUID) async {}
}

final class SQLiteConversationArchiveStore: ConversationArchiveStore, @unchecked Sendable {
    private static let schemaVersion: Int32 = 1
    private static let taskIDChunkSize = 400
    private static let damageCodes = [SQLITE_CORRUPT, SQLITE_NOTADB]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private struct StoredItemMeta {
        var sequence: Int64
        var version: Int
        var orderKey: Double
        var isFinal: Bool
        var contentHash: String
        var isUnpaired = false
    }

    private struct TaskState {
        var enrolled: Bool
        var minOrderKey: Double
        var maxOrderKey: Double
        var itemCount: Int
        var latestByKey: [String: StoredItemMeta]
        var activeKeys: [String]
    }

    private let databasePath: String
    private let isInMemory: Bool
    private let queue = DispatchQueue(label: "Yardlet.ConversationArchive", qos: .utility)
    private var database: OpaquePointer?
    private var taskStates: [UUID: TaskState] = [:]
    private var stateUses: [UUID] = []
    static let mostStates = 32
    private let log: @Sendable (String) -> Void
    private var lastErrorCode = SQLITE_OK
    private var loggedErrorCodes = Set<Int32>()
    private var gaveUpOpening = false
    private var isNewer = false
    private var hasCheckedDamage = false

    init(databaseURL: URL, log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.log = log
        self.databasePath = databaseURL.standardizedFileURL.path(percentEncoded: false)
        self.isInMemory = false
    }

    init(inMemory: Bool = true) {
        self.log = { _ in }
        self.databasePath = ":memory:"
        self.isInMemory = inMemory
    }

    deinit {
        if let db = database {
            sqlite3_close(db)
        }
    }

    func enrollTask(_ identity: ConversationArchiveTaskIdentity) async throws {
        try await runOnQueue {
            try self.enrollTaskLocked(identity)
        }
    }

    func isTaskEnrolled(_ taskID: UUID) async throws -> Bool {
        try await runOnQueue(whenNewer: false) {
            try self.isTaskEnrolledLocked(taskID)
        }
    }

    func syncItems(
        taskID: UUID,
        items: [ConversationArchiveRecordInput],
        anchorKey: String?,
        droppedFromHead: Int,
        isFullSnapshot: Bool,
        timestamp: Date = Date()
    ) async throws -> ConversationArchiveSyncResult {
        try await runOnQueue {
            try self.syncItemsLocked(
                taskID: taskID,
                items: items,
                anchorKey: anchorKey,
                droppedFromHead: droppedFromHead,
                isFullSnapshot: isFullSnapshot,
                timestamp: timestamp
            )
        }
    }

    func recordRevision(
        taskID: UUID,
        revision: ConversationArchiveRevision,
        timestamp: Date = Date(),
        rewoundToKey: String? = nil
    ) async throws {
        try await runOnQueue {
            try self.recordRevisionLocked(
                taskID: taskID,
                revision: revision,
                timestamp: timestamp,
                rewoundToKey: rewoundToKey
            )
        }
    }

    func deleteTask(_ taskID: UUID) async throws {
        try await runOnQueue {
            try self.deleteTaskLocked(taskID)
        }
    }

    func loadItems(for taskID: UUID, limit: Int? = nil, afterSequence: Int64? = nil) async throws -> [ConversationArchiveItem] {
        try await runOnQueue(whenNewer: []) {
            try self.loadItemsLocked(for: taskID, orderedByLog: false, limit: limit, afterSequence: afterSequence)
        }
    }

    func loadLog(for taskID: UUID) async throws -> [ConversationArchiveItem] {
        try await runOnQueue(whenNewer: []) {
            try self.loadItemsLocked(for: taskID, orderedByLog: true, limit: nil, afterSequence: nil)
        }
    }

    func taskMetadata(for taskID: UUID) async throws -> ConversationArchiveTaskMetadata? {
        try await runOnQueue(whenNewer: .some(nil)) {
            try self.taskMetadataLocked(for: taskID)
        }
    }

    func search(_ query: ConversationArchiveSearchQuery) async throws -> [ConversationArchiveSearchHit] {
        try await runOnQueue(whenNewer: []) {
            try self.searchLocked(query)
        }
    }

    func flush() {
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + ConversationArchiveCoordinator.blockingLimit)
    }

    func flushed() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
    }

    func close() async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.closeLocked()
                done.resume()
            }
        }
    }

    private func closeLocked() {
        guard !isInMemory else { return }
        for taskID in taskStates.keys { pairLocked(taskID) }
        sqlite3_close(database)
        database = nil
        taskStates = [:]
        stateUses = []
    }

    var heldStates: Int { queue.sync { taskStates.count } }

    func release(_ taskID: UUID) async {
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async {
                self.pairLocked(taskID)
                self.dropLocked(taskID)
                done.resume()
            }
        }
    }

    private func holdLocked(_ state: TaskState, for taskID: UUID) {
        taskStates[taskID] = state
        noteUseLocked(taskID)
        while stateUses.count > Self.mostStates { taskStates.removeValue(forKey: stateUses.removeFirst()) }
    }

    private func noteUseLocked(_ taskID: UUID) {
        guard stateUses.last != taskID else { return }
        stateUses.removeAll { $0 == taskID }
        stateUses.append(taskID)
    }

    private func pairLocked(_ taskID: UUID) {
        let waiting = taskStates[taskID]?.latestByKey.values.filter(\.isUnpaired).map(\.sequence) ?? []
        guard !waiting.isEmpty, database != nil else { return }
        let taskKey = taskID.uuidString
        try? inTransactionLocked {
            let read = try prepareLocked("SELECT searchable_norm FROM archive_items WHERE seq = ? AND task_id = ?;")
            defer { sqlite3_finalize(read) }
            let insert = try prepareLocked("""
                INSERT OR IGNORE INTO archive_ngrams (gram, task_id, item_seq) VALUES (?, ?, ?);
                """)
            defer { sqlite3_finalize(insert) }
            for sequence in waiting {
                sqlite3_reset(read)
                sqlite3_bind_int64(read, 1, sequence)
                bindText(taskKey, to: 2, in: read)
                guard try stepRowLocked(read) else { continue }
                for gram in ConversationArchiveSearchTokenizer.bigrams(of: columnText(read, 0)) {
                    sqlite3_reset(insert)
                    bindText(gram, to: 1, in: insert)
                    bindText(taskKey, to: 2, in: insert)
                    sqlite3_bind_int64(insert, 3, sequence)
                    try stepDoneLocked(insert)
                }
            }
            sqlite3_reset(read)
        }
    }

    private func dropLocked(_ taskID: UUID) {
        taskStates.removeValue(forKey: taskID)
        stateUses.removeAll { $0 == taskID }
    }

    private func runOnQueue<T: Sendable>(whenNewer empty: T? = nil, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    continuation.resume(returning: try work())
                } catch {
                    if self.isNewer, let empty { return continuation.resume(returning: empty) }
                    if !self.isNewer, !self.replaceIfDamagedLocked() { self.logLocked() }
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func logLocked() {
        guard loggedErrorCodes.insert(lastErrorCode).inserted else { return }
        log("conversation archive: SQLite error \(lastErrorCode), what is missing is written with the next message")
    }

    private func replaceIfDamagedLocked() -> Bool {
        guard !isInMemory, !hasCheckedDamage, Self.damageCodes.contains(lastErrorCode) else { return false }
        closeLocked()
        guard let isDamaged = checkDamageLocked() else { return false }
        hasCheckedDamage = true
        guard isDamaged else { return false }
        StateFile.setAside(URL(filePath: databasePath))
        do {
            for suffix in ["-wal", "-shm", ""] { try StateFile.remove(URL(filePath: databasePath + suffix)) }
        } catch {
            return false
        }
        gaveUpOpening = false
        log("conversation archive: damaged, set aside and begun anew")
        return true
    }

    private func checkDamageLocked() -> Bool? {
        var handle: OpaquePointer?
        var statement: OpaquePointer?
        defer {
            sqlite3_finalize(statement)
            sqlite3_close(handle)
        }
        var code = sqlite3_open_v2(databasePath, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil)
        if code == SQLITE_OK { code = sqlite3_prepare_v2(handle, "PRAGMA quick_check(1);", -1, &statement, nil) }
        if code == SQLITE_OK { code = sqlite3_step(statement) }
        if Self.damageCodes.contains(code & 0xFF) { return true }
        guard code == SQLITE_ROW, let statement else { return nil }
        return columnText(statement, 0) != "ok"
    }

    private func ensureOpenLocked() throws {
        if isNewer { throw ConversationArchiveStoreError.newerVersion }
        if database != nil { return }
        guard !isInMemory, !gaveUpOpening else {
            try openLocked()
            gaveUpOpening = false
            return
        }
        do {
            let opened: Result<Void, any Error> = try StateFile.patiently {
                do { return .success(try openLocked()) } catch where !isHeldLocked { return .failure(error) }
            }
            try opened.get()
        } catch {
            gaveUpOpening = true
            throw error
        }
    }

    private var isHeldLocked: Bool {
        [SQLITE_CANTOPEN, SQLITE_READONLY, SQLITE_IOERR, SQLITE_PERM].contains(lastErrorCode)
    }

    private func openLocked() throws {
        lastErrorCode = SQLITE_CANTOPEN
        if !isInMemory {
            let parent = URL(filePath: databasePath).deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: parent,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        }
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let code = sqlite3_open_v2(databasePath, &handle, flags, nil)
        guard code == SQLITE_OK, let handle else {
            let message = handle.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "SQLite open failed (\(code))"
            if let handle { sqlite3_close(handle) }
            lastErrorCode = code & 0xFF
            throw ConversationArchiveStoreError.openFailed(message)
        }
        guard isInMemory || sqlite3_db_readonly(handle, "main") != 1 else {
            sqlite3_close(handle)
            lastErrorCode = SQLITE_READONLY
            throw ConversationArchiveStoreError.openFailed("The archive can only be read")
        }
        database = handle
        do {
            try executeLocked("PRAGMA busy_timeout = 5000;")
            isNewer = try storedVersionLocked() > Self.schemaVersion
            if isNewer {
                lastErrorCode = SQLITE_OK
                log("conversation archive: written by a newer version, left alone")
                throw ConversationArchiveStoreError.newerVersion
            }
            try executeLocked("""
                PRAGMA journal_mode = WAL;
                PRAGMA synchronous = NORMAL;
                PRAGMA foreign_keys = ON;
                """)
            try executeLocked("""
                CREATE TABLE IF NOT EXISTS archive_tasks (
                    task_id TEXT PRIMARY KEY,
                    harness TEXT NOT NULL,
                    provider_session_id TEXT,
                    enrolled_reason TEXT NOT NULL,
                    created_at REAL NOT NULL,
                    updated_at REAL NOT NULL,
                    min_order_key REAL NOT NULL DEFAULT 0,
                    max_order_key REAL NOT NULL DEFAULT 0,
                    item_count INTEGER NOT NULL DEFAULT 0
                );
                CREATE TABLE IF NOT EXISTS archive_items (
                    seq INTEGER PRIMARY KEY AUTOINCREMENT,
                    task_id TEXT NOT NULL,
                    item_key TEXT NOT NULL,
                    version INTEGER NOT NULL DEFAULT 1,
                    order_key REAL NOT NULL,
                    kind TEXT NOT NULL,
                    timestamp REAL NOT NULL,
                    is_final INTEGER NOT NULL DEFAULT 1,
                    content_hash TEXT NOT NULL,
                    payload_json TEXT NOT NULL,
                    searchable_text TEXT NOT NULL,
                    searchable_norm TEXT NOT NULL,
                    FOREIGN KEY (task_id) REFERENCES archive_tasks(task_id) ON DELETE CASCADE
                );
                CREATE UNIQUE INDEX IF NOT EXISTS idx_archive_items_task_key_version
                    ON archive_items(task_id, item_key, version);
                CREATE INDEX IF NOT EXISTS idx_archive_items_task_order
                    ON archive_items(task_id, order_key, seq);
                CREATE INDEX IF NOT EXISTS idx_archive_items_task_seq
                    ON archive_items(task_id, seq);
                CREATE TABLE IF NOT EXISTS archive_ngrams (
                    gram TEXT NOT NULL,
                    task_id TEXT NOT NULL,
                    item_seq INTEGER NOT NULL,
                    PRIMARY KEY (gram, task_id, item_seq)
                ) WITHOUT ROWID;
                PRAGMA user_version = \(Self.schemaVersion);
                """)
        } catch {
            sqlite3_close(handle)
            database = nil
            throw error
        }
    }

    private func storedVersionLocked() throws -> Int32 {
        let statement = try prepareLocked("PRAGMA user_version;")
        defer { sqlite3_finalize(statement) }
        return try stepRowLocked(statement) ? sqlite3_column_int(statement, 0) : 0
    }

    private func enrollTaskLocked(_ identity: ConversationArchiveTaskIdentity) throws {
        try ensureOpenLocked()
        let now = Date().timeIntervalSince1970
        let taskKey = identity.taskID.uuidString
        try inTransactionLocked {
            let sql = """
                INSERT INTO archive_tasks (
                    task_id, harness, provider_session_id, enrolled_reason, created_at, updated_at,
                    min_order_key, max_order_key, item_count
                ) VALUES (?, ?, ?, ?, ?, ?, 0, 0, 0)
                ON CONFLICT(task_id) DO UPDATE SET
                    harness = excluded.harness,
                    provider_session_id = COALESCE(excluded.provider_session_id, archive_tasks.provider_session_id),
                    updated_at = excluded.updated_at;
                """
            let statement = try prepareLocked(sql)
            defer { sqlite3_finalize(statement) }
            bindText(taskKey, to: 1, in: statement)
            bindText(identity.harness, to: 2, in: statement)
            bindOptionalText(identity.providerSessionID, to: 3, in: statement)
            bindText(identity.enrolledReason.rawValue, to: 4, in: statement)
            sqlite3_bind_double(statement, 5, now)
            sqlite3_bind_double(statement, 6, now)
            try stepDoneLocked(statement)
        }
        if var state = taskStates[identity.taskID] {
            state.enrolled = true
            taskStates[identity.taskID] = state
        }
    }

    private func isTaskEnrolledLocked(_ taskID: UUID) throws -> Bool {
        if let state = taskStates[taskID] {
            return state.enrolled
        }
        try ensureOpenLocked()
        let statement = try prepareLocked("SELECT 1 FROM archive_tasks WHERE task_id = ? LIMIT 1;")
        defer { sqlite3_finalize(statement) }
        bindText(taskID.uuidString, to: 1, in: statement)
        let enrolled = try stepRowLocked(statement)
        if !enrolled {
            return false
        }
        _ = try loadTaskStateLocked(taskID)
        return true
    }

    private func loadTaskStateLocked(_ taskID: UUID) throws -> TaskState? {
        if let cached = taskStates[taskID] {
            noteUseLocked(taskID)
            return cached
        }
        try ensureOpenLocked()
        let taskKey = taskID.uuidString
        let headerStmt = try prepareLocked("""
            SELECT min_order_key, max_order_key, item_count FROM archive_tasks WHERE task_id = ? LIMIT 1;
            """)
        defer { sqlite3_finalize(headerStmt) }
        bindText(taskKey, to: 1, in: headerStmt)
        guard try stepRowLocked(headerStmt) else { return nil }
        let minOrderKey = sqlite3_column_double(headerStmt, 0)
        let maxOrderKey = sqlite3_column_double(headerStmt, 1)
        let itemCount = Int(sqlite3_column_int64(headerStmt, 2))

        let itemsStmt = try prepareLocked("""
            SELECT seq, item_key, version, order_key, is_final, content_hash, kind, payload_json
            FROM archive_items
            WHERE task_id = ?
            ORDER BY seq ASC;
            """)
        defer { sqlite3_finalize(itemsStmt) }
        bindText(taskKey, to: 1, in: itemsStmt)

        let decoder = JSONDecoder()
        var latestByKey: [String: StoredItemMeta] = [:]
        var activeKeys: [String] = []
        var activeKeySet: Set<String> = []
        var orderByKey: [String: Double] = [:]
        var maxActiveOrderKey = -Double.greatestFiniteMagnitude
        while try stepRowLocked(itemsStmt) {
            let seq = sqlite3_column_int64(itemsStmt, 0)
            let key = columnText(itemsStmt, 1)
            let version = Int(sqlite3_column_int64(itemsStmt, 2))
            let orderKey = sqlite3_column_double(itemsStmt, 3)
            let isFinal = sqlite3_column_int(itemsStmt, 4) != 0
            let hash = columnText(itemsStmt, 5)
            let kind = columnText(itemsStmt, 6)
            if latestByKey[key].map({ $0.version <= version }) ?? true {
                latestByKey[key] = StoredItemMeta(
                    sequence: seq,
                    version: version,
                    orderKey: orderKey,
                    isFinal: isFinal,
                    contentHash: hash,
                    isUnpaired: !isFinal
                )
            }
            if kind == ConversationArchiveItemKind.revision.rawValue {
                let payloadText = columnText(itemsStmt, 7)
                if let payload = try? decoder.decode(ConversationArchivePayload.self, from: Data(payloadText.utf8)),
                   let revision = payload.revision {
                    if let target = revision.rewoundToKey {
                        if target.isEmpty {
                            activeKeys.removeAll()
                            activeKeySet.removeAll()
                            maxActiveOrderKey = -Double.greatestFiniteMagnitude
                        } else if let idx = activeKeys.lastIndex(of: target) {
                            for dropped in activeKeys[(idx + 1)...] { activeKeySet.remove(dropped) }
                            activeKeys.removeSubrange((idx + 1)...)
                            maxActiveOrderKey = activeKeys.last.flatMap { orderByKey[$0] } ?? -Double.greatestFiniteMagnitude
                        }
                    } else if revision.kind == .rewind || revision.kind == .truncation {
                        if let affected = revision.affectedItemKey,
                           let idx = activeKeys.lastIndex(of: affected) {
                            for dropped in activeKeys[(idx + 1)...] { activeKeySet.remove(dropped) }
                            activeKeys.removeSubrange((idx + 1)...)
                            maxActiveOrderKey = activeKeys.last.flatMap { orderByKey[$0] } ?? -Double.greatestFiniteMagnitude
                        } else {
                            activeKeys.removeAll()
                            activeKeySet.removeAll()
                            maxActiveOrderKey = -Double.greatestFiniteMagnitude
                        }
                    }
                }
            } else {
                orderByKey[key] = orderKey
                if activeKeySet.insert(key).inserted {
                    if activeKeys.isEmpty || orderKey >= maxActiveOrderKey {
                        activeKeys.append(key)
                        maxActiveOrderKey = orderKey
                    } else if let insertAt = activeKeys.firstIndex(where: { (orderByKey[$0] ?? .greatestFiniteMagnitude) > orderKey }) {
                        activeKeys.insert(key, at: insertAt)
                    } else {
                        activeKeys.append(key)
                        maxActiveOrderKey = orderKey
                    }
                }
            }
        }

        let state = TaskState(
            enrolled: true,
            minOrderKey: minOrderKey,
            maxOrderKey: maxOrderKey,
            itemCount: itemCount,
            latestByKey: latestByKey,
            activeKeys: activeKeys
        )
        holdLocked(state, for: taskID)
        return state
    }

    private func syncItemsLocked(
        taskID: UUID,
        items: [ConversationArchiveRecordInput],
        anchorKey: String?,
        droppedFromHead: Int,
        isFullSnapshot: Bool,
        timestamp: Date
    ) throws -> ConversationArchiveSyncResult {
        guard var state = try loadTaskStateLocked(taskID), state.enrolled else {
            return ConversationArchiveSyncResult(insertedCount: 0, updatedInFlightCount: 0, revisionCount: 0, skippedUnchangedCount: 0)
        }
        let isPureTailTruncationCheck = items.isEmpty && !isFullSnapshot && anchorKey != nil
        guard !items.isEmpty || isPureTailTruncationCheck else {
            return ConversationArchiveSyncResult(insertedCount: 0, updatedInFlightCount: 0, revisionCount: 0, skippedUnchangedCount: 0)
        }

        let taskKey = taskID.uuidString
        var inserted = 0
        var updatedInFlight = 0
        var revisions = 0
        var skipped = 0
        let now = timestamp.timeIntervalSince1970

        try inTransactionLocked {
            let insertItemStmt = try prepareLocked("""
                INSERT INTO archive_items (
                    task_id, item_key, version, order_key, kind, timestamp, is_final,
                    content_hash, payload_json, searchable_text, searchable_norm
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                """)
            defer { sqlite3_finalize(insertItemStmt) }

            let updateInFlightStmt = try prepareLocked("""
                UPDATE archive_items
                SET timestamp = ?, is_final = ?, content_hash = ?, payload_json = ?,
                    searchable_text = ?, searchable_norm = ?
                WHERE seq = ?;
                """)
            defer { sqlite3_finalize(updateInFlightStmt) }

            let readNormStmt = try prepareLocked("SELECT searchable_norm FROM archive_items WHERE seq = ?;")
            defer { sqlite3_finalize(readNormStmt) }

            let insertGramStmt = try prepareLocked("""
                INSERT OR IGNORE INTO archive_ngrams (gram, task_id, item_seq) VALUES (?, ?, ?);
                """)
            defer { sqlite3_finalize(insertGramStmt) }

            let deleteGramStmt = try prepareLocked("""
                DELETE FROM archive_ngrams WHERE gram = ? AND task_id = ? AND item_seq = ?;
                """)
            defer { sqlite3_finalize(deleteGramStmt) }

            func addPairs(_ grams: Set<String>, to seq: Int64) throws {
                for gram in grams {
                    sqlite3_reset(insertGramStmt)
                    sqlite3_clear_bindings(insertGramStmt)
                    bindText(gram, to: 1, in: insertGramStmt)
                    bindText(taskKey, to: 2, in: insertGramStmt)
                    sqlite3_bind_int64(insertGramStmt, 3, seq)
                    try stepDoneLocked(insertGramStmt)
                }
            }

            func insertRow(
                itemKey: String,
                version: Int,
                orderKey: Double,
                kind: ConversationArchiveItemKind,
                rowTimestamp: Date,
                isFinal: Bool,
                contentHash: String,
                payload: ConversationArchivePayload,
                searchableText: String
            ) throws -> Int64 {
                let payloadJSON = encodePayloadJSON(payload)
                let norm = ConversationArchiveSearchTokenizer.normalize(searchableText)
                sqlite3_reset(insertItemStmt)
                sqlite3_clear_bindings(insertItemStmt)
                bindText(taskKey, to: 1, in: insertItemStmt)
                bindText(itemKey, to: 2, in: insertItemStmt)
                sqlite3_bind_int64(insertItemStmt, 3, Int64(version))
                sqlite3_bind_double(insertItemStmt, 4, orderKey)
                bindText(kind.rawValue, to: 5, in: insertItemStmt)
                sqlite3_bind_double(insertItemStmt, 6, rowTimestamp.timeIntervalSince1970)
                sqlite3_bind_int(insertItemStmt, 7, isFinal ? 1 : 0)
                bindText(contentHash, to: 8, in: insertItemStmt)
                bindText(payloadJSON, to: 9, in: insertItemStmt)
                bindText(searchableText, to: 10, in: insertItemStmt)
                bindText(norm, to: 11, in: insertItemStmt)
                try stepDoneLocked(insertItemStmt)

                let seq = sqlite3_last_insert_rowid(database)
                try addPairs(ConversationArchiveSearchTokenizer.bigrams(of: norm), to: seq)
                if state.itemCount == 0 {
                    state.minOrderKey = orderKey
                    state.maxOrderKey = orderKey
                } else {
                    state.minOrderKey = min(state.minOrderKey, orderKey)
                    state.maxOrderKey = max(state.maxOrderKey, orderKey)
                }
                state.itemCount += 1
                return seq
            }

            func appendRevisionRow(_ revision: ConversationArchiveRevision) throws {
                let revKey = "revision:\(UUID().uuidString)"
                let detailText = revision.detail ?? revision.kind.rawValue
                let payload = ConversationArchivePayload(text: detailText, revision: revision)
                let input = ConversationArchiveRecordInput(
                    itemKey: revKey,
                    kind: .revision,
                    timestamp: timestamp,
                    isFinal: true,
                    payload: payload,
                    searchableText: detailText
                )
                let nextOrder = state.itemCount == 0 ? 1.0 : state.maxOrderKey + 1.0
                let seq = try insertRow(
                    itemKey: revKey,
                    version: 1,
                    orderKey: nextOrder,
                    kind: .revision,
                    rowTimestamp: timestamp,
                    isFinal: true,
                    contentHash: input.contentHash,
                    payload: payload,
                    searchableText: detailText
                )
                state.latestByKey[revKey] = StoredItemMeta(
                    sequence: seq,
                    version: 1,
                    orderKey: nextOrder,
                    isFinal: true,
                    contentHash: input.contentHash
                )
                revisions += 1
            }

            if !isFullSnapshot, let anchorKey, let anchorPos = state.activeKeys.lastIndex(of: anchorKey) {
                let tailDroppedKeys = Array(state.activeKeys[(anchorPos + 1)...])
                let incomingKeySet = Set(items.map(\.itemKey))
                let missingFinalized = tailDroppedKeys.filter { key in
                    !incomingKeySet.contains(key) && (state.latestByKey[key]?.isFinal == true)
                }
                if !missingFinalized.isEmpty {
                    let prevSeq = tailDroppedKeys.last.flatMap { state.latestByKey[$0]?.sequence }
                    try appendRevisionRow(ConversationArchiveRevision(
                        kind: items.isEmpty ? .truncation : .rewind,
                        affectedItemKey: anchorKey,
                        previousSequence: prevSeq,
                        droppedCount: missingFinalized.count,
                        detail: items.isEmpty ? "Conversation truncated" : "Conversation rewound",
                        rewoundToKey: anchorKey
                    ))
                    state.activeKeys.removeSubrange((anchorPos + 1)...)
                }
            } else if isFullSnapshot, !state.activeKeys.isEmpty {
                let incomingKeySet = Set(items.map(\.itemKey))
                if let lastKeptActiveIdx = state.activeKeys.lastIndex(where: { incomingKeySet.contains($0) }) {
                    let tailDropped = Array(state.activeKeys[(lastKeptActiveIdx + 1)...])
                    let missingFinalized = tailDropped.filter { state.latestByKey[$0]?.isFinal == true }
                    if !missingFinalized.isEmpty {
                        let boundaryKey = state.activeKeys[lastKeptActiveIdx]
                        let prevSeq = tailDropped.last.flatMap { state.latestByKey[$0]?.sequence }
                        try appendRevisionRow(ConversationArchiveRevision(
                            kind: .rewind,
                            affectedItemKey: boundaryKey,
                            previousSequence: prevSeq,
                            droppedCount: missingFinalized.count,
                            detail: items.count < state.activeKeys.count ? "Conversation truncated" : "Conversation rewound",
                            rewoundToKey: boundaryKey
                        ))
                        state.activeKeys.removeSubrange((lastKeptActiveIdx + 1)...)
                    }
                } else {
                    let allFinalized = state.activeKeys.filter { state.latestByKey[$0]?.isFinal == true }
                    if !allFinalized.isEmpty, droppedFromHead == 0 {
                        let prevSeq = state.activeKeys.last.flatMap { state.latestByKey[$0]?.sequence }
                        try appendRevisionRow(ConversationArchiveRevision(
                            kind: .rewind,
                            affectedItemKey: state.activeKeys.first,
                            previousSequence: prevSeq,
                            droppedCount: allFinalized.count,
                            detail: items.isEmpty ? "Conversation truncated" : "Conversation rewound",
                            rewoundToKey: ""
                        ))
                        state.activeKeys.removeAll()
                    }
                }
            }

            let firstKnownIncomingIdx = items.firstIndex { state.latestByKey[$0.itemKey] != nil }
            let prependCount = (isFullSnapshot && firstKnownIncomingIdx != nil) ? (firstKnownIncomingIdx ?? 0) : 0
            let prependBaseOrder: Double = {
                guard prependCount > 0, let idx = firstKnownIncomingIdx,
                      let existingOrder = state.latestByKey[items[idx].itemKey]?.orderKey else {
                    return state.minOrderKey
                }
                return min(state.minOrderKey, existingOrder)
            }()

            var prependedKeys: [String] = []
            for (index, item) in items.enumerated() {
                if let existing = state.latestByKey[item.itemKey] {
                    if existing.contentHash == item.contentHash {
                        if !existing.isFinal, item.isFinal {
                            let payloadJSON = encodePayloadJSON(item.payload)
                            let norm = ConversationArchiveSearchTokenizer.normalize(item.searchableText)
                            sqlite3_reset(updateInFlightStmt)
                            sqlite3_clear_bindings(updateInFlightStmt)
                            sqlite3_bind_double(updateInFlightStmt, 1, item.timestamp.timeIntervalSince1970)
                            sqlite3_bind_int(updateInFlightStmt, 2, 1)
                            bindText(item.contentHash, to: 3, in: updateInFlightStmt)
                            bindText(payloadJSON, to: 4, in: updateInFlightStmt)
                            bindText(item.searchableText, to: 5, in: updateInFlightStmt)
                            bindText(norm, to: 6, in: updateInFlightStmt)
                            sqlite3_bind_int64(updateInFlightStmt, 7, existing.sequence)
                            try stepDoneLocked(updateInFlightStmt)
                            if existing.isUnpaired {
                                try addPairs(ConversationArchiveSearchTokenizer.bigrams(of: norm), to: existing.sequence)
                            }
                            var finalized = existing
                            finalized.isFinal = true
                            finalized.isUnpaired = false
                            state.latestByKey[item.itemKey] = finalized
                            updatedInFlight += 1
                        } else {
                            skipped += 1
                        }
                        continue
                    }

                    if !existing.isFinal {
                        var oldNorm = ""
                        if item.isFinal {
                            sqlite3_reset(readNormStmt)
                            sqlite3_clear_bindings(readNormStmt)
                            sqlite3_bind_int64(readNormStmt, 1, existing.sequence)
                            if try stepRowLocked(readNormStmt) { oldNorm = columnText(readNormStmt, 0) }
                            sqlite3_reset(readNormStmt)
                        }
                        let newNorm = ConversationArchiveSearchTokenizer.normalize(item.searchableText)
                        let payloadJSON = encodePayloadJSON(item.payload)

                        sqlite3_reset(updateInFlightStmt)
                        sqlite3_clear_bindings(updateInFlightStmt)
                        sqlite3_bind_double(updateInFlightStmt, 1, item.timestamp.timeIntervalSince1970)
                        sqlite3_bind_int(updateInFlightStmt, 2, item.isFinal ? 1 : 0)
                        bindText(item.contentHash, to: 3, in: updateInFlightStmt)
                        bindText(payloadJSON, to: 4, in: updateInFlightStmt)
                        bindText(item.searchableText, to: 5, in: updateInFlightStmt)
                        bindText(newNorm, to: 6, in: updateInFlightStmt)
                        sqlite3_bind_int64(updateInFlightStmt, 7, existing.sequence)
                        try stepDoneLocked(updateInFlightStmt)

                        if item.isFinal {
                            let oldGrams = ConversationArchiveSearchTokenizer.bigrams(of: oldNorm)
                            let newGrams = ConversationArchiveSearchTokenizer.bigrams(of: newNorm)
                            for removed in oldGrams.subtracting(newGrams) {
                                sqlite3_reset(deleteGramStmt)
                                sqlite3_clear_bindings(deleteGramStmt)
                                bindText(removed, to: 1, in: deleteGramStmt)
                                bindText(taskKey, to: 2, in: deleteGramStmt)
                                sqlite3_bind_int64(deleteGramStmt, 3, existing.sequence)
                                try stepDoneLocked(deleteGramStmt)
                            }
                            try addPairs(existing.isUnpaired ? newGrams : newGrams.subtracting(oldGrams), to: existing.sequence)
                        }
                        state.latestByKey[item.itemKey] = StoredItemMeta(
                            sequence: existing.sequence,
                            version: existing.version,
                            orderKey: existing.orderKey,
                            isFinal: item.isFinal,
                            contentHash: item.contentHash,
                            isUnpaired: !item.isFinal
                        )
                        updatedInFlight += 1
                    } else {
                        try appendRevisionRow(ConversationArchiveRevision(
                            kind: .edit,
                            affectedItemKey: item.itemKey,
                            previousSequence: existing.sequence,
                            droppedCount: nil,
                            detail: "Archived item edited"
                        ))
                        let nextVersion = existing.version + 1
                        let nextOrder = state.maxOrderKey + 1.0
                        let seq = try insertRow(
                            itemKey: item.itemKey,
                            version: nextVersion,
                            orderKey: nextOrder,
                            kind: item.kind,
                            rowTimestamp: item.timestamp,
                            isFinal: item.isFinal,
                            contentHash: item.contentHash,
                            payload: item.payload,
                            searchableText: item.searchableText
                        )
                        state.latestByKey[item.itemKey] = StoredItemMeta(
                            sequence: seq,
                            version: nextVersion,
                            orderKey: nextOrder,
                            isFinal: item.isFinal,
                            contentHash: item.contentHash
                        )
                        inserted += 1
                    }
                    continue
                }

                let orderKey: Double
                if index < prependCount {
                    orderKey = prependBaseOrder - Double(prependCount - index)
                    prependedKeys.append(item.itemKey)
                } else {
                    orderKey = state.itemCount == 0 ? 1.0 : state.maxOrderKey + 1.0
                    state.activeKeys.append(item.itemKey)
                }

                let seq = try insertRow(
                    itemKey: item.itemKey,
                    version: 1,
                    orderKey: orderKey,
                    kind: item.kind,
                    rowTimestamp: item.timestamp,
                    isFinal: item.isFinal,
                    contentHash: item.contentHash,
                    payload: item.payload,
                    searchableText: item.searchableText
                )
                state.latestByKey[item.itemKey] = StoredItemMeta(
                    sequence: seq,
                    version: 1,
                    orderKey: orderKey,
                    isFinal: item.isFinal,
                    contentHash: item.contentHash
                )
                inserted += 1
            }

            if !prependedKeys.isEmpty {
                state.activeKeys.insert(contentsOf: prependedKeys, at: 0)
            }
            if droppedFromHead > 0, state.activeKeys.count > 2_000 {
                let trim = min(droppedFromHead, state.activeKeys.count - 500)
                if trim > 0 { state.activeKeys.removeFirst(trim) }
            }

            if inserted > 0 || updatedInFlight > 0 || revisions > 0 {
                let updateTaskStmt = try prepareLocked("""
                    UPDATE archive_tasks
                    SET updated_at = ?, min_order_key = ?, max_order_key = ?, item_count = ?
                    WHERE task_id = ?;
                    """)
                defer { sqlite3_finalize(updateTaskStmt) }
                sqlite3_bind_double(updateTaskStmt, 1, now)
                sqlite3_bind_double(updateTaskStmt, 2, state.minOrderKey)
                sqlite3_bind_double(updateTaskStmt, 3, state.maxOrderKey)
                sqlite3_bind_int64(updateTaskStmt, 4, Int64(state.itemCount))
                bindText(taskKey, to: 5, in: updateTaskStmt)
                try stepDoneLocked(updateTaskStmt)
            }
        }

        holdLocked(state, for: taskID)
        return ConversationArchiveSyncResult(
            insertedCount: inserted,
            updatedInFlightCount: updatedInFlight,
            revisionCount: revisions,
            skippedUnchangedCount: skipped
        )
    }

    private func recordRevisionLocked(
        taskID: UUID,
        revision: ConversationArchiveRevision,
        timestamp: Date,
        rewoundToKey: String?
    ) throws {
        guard var state = try loadTaskStateLocked(taskID), state.enrolled else { return }
        let taskKey = taskID.uuidString
        let revKey = "revision:\(UUID().uuidString)"
        let storedRevision = ConversationArchiveRevision(
            kind: revision.kind,
            affectedItemKey: revision.affectedItemKey,
            previousSequence: revision.previousSequence,
            droppedCount: revision.droppedCount,
            detail: revision.detail,
            rewoundToKey: revision.rewoundToKey ?? rewoundToKey
        )
        let detailText = storedRevision.detail ?? storedRevision.kind.rawValue
        let payload = ConversationArchivePayload(text: detailText, revision: storedRevision)
        let input = ConversationArchiveRecordInput(
            itemKey: revKey,
            kind: .revision,
            timestamp: timestamp,
            isFinal: true,
            payload: payload,
            searchableText: detailText
        )
        let norm = ConversationArchiveSearchTokenizer.normalize(detailText)
        let orderKey = state.itemCount == 0 ? 1.0 : state.maxOrderKey + 1.0
        var insertedSeq: Int64 = 0

        try inTransactionLocked {
            let insertItemStmt = try prepareLocked("""
                INSERT INTO archive_items (
                    task_id, item_key, version, order_key, kind, timestamp, is_final,
                    content_hash, payload_json, searchable_text, searchable_norm
                ) VALUES (?, ?, 1, ?, ?, ?, 1, ?, ?, ?, ?);
                """)
            defer { sqlite3_finalize(insertItemStmt) }
            bindText(taskKey, to: 1, in: insertItemStmt)
            bindText(revKey, to: 2, in: insertItemStmt)
            sqlite3_bind_double(insertItemStmt, 3, orderKey)
            bindText(ConversationArchiveItemKind.revision.rawValue, to: 4, in: insertItemStmt)
            sqlite3_bind_double(insertItemStmt, 5, timestamp.timeIntervalSince1970)
            bindText(input.contentHash, to: 6, in: insertItemStmt)
            bindText(encodePayloadJSON(payload), to: 7, in: insertItemStmt)
            bindText(detailText, to: 8, in: insertItemStmt)
            bindText(norm, to: 9, in: insertItemStmt)
            try stepDoneLocked(insertItemStmt)
            insertedSeq = sqlite3_last_insert_rowid(database)

            let insertGramStmt = try prepareLocked("""
                INSERT OR IGNORE INTO archive_ngrams (gram, task_id, item_seq) VALUES (?, ?, ?);
                """)
            defer { sqlite3_finalize(insertGramStmt) }
            for gram in ConversationArchiveSearchTokenizer.bigrams(of: norm) {
                sqlite3_reset(insertGramStmt)
                sqlite3_clear_bindings(insertGramStmt)
                bindText(gram, to: 1, in: insertGramStmt)
                bindText(taskKey, to: 2, in: insertGramStmt)
                sqlite3_bind_int64(insertGramStmt, 3, insertedSeq)
                try stepDoneLocked(insertGramStmt)
            }

            if state.itemCount == 0 {
                state.minOrderKey = orderKey
                state.maxOrderKey = orderKey
            } else {
                state.minOrderKey = min(state.minOrderKey, orderKey)
                state.maxOrderKey = max(state.maxOrderKey, orderKey)
            }
            state.itemCount += 1

            let updateTaskStmt = try prepareLocked("""
                UPDATE archive_tasks
                SET updated_at = ?, min_order_key = ?, max_order_key = ?, item_count = ?
                WHERE task_id = ?;
                """)
            defer { sqlite3_finalize(updateTaskStmt) }
            sqlite3_bind_double(updateTaskStmt, 1, timestamp.timeIntervalSince1970)
            sqlite3_bind_double(updateTaskStmt, 2, state.minOrderKey)
            sqlite3_bind_double(updateTaskStmt, 3, state.maxOrderKey)
            sqlite3_bind_int64(updateTaskStmt, 4, Int64(state.itemCount))
            bindText(taskKey, to: 5, in: updateTaskStmt)
            try stepDoneLocked(updateTaskStmt)
        }

        state.latestByKey[revKey] = StoredItemMeta(
            sequence: insertedSeq,
            version: 1,
            orderKey: orderKey,
            isFinal: true,
            contentHash: input.contentHash
        )
        if let rewoundToKey {
            if let index = state.activeKeys.lastIndex(of: rewoundToKey) {
                state.activeKeys.removeSubrange((index + 1)...)
            } else if rewoundToKey.isEmpty {
                state.activeKeys.removeAll()
            }
        }
        holdLocked(state, for: taskID)
    }

    private func deleteTaskLocked(_ taskID: UUID) throws {
        try ensureOpenLocked()
        let taskKey = taskID.uuidString
        try inTransactionLocked {
            let readStmt = try prepareLocked("SELECT seq, searchable_norm FROM archive_items WHERE task_id = ?;")
            defer { sqlite3_finalize(readStmt) }
            bindText(taskKey, to: 1, in: readStmt)
            var rows: [(seq: Int64, norm: String)] = []
            while try stepRowLocked(readStmt) {
                rows.append((sqlite3_column_int64(readStmt, 0), columnText(readStmt, 1)))
            }

            let deleteGramStmt = try prepareLocked("""
                DELETE FROM archive_ngrams WHERE gram = ? AND task_id = ? AND item_seq = ?;
                """)
            defer { sqlite3_finalize(deleteGramStmt) }
            for row in rows {
                for gram in ConversationArchiveSearchTokenizer.bigrams(of: row.norm) {
                    sqlite3_reset(deleteGramStmt)
                    sqlite3_clear_bindings(deleteGramStmt)
                    bindText(gram, to: 1, in: deleteGramStmt)
                    bindText(taskKey, to: 2, in: deleteGramStmt)
                    sqlite3_bind_int64(deleteGramStmt, 3, row.seq)
                    try stepDoneLocked(deleteGramStmt)
                }
            }

            let deleteItemsStmt = try prepareLocked("DELETE FROM archive_items WHERE task_id = ?;")
            defer { sqlite3_finalize(deleteItemsStmt) }
            bindText(taskKey, to: 1, in: deleteItemsStmt)
            try stepDoneLocked(deleteItemsStmt)

            let deleteTaskStmt = try prepareLocked("DELETE FROM archive_tasks WHERE task_id = ?;")
            defer { sqlite3_finalize(deleteTaskStmt) }
            bindText(taskKey, to: 1, in: deleteTaskStmt)
            try stepDoneLocked(deleteTaskStmt)
        }
        dropLocked(taskID)
    }

    private func loadItemsLocked(
        for taskID: UUID,
        orderedByLog: Bool,
        limit: Int?,
        afterSequence: Int64?
    ) throws -> [ConversationArchiveItem] {
        try ensureOpenLocked()
        let taskKey = taskID.uuidString

        var cursorOrderKey: Double?
        var startingPosition = 0
        if let afterSequence {
            if orderedByLog {
                let countStmt = try prepareLocked("""
                    SELECT COUNT(*) FROM archive_items WHERE task_id = ? AND seq <= ?;
                    """)
                defer { sqlite3_finalize(countStmt) }
                bindText(taskKey, to: 1, in: countStmt)
                sqlite3_bind_int64(countStmt, 2, afterSequence)
                if try stepRowLocked(countStmt) {
                    startingPosition = Int(sqlite3_column_int64(countStmt, 0))
                }
            } else {
                let cursorStmt = try prepareLocked("""
                    SELECT order_key FROM archive_items WHERE task_id = ? AND seq = ? LIMIT 1;
                    """)
                defer { sqlite3_finalize(cursorStmt) }
                bindText(taskKey, to: 1, in: cursorStmt)
                sqlite3_bind_int64(cursorStmt, 2, afterSequence)
                guard try stepRowLocked(cursorStmt) else { return [] }
                let resolvedOrderKey = sqlite3_column_double(cursorStmt, 0)
                cursorOrderKey = resolvedOrderKey

                let countStmt = try prepareLocked("""
                    SELECT COUNT(*) FROM archive_items
                    WHERE task_id = ? AND (order_key < ? OR (order_key = ? AND seq <= ?));
                    """)
                defer { sqlite3_finalize(countStmt) }
                bindText(taskKey, to: 1, in: countStmt)
                sqlite3_bind_double(countStmt, 2, resolvedOrderKey)
                sqlite3_bind_double(countStmt, 3, resolvedOrderKey)
                sqlite3_bind_int64(countStmt, 4, afterSequence)
                if try stepRowLocked(countStmt) {
                    startingPosition = Int(sqlite3_column_int64(countStmt, 0))
                }
            }
        }

        var sql = """
            SELECT seq, item_key, version, order_key, kind, timestamp, is_final, payload_json
            FROM archive_items
            WHERE task_id = ?
            """
        if afterSequence != nil {
            if orderedByLog {
                sql += " AND seq > ?"
            } else {
                sql += " AND (order_key > ? OR (order_key = ? AND seq > ?))"
            }
        }
        sql += orderedByLog ? " ORDER BY seq ASC" : " ORDER BY order_key ASC, seq ASC"
        if limit != nil {
            sql += " LIMIT ?"
        }
        sql += ";"

        let statement = try prepareLocked(sql)
        defer { sqlite3_finalize(statement) }
        var bindIndex: Int32 = 1
        bindText(taskKey, to: bindIndex, in: statement)
        bindIndex += 1
        if let afterSequence {
            if orderedByLog {
                sqlite3_bind_int64(statement, bindIndex, afterSequence)
                bindIndex += 1
            } else if let cursorOrderKey {
                sqlite3_bind_double(statement, bindIndex, cursorOrderKey)
                bindIndex += 1
                sqlite3_bind_double(statement, bindIndex, cursorOrderKey)
                bindIndex += 1
                sqlite3_bind_int64(statement, bindIndex, afterSequence)
                bindIndex += 1
            }
        }
        if let limit {
            sqlite3_bind_int64(statement, bindIndex, Int64(max(0, limit)))
        }

        let decoder = JSONDecoder()
        var items: [ConversationArchiveItem] = []
        var position = startingPosition
        while try stepRowLocked(statement) {
            let seq = sqlite3_column_int64(statement, 0)
            let itemKey = columnText(statement, 1)
            let version = Int(sqlite3_column_int64(statement, 2))
            let orderKey = sqlite3_column_double(statement, 3)
            let kindRaw = columnText(statement, 4)
            let kind = ConversationArchiveItemKind(rawValue: kindRaw) ?? .assistantMessage
            let timestamp = Date(timeIntervalSince1970: sqlite3_column_double(statement, 5))
            let isFinal = sqlite3_column_int(statement, 6) != 0
            let payloadText = columnText(statement, 7)
            let payload = (try? decoder.decode(ConversationArchivePayload.self, from: Data(payloadText.utf8)))
                ?? ConversationArchivePayload()
            items.append(ConversationArchiveItem(
                sequence: seq,
                taskID: taskID,
                itemKey: itemKey,
                version: version,
                orderKey: orderKey,
                position: position,
                kind: kind,
                timestamp: timestamp,
                isFinal: isFinal,
                payload: payload
            ))
            position += 1
        }
        return items
    }

    private func taskMetadataLocked(for taskID: UUID) throws -> ConversationArchiveTaskMetadata? {
        try ensureOpenLocked()
        let statement = try prepareLocked("""
            SELECT harness, provider_session_id, enrolled_reason, created_at, updated_at, item_count
            FROM archive_tasks
            WHERE task_id = ?
            LIMIT 1;
            """)
        defer { sqlite3_finalize(statement) }
        bindText(taskID.uuidString, to: 1, in: statement)
        guard try stepRowLocked(statement) else { return nil }
        let harness = columnText(statement, 0)
        let providerID = optionalColumnText(statement, 1)
        let reason = ConversationArchiveEnrollmentReason(rawValue: columnText(statement, 2)) ?? .opened
        let createdAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))
        let updatedAt = Date(timeIntervalSince1970: sqlite3_column_double(statement, 4))
        let itemCount = Int(sqlite3_column_int64(statement, 5))
        return ConversationArchiveTaskMetadata(
            taskID: taskID,
            harness: harness,
            providerSessionID: providerID,
            enrolledReason: reason,
            createdAt: createdAt,
            updatedAt: updatedAt,
            itemCount: itemCount
        )
    }

    private func searchLocked(_ query: ConversationArchiveSearchQuery) throws -> [ConversationArchiveSearchHit] {
        let normalizedQuery = ConversationArchiveSearchTokenizer.normalize(query.query)
        let terms = ConversationArchiveSearchTokenizer.terms(in: normalizedQuery)
        let allowedIDs = query.scope.taskIDs
        guard !terms.isEmpty, !allowedIDs.isEmpty else { return [] }
        if let kinds = query.kinds, kinds.isEmpty { return [] }

        try ensureOpenLocked()
        let allowedStrings = allowedIDs.map(\.uuidString)
        let grams = ConversationArchiveSearchTokenizer.queryBigrams(for: normalizedQuery)
        let batchSize = max(query.limit * 10, 500)

        struct CandidateRow {
            let seq: Int64
            let taskID: UUID
            let itemKey: String
            let version: Int
            let orderKey: Double
            let kind: ConversationArchiveItemKind
            let timestamp: Date
            let searchableText: String
            let searchableNorm: String
            let exactPhrase: Bool
        }

        var candidates: [CandidateRow] = []
        var seenSeqs: Set<Int64> = []

        if !grams.isEmpty {
            var beforeSeq: Int64?
            while candidates.count < query.limit * 4 {
                let candidateSeqs = try queryCandidateSequencesLocked(
                    grams: grams,
                    taskIDs: allowedStrings,
                    beforeSequence: beforeSeq,
                    limit: batchSize
                )
                guard !candidateSeqs.isEmpty else { break }
                let rows = try fetchSearchRowsLocked(sequences: candidateSeqs, kinds: query.kinds)
                for row in rows where seenSeqs.insert(row.seq).inserted {
                    let check = ConversationArchiveSearchTokenizer.matches(
                        normalizedText: row.searchableNorm,
                        normalizedQuery: normalizedQuery,
                        terms: terms
                    )
                    if check.matched {
                        candidates.append(CandidateRow(
                            seq: row.seq,
                            taskID: row.taskID,
                            itemKey: row.itemKey,
                            version: row.version,
                            orderKey: row.orderKey,
                            kind: row.kind,
                            timestamp: row.timestamp,
                            searchableText: row.searchableText,
                            searchableNorm: row.searchableNorm,
                            exactPhrase: check.exactPhrase
                        ))
                    }
                }
                if candidateSeqs.count < batchSize { break }
                guard let smallest = candidateSeqs.min() else { break }
                beforeSeq = smallest
            }
        } else {
            let perChunkLimit = max(query.limit * 4, 200)
            let rows = try scanSingleCharacterCandidatesLocked(
                taskIDs: allowedStrings,
                terms: terms,
                kinds: query.kinds,
                perChunkLimit: perChunkLimit
            )
            for row in rows where seenSeqs.insert(row.seq).inserted {
                let check = ConversationArchiveSearchTokenizer.matches(
                    normalizedText: row.searchableNorm,
                    normalizedQuery: normalizedQuery,
                    terms: terms
                )
                if check.matched {
                    candidates.append(CandidateRow(
                        seq: row.seq,
                        taskID: row.taskID,
                        itemKey: row.itemKey,
                        version: row.version,
                        orderKey: row.orderKey,
                        kind: row.kind,
                        timestamp: row.timestamp,
                        searchableText: row.searchableText,
                        searchableNorm: row.searchableNorm,
                        exactPhrase: check.exactPhrase
                    ))
                }
            }
        }

        candidates.sort { lhs, rhs in
            if lhs.exactPhrase != rhs.exactPhrase { return lhs.exactPhrase }
            if lhs.timestamp != rhs.timestamp { return lhs.timestamp > rhs.timestamp }
            return lhs.seq > rhs.seq
        }

        let top = Array(candidates.prefix(query.limit))
        let positionStmt = try prepareLocked("""
            SELECT COUNT(*) FROM archive_items
            WHERE task_id = ? AND (order_key < ? OR (order_key = ? AND seq < ?));
            """)
        defer { sqlite3_finalize(positionStmt) }

        var hits: [ConversationArchiveSearchHit] = []
        hits.reserveCapacity(top.count)
        for row in top {
            sqlite3_reset(positionStmt)
            sqlite3_clear_bindings(positionStmt)
            bindText(row.taskID.uuidString, to: 1, in: positionStmt)
            sqlite3_bind_double(positionStmt, 2, row.orderKey)
            sqlite3_bind_double(positionStmt, 3, row.orderKey)
            sqlite3_bind_int64(positionStmt, 4, row.seq)
            let position = (try stepRowLocked(positionStmt)) ? Int(sqlite3_column_int64(positionStmt, 0)) : 0
            let snippetResult = ConversationArchiveSearchTokenizer.snippet(
                from: row.searchableText,
                normalizedQuery: normalizedQuery,
                terms: terms
            )
            hits.append(ConversationArchiveSearchHit(
                taskID: row.taskID,
                sequence: row.seq,
                itemKey: row.itemKey,
                version: row.version,
                position: position,
                kind: row.kind,
                timestamp: row.timestamp,
                snippet: snippetResult.snippet,
                matchRangeInSnippet: snippetResult.matchRange
            ))
        }
        return hits
    }

    private func queryCandidateSequencesLocked(
        grams: [String],
        taskIDs: [String],
        beforeSequence: Int64?,
        limit: Int
    ) throws -> [Int64] {
        var collected: [Int64] = []
        var seen: Set<Int64> = []
        let gramPlaceholders = Array(repeating: "?", count: grams.count).joined(separator: ",")
        let seqClause = beforeSequence != nil ? " AND item_seq < ?" : ""

        var offset = 0
        while offset < taskIDs.count {
            let end = min(offset + Self.taskIDChunkSize, taskIDs.count)
            let chunk = Array(taskIDs[offset..<end])
            let taskPlaceholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql: String
            if grams.count == 1 {
                sql = """
                    SELECT item_seq
                    FROM archive_ngrams
                    WHERE gram = ? AND task_id IN (\(taskPlaceholders))\(seqClause)
                    ORDER BY item_seq DESC
                    LIMIT ?;
                    """
            } else {
                sql = """
                    SELECT item_seq
                    FROM archive_ngrams
                    WHERE gram IN (\(gramPlaceholders)) AND task_id IN (\(taskPlaceholders))\(seqClause)
                    GROUP BY item_seq
                    HAVING COUNT(*) = ?
                    ORDER BY item_seq DESC
                    LIMIT ?;
                    """
            }
            let statement = try prepareLocked(sql)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            for gram in grams {
                bindText(gram, to: bindIndex, in: statement)
                bindIndex += 1
            }
            for id in chunk {
                bindText(id, to: bindIndex, in: statement)
                bindIndex += 1
            }
            if let beforeSequence {
                sqlite3_bind_int64(statement, bindIndex, beforeSequence)
                bindIndex += 1
            }
            if grams.count > 1 {
                sqlite3_bind_int64(statement, bindIndex, Int64(grams.count))
                bindIndex += 1
            }
            sqlite3_bind_int64(statement, bindIndex, Int64(limit))
            while try stepRowLocked(statement) {
                let seq = sqlite3_column_int64(statement, 0)
                if seen.insert(seq).inserted { collected.append(seq) }
            }
            offset = end
        }
        collected.sort(by: >)
        return Array(collected.prefix(limit))
    }

    private struct RawSearchRow {
        let seq: Int64
        let taskID: UUID
        let itemKey: String
        let version: Int
        let orderKey: Double
        let kind: ConversationArchiveItemKind
        let timestamp: Date
        let searchableText: String
        let searchableNorm: String
    }

    private func fetchSearchRowsLocked(sequences: [Int64], kinds: Set<ConversationArchiveItemKind>?) throws -> [RawSearchRow] {
        var rows: [RawSearchRow] = []
        let sortedKinds = kinds.map { $0.map(\.rawValue).sorted() }
        let kindClause: String = if let sortedKinds, !sortedKinds.isEmpty {
            " AND kind IN (\(Array(repeating: "?", count: sortedKinds.count).joined(separator: ",")))"
        } else {
            ""
        }
        var offset = 0
        while offset < sequences.count {
            let end = min(offset + Self.taskIDChunkSize, sequences.count)
            let chunk = Array(sequences[offset..<end])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = """
                SELECT seq, task_id, item_key, version, order_key, kind, timestamp, searchable_text, searchable_norm
                FROM archive_items
                WHERE seq IN (\(placeholders))\(kindClause);
                """
            let statement = try prepareLocked(sql)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            for seq in chunk {
                sqlite3_bind_int64(statement, bindIndex, seq)
                bindIndex += 1
            }
            if let sortedKinds {
                for kindRaw in sortedKinds {
                    bindText(kindRaw, to: bindIndex, in: statement)
                    bindIndex += 1
                }
            }
            while try stepRowLocked(statement) {
                guard let row = decodeRawSearchRow(statement, kinds: kinds) else { continue }
                rows.append(row)
            }
            offset = end
        }
        return rows
    }

    private func scanSingleCharacterCandidatesLocked(
        taskIDs: [String],
        terms: [String],
        kinds: Set<ConversationArchiveItemKind>?,
        perChunkLimit: Int
    ) throws -> [RawSearchRow] {
        var rows: [RawSearchRow] = []
        let patterns = terms.map { term in
            let escaped = term
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "%", with: "\\%")
                .replacingOccurrences(of: "_", with: "\\_")
            return "%\(escaped)%"
        }
        let likeClauses = Array(repeating: "searchable_norm LIKE ? ESCAPE '\\'", count: patterns.count)
            .joined(separator: " AND ")
        let sortedKinds = kinds.map { $0.map(\.rawValue).sorted() }
        let kindClause: String = if let sortedKinds, !sortedKinds.isEmpty {
            " AND kind IN (\(Array(repeating: "?", count: sortedKinds.count).joined(separator: ",")))"
        } else {
            ""
        }

        var offset = 0
        while offset < taskIDs.count {
            let end = min(offset + Self.taskIDChunkSize, taskIDs.count)
            let chunk = Array(taskIDs[offset..<end])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let sql = """
                SELECT seq, task_id, item_key, version, order_key, kind, timestamp, searchable_text, searchable_norm
                FROM archive_items
                WHERE task_id IN (\(placeholders))\(kindClause) AND \(likeClauses)
                ORDER BY timestamp DESC, seq DESC
                LIMIT ?;
                """
            let statement = try prepareLocked(sql)
            defer { sqlite3_finalize(statement) }
            var bindIndex: Int32 = 1
            for id in chunk {
                bindText(id, to: bindIndex, in: statement)
                bindIndex += 1
            }
            if let sortedKinds {
                for kindRaw in sortedKinds {
                    bindText(kindRaw, to: bindIndex, in: statement)
                    bindIndex += 1
                }
            }
            for pattern in patterns {
                bindText(pattern, to: bindIndex, in: statement)
                bindIndex += 1
            }
            sqlite3_bind_int64(statement, bindIndex, Int64(perChunkLimit))
            while try stepRowLocked(statement) {
                guard let row = decodeRawSearchRow(statement, kinds: kinds) else { continue }
                rows.append(row)
            }
            offset = end
        }
        return rows
    }

    private func decodeRawSearchRow(_ statement: OpaquePointer, kinds: Set<ConversationArchiveItemKind>?) -> RawSearchRow? {
        let seq = sqlite3_column_int64(statement, 0)
        guard let taskID = UUID(uuidString: columnText(statement, 1)) else { return nil }
        let itemKey = columnText(statement, 2)
        let version = Int(sqlite3_column_int64(statement, 3))
        let orderKey = sqlite3_column_double(statement, 4)
        let kind = ConversationArchiveItemKind(rawValue: columnText(statement, 5)) ?? .assistantMessage
        if let kinds, !kinds.contains(kind) { return nil }
        let timestamp = Date(timeIntervalSince1970: sqlite3_column_double(statement, 6))
        let searchableText = columnText(statement, 7)
        let searchableNorm = columnText(statement, 8)
        return RawSearchRow(
            seq: seq,
            taskID: taskID,
            itemKey: itemKey,
            version: version,
            orderKey: orderKey,
            kind: kind,
            timestamp: timestamp,
            searchableText: searchableText,
            searchableNorm: searchableNorm
        )
    }

    private func inTransactionLocked(_ body: () throws -> Void) throws {
        try executeLocked("BEGIN IMMEDIATE;")
        do {
            try body()
            try executeLocked("COMMIT;")
        } catch {
            let code = lastErrorCode
            try? executeLocked("ROLLBACK;")
            lastErrorCode = code
            throw error
        }
    }

    private func executeLocked(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw failureLocked()
        }
    }

    private func prepareLocked(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw failureLocked()
        }
        return statement
    }

    private func stepRowLocked(_ statement: OpaquePointer) throws -> Bool {
        let code = sqlite3_step(statement)
        if code == SQLITE_ROW { return true }
        if code == SQLITE_DONE { return false }
        throw failureLocked()
    }

    private func stepDoneLocked(_ statement: OpaquePointer) throws {
        let code = sqlite3_step(statement)
        guard code == SQLITE_DONE else {
            throw failureLocked()
        }
    }

    private func bindText(_ value: String, to index: Int32, in statement: OpaquePointer) {
        sqlite3_bind_text(statement, index, value, -1, Self.transient)
    }

    private func bindOptionalText(_ value: String?, to index: Int32, in statement: OpaquePointer) {
        if let value {
            bindText(value, to: index, in: statement)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func columnText(_ statement: OpaquePointer, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    private func optionalColumnText(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : columnText(statement, column)
    }

    private func failureLocked() -> ConversationArchiveStoreError {
        lastErrorCode = sqlite3_errcode(database) & 0xFF
        return .statementFailed(errorMessageLocked())
    }

    private func errorMessageLocked() -> String {
        guard let database, let message = sqlite3_errmsg(database) else {
            return "Unknown SQLite error"
        }
        return String(cString: message)
    }

    private func encodePayloadJSON(_ payload: ConversationArchivePayload) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(payload) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
