enum ConversationArchiveSchema {
    static let version: Int32 = 2
    static let firstVersion: Int32 = 1
    static let unindexedKinds = "'\(ConversationArchiveItemKind.toolCall.rawValue)', '\(ConversationArchiveItemKind.reasoning.rawValue)'"

    static func create(in schema: String) -> String {
        """
        CREATE TABLE IF NOT EXISTS \(schema).archive_tasks (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            task_id TEXT NOT NULL UNIQUE,
            harness TEXT NOT NULL,
            provider_session_id TEXT,
            enrolled_reason TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            min_order_key REAL NOT NULL DEFAULT 0,
            max_order_key REAL NOT NULL DEFAULT 0,
            item_count INTEGER NOT NULL DEFAULT 0
        );
        CREATE TABLE IF NOT EXISTS \(schema).archive_items (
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
        CREATE UNIQUE INDEX IF NOT EXISTS \(schema).idx_archive_items_task_key_version
            ON archive_items(task_id, item_key, version);
        CREATE INDEX IF NOT EXISTS \(schema).idx_archive_items_task_order
            ON archive_items(task_id, order_key, seq);
        CREATE INDEX IF NOT EXISTS \(schema).idx_archive_items_task_seq
            ON archive_items(task_id, seq);
        CREATE TABLE IF NOT EXISTS \(schema).archive_ngrams (
            gram TEXT NOT NULL,
            task_ref INTEGER NOT NULL,
            item_seq INTEGER NOT NULL,
            PRIMARY KEY (gram, task_ref, item_seq)
        ) WITHOUT ROWID;
        """
    }
}
