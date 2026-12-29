import Foundation

extension BotStateStore {
    static let draftSchema = """
        CREATE TABLE IF NOT EXISTS drafts (
            id TEXT PRIMARY KEY,
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            kind TEXT NOT NULL,
            channel TEXT NOT NULL,
            recipients TEXT NOT NULL,
            cc TEXT NOT NULL,
            bcc TEXT NOT NULL,
            subject TEXT NOT NULL,
            body TEXT NOT NULL,
            attachments TEXT NOT NULL,
            status TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            shown_at REAL NOT NULL,
            approved_fingerprint TEXT,
            approved_by TEXT,
            dispatch_at REAL,
            send_id TEXT NOT NULL UNIQUE,
            attempts INTEGER NOT NULL DEFAULT 0,
            tainted INTEGER NOT NULL DEFAULT 0,
            source_task_id TEXT,
            source_position INTEGER,
            first_time TEXT NOT NULL,
            outcome TEXT,
            sent_reference TEXT,
            details TEXT NOT NULL DEFAULT '{}'
        );
        CREATE INDEX IF NOT EXISTS idx_drafts_bot ON drafts(bot_id, status);
        CREATE TABLE IF NOT EXISTS known_recipients (
            workspace_id TEXT NOT NULL,
            address TEXT NOT NULL,
            first_sent_at REAL NOT NULL,
            PRIMARY KEY (workspace_id, address)
        );
        CREATE TABLE IF NOT EXISTS delegations (
            bot_id TEXT NOT NULL REFERENCES bots(bot_id) ON DELETE CASCADE,
            target_id TEXT NOT NULL,
            tainted INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            PRIMARY KEY (bot_id, target_id)
        );
        """

    private static let draftColumns = """
        id, bot_id, kind, channel, recipients, cc, bcc, subject, body, attachments, status, created_at, updated_at, shown_at,
        approved_fingerprint, approved_by, dispatch_at, send_id, attempts, tainted, source_task_id, source_position,
        first_time, outcome, sent_reference, details
        """

    func insertDraft(_ draft: BotDraft) throws {
        try locked {
            try requireBot(draft.botID)
            let marks = Array(repeating: "?", count: 26).joined(separator: ", ")
            try database.run("INSERT INTO drafts (\(Self.draftColumns)) VALUES (\(marks));", values(draft))
        }
    }

    func draft(_ id: String) throws -> BotDraft? {
        try lock.withLock { try draftRows("WHERE id = ?", [.text(id)]).first }
    }

    func drafts(botID: String, statuses: Set<BotDraftStatus>? = nil) throws -> [BotDraft] {
        try lock.withLock {
            try draftRows("WHERE bot_id = ? ORDER BY created_at, id", [.text(botID)])
                .filter { statuses?.contains($0.status) ?? true }
        }
    }

    @discardableResult
    func changeDraft(_ id: String, _ change: (inout BotDraft) throws -> Void) throws -> BotDraft {
        try locked { try changeDraftLocked(id, change) }
    }

    func changeDraftLocked(_ id: String, _ change: (inout BotDraft) throws -> Void) throws -> BotDraft {
        guard var draft = try draftRows("WHERE id = ?", [.text(id)]).first else { throw BotStateStoreError.notFound(id) }
        let original = draft
        try change(&draft)
        draft.id = original.id
        draft.botID = original.botID
        draft.createdAt = original.createdAt
        draft.updatedAt = now()
        let assignments = Self.draftColumns.split(separator: ",").dropFirst()
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) + " = ?" }.joined(separator: ", ")
        try database.run("UPDATE drafts SET \(assignments) WHERE id = ?;", Array(values(draft).dropFirst()) + [.text(id)])
        return draft
    }

    func recordSent(_ id: String, reference: String?, summary: String) throws -> BotDraft {
        try locked {
            let draft = try changeDraftLocked(id) {
                $0.status = .sent
                $0.sentReference = reference
                $0.dispatchAt = nil
            }
            try insertActivity(botID: draft.botID, kind: "sent." + draft.content.kind.rawValue, summary: summary,
                               targetRef: reference, idempotencyKey: draft.sendID, source: draft.source)
            let workspace = try database.scalar("SELECT workspace_id FROM bots WHERE bot_id = ?;", [.text(draft.botID)]).text ?? ""
            for address in Set(draft.content.everyone.map(BotDraftContent.address)) where !address.isEmpty {
                try database.run("INSERT OR IGNORE INTO known_recipients (workspace_id, address, first_sent_at) VALUES (?, ?, ?);",
                                 [.text(workspace), .text(address), BotSQLValue(now())])
            }
            return draft
        }
    }

    func firstTimeRecipients(botID: String, among recipients: [String]) throws -> [String] {
        try lock.withLock {
            let workspace = try database.scalar("SELECT workspace_id FROM bots WHERE bot_id = ?;", [.text(botID)]).text ?? ""
            var seen: Set<String> = []
            return try recipients.filter { recipient in
                let address = BotDraftContent.address(recipient)
                guard !address.isEmpty, seen.insert(address).inserted else { return false }
                return try database.scalar("SELECT 1 FROM known_recipients WHERE workspace_id = ? AND address = ?;",
                                           [.text(workspace), .text(address)]).int != 1
            }
        }
    }

    func settleInterruptedDrafts(botID: String) throws -> [BotDraft] {
        try locked {
            let open = try draftRows("WHERE bot_id = ? AND status IN ('sending', 'counting')", [.text(botID)])
            return try open.map { draft in
                try changeDraftLocked(draft.id) {
                    if draft.status == .sending {
                        $0.status = .uncertain
                        $0.dispatchAt = nil
                        $0.outcome = "Yardlet stopped while sending; it is not known whether it went out"
                    } else {
                        BotDraftGate.showAgain(&$0, at: now())
                    }
                }
            }
        }
    }

    func recordDelegation(botID: String, targetID: String, tainted: Bool) throws {
        try locked {
            try requireBot(botID)
            try database.run("""
                INSERT INTO delegations (bot_id, target_id, tainted, created_at) VALUES (?, ?, ?, ?)
                ON CONFLICT (bot_id, target_id) DO UPDATE SET tainted = MAX(tainted, excluded.tainted);
                """, [.text(botID), .text(targetID), .int(tainted ? 1 : 0), BotSQLValue(now())])
        }
    }

    func delegationIsTainted(botID: String, targetID: String) throws -> Bool {
        try lock.withLock {
            let anyTainted = try database.scalar("SELECT MAX(tainted) FROM delegations WHERE target_id = ?;",
                                                 [.text(targetID)]).int
            let own = try database.scalar("SELECT tainted FROM delegations WHERE bot_id = ? AND target_id = ?;",
                                          [.text(botID), .text(targetID)]).int
            return !(own == 0 && anyTainted == 0)
        }
    }

    private func draftRows(_ clause: String, _ values: [BotSQLValue]) throws -> [BotDraft] {
        try database.rows("SELECT \(Self.draftColumns) FROM drafts \(clause);", values).map { row in
            let content = BotDraftContent(kind: BotDraftKind(rawValue: row[2].text ?? "") ?? .mail, channel: row[3].text ?? "",
                                          recipients: Self.strings(row[4].text), cc: Self.strings(row[5].text),
                                          bcc: Self.strings(row[6].text), subject: row[7].text ?? "",
                                          body: row[8].text ?? "", attachments: Self.attachments(row[9].text),
                                          details: Self.details(row[25].text))
            return BotDraft(id: row[0].text ?? "", botID: row[1].text ?? "", content: content,
                            status: BotDraftStatus(rawValue: row[10].text ?? "") ?? .uncertain,
                            createdAt: row[11].date ?? .distantPast, updatedAt: row[12].date ?? .distantPast,
                            shownAt: row[13].date ?? .distantPast, approvedFingerprint: row[14].text,
                            approvedBy: row[15].text.flatMap(BotDraftApprover.init(rawValue:)), dispatchAt: row[16].date,
                            sendID: row[17].text ?? "", attempts: row[18].int ?? 0, tainted: row[19].int == 1,
                            source: row[20].text.map { BotSourceRef(taskID: $0, position: row[21].int) },
                            firstTimeRecipients: Self.strings(row[22].text), outcome: row[23].text, sentReference: row[24].text)
        }
    }

    private func values(_ draft: BotDraft) -> [BotSQLValue] {
        let content = draft.content
        return [.text(draft.id), .text(draft.botID), .text(content.kind.rawValue), .text(content.channel),
                .text(Self.json(content.recipients)), .text(Self.json(content.cc)), .text(Self.json(content.bcc)),
                .text(content.subject), .text(content.body),
                .text(Self.json(content.attachments.map {
                    ["location": $0.location, "name": $0.name, "size": $0.size.map { $0 as Any } ?? NSNull(),
                     "digest": $0.digest]
                })),
                .text(draft.status.rawValue), BotSQLValue(draft.createdAt), BotSQLValue(draft.updatedAt),
                BotSQLValue(draft.shownAt), BotSQLValue(draft.approvedFingerprint), BotSQLValue(draft.approvedBy?.rawValue),
                BotSQLValue(draft.dispatchAt), .text(draft.sendID), BotSQLValue(draft.attempts),
                .int(draft.tainted ? 1 : 0), BotSQLValue(draft.source?.taskID), BotSQLValue(draft.source?.position),
                .text(Self.json(draft.firstTimeRecipients)), BotSQLValue(draft.outcome), BotSQLValue(draft.sentReference),
                .text(Self.json(content.details))]
    }

    private static func json(_ value: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "[]"
    }

    private static func strings(_ text: String?) -> [String] {
        (try? JSONSerialization.jsonObject(with: Data((text ?? "[]").utf8))) as? [String] ?? []
    }

    private static func details(_ text: String?) -> [String: String] {
        (try? JSONSerialization.jsonObject(with: Data((text ?? "{}").utf8))) as? [String: String] ?? [:]
    }

    private static func attachments(_ text: String?) -> [BotDraftAttachment] {
        let items = (try? JSONSerialization.jsonObject(with: Data((text ?? "[]").utf8))) as? [[String: Any]] ?? []
        return items.map { BotDraftAttachment(location: $0["location"] as? String ?? "", name: $0["name"] as? String ?? "",
                                              size: $0["size"] as? Int, digest: $0["digest"] as? String ?? "") }
    }
}
