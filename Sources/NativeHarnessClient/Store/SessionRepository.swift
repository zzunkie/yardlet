import CSQLite
import Foundation

protocol SessionRepository: Sendable {
    func loadSessions() async throws -> [SessionRecord]
    func upsert(_ session: SessionRecord) async throws
    func archive(id: UUID) async throws
    func archive(id: UUID, providerArchived: Bool) async throws
    func loadArchivedSessions() async throws -> [ArchivedSessionRecord]
    func loadArchivedOutline() async throws -> [ArchivedSessionOutline]
    func unarchive(id: UUID) async throws -> SessionRecord?
    func discard(id: UUID) async throws
    func loadContextUsage() async throws -> [UUID: TaskContextUsageSnapshot]
    func saveContextUsage(_ snapshot: TaskContextUsageSnapshot, for id: UUID) async throws
    func indexedProviderSessions() async throws -> Set<SessionListFollow.IndexedSession>
}

extension SessionRepository {
    func archive(id: UUID, providerArchived: Bool) async throws {
        try await archive(id: id)
    }

    func loadArchivedSessions() async throws -> [ArchivedSessionRecord] { [] }

    func loadArchivedOutline() async throws -> [ArchivedSessionOutline] {
        try await loadArchivedSessions().map(ArchivedSessionOutline.init)
    }

    func unarchive(id: UUID) async throws -> SessionRecord? { nil }

    func discard(id: UUID) async throws {
        try await archive(id: id)
    }

    func loadContextUsage() async throws -> [UUID: TaskContextUsageSnapshot] { [:] }

    func saveContextUsage(_ snapshot: TaskContextUsageSnapshot, for id: UUID) async throws {}

    func indexedProviderSessions() async throws -> Set<SessionListFollow.IndexedSession> {
        let records = try await loadSessions() + loadArchivedSessions().map(\.session)
        return Set(records.compactMap { record in
            record.providerSessionID.map { SessionListFollow.IndexedSession(harness: record.harness, providerSessionID: $0) }
        })
    }
}

struct ArchivedSessionRecord: Identifiable, Hashable, Sendable {
    let session: SessionRecord
    let archivedAt: Date?
    let isProviderArchived: Bool

    var id: UUID { session.id }
}

struct ArchivedSessionOutline: Identifiable, Hashable, Sendable {
    let id: UUID
    let parentTaskID: UUID?
    let connectionID: String?
    var title = ""
    var harness: HarnessKind?
    var startedFromTaskID: UUID?

    init(id: UUID, parentTaskID: UUID?, connectionID: String?, title: String = "", harness: HarnessKind? = nil,
         startedFromTaskID: UUID? = nil) {
        self.id = id
        self.parentTaskID = parentTaskID
        self.connectionID = connectionID
        self.title = title
        self.harness = harness
        self.startedFromTaskID = startedFromTaskID
    }

    init(_ record: ArchivedSessionRecord) {
        self.init(id: record.id, parentTaskID: record.session.parentTaskID, connectionID: record.session.connection?.id,
                  title: record.session.title, harness: record.session.harness,
                  startedFromTaskID: record.session.startedFromTaskID)
    }
}

enum SessionRepositoryError: Error, Equatable, Sendable, LocalizedError {
    case openFailed(String)
    case statementFailed(String)
    case invalidRow(String)

    var errorDescription: String? {
        switch self {
        case let .openFailed(detail), let .statementFailed(detail), let .invalidRow(detail):
            L10n.format("Yardlet's task list couldn't be read or saved (%@).", detail)
        }
    }
}

actor SQLiteSessionRepository: SessionRepository {
    private let databaseURL: URL
    private let chatWorkspaceHome: URL
    private let connection = SQLiteConnection()

    private var database: OpaquePointer? {
        get { connection.pointer }
        set { connection.pointer = newValue }
    }

    init(databaseURL: URL, chatWorkspaceHome: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        self.databaseURL = databaseURL.standardizedFileURL
        self.chatWorkspaceHome = chatWorkspaceHome
        try FileManager.default.createDirectory(
            at: self.databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
    }

    func loadSessions() async throws -> [SessionRecord] {
        try ensureOpen()
        let statement = try prepare("""
            SELECT \(Self.recordColumns)
            FROM sessions
            WHERE archived = \(IndexState.active.rawValue)
            ORDER BY updated_at DESC;
            """)
        defer { sqlite3_finalize(statement) }
        var sessions: [SessionRecord] = []
        while try hasRow(statement) { sessions.append(try record(from: statement)) }
        return sessions
    }

    func loadArchivedSessions() async throws -> [ArchivedSessionRecord] {
        let ids = try archivedIDs()
        var archived: [ArchivedSessionRecord] = []
        archived.reserveCapacity(ids.count)
        for start in stride(from: 0, to: ids.count, by: Self.archiveSlice) {
            if start > 0 { await Task.yield() }
            try readArchived(ids[start..<min(start + Self.archiveSlice, ids.count)], into: &archived)
        }
        return archived
    }

    private static let archiveSlice = 100

    private func archivedIDs() throws -> [String] {
        try ensureOpen()
        let statement = try prepare("""
            SELECT id FROM sessions
            WHERE archived = \(IndexState.archived.rawValue)
            ORDER BY COALESCE(archived_at, updated_at) DESC;
            """)
        defer { sqlite3_finalize(statement) }
        var ids: [String] = []
        while try hasRow(statement) { ids.append(text(statement, column: 0)) }
        return ids
    }

    private func readArchived(_ ids: ArraySlice<String>, into archived: inout [ArchivedSessionRecord]) throws {
        try ensureOpen()
        let statement = try prepare("""
            SELECT \(Self.recordColumns), archived_at, provider_archived
            FROM sessions
            WHERE id = ? AND archived = \(IndexState.archived.rawValue);
            """)
        defer { sqlite3_finalize(statement) }
        let archivedAt = Self.recordColumnCount
        for id in ids {
            sqlite3_reset(statement)
            bind(id, to: 1, in: statement)
            guard try hasRow(statement) else { continue }
            archived.append(ArchivedSessionRecord(
                session: try record(from: statement),
                archivedAt: sqlite3_column_type(statement, archivedAt) == SQLITE_NULL
                    ? nil
                    : Date(timeIntervalSince1970: sqlite3_column_double(statement, archivedAt)),
                isProviderArchived: sqlite3_column_int(statement, archivedAt + 1) != 0
            ))
        }
    }

    func loadArchivedOutline() async throws -> [ArchivedSessionOutline] {
        try ensureOpen()
        let statement = try prepare("""
            SELECT id, parent_task_id, connection_binding, harness, title, title_origin, workspace_path,
                lineage_detached, placed_started_from_task_id
            FROM sessions
            WHERE archived = \(IndexState.archived.rawValue);
            """)
        defer { sqlite3_finalize(statement) }
        var connectionIDs: [String: String] = [:]
        var outline: [ArchivedSessionOutline] = []
        while try hasRow(statement) {
            guard let id = UUID(uuidString: text(statement, column: 0)) else {
                throw SessionRepositoryError.invalidRow("Invalid session identity or enum value")
            }
            var connectionID: String?
            if let binding = optionalText(statement, column: 2) {
                connectionID = try connectionIDs[binding]
                    ?? JSONDecoder().decode(ProviderConnection.self, from: Data(binding.utf8)).id
                connectionIDs[binding] = connectionID
            }
            let parentTaskID = optionalText(statement, column: 1).flatMap(UUID.init(uuidString:))
            let harness = text(statement, column: 3)
            let titleOrigin = SessionTitleOrigin(rawValue: text(statement, column: 5)) ?? .legacy
            let title = SessionTitleProjection.storedTitle(
                text(statement, column: 4), origin: titleOrigin,
                workspaceURL: URL(filePath: text(statement, column: 6)), home: chatWorkspaceHome)
            let startedFromTaskID = sqlite3_column_int(statement, 7) != 0
                ? optionalText(statement, column: 8).flatMap(UUID.init(uuidString:)) : parentTaskID
            outline.append(ArchivedSessionOutline(
                id: id, parentTaskID: parentTaskID, connectionID: connectionID, title: title,
                harness: harness.isEmpty ? nil : HarnessKind(rawValue: harness), startedFromTaskID: startedFromTaskID))
        }
        return outline
    }

    private func hasRow(_ statement: OpaquePointer) throws -> Bool {
        let result = sqlite3_step(statement)
        guard result == SQLITE_ROW || result == SQLITE_DONE else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
        return result == SQLITE_ROW
    }

    private enum IndexState: Int32 {
        case active = 0
        case archived = 1
        case discarded = 2
    }

    private static let recordColumns = """
        id, harness, workspace_path, runtime_path, title, status,
        created_at, updated_at, provider_session_id, unread, completion_state,
        environment_scope, pinned, title_origin, provider_options, inherited_context, connection_binding,
        project_id, additional_roots, origin_workspace_path, worktree_name, branch, parent_task_id,
        lineage_detached, previous_titles, placed_started_from_task_id, moved_to_chats, idle_compactions, parent_read,
        session_chain
        """
    private static let recordColumnCount: Int32 = 30

    private func record(from statement: OpaquePointer) throws -> SessionRecord {
        let harnessValue = text(statement, column: 1)
        guard let id = UUID(uuidString: text(statement, column: 0)),
              !harnessValue.isEmpty,
              let status = SessionStatus(rawValue: text(statement, column: 5)) else {
            throw SessionRepositoryError.invalidRow("Invalid session identity or enum value")
        }
        let harness = HarnessKind(rawValue: harnessValue)
        let providerSessionID = sqlite3_column_type(statement, 8) == SQLITE_NULL
            ? nil
            : text(statement, column: 8)
        let hasUnreadUpdate = sqlite3_column_int(statement, 9) != 0
        let completionState = SessionCompletionState(rawValue: text(statement, column: 10)) ?? .none
        let environmentScope = SessionEnvironmentScope(rawValue: text(statement, column: 11)) ?? .native
        let isPinned = sqlite3_column_int(statement, 12) != 0
        let titleOrigin = SessionTitleOrigin(rawValue: text(statement, column: 13)) ?? .legacy
        let providerOptions = decodeProviderOptions(text(statement, column: 14))
        let inheritedContext = sqlite3_column_type(statement, 15) == SQLITE_NULL ? nil
            : try JSONDecoder().decode(SideChatContext.self, from: Data(text(statement, column: 15).utf8))
        let workspaceURL = URL(filePath: text(statement, column: 2))
        return SessionRecord(
            id: id,
            harness: harness,
            workspaceURL: workspaceURL,
            runtimeExecutableURL: URL(filePath: text(statement, column: 3)),
            title: SessionTitleProjection.storedTitle(text(statement, column: 4), origin: titleOrigin,
                                                      workspaceURL: workspaceURL, home: chatWorkspaceHome),
            titleOrigin: titleOrigin,
            previousTitles: decodeStringList(optionalText(statement, column: 24) ?? ""),
            status: status,
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6)),
            updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 7)),
            providerSessionID: providerSessionID,
            hasUnreadUpdate: hasUnreadUpdate,
            isParentRead: sqlite3_column_int(statement, 28) != 0,
            completionState: completionState,
            isPinned: isPinned,
            providerOptions: providerOptions,
            environmentScope: environmentScope,
            inheritedContext: inheritedContext,
            connection: sqlite3_column_type(statement, 16) == SQLITE_NULL ? nil
                : try JSONDecoder().decode(ProviderConnection.self, from: Data(text(statement, column: 16).utf8)),
            projectID: sqlite3_column_type(statement, 17) == SQLITE_NULL
                ? nil
                : UUID(uuidString: text(statement, column: 17)),
            additionalRoots: decodeStringList(
                sqlite3_column_type(statement, 18) == SQLITE_NULL ? "" : text(statement, column: 18)
            ),
            originWorkspacePath: optionalText(statement, column: 19),
            worktreeName: optionalText(statement, column: 20),
            branch: optionalText(statement, column: 21),
            parentTaskID: optionalText(statement, column: 22).flatMap(UUID.init(uuidString:)),
            isLineageDetached: sqlite3_column_int(statement, 23) != 0,
            placedStartedFromTaskID: optionalText(statement, column: 25).flatMap(UUID.init(uuidString:)),
            isMovedToChats: sqlite3_column_int(statement, 26) != 0,
            idleCompactions: decodeStringList(optionalText(statement, column: 27) ?? ""),
            sessionChain: optionalText(statement, column: 29).flatMap {
                try? JSONDecoder().decode(TaskSessionChain.self, from: Data($0.utf8))
            }
        )
    }

    func upsert(_ session: SessionRecord) async throws {
        try ensureOpen(toWrite: true)
        let sql = """
            INSERT INTO sessions (
                id, harness, workspace_path, runtime_path, title, status,
                created_at, updated_at, provider_session_id, unread, completion_state,
                environment_scope, pinned, title_origin, provider_options, inherited_context, connection_binding,
                project_id, additional_roots, origin_workspace_path, worktree_name, branch, parent_task_id,
                lineage_detached, previous_titles, placed_started_from_task_id, moved_to_chats, idle_compactions,
                parent_read, session_chain, archived
            ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
            ON CONFLICT(id) DO UPDATE SET
                harness = excluded.harness,
                workspace_path = excluded.workspace_path,
                runtime_path = excluded.runtime_path,
                title = excluded.title,
                status = excluded.status,
                updated_at = excluded.updated_at,
                provider_session_id = excluded.provider_session_id,
                unread = excluded.unread,
                completion_state = excluded.completion_state,
                environment_scope = excluded.environment_scope,
                pinned = excluded.pinned,
                title_origin = excluded.title_origin,
                provider_options = excluded.provider_options,
                inherited_context = excluded.inherited_context,
                connection_binding = excluded.connection_binding,
                project_id = excluded.project_id,
                additional_roots = excluded.additional_roots,
                origin_workspace_path = excluded.origin_workspace_path,
                worktree_name = excluded.worktree_name,
                branch = excluded.branch,
                parent_task_id = excluded.parent_task_id,
                lineage_detached = excluded.lineage_detached,
                previous_titles = excluded.previous_titles,
                placed_started_from_task_id = excluded.placed_started_from_task_id,
                moved_to_chats = excluded.moved_to_chats,
                idle_compactions = excluded.idle_compactions,
                parent_read = excluded.parent_read,
                session_chain = excluded.session_chain;
            """
        let statement = try prepare(sql)
        defer { sqlite3_finalize(statement) }
        bind(session.id.uuidString, to: 1, in: statement)
        bind(session.harness.rawValue, to: 2, in: statement)
        bind(session.workspaceURL.path(percentEncoded: false), to: 3, in: statement)
        bind(session.runtimeExecutableURL.path(percentEncoded: false), to: 4, in: statement)
        bind(session.title, to: 5, in: statement)
        bind(session.status.rawValue, to: 6, in: statement)
        sqlite3_bind_double(statement, 7, session.createdAt.timeIntervalSince1970)
        sqlite3_bind_double(statement, 8, session.updatedAt.timeIntervalSince1970)
        if let providerSessionID = session.providerSessionID {
            bind(providerSessionID, to: 9, in: statement)
        } else {
            sqlite3_bind_null(statement, 9)
        }
        sqlite3_bind_int(statement, 10, session.hasUnreadUpdate ? 1 : 0)
        bind(session.completionState.rawValue, to: 11, in: statement)
        bind(session.environmentScope.rawValue, to: 12, in: statement)
        sqlite3_bind_int(statement, 13, session.isPinned ? 1 : 0)
        bind(session.titleOrigin.rawValue, to: 14, in: statement)
        bind(encodeProviderOptions(session.providerOptions), to: 15, in: statement)
        if let context = session.inheritedContext {
            bind(String(decoding: try JSONEncoder().encode(context), as: UTF8.self), to: 16, in: statement)
        } else { sqlite3_bind_null(statement, 16) }
        if let connection = session.connection {
            bind(String(decoding: try JSONEncoder().encode(connection), as: UTF8.self), to: 17, in: statement)
        } else { sqlite3_bind_null(statement, 17) }
        if let projectID = session.projectID {
            bind(projectID.uuidString, to: 18, in: statement)
        } else { sqlite3_bind_null(statement, 18) }
        if session.additionalRoots.isEmpty {
            sqlite3_bind_null(statement, 19)
        } else {
            bind(encodeStringList(session.additionalRoots), to: 19, in: statement)
        }
        bindOptional(session.originWorkspacePath, to: 20, in: statement)
        bindOptional(session.worktreeName, to: 21, in: statement)
        bindOptional(session.branch, to: 22, in: statement)
        bindOptional(session.parentTaskID?.uuidString, to: 23, in: statement)
        sqlite3_bind_int(statement, 24, session.isLineageDetached ? 1 : 0)
        bindOptional(session.previousTitles.isEmpty ? nil : encodeStringList(session.previousTitles),
                     to: 25, in: statement)
        bindOptional(session.placedStartedFromTaskID?.uuidString, to: 26, in: statement)
        sqlite3_bind_int(statement, 27, session.isMovedToChats ? 1 : 0)
        bindOptional(session.idleCompactions.isEmpty ? nil : encodeStringList(session.idleCompactions),
                     to: 28, in: statement)
        sqlite3_bind_int(statement, 29, session.isParentRead ? 1 : 0)
        bindOptional(try session.sessionChain.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) },
                     to: 30, in: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
    }

    func archive(id: UUID) async throws {
        try await archive(id: id, providerArchived: false)
    }

    func archive(id: UUID, providerArchived: Bool) async throws {
        try ensureOpen(toWrite: true)
        let statement = try prepare("""
            UPDATE sessions SET archived = \(IndexState.archived.rawValue), archived_at = ?, provider_archived = ?
            WHERE id = ?;
            """)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, Date().timeIntervalSince1970)
        sqlite3_bind_int(statement, 2, providerArchived ? 1 : 0)
        bind(id.uuidString, to: 3, in: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
    }

    func unarchive(id: UUID) async throws -> SessionRecord? {
        try ensureOpen(toWrite: true)
        let update = try prepare("""
            UPDATE sessions SET archived = \(IndexState.active.rawValue), archived_at = NULL, provider_archived = 0
            WHERE id = ? AND archived = \(IndexState.archived.rawValue);
            """)
        defer { sqlite3_finalize(update) }
        bind(id.uuidString, to: 1, in: update)
        guard sqlite3_step(update) == SQLITE_DONE else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
        guard sqlite3_changes(database) == 1 else { return nil }
        let select = try prepare("SELECT \(Self.recordColumns) FROM sessions WHERE id = ?;")
        defer { sqlite3_finalize(select) }
        bind(id.uuidString, to: 1, in: select)
        guard sqlite3_step(select) == SQLITE_ROW else { return nil }
        return try record(from: select)
    }

    func discard(id: UUID) async throws {
        try ensureOpen(toWrite: true)
        let statement = try prepare(
            "UPDATE sessions SET archived = \(IndexState.discarded.rawValue), idle_compactions = NULL WHERE id = ?;")
        defer { sqlite3_finalize(statement) }
        bind(id.uuidString, to: 1, in: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
    }

    func loadContextUsage() async throws -> [UUID: TaskContextUsageSnapshot] {
        try ensureOpen()
        let statement = try prepare("""
            SELECT id, context_usage FROM sessions
            WHERE archived = \(IndexState.active.rawValue) AND context_usage IS NOT NULL;
            """)
        defer { sqlite3_finalize(statement) }
        var usage: [UUID: TaskContextUsageSnapshot] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = UUID(uuidString: text(statement, column: 0)),
                  let snapshot = optionalText(statement, column: 1).flatMap(TaskContextUsageSnapshot.decoded)
            else { continue }
            usage[id] = snapshot
        }
        return usage
    }

    func saveContextUsage(_ snapshot: TaskContextUsageSnapshot, for id: UUID) async throws {
        try ensureOpen(toWrite: true)
        let statement = try prepare("UPDATE sessions SET context_usage = ? WHERE id = ?;")
        defer { sqlite3_finalize(statement) }
        bind(try TaskContextUsageSnapshot.encoded(snapshot), to: 1, in: statement)
        bind(id.uuidString, to: 2, in: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
    }

    func indexedProviderSessions() async throws -> Set<SessionListFollow.IndexedSession> {
        try ensureOpen()
        let statement = try prepare("""
            SELECT harness, provider_session_id FROM sessions
            WHERE provider_session_id IS NOT NULL AND provider_session_id != '';
            """)
        defer { sqlite3_finalize(statement) }
        var indexed = Set<SessionListFollow.IndexedSession>()
        while sqlite3_step(statement) == SQLITE_ROW {
            let harness = text(statement, column: 0)
            guard !harness.isEmpty else { continue }
            indexed.insert(SessionListFollow.IndexedSession(harness: HarnessKind(rawValue: harness),
                                                            providerSessionID: text(statement, column: 1)))
        }
        return indexed
    }

    private func ensureOpen(toWrite: Bool = false) throws {
        #if os(Windows)
        if toWrite, isReadOnly { close() }
        guard database == nil else { return }
        for wait in Self.openWaits {
            if (try? open()) != nil, !toWrite || !isReadOnly || gaveUpWriting { break }
            close()
            Thread.sleep(forTimeInterval: wait)
        }
        if database == nil { try open() }
        if toWrite { gaveUpWriting = isReadOnly }
        #else
        guard database == nil else { return }
        try open()
        #endif
    }

    #if os(Windows)
    private static let openWaits: [TimeInterval] = [0.1, 0.3, 0.8]
    private var gaveUpWriting = false

    private var isReadOnly: Bool { database.map { sqlite3_db_readonly($0, "main") == 1 } ?? false }
    #endif

    private func close() {
        sqlite3_close(database)
        database = nil
    }

    private func open() throws {
        let result = sqlite3_open_v2(
            databaseURL.path(percentEncoded: false),
            &database,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard result == SQLITE_OK else {
            let message = errorMessage()
            close()
            throw SessionRepositoryError.openFailed(message)
        }
        sqlite3_busy_timeout(database, 2_000)
        do { try migrate() } catch {
            close()
            throw error
        }
    }

    private func migrate() throws {
        let sql = """
            CREATE TABLE IF NOT EXISTS sessions (
                id TEXT PRIMARY KEY NOT NULL,
                harness TEXT NOT NULL,
                workspace_path TEXT NOT NULL,
                runtime_path TEXT NOT NULL,
                title TEXT NOT NULL,
                status TEXT NOT NULL,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                provider_session_id TEXT,
                unread INTEGER NOT NULL DEFAULT 0,
                completion_state TEXT NOT NULL DEFAULT 'none',
                environment_scope TEXT NOT NULL DEFAULT 'native',
                pinned INTEGER NOT NULL DEFAULT 0,
                title_origin TEXT NOT NULL DEFAULT 'legacy',
                archived INTEGER NOT NULL DEFAULT 0,
                provider_options TEXT NOT NULL DEFAULT '{}'
            );
            CREATE INDEX IF NOT EXISTS sessions_workspace_updated
                ON sessions(workspace_path, updated_at DESC);
            """
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
        try addColumnIfMissing(name: "unread", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(name: "completion_state", definition: "TEXT NOT NULL DEFAULT 'none'")
        try addColumnIfMissing(name: "environment_scope", definition: "TEXT NOT NULL DEFAULT 'native'")
        try addColumnIfMissing(name: "pinned", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(name: "title_origin", definition: "TEXT NOT NULL DEFAULT 'legacy'")
        try addColumnIfMissing(name: "provider_options", definition: "TEXT NOT NULL DEFAULT '{}'")
        try addColumnIfMissing(name: "inherited_context", definition: "TEXT")
        try addColumnIfMissing(name: "connection_binding", definition: "TEXT")
        try addColumnIfMissing(name: "project_id", definition: "TEXT")
        try addColumnIfMissing(name: "additional_roots", definition: "TEXT")
        try addColumnIfMissing(name: "origin_workspace_path", definition: "TEXT")
        try addColumnIfMissing(name: "worktree_name", definition: "TEXT")
        try addColumnIfMissing(name: "branch", definition: "TEXT")
        try addColumnIfMissing(name: "archived_at", definition: "REAL")
        try addColumnIfMissing(name: "provider_archived", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(name: "parent_task_id", definition: "TEXT")
        try addColumnIfMissing(name: "lineage_detached", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(name: "context_usage", definition: "TEXT")
        try addColumnIfMissing(name: "previous_titles", definition: "TEXT")
        try addColumnIfMissing(name: "placed_started_from_task_id", definition: "TEXT")
        try addColumnIfMissing(name: "moved_to_chats", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(name: "idle_compactions", definition: "TEXT")
        try addColumnIfMissing(name: "parent_read", definition: "INTEGER NOT NULL DEFAULT 0")
        try addColumnIfMissing(name: "session_chain", definition: "TEXT")
    }

    private func addColumnIfMissing(name: String, definition: String) throws {
        let statement = try prepare("PRAGMA table_info(sessions);")
        defer { sqlite3_finalize(statement) }
        var exists = false
        while sqlite3_step(statement) == SQLITE_ROW {
            if text(statement, column: 1) == name {
                exists = true
                break
            }
        }
        guard !exists else { return }
        let sql = "ALTER TABLE sessions ADD COLUMN \(name) \(definition);"
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK,
              let statement else {
            throw SessionRepositoryError.statementFailed(errorMessage())
        }
        return statement
    }

    private func bind(_ value: String, to index: Int32, in statement: OpaquePointer) {
        sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
    }

    private func bindOptional(_ value: String?, to index: Int32, in statement: OpaquePointer) {
        if let value {
            bind(value, to: index, in: statement)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func text(_ statement: OpaquePointer, column: Int32) -> String {
        guard let value = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: value)
    }

    private func optionalText(_ statement: OpaquePointer, column: Int32) -> String? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : text(statement, column: column)
    }

    private func errorMessage() -> String {
        guard let database, let message = sqlite3_errmsg(database) else {
            return "Unknown SQLite error"
        }
        return String(cString: message)
    }

    private func encodeProviderOptions(_ options: [String: String]) -> String {
        guard let data = try? JSONEncoder().encode(options) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private func encodeStringList(_ values: [String]) -> String {
        guard let data = try? JSONEncoder().encode(values) else { return "[]" }
        return String(decoding: data, as: UTF8.self)
    }

    private func decodeStringList(_ value: String) -> [String] {
        guard !value.isEmpty, value != "[]", let data = value.data(using: .utf8),
              let values = try? JSONDecoder().decode([String].self, from: data)
        else { return [] }
        return values
    }

    private func decodeProviderOptions(_ value: String) -> [String: String] {
        guard !value.isEmpty, value != "{}", let data = value.data(using: .utf8),
              let options = try? JSONDecoder().decode([String: String].self, from: data)
        else { return [:] }
        return options
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private final class SQLiteConnection: @unchecked Sendable {
    var pointer: OpaquePointer?

    deinit {
        sqlite3_close(pointer)
    }
}

actor InMemorySessionRepository: SessionRepository {
    private var sessions: [UUID: SessionRecord] = [:]
    private var contextUsage: [UUID: TaskContextUsageSnapshot] = [:]
    private var archived: [UUID: (at: Date, providerArchived: Bool)] = [:]
    private var discarded: Set<UUID> = []

    init(sessions: [SessionRecord] = [], archived: [UUID] = []) {
        self.sessions = Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0) })
        let now = Date()
        self.archived = Dictionary(uniqueKeysWithValues: archived.enumerated().map {
            ($0.element, (at: now.addingTimeInterval(-Double($0.offset) * 600), providerArchived: false))
        })
    }

    func loadSessions() async throws -> [SessionRecord] {
        sessions.values
            .filter { archived[$0.id] == nil && !discarded.contains($0.id) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func upsert(_ session: SessionRecord) async throws {
        sessions[session.id] = session
    }

    func archive(id: UUID) async throws {
        try await archive(id: id, providerArchived: false)
    }

    func archive(id: UUID, providerArchived: Bool) async throws {
        guard sessions[id] != nil else { return }
        archived[id] = (Date(), providerArchived)
    }

    func loadArchivedSessions() async throws -> [ArchivedSessionRecord] {
        archived.compactMap { id, entry in
            sessions[id].map {
                ArchivedSessionRecord(session: $0, archivedAt: entry.at, isProviderArchived: entry.providerArchived)
            }
        }
        .sorted { ($0.archivedAt ?? .distantPast) > ($1.archivedAt ?? .distantPast) }
    }

    func unarchive(id: UUID) async throws -> SessionRecord? {
        guard archived.removeValue(forKey: id) != nil else { return nil }
        return sessions[id]
    }

    func discard(id: UUID) async throws {
        archived.removeValue(forKey: id)
        discarded.insert(id)
    }

    func loadContextUsage() async throws -> [UUID: TaskContextUsageSnapshot] {
        contextUsage.filter { sessions[$0.key] != nil && archived[$0.key] == nil && !discarded.contains($0.key) }
    }

    func saveContextUsage(_ snapshot: TaskContextUsageSnapshot, for id: UUID) async throws {
        guard sessions[id] != nil else { return }
        contextUsage[id] = snapshot
    }

    func indexedProviderSessions() async throws -> Set<SessionListFollow.IndexedSession> {
        Set(sessions.values.compactMap { record in
            record.providerSessionID.map { SessionListFollow.IndexedSession(harness: record.harness, providerSessionID: $0) }
        })
    }
}
