import CSQLite
import Foundation

/// One model request a transcript recorded, as the harness counted its tokens.
struct TokenUsageRequest: Equatable, Sendable {
    var harness: HarnessKind
    var date: Date
    var model: String
    /// The provider's session (Claude Code's `sessionId`, Codex's thread id).
    var session: String
    /// The folder the session worked in.
    var folder: String
    var freshInput: Int64 = 0
    var cacheWrite: Int64 = 0
    /// Claude's 1-hour cache writes, priced apart from its 5-minute ones.
    var longCacheWrite: Int64 = 0
    var cacheRead: Int64 = 0
    var output: Int64 = 0
    var fast = false
    var usOnly = false
    /// Claude writes one line per content block of a response, each with the response's usage and an
    /// output that grows to its final count; the id counts the response once.
    var messageID: String?

    /// Every input token of the request, which a long-prompt price is decided by.
    var prompt: Int64 { freshInput + cacheWrite + longCacheWrite + cacheRead }
}

/// The lines of a transcript file not read yet: whole lines only, the rest left for the next read.
enum TokenUsageLines {
    /// The complete lines in `data` and how many bytes they took.
    static func complete(_ data: Data) -> (lines: [Data], consumed: Int) {
        var lines: [Data] = []
        var start = data.startIndex
        while let newline = data[start...].firstIndex(of: 0x0A) {
            if newline > start { lines.append(data[start..<newline]) }
            start = data.index(after: newline)
        }
        return (lines, start - data.startIndex)
    }

    private static let isoWithFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let iso = Date.ISO8601FormatStyle()

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return (try? isoWithFraction.parse(text)) ?? (try? iso.parse(text))
    }

    static func int(_ value: Any?) -> Int64 {
        (value as? NSNumber)?.int64Value ?? 0
    }

    static func object(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    static func contains(_ line: Data, _ needle: [UInt8]) -> Bool {
        // memmem comes with Darwin; Glibc's module leaves it out, and Windows has none.
        #if canImport(Darwin)
        line.withUnsafeBytes { buffer in
            guard buffer.count >= needle.count else { return false }
            return memmem(buffer.baseAddress, buffer.count, needle, needle.count) != nil
        }
        #else
        line.range(of: Data(needle)) != nil
        #endif
    }
}

/// Claude Code's transcripts (`~/.claude/projects/<folder>/<session>.jsonl` and its subagents'):
/// each `assistant` line's `message.usage`.
enum ClaudeUsageReader {
    private static let usageKey = Array(#""usage""#.utf8)
    private static let assistantKey = Array(#""assistant""#.utf8)

    static func requests(in lines: [Data]) -> [TokenUsageRequest] {
        lines.compactMap { line in
            // Most lines are messages, tool results and progress; only an assistant's carries usage.
            guard TokenUsageLines.contains(line, usageKey), TokenUsageLines.contains(line, assistantKey),
                  let object = TokenUsageLines.object(line) else { return nil }
            return request(object)
        }
    }

    static func request(_ object: [String: Any]) -> TokenUsageRequest? {
        guard object["type"] as? String == "assistant",
              let message = object["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any],
              let model = message["model"] as? String, model != "<synthetic>",
              let date = TokenUsageLines.date(object["timestamp"]) else { return nil }
        let writes = TokenUsageLines.int(usage["cache_creation_input_tokens"])
        let split = usage["cache_creation"] as? [String: Any]
        let longWrites = TokenUsageLines.int(split?["ephemeral_1h_input_tokens"])
        return TokenUsageRequest(
            harness: .claudeCode, date: date, model: model,
            session: object["sessionId"] as? String ?? "", folder: object["cwd"] as? String ?? "",
            freshInput: TokenUsageLines.int(usage["input_tokens"]), cacheWrite: max(0, writes - longWrites),
            longCacheWrite: min(longWrites, writes), cacheRead: TokenUsageLines.int(usage["cache_read_input_tokens"]),
            output: TokenUsageLines.int(usage["output_tokens"]),
            fast: usage["speed"] as? String == "fast", usOnly: usage["inference_geo"] as? String == "us",
            messageID: message["id"] as? String ?? object["requestId"] as? String)
    }
}

/// Codex's rollouts (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`): the running totals each
/// `token_count` event carries, as the difference from the one before. A subagent's rollout first
/// replays its parent's history up to `subagent_history_start_ordinal`; nothing there is counted.
enum CodexUsageReader {
    /// What a rollout said before the lines being read: its session, folder and model, and the totals
    /// its last count gave.
    struct Carry: Codable, Equatable, Sendable {
        var session = ""
        var folder = ""
        var model = ""
        var historyStart: Int?
        var hasMeta = false
        var totals: Totals?
    }

    struct Totals: Codable, Equatable, Sendable {
        var input: Int64
        var cached: Int64
        var written: Int64
        var output: Int64

        init(_ value: [String: Any]) {
            input = TokenUsageLines.int(value["input_tokens"])
            cached = TokenUsageLines.int(value["cached_input_tokens"])
            written = TokenUsageLines.int(value["cache_write_input_tokens"])
            output = TokenUsageLines.int(value["output_tokens"])
        }

        init(input: Int64, cached: Int64, written: Int64, output: Int64) {
            (self.input, self.cached, self.written, self.output) = (input, cached, written, output)
        }

        func minus(_ other: Totals) -> Totals? {
            let difference = Totals(input: input - other.input, cached: cached - other.cached,
                                    written: written - other.written, output: output - other.output)
            return [difference.input, difference.cached, difference.written, difference.output].allSatisfy { $0 >= 0 }
                ? difference : nil
        }
    }

    private static let keys = [#""session_meta""#, #""turn_context""#, #""token_count""#].map { Array($0.utf8) }

    static func requests(in lines: [Data], carry: inout Carry) -> [TokenUsageRequest] {
        var requests: [TokenUsageRequest] = []
        for line in lines {
            guard keys.contains(where: { TokenUsageLines.contains(line, $0) }),
                  let object = TokenUsageLines.object(line),
                  let payload = object["payload"] as? [String: Any] else { continue }
            switch object["type"] as? String {
            case "session_meta":
                // A replayed parent's meta follows the rollout's own; only the first is this session.
                guard !carry.hasMeta else { continue }
                carry.hasMeta = true
                carry.session = payload["id"] as? String ?? payload["session_id"] as? String ?? ""
                carry.folder = payload["cwd"] as? String ?? ""
                carry.historyStart = (payload["subagent_history_start_ordinal"] as? NSNumber)?.intValue
            case "turn_context":
                if let model = payload["model"] as? String { carry.model = model }
            case "event_msg":
                guard payload["type"] as? String == "token_count",
                      let info = payload["info"] as? [String: Any],
                      let total = info["total_token_usage"] as? [String: Any] else { continue }
                let totals = Totals(total)
                let replayed = (object["ordinal"] as? NSNumber).map { $0.intValue < (carry.historyStart ?? 0) } ?? false
                defer { carry.totals = totals }
                guard !replayed, totals != carry.totals, let date = TokenUsageLines.date(object["timestamp"]) else {
                    continue
                }
                // A count that went back (a compacted or restarted thread) starts over from its last request.
                let last = (info["last_token_usage"] as? [String: Any]).map(Totals.init)
                guard let used = carry.totals.flatMap(totals.minus) ?? last ?? (carry.totals == nil ? totals : nil),
                      used.input + used.output > 0 else { continue }
                requests.append(TokenUsageRequest(
                    harness: .codex, date: date, model: carry.model, session: carry.session, folder: carry.folder,
                    freshInput: max(0, used.input - used.cached - used.written), cacheWrite: used.written,
                    cacheRead: used.cached, output: used.output))
            default:
                continue
            }
        }
        return requests
    }
}

/// Antigravity CLI's conversation logs (`~/.gemini/antigravity-cli/brain/<conversation>/.system_generated/logs/transcript.jsonl`):
/// each `PLANNER_RESPONSE` line, one model request with its `input_tokens` (new input, which leaves out the
/// cache), `cache_read_tokens` and `output_tokens`. The log names neither its conversation nor its folder; the
/// conversation is its folder's name. `transcript_full.jsonl` beside it and the `chunks` under it hold the same
/// requests again, so they are not read.
enum AntigravityUsageReader {
    private static let responseKey = Array(#""PLANNER_RESPONSE""#.utf8)
    private static let logTail = [".system_generated", "logs", "transcript.jsonl"]
    /// The thinking levels `agy` appends to a model id (`gemini-4-neon-high`, `claude-opus-5-5-xhigh`).
    private static let levels: Set<Substring> = ["minimal", "low", "medium", "high", "xhigh", "max"]

    /// The log of a conversation's folder under `brain`.
    static func transcript(in conversation: URL) -> URL {
        logTail.reduce(conversation) { $0.appending(path: $1) }
    }

    /// The conversation of a path below `brain`, when it is that conversation's own log.
    static func conversation(relativePath: String) -> String? {
        let names = relativePath.split(separator: "/").map(String.init)
        guard names.count == logTail.count + 1, Array(names.suffix(logTail.count)) == logTail,
              let id = names.first, !id.hasPrefix(".") else { return nil }
        return id
    }

    static func requests(in lines: [Data], conversation: String) -> [TokenUsageRequest] {
        lines.compactMap { line in
            // Most lines are steps, tool output and messages; only a response carries tokens.
            guard TokenUsageLines.contains(line, responseKey), let object = TokenUsageLines.object(line) else { return nil }
            return request(object, conversation: conversation)
        }
    }

    static func request(_ object: [String: Any], conversation: String) -> TokenUsageRequest? {
        guard object["type"] as? String == "PLANNER_RESPONSE", let model = object["model"] as? String,
              let stamp = object["created_at"] as? String, let date = TokenUsageLines.date(stamp) else { return nil }
        let input = TokenUsageLines.int(object["input_tokens"])
        let read = TokenUsageLines.int(object["cache_read_tokens"])
        let output = TokenUsageLines.int(object["output_tokens"])
        guard input + read + output > 0 else { return nil }
        // A log written again from its start repeats its steps; a step and its time count it once.
        let step = (object["step_index"] as? NSNumber)?.stringValue ?? ""
        return TokenUsageRequest(
            harness: .antigravityCLI, date: date, model: modelID(model), session: conversation, folder: "",
            freshInput: input, cacheRead: read, output: output,
            messageID: step.isEmpty ? nil : "agy:\(conversation):\(step):\(stamp)")
    }

    /// The model without the thinking level `agy` appends: `gemini-4-neon-high` → `gemini-4-neon`.
    static func modelID(_ id: String) -> String {
        guard let dash = id.lastIndex(of: "-"), levels.contains(id[id.index(after: dash)...]) else { return id }
        return String(id[..<dash])
    }
}

/// OpenCode's database (`~/.local/share/opencode/opencode.db`, a SQLite file it writes in place): each
/// assistant row of `session_message`, one model step, once its `data.time.completed` is set, with
/// `data.tokens` (`input` without the cache, `cache.read`, `cache.write`, and `output` and `reasoning`, which
/// OpenCode counts apart and the providers bill as output), `data.model.id`, and its session's
/// `session_v2.directory`. The older `message` table repeats some of those steps and is not read.
enum OpenCodeUsageReader {
    static let databaseName = "opencode.db"
    /// Rows are read again from this long before the last one read, as a row may commit a moment after a
    /// later one.
    static let overlap: UInt64 = 60_000

    /// What the last read left: the last update it read, the steps it counted within `overlap` of it (by the
    /// time each was updated), so those are not counted again, and the database's and its log's size and time
    /// then.
    struct Carry: Codable, Equatable, Sendable {
        var updated: UInt64 = 0
        var counted: [String: UInt64] = [:]
        var stamp: String?
    }

    /// The database's and its write-ahead log's size and modification time, which change with any write.
    static func stamp(database: URL) -> String {
        [database, URL(filePath: database.path(percentEncoded: false) + "-wal")].map { url in
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)) else {
                return "-"
            }
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            return "\((attributes[.size] as? NSNumber)?.uint64Value ?? 0)@\(modified)"
        }.joined(separator: "|")
    }

    /// The steps completed and updated after `since` (milliseconds) that `carry` has not counted. OpenCode may be
    /// writing the file, so it is read from a private copy (a clone on APFS) with its write-ahead log, removed at
    /// once. Nil when the copy cannot be read to its end, so nothing of it counts and it is read again.
    static func requests(database: URL, since: UInt64, carry: inout Carry) -> [TokenUsageRequest]? {
        let copy = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-opencode-usage-\(UUID().uuidString)", directoryHint: .isDirectory)
        guard (try? FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true,
                                                         attributes: [.posixPermissions: 0o700])) != nil else { return nil }
        defer { try? FileManager.default.removeItem(at: copy) }
        let file = copy.appending(path: databaseName)
        guard (try? FileManager.default.copyItem(at: database, to: file)) != nil else { return nil }
        let wal = URL(filePath: database.path(percentEncoded: false) + "-wal")
        if FileManager.default.fileExists(atPath: wal.path(percentEncoded: false)) {
            try? FileManager.default.copyItem(at: wal, to: URL(filePath: file.path(percentEncoded: false) + "-wal"))
        }
        var handle: OpaquePointer?
        guard sqlite3_open_v2(file.path(percentEncoded: false), &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            return nil
        }
        defer { sqlite3_close(handle) }
        let sql = """
            SELECT m.id, m.session_id, m.time_updated, m.data, s.directory FROM session_message m
            LEFT JOIN session_v2 s ON s.id = m.session_id
            WHERE m.type = 'assistant' AND m.time_updated > ? ORDER BY m.time_updated
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(since > overlap ? since - overlap : 0))
        func text(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
        var requests: [TokenUsageRequest] = []
        var next = carry
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW {
            let id = text(0)
            let updated = UInt64(max(0, sqlite3_column_int64(statement, 2)))
            next.updated = max(next.updated, updated)
            if next.counted[id] == nil, let object = TokenUsageLines.object(Data(text(3).utf8)),
               let request = request(object, id: id, session: text(1), folder: text(4)) {
                requests.append(request)
                next.counted[id] = updated
            }
            result = sqlite3_step(statement)
        }
        guard result == SQLITE_DONE else { return nil }
        let oldest = next.updated > overlap ? next.updated - overlap : 0
        next.counted = next.counted.filter { $0.value >= oldest }
        carry = next
        return requests
    }

    static func request(_ data: [String: Any], id: String, session: String, folder: String) -> TokenUsageRequest? {
        guard let time = data["time"] as? [String: Any], time["completed"] is NSNumber,
              let created = (time["created"] as? NSNumber)?.doubleValue,
              let tokens = data["tokens"] as? [String: Any] else { return nil }
        let cache = tokens["cache"] as? [String: Any]
        let request = TokenUsageRequest(
            harness: .openCode, date: Date(timeIntervalSince1970: created / 1000),
            model: (data["model"] as? [String: Any])?["id"] as? String ?? "", session: session, folder: folder,
            freshInput: TokenUsageLines.int(tokens["input"]), cacheWrite: TokenUsageLines.int(cache?["write"]),
            cacheRead: TokenUsageLines.int(cache?["read"]),
            output: TokenUsageLines.int(tokens["output"]) + TokenUsageLines.int(tokens["reasoning"]),
            messageID: "opencode:\(id)")
        return request.prompt + request.output > 0 ? request : nil
    }
}

/// Grok Build's log (`~/.grok/logs/unified.jsonl`, every `grok` process's): each `shell.turn.inference_done`
/// line, one model request, with its session (`sid`) and `ctx.prompt_tokens` (which include
/// `cached_prompt_tokens`) and `ctx.completion_tokens` (which include reasoning). The line does not name its
/// model: that is the session's last `model changed`, else its process's current model as the model catalog
/// last told its clients.
enum GrokUsageReader {
    static let logName = "unified.jsonl"
    private static let keys = [#""shell.turn.inference_done""#, #""model changed""#, #""current_model_id""#]
        .map { Array($0.utf8) }

    /// The models the log named before the lines being read, by session and by process.
    struct Carry: Codable, Equatable, Sendable {
        var sessions: [String: String] = [:]
        var processes: [String: String] = [:]
    }

    static func requests(in lines: [Data], carry: inout Carry) -> [TokenUsageRequest] {
        var requests: [TokenUsageRequest] = []
        for line in lines {
            guard keys.contains(where: { TokenUsageLines.contains(line, $0) }),
                  let object = TokenUsageLines.object(line), let ctx = object["ctx"] as? [String: Any] else { continue }
            let session = object["sid"] as? String ?? ""
            let process = (object["pid"] as? NSNumber)?.stringValue ?? ""
            switch object["msg"] as? String {
            case "model changed":
                if let model = ctx["model"] as? String, !session.isEmpty { carry.sessions[session] = model }
            case "shell.turn.inference_done":
                guard let stamp = object["ts"] as? String, let date = TokenUsageLines.date(stamp) else { continue }
                let prompt = TokenUsageLines.int(ctx["prompt_tokens"])
                let cached = min(TokenUsageLines.int(ctx["cached_prompt_tokens"]), prompt)
                let output = TokenUsageLines.int(ctx["completion_tokens"])
                guard prompt + output > 0 else { continue }
                let step = (ctx["loop_index"] as? NSNumber)?.stringValue ?? ""
                requests.append(TokenUsageRequest(
                    harness: .grokBuild, date: date, model: carry.sessions[session] ?? carry.processes[process] ?? "",
                    session: session, folder: "", freshInput: prompt - cached, cacheRead: cached, output: output,
                    messageID: "grok:\(session):\(stamp):\(step)"))
            default:
                if let model = ctx["current_model_id"] as? String, !process.isEmpty { carry.processes[process] = model }
            }
        }
        return requests
    }
}
