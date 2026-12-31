import Foundation

final class BotStateStore: @unchecked Sendable {
    static let schemaVersion = 7
    static let fileName = "bot-state.sqlite3"

    let lock = NSRecursiveLock()
    let database: BotSQLite
    let now: @Sendable () -> Date

    init(url: URL?, now: @escaping @Sendable () -> Date = Date.init) throws {
        self.now = now
        database = try BotSQLite(path: url?.standardizedFileURL.nativePath ?? ":memory:")
        try database.execute("PRAGMA busy_timeout = 5000;")
        if try storedVersion() > Self.schemaVersion {
            database.close()
            throw BotStateStoreError.newerVersion
        }
        try database.execute("PRAGMA foreign_keys = ON;")
        if url != nil { try database.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;") }
        try migrate()
    }

    static func url(in dataRoot: URL) -> URL {
        dataRoot.appending(path: fileName, directoryHint: .notDirectory)
    }

    func close() {
        lock.withLock { database.close() }
    }

    @discardableResult
    func locked<T>(_ body: () throws -> T) throws -> T {
        try lock.withLock { try database.transaction(body) }
    }

    private func storedVersion() throws -> Int {
        guard try database.scalar("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'schema_version';").int == 1
        else { return 0 }
        return try database.scalar("SELECT MAX(version) FROM schema_version;").int ?? 0
    }

    private func migrate() throws {
        let stored = try storedVersion()
        guard stored < Self.schemaVersion else { return }
        try database.transaction {
            try database.execute("CREATE TABLE IF NOT EXISTS schema_version (version INTEGER NOT NULL);")
            if stored == 1 { try database.execute(Self.sessionColumnsAddedInVersion2) }
            if stored == 1 || stored == 2 { try database.execute(Self.promiseColumnsAddedInVersion3) }
            if stored == 4 { try database.execute(Self.draftColumnsAddedInVersion5) }
            if (1...4).contains(stored) { try database.execute(Self.sessionColumnsAddedInVersion5) }
            try database.execute(Self.schema)
            try database.execute(Self.draftSchema)
            try database.execute(Self.proactiveSchema)
            try database.execute(Self.callSchema)
            try database.run("DELETE FROM schema_version;")
            try database.run("INSERT INTO schema_version (version) VALUES (?);", [.int(Int64(Self.schemaVersion))])
        }
    }

    private static let schema = """
        CREATE TABLE IF NOT EXISTS bots (
            bot_id TEXT PRIMARY KEY,
            workspace_id TEXT NOT NULL,
            created_at REAL NOT NULL,
            active_revision_id INTEGER,
            working_folder TEXT,
            memory_resend_revision INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS counters (name TEXT PRIMARY KEY, value INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS definition_revisions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            created_at REAL NOT NULL,
            summary TEXT NOT NULL,
            definition_text TEXT NOT NULL,
            instructions TEXT NOT NULL,
            content_hash TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_definition_revisions_bot ON definition_revisions(bot_id, id);
        CREATE TABLE IF NOT EXISTS definition_pending (
            bot_id TEXT PRIMARY KEY REFERENCES bots(bot_id) ON DELETE CASCADE,
            created_at REAL NOT NULL,
            definition_text TEXT NOT NULL,
            instructions TEXT NOT NULL,
            content_hash TEXT NOT NULL,
            rollback_of INTEGER
        );
        CREATE TABLE IF NOT EXISTS memories (
            id TEXT PRIMARY KEY,
            scope TEXT NOT NULL,
            workspace_id TEXT NOT NULL,
            bot_id TEXT REFERENCES bots(bot_id) ON DELETE CASCADE,
            origin_bot_id TEXT,
            text TEXT NOT NULL,
            normalized_key TEXT NOT NULL,
            provenance TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            source_task_id TEXT,
            source_position INTEGER,
            status TEXT NOT NULL,
            revision INTEGER NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_memories_key ON memories(workspace_id, scope, normalized_key);
        CREATE INDEX IF NOT EXISTS idx_memories_bot ON memories(bot_id);
        CREATE TABLE IF NOT EXISTS memory_revisions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            memory_id TEXT NOT NULL REFERENCES memories(id) ON DELETE CASCADE,
            batch_id TEXT,
            recorded_at REAL NOT NULL,
            prior_exists INTEGER NOT NULL,
            prior_text TEXT,
            prior_normalized_key TEXT,
            prior_provenance TEXT,
            prior_status TEXT,
            undone INTEGER NOT NULL DEFAULT 0
        );
        CREATE INDEX IF NOT EXISTS idx_memory_revisions_memory ON memory_revisions(memory_id, id);
        CREATE INDEX IF NOT EXISTS idx_memory_revisions_batch ON memory_revisions(batch_id);
        CREATE TABLE IF NOT EXISTS promises (
            id TEXT PRIMARY KEY,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            title TEXT NOT NULL,
            task TEXT NOT NULL,
            when_spec TEXT NOT NULL,
            scheduled_task_id TEXT,
            source_task_id TEXT,
            source_position INTEGER,
            status TEXT NOT NULL,
            consecutive_failures INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            last_fired_at REAL,
            last_outcome TEXT,
            revision INTEGER NOT NULL DEFAULT 0,
            trigger TEXT,
            last_slot REAL
        );
        CREATE INDEX IF NOT EXISTS idx_promises_bot ON promises(bot_id, status);
        CREATE TABLE IF NOT EXISTS promise_firings (
            id TEXT PRIMARY KEY,
            promise_id TEXT NOT NULL REFERENCES promises(id) ON DELETE CASCADE,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            slot REAL NOT NULL,
            claimed_at REAL NOT NULL,
            delivered_at REAL,
            attempts INTEGER NOT NULL DEFAULT 0,
            abandoned INTEGER NOT NULL DEFAULT 0,
            UNIQUE (promise_id, slot)
        );
        CREATE INDEX IF NOT EXISTS idx_promise_firings_open ON promise_firings(bot_id, delivered_at, abandoned);
        CREATE TABLE IF NOT EXISTS activity (
            id TEXT PRIMARY KEY,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            timestamp REAL NOT NULL,
            kind TEXT NOT NULL,
            summary TEXT NOT NULL,
            target_ref TEXT,
            idempotency_key TEXT,
            source_task_id TEXT,
            source_position INTEGER
        );
        CREATE INDEX IF NOT EXISTS idx_activity_bot ON activity(bot_id, timestamp);
        CREATE UNIQUE INDEX IF NOT EXISTS idx_activity_idempotency ON activity(bot_id, idempotency_key)
            WHERE idempotency_key IS NOT NULL;
        CREATE TABLE IF NOT EXISTS session_links (
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            task_id TEXT NOT NULL,
            harness_id TEXT NOT NULL,
            account_id TEXT,
            session_id TEXT,
            last_delivered_definition_revision INTEGER,
            last_delivered_memory_revision INTEGER,
            updated_at REAL NOT NULL,
            last_delivered_promise_revision INTEGER,
            needs_full_delivery INTEGER NOT NULL DEFAULT 1,
            retired_at REAL,
            read_private INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (bot_id, task_id)
        );
        CREATE TABLE IF NOT EXISTS vendor_consents (
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            vendor TEXT NOT NULL,
            confirmed_at REAL NOT NULL,
            PRIMARY KEY (bot_id, vendor)
        );
        """

    private static let proactiveSchema = """
        CREATE TABLE IF NOT EXISTS turn_marks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            task_id TEXT NOT NULL,
            position INTEGER,
            kind TEXT NOT NULL,
            tainted INTEGER NOT NULL,
            at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_turn_marks_bot ON turn_marks(bot_id, at);
        CREATE TABLE IF NOT EXISTS usage_records (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            at REAL NOT NULL,
            category TEXT NOT NULL,
            input_tokens INTEGER NOT NULL,
            output_tokens INTEGER NOT NULL,
            cost REAL
        );
        CREATE INDEX IF NOT EXISTS idx_usage_records_bot ON usage_records(bot_id, at);
        CREATE TABLE IF NOT EXISTS memory_tidies (
            id TEXT PRIMARY KEY,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            ran_at REAL NOT NULL,
            through REAL NOT NULL,
            added INTEGER NOT NULL,
            updated INTEGER NOT NULL,
            removed INTEGER NOT NULL,
            refused INTEGER NOT NULL,
            failure TEXT,
            undone_at REAL
        );
        CREATE INDEX IF NOT EXISTS idx_memory_tidies_bot ON memory_tidies(bot_id, ran_at);
        CREATE TABLE IF NOT EXISTS tidy_refusals (
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            normalized_key TEXT NOT NULL,
            recorded_at REAL NOT NULL,
            PRIMARY KEY (bot_id, normalized_key)
        );
        CREATE TABLE IF NOT EXISTS digests (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            source TEXT NOT NULL,
            title TEXT NOT NULL,
            delivered_at REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_digests_bot ON digests(bot_id, source, delivered_at);
        CREATE TABLE IF NOT EXISTS conversation_reads (
            bot_id TEXT PRIMARY KEY REFERENCES bots(bot_id) ON DELETE CASCADE,
            read_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS schedule_states (
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            schedule_key TEXT NOT NULL,
            scan_floor REAL NOT NULL,
            last_slot REAL,
            consecutive_failures INTEGER NOT NULL DEFAULT 0,
            paused INTEGER NOT NULL DEFAULT 0,
            PRIMARY KEY (bot_id, schedule_key)
        );
        CREATE TABLE IF NOT EXISTS schedule_runs (
            id TEXT PRIMARY KEY,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            schedule_key TEXT NOT NULL,
            slot REAL NOT NULL,
            claimed_at REAL NOT NULL,
            delivered_at REAL,
            attempts INTEGER NOT NULL DEFAULT 0,
            abandoned INTEGER NOT NULL DEFAULT 0,
            UNIQUE (bot_id, schedule_key, slot)
        );
        """

    private static let sessionColumnsAddedInVersion2 = """
        ALTER TABLE promises ADD COLUMN revision INTEGER NOT NULL DEFAULT 0;
        ALTER TABLE session_links ADD COLUMN last_delivered_promise_revision INTEGER;
        ALTER TABLE session_links ADD COLUMN needs_full_delivery INTEGER NOT NULL DEFAULT 1;
        ALTER TABLE session_links ADD COLUMN retired_at REAL;
        """

    private static let promiseColumnsAddedInVersion3 = """
        ALTER TABLE promises ADD COLUMN trigger TEXT;
        ALTER TABLE promises ADD COLUMN last_slot REAL;
        ALTER TABLE bots ADD COLUMN memory_resend_revision INTEGER NOT NULL DEFAULT 0;
        """

    private static let sessionColumnsAddedInVersion5 = """
        ALTER TABLE session_links ADD COLUMN read_private INTEGER NOT NULL DEFAULT 0;
        """

    private static let draftColumnsAddedInVersion5 = """
        ALTER TABLE drafts ADD COLUMN details TEXT NOT NULL DEFAULT '{}';
        """

    func registerBot(_ botID: String, workspaceID: String) throws {
        try locked {
            try database.run("INSERT OR IGNORE INTO bots (bot_id, workspace_id, created_at) VALUES (?, ?, ?);",
                             [.text(botID), .text(workspaceID), BotSQLValue(now())])
        }
    }

    func workspaceID(of botID: String) throws -> String? {
        try lock.withLock { try database.scalar("SELECT workspace_id FROM bots WHERE bot_id = ?;", [.text(botID)]).text }
    }

    func botIDs() throws -> [String] {
        try lock.withLock { try database.rows("SELECT bot_id FROM bots ORDER BY created_at, bot_id;").compactMap { $0[0].text } }
    }

    func setWorkingFolder(_ folder: URL?, botID: String) throws {
        try locked {
            try requireBot(botID)
            try database.run("UPDATE bots SET working_folder = ? WHERE bot_id = ?;",
                             [BotSQLValue(folder?.nativePath), .text(botID)])
        }
    }

    func workingFolder(botID: String) throws -> URL? {
        try lock.withLock {
            try database.scalar("SELECT working_folder FROM bots WHERE bot_id = ?;", [.text(botID)]).text
                .map { URL(filePath: $0, directoryHint: .isDirectory) }
        }
    }

    func requireBot(_ botID: String) throws {
        guard try database.scalar("SELECT 1 FROM bots WHERE bot_id = ?;", [.text(botID)]).int == 1 else {
            throw BotStateStoreError.unknownBot(botID)
        }
    }

    func bump(_ counter: String) throws -> Int {
        if try database.run("UPDATE counters SET value = value + 1 WHERE name = ?;", [.text(counter)]) == 0 {
            try database.run("INSERT INTO counters (name, value) VALUES (?, 1);", [.text(counter)])
        }
        return try database.scalar("SELECT value FROM counters WHERE name = ?;", [.text(counter)]).int ?? 0
    }

    func counts(for botID: String) throws -> BotStateCounts {
        try lock.withLock {
            func count(_ sql: String) throws -> Int { try database.scalar(sql, [.text(botID)]).int ?? 0 }
            return BotStateCounts(
                currentStateMemories: try count("SELECT COUNT(*) FROM memories WHERE bot_id = ?;"),
                sharedMemoriesFromBot: try count("SELECT COUNT(*) FROM memories WHERE bot_id IS NULL AND origin_bot_id = ?;"),
                promises: try count("SELECT COUNT(*) FROM promises WHERE bot_id = ?;"),
                activity: try count("SELECT COUNT(*) FROM activity WHERE bot_id = ?;"),
                sessionLinks: try count("SELECT COUNT(*) FROM session_links WHERE bot_id = ?;"),
                definitionRevisions: try count("SELECT COUNT(*) FROM definition_revisions WHERE bot_id = ?;"),
                drafts: try count("SELECT COUNT(*) FROM drafts WHERE bot_id = ?;"))
        }
    }

    func deleteBot(_ botID: String, includingSharedMemories: Bool) throws {
        try locked {
            if includingSharedMemories {
                try database.run("DELETE FROM memories WHERE bot_id IS NULL AND origin_bot_id = ?;", [.text(botID)])
            } else {
                try database.run("UPDATE memories SET origin_bot_id = NULL WHERE bot_id IS NULL AND origin_bot_id = ?;",
                                 [.text(botID)])
            }
            try database.run("DELETE FROM calls WHERE conversation_kind = 'bot' AND conversation_id = ?;", [.text(botID)])
            try database.run("DELETE FROM exchange_chains WHERE chain_id = ?;", [.text("bot:" + botID)])
            try database.run("DELETE FROM bots WHERE bot_id = ?;", [.text(botID)])
        }
    }
}
