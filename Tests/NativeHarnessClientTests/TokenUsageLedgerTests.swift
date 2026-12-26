import CSQLite
import Foundation
import Observation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class TokenUsageLedgerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "token-usage-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        root = TokenUsageLedger.Roots.canonical(folder)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private var claudeRoot: URL { root.appending(path: "claude/projects", directoryHint: .isDirectory) }
    private var codexRoot: URL { root.appending(path: "codex/sessions", directoryHint: .isDirectory) }
    private var roots: TokenUsageLedger.Roots { TokenUsageLedger.Roots(claude: [claudeRoot], codex: [codexRoot]) }

    private func line(_ object: [String: Any]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]), as: UTF8.self) + "\n"
    }

    private func timestamp(_ minutesAgo: Double) -> String {
        Date().addingTimeInterval(-minutesAgo * 60).formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    }

    private func claude(_ id: String, session: String, output: Int64, read: Int64 = 100_000, write1h: Int64 = 2_000,
                        model: String = "claude-opus-5-6-20261221", minutesAgo: Double = 5) throws -> String {
        try line(["type": "assistant", "sessionId": session, "cwd": "/work/app", "requestId": "req_\(id)",
                  "timestamp": timestamp(minutesAgo),
                  "message": ["id": id, "model": model, "role": "assistant", "content": [["type": "text", "text": "ok"]],
                              "usage": ["input_tokens": 4, "cache_read_input_tokens": read,
                                        "cache_creation_input_tokens": write1h, "output_tokens": output,
                                        "cache_creation": ["ephemeral_1h_input_tokens": write1h,
                                                           "ephemeral_5m_input_tokens": 0]]]])
    }

    private func write(_ text: String, to url: URL, appending: Bool = false) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if appending, let handle = try? FileHandle(forWritingTo: url) {
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
            try handle.close()
        } else {
            try Data(text.utf8).write(to: url)
        }
    }

    private func start(_ ledger: TokenUsageLedger) async throws -> SummaryBox {
        let box = SummaryBox()
        await ledger.start { summary in Task { @MainActor in box.summaries.append(summary) } }
        try await waitUntil { !box.summaries.isEmpty }
        return box
    }

    @MainActor final class SummaryBox {
        var summaries: [TokenUsageSummary] = []
        var counted: TokenUsageAmount {
            (summaries.last?.days ?? []).reduce(into: TokenUsageAmount()) { $0.add($1.amount) }
        }
    }

    func testCountsEachResponseOnceAndReadsOnlyWhatWasWritten() async throws {
        let main = claudeRoot.appending(path: "-work-app/session-a.jsonl")
        try write(try claude("msg_1", session: "a", output: 5) + claude("msg_1", session: "a", output: 120)
                  + line(["type": "user", "sessionId": "a", "message": ["role": "user", "content": "next"]])
                  + claude("msg_2", session: "a", output: 80), to: main)
        let fork = claudeRoot.appending(path: "-work-app/session-b.jsonl")
        try write(try claude("msg_1", session: "b", output: 120) + claude("msg_2", session: "b", output: 80)
                  + claude("msg_3", session: "b", output: 40), to: fork)
        let partial = try claude("msg_4", session: "b", output: 10)
        try write(String(partial.dropLast(20)), to: fork, appending: true)

        let ledger = TokenUsageLedger(directory: root.appending(path: "usage"), roots: roots, resolve: { _ in
            TokenUsageLedger.Attribution(accounts: ["a": "jordan@example.com"], defaults: [.claudeCode: "default"])
        })
        let box = try await start(ledger)
        var counted = box.counted
        XCTAssertEqual(counted.requests, 3)
        XCTAssertEqual(counted.output, 240)
        XCTAssertEqual(counted.cacheRead, 300_000)
        XCTAssertEqual(counted.cacheWrite, 6_000)
        XCTAssertEqual(counted.kindCost[.cacheRead]!, 0.06, accuracy: 1e-9)
        XCTAssertEqual(counted.kindCost[.cacheWrite]!, 0.048, accuracy: 1e-9)
        XCTAssertEqual(counted.kindCost[.output]!, 0.0048, accuracy: 1e-9)
        let accounts = box.summaries.last?.groups[.month]?[.account] ?? [:]
        XCTAssertEqual(accounts[TokenUsageSummary.Key(harness: .claudeCode, value: "jordan@example.com")]?.requests, 2)
        XCTAssertEqual(accounts[TokenUsageSummary.Key(harness: .claudeCode, value: "default")]?.requests, 1)

        try write(String(partial.suffix(20)), to: fork, appending: true)
        await ledger.changed([fork.path])
        try await waitUntil { box.counted.requests == 4 }
        let published = box.summaries.count
        let before = await ledger.bytesRead
        await ledger.changed([fork.path, main.path])
        let after = await ledger.bytesRead
        XCTAssertEqual(after, before)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(box.summaries.count, published, "A read that counted nothing published a summary")
        counted = box.counted
        XCTAssertEqual(counted.output, 250)
        await ledger.stop()
    }

    func testClaude56PricesIncludeFastModeAndDatedIDs() throws {
        let opus = try XCTUnwrap(TokenUsagePrices.rates(model: "claude-opus-5-6-20261221", prompt: 1, fast: false,
                                                        usOnly: false))
        XCTAssertEqual(opus, TokenUsagePrices.Rates(input: 4, cacheWrite: 5, longCacheWrite: 8, cacheRead: 0.2, output: 20))
        XCTAssertEqual(TokenUsagePrices.rates(model: "claude-opus-5-6", prompt: 1, fast: true, usOnly: false),
                       opus.scaled(2))
        XCTAssertEqual(TokenUsagePrices.rates(model: "claude-sonnet-5-6", prompt: 1, fast: true, usOnly: false),
                       TokenUsagePrices.Rates(input: 2, cacheWrite: 2.5, longCacheWrite: 4, cacheRead: 0.1, output: 10))
    }

    func testGPT63AstraAndGeminiHeliumPrices() throws {
        XCTAssertEqual(TokenUsagePrices.rates(model: "gpt-6.3-astra", prompt: 272_000, fast: false, usOnly: false),
                       TokenUsagePrices.Rates(input: 8, cacheWrite: 10, longCacheWrite: 10, cacheRead: 0.4, output: 40))
        XCTAssertEqual(TokenUsagePrices.rates(model: "gpt-6.3-astra", prompt: 272_001, fast: false, usOnly: false),
                       TokenUsagePrices.Rates(input: 16, cacheWrite: 20, longCacheWrite: 20, cacheRead: 0.8, output: 60))
        let helium = AntigravityUsageReader.modelID("gemini-helium-xhigh")
        XCTAssertEqual(helium, "gemini-helium")
        XCTAssertEqual(TokenUsagePrices.rates(model: helium, prompt: 1_000_000, fast: false, usOnly: false),
                       TokenUsagePrices.Rates(input: 1.5, cacheWrite: 0, longCacheWrite: 0, cacheRead: 0.075, output: 7.5))
    }

    func testCodexCountsItsRunningTotalsLeavingOutReplayedHistory() async throws {
        func count(_ ordinal: Int, input: Int64, cached: Int64, written: Int64 = 0, output: Int64) throws -> String {
            try line(["timestamp": timestamp(3), "ordinal": ordinal, "type": "event_msg",
                      "payload": ["type": "token_count", "info": [
                          "total_token_usage": ["input_tokens": input, "cached_input_tokens": cached,
                                                "cache_write_input_tokens": written, "output_tokens": output],
                          "last_token_usage": ["input_tokens": input, "cached_input_tokens": cached,
                                               "cache_write_input_tokens": written, "output_tokens": output]]]])
        }
        let rollout = codexRoot.appending(path: "2026/11/03/rollout-2026-11-03T10-00-00-thread-1.jsonl")
        try write(try line(["timestamp": timestamp(10), "ordinal": 0, "type": "session_meta",
                            "payload": ["id": "thread-1", "cwd": "/work/app", "subagent_history_start_ordinal": 4]])
                  + line(["timestamp": timestamp(30), "ordinal": 1, "type": "session_meta",
                          "payload": ["id": "parent", "cwd": "/elsewhere"]])
                  + count(2, input: 900_000, cached: 800_000, output: 9_000)
                  + line(["timestamp": timestamp(9), "ordinal": 5, "type": "turn_context",
                          "payload": ["model": "gpt-6.2-astra", "cwd": "/work/app"]])
                  + count(6, input: 1_172_000, cached: 1_060_000, written: 2_000, output: 10_000)
                  + count(7, input: 1_172_000, cached: 1_060_000, written: 2_000, output: 10_000)
                  + line(["timestamp": timestamp(3), "ordinal": 8, "type": "turn_context",
                          "payload": ["model": "gpt-6.2-sol", "cwd": "/work/app"]])
                  + count(9, input: 1_444_001, cached: 1_320_001, written: 4_000, output: 12_000),
                  to: rollout)

        let ledger = TokenUsageLedger(directory: root.appending(path: "usage"), roots: roots, resolve: { _ in
            TokenUsageLedger.Attribution(defaults: [.codex: "jordan@example.com"])
        })
        let box = try await start(ledger)
        let counted = box.counted
        XCTAssertEqual(counted.requests, 2)
        XCTAssertEqual(counted.freshInput, 10_000 + 10_000)
        XCTAssertEqual(counted.cacheRead, 260_000 + 260_001)
        XCTAssertEqual(counted.cacheWrite, 4_000)
        XCTAssertEqual(counted.output, 1_000 + 2_000)
        let standard: Double = 10_000 * 8 + 260_000 * 0.4 + 2_000 * 10 + 1_000 * 40
        let long: Double = 10_000 * 4 + 260_001 * 0.2 + 2_000 * 5 + 2_000 * 15
        XCTAssertEqual(try XCTUnwrap(counted.cost), (standard + long) / 1e6, accuracy: 1e-9)
        let models = box.summaries.last?.groups[.month]?[.model] ?? [:]
        XCTAssertEqual(Set(models.keys.map { (key: TokenUsageSummary.Key) in key.value }),
                       ["gpt-6.2-astra", "gpt-6.2-sol"])
        await ledger.stop()
    }

    func testAntigravityCountsEachResponseOfAConversationsOwnLog() async throws {
        let brain = root.appending(path: "gemini/antigravity-cli/brain", directoryHint: .isDirectory)
        func response(_ step: Int, model: String, input: Int64, read: Int64, output: Int64,
                      minutesAgo: Double = 5) throws -> String {
            try line(["step_index": step, "source": "MODEL", "type": "PLANNER_RESPONSE", "status": "DONE",
                      "created_at": Date().addingTimeInterval(-minutesAgo * 60).formatted(Date.ISO8601FormatStyle()),
                      "model": model, "input_tokens": input, "cache_read_tokens": read, "output_tokens": output,
                      "content": "ok"])
        }
        func logs(_ conversation: String) -> URL {
            brain.appending(path: "\(conversation)/.system_generated/logs", directoryHint: .isDirectory)
        }
        let started = logs("conv-yardlet").appending(path: "transcript.jsonl")
        let text = try line(["step_index": 0, "source": "USER", "type": "USER_INPUT", "status": "DONE",
                             "created_at": "2026-12-03T04:53:17Z", "content": "go"])
            + response(1, model: "gemini-4-neon-high", input: 20_000, read: 100_000, output: 1_000)
            + response(2, model: "gemini-4-neon-xhigh", input: 2_000, read: 120_000, output: 500)
        try write(text, to: started)
        try write(text, to: logs("conv-yardlet").appending(path: "transcript_full.jsonl"))
        try write(text, to: logs("conv-yardlet").appending(path: "chunks/transcript/00000000.jsonl"))
        let other = logs("conv-other").appending(path: "transcript.jsonl")
        try write(try response(1, model: "claude-opus-5-5-high", input: 4_000, read: 50_000, output: 300)
                  + response(2, model: "gemini-4-hydrogen-tiered-high", input: 1_000, read: 0, output: 100), to: other)
        try write(try line(["/work/elsewhere": "conv-other"]),
                  to: brain.deletingLastPathComponent().appending(path: "cache/last_conversations.json"))

        let ledger = TokenUsageLedger(
            directory: root.appending(path: "usage"), roots: TokenUsageLedger.Roots(antigravity: [brain]),
            resolve: { _ in
                TokenUsageLedger.Attribution(accounts: ["conv-yardlet": "jordan@example.com"],
                                             defaults: [.antigravityCLI: "default"],
                                             folders: ["conv-yardlet": "/work/app"])
            })
        let box = try await start(ledger)
        var counted = box.counted
        XCTAssertEqual(counted.requests, 4)
        XCTAssertEqual(counted.freshInput, 27_000)
        XCTAssertEqual(counted.cacheRead, 270_000)
        XCTAssertEqual(counted.output, 1_900)
        let models = box.summaries.last?.groups[.month]?[.model] ?? [:]
        XCTAssertEqual(Set(models.keys.map(\.value)), ["gemini-4-neon", "claude-opus-5-5", "gemini-4-hydrogen-tiered"])
        let neon = try XCTUnwrap(models[TokenUsageSummary.Key(harness: .antigravityCLI, value: "gemini-4-neon")]?.cost)
        XCTAssertEqual(neon, (22_000 * 3 + 220_000 * 0.15 + 1_500 * 15) / 1e6, accuracy: 1e-9)
        XCTAssertNil(models[TokenUsageSummary.Key(harness: .antigravityCLI, value: "gemini-4-hydrogen-tiered")]?.cost)
        let folders = box.summaries.last?.groups[.month]?[.project] ?? [:]
        XCTAssertEqual(folders[TokenUsageSummary.Key(harness: nil, value: "/work/app")]?.requests, 2)
        XCTAssertEqual(folders[TokenUsageSummary.Key(harness: nil, value: "/work/elsewhere")]?.requests, 2)
        let accounts = box.summaries.last?.groups[.month]?[.account] ?? [:]
        XCTAssertEqual(accounts[TokenUsageSummary.Key(harness: .antigravityCLI, value: "jordan@example.com")]?.requests, 2)
        XCTAssertEqual(accounts[TokenUsageSummary.Key(harness: .antigravityCLI, value: "default")]?.requests, 2)

        let next = try response(3, model: "gemini-4-carbon-high", input: 1_000, read: 130_000, output: 200, minutesAgo: 1)
        let before = await ledger.bytesRead
        try write(next, to: started, appending: true)
        try write(next, to: logs("conv-yardlet").appending(path: "transcript_full.jsonl"), appending: true)
        await ledger.changed([started.path, logs("conv-yardlet").appending(path: "transcript_full.jsonl").path])
        try await waitUntil { box.counted.requests == 5 }
        let after = await ledger.bytesRead
        XCTAssertEqual(after - before, UInt64(next.utf8.count))
        try FileManager.default.removeItem(at: started)
        try write(text + next, to: started)
        await ledger.changed([started.path])
        try await Task.sleep(for: .milliseconds(100))
        counted = box.counted
        XCTAssertEqual(counted.requests, 5)
        XCTAssertEqual(counted.output, 2_100)
        await ledger.stop()
    }

    func testOpenCodeAndGrokCountTheirStepsOnce() async throws {
        let openCode = root.appending(path: "opencode", directoryHint: .isDirectory)
        let grok = root.appending(path: "grok/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: openCode, withIntermediateDirectories: true)
        let database = openCode.appending(path: "opencode.db")
        var handle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(database.path, &handle), SQLITE_OK)
        defer { sqlite3_close(handle) }
        func execute(_ sql: String) {
            XCTAssertEqual(sqlite3_exec(handle, sql, nil, nil, nil), SQLITE_OK, String(cString: sqlite3_errmsg(handle)))
        }
        let now = UInt64(Date().timeIntervalSince1970 * 1000)
        func step(_ id: String, updated: UInt64, completed: Bool, input: Int, output: Int, reasoning: Int,
                  read: Int, write: Int = 0) -> String {
            let time = completed ? #"{"created":\#(updated - 5_000),"completed":\#(updated)}"# : #"{"created":\#(updated - 5_000)}"#
            let data = #"{"time":\#(time),"model":{"id":"gpt-6.2-sol","providerID":"openai"},"tokens":{"input":\#(input),"output":\#(output),"reasoning":\#(reasoning),"cache":{"read":\#(read),"write":\#(write)}}}"#
            return "INSERT OR REPLACE INTO session_message VALUES('\(id)', 'ses_1', 'assistant', \(updated), '\(data)');"
        }
        execute("""
            CREATE TABLE session_v2(id TEXT PRIMARY KEY, directory TEXT);
            CREATE TABLE session_message(id TEXT PRIMARY KEY, session_id TEXT, type TEXT, time_updated INTEGER, data TEXT);
            INSERT INTO session_v2 VALUES('ses_1', '/work/app');
            INSERT INTO session_message VALUES('msg_0', 'ses_1', 'user', \(now - 70_000), '{}');
            \(step("msg_1", updated: now - 60_000, completed: true, input: 400, output: 6, reasoning: 26, read: 100_000))
            \(step("msg_2", updated: now - 50_000, completed: false, input: 0, output: 0, reasoning: 0, read: 0))
            """)
        let log = grok.appending(path: "unified.jsonl")
        func grokLine(_ msg: String, ctx: [String: Any], sid: String? = "sid-1", minutesAgo: Double = 3) throws -> String {
            var object: [String: Any] = ["ts": timestamp(minutesAgo), "src": "shell", "pid": 42, "lvl": "info",
                                         "msg": msg, "ctx": ctx]
            object["sid"] = sid
            return try line(object)
        }
        try write(try grokLine("model catalog: notifying clients", ctx: ["current_model_id": "grok-4.5"], sid: nil)
                  + grokLine("model changed", ctx: ["model": "grok-4.6"])
                  + grokLine("shell.turn.inference_done", ctx: ["prompt_tokens": 47_613, "cached_prompt_tokens": 34_688,
                                                                "completion_tokens": 386, "reasoning_tokens": 383,
                                                                "loop_index": 0])
                  + grokLine("shell.turn.inference_done", ctx: ["prompt_tokens": 1_000, "cached_prompt_tokens": 0,
                                                                "completion_tokens": 10, "loop_index": 0], sid: "sid-2"),
                  to: log)

        let ledger = TokenUsageLedger(directory: root.appending(path: "usage"),
                                      roots: TokenUsageLedger.Roots(openCode: [openCode], grok: [grok]),
                                      resolve: { _ in TokenUsageLedger.Attribution(folders: ["sid-1": "/work/grok"]) })
        let box = try await start(ledger)
        var models = box.summaries.last?.groups[.month]?[.model] ?? [:]
        var sol = try XCTUnwrap(models[TokenUsageSummary.Key(harness: .openCode, value: "gpt-6.2-sol")])
        XCTAssertEqual(sol.requests, 1)
        XCTAssertEqual(sol.output, 32)
        XCTAssertEqual(sol.cacheRead, 100_000)
        XCTAssertEqual(try XCTUnwrap(sol.cost), (400 * 2 + 100_000 * 0.1 + 32 * 10) / 1e6, accuracy: 1e-12)
        let grok46 = try XCTUnwrap(models[TokenUsageSummary.Key(harness: .grokBuild, value: "grok-4.6")])
        XCTAssertEqual(grok46.freshInput, 12_925)
        XCTAssertEqual(grok46.cacheRead, 34_688)
        XCTAssertEqual(grok46.output, 386)
        XCTAssertNil(grok46.cost)
        XCTAssertEqual(models[TokenUsageSummary.Key(harness: .grokBuild, value: "grok-4.5")]?.requests, 1)
        let folders = box.summaries.last?.groups[.month]?[.project] ?? [:]
        XCTAssertEqual(folders[TokenUsageSummary.Key(harness: nil, value: "/work/app")]?.requests, 1)
        XCTAssertEqual(folders[TokenUsageSummary.Key(harness: nil, value: "/work/grok")]?.requests, 1)

        execute(step("msg_2", updated: now - 1_000, completed: true, input: 500, output: 100, reasoning: 0, read: 110_000))
        await ledger.changed([database.path])
        try await waitUntil { (box.summaries.last?.groups[.month]?[.model]?[TokenUsageSummary.Key(harness: .openCode, value: "gpt-6.2-sol")]?.requests ?? 0) == 2 }
        await ledger.changed([database.path + "-wal", database.path])
        try await Task.sleep(for: .milliseconds(100))
        models = box.summaries.last?.groups[.month]?[.model] ?? [:]
        sol = try XCTUnwrap(models[TokenUsageSummary.Key(harness: .openCode, value: "gpt-6.2-sol")])
        XCTAssertEqual(sol.requests, 2)
        XCTAssertEqual(sol.output, 132)
        let opened = await ledger.databaseReads
        await ledger.scanAll()
        let reopened = await ledger.databaseReads
        XCTAssertEqual(reopened, opened)

        try write(try grokLine("shell.turn.inference_done", ctx: ["prompt_tokens": 2_000, "cached_prompt_tokens": 1_500,
                                                                  "completion_tokens": 40, "loop_index": 1], minutesAgo: 1),
                  to: log, appending: true)
        await ledger.changed([log.path])
        try await waitUntil {
            (box.summaries.last?.groups[.month]?[.model]?[TokenUsageSummary.Key(harness: .grokBuild, value: "grok-4.6")]?.requests ?? 0) == 2
        }
        await ledger.stop()

        let later = Date().addingTimeInterval(21 * 86_400)
        let resumed = TokenUsageLedger(directory: root.appending(path: "usage"),
                                       roots: TokenUsageLedger.Roots(openCode: [openCode], grok: [grok]),
                                       now: { later })
        execute("INSERT INTO session_message VALUES('msg_3', 'ses_1', 'user', \(now), '{}');")
        let resumedBox = try await start(resumed)
        let total = resumedBox.summaries.last?.days.reduce(into: TokenUsageAmount()) { $0.add($1.amount) } ?? TokenUsageAmount()
        XCTAssertEqual(total.requests, 2 + 3, "Two OpenCode steps and three Grok requests, none twice")
        await resumed.stop()
    }

    func testWhereItWentBarsKeepOneAxis() {
        func row(_ id: String, tokens: Int64, cost: Double?) -> TokenUsageRow {
            var amount = TokenUsageAmount(output: tokens, requests: 1)
            if let cost { amount.kindCost = [.output: cost] }
            return TokenUsageRow(id: id, title: id, detail: nil, harness: nil, amount: amount)
        }
        let priced = [row("opus", tokens: 1_000_000, cost: 13_800), row("sol", tokens: 500_000, cost: 6_900)]
        let grok = row("grok", tokens: 2_900_000, cost: nil)
        let bars = TokenUsageBreakdownBars(priced + [grok])
        XCTAssertEqual(bars.share(priced[0]), 1)
        XCTAssertEqual(bars.share(priced[1])!, 0.5, accuracy: 1e-9)
        XCTAssertNil(bars.share(grok))
        let unpriced = TokenUsageBreakdownBars([grok, row("free", tokens: 1_450_000, cost: nil)])
        XCTAssertEqual(unpriced.share(grok), 1)
    }

    @MainActor final class Answers {
        var attribution: TokenUsageLedger.Attribution
        var asked = 0

        init(_ attribution: TokenUsageLedger.Attribution) {
            self.attribution = attribution
        }

        func answer(_ sessions: Set<String>) -> TokenUsageLedger.Attribution {
            asked += 1
            return attribution
        }
    }

    func testCountsTheTurnsOfSchedulesRunsForTheirSchedules() async throws {
        func ago(_ minutes: Double) -> Date { Date().addingTimeInterval(-minutes * 60) }
        let schedule = UUID()
        let answers = Answers(TokenUsageLedger.Attribution(scheduledTurns: [
            "a": [ScheduledTurn(scheduleID: schedule, start: ago(20), end: ago(10))]]))
        let main = claudeRoot.appending(path: "-work-app/session-a.jsonl")
        let other = claudeRoot.appending(path: "-work-app/session-b.jsonl")
        try write(try claude("msg_before", session: "a", output: 1, minutesAgo: 30)
                  + claude("msg_run_1", session: "a", output: 20, minutesAgo: 18)
                  + claude("msg_run_2", session: "a", output: 30, minutesAgo: 12)
                  + claude("msg_after", session: "a", output: 4_000, minutesAgo: 5), to: main)
        try write(try claude("msg_other", session: "b", output: 500, minutesAgo: 15), to: other)
        let directory = root.appending(path: "usage")
        let ledger = TokenUsageLedger(directory: directory, roots: roots, resolve: { await answers.answer($0) })
        let box = try await start(ledger)
        func scheduled() -> TokenUsageAmount? { box.summaries.last?.schedules[.week]?[schedule.uuidString] }

        XCTAssertEqual(scheduled()?.requests, 2)
        XCTAssertEqual(scheduled()?.output, 50)
        XCTAssertEqual(box.summaries.last?.schedules[.week]?.count, 1)
        XCTAssertEqual(box.counted.requests, 5, "They count everywhere else as before")
        XCTAssertEqual(try XCTUnwrap(scheduled()?.cost), (50 * 20 + 200_000 * 0.2 + 4_000 * 8 + 8 * 4) / 1e6, accuracy: 1e-9)
        XCTAssertEqual(answers.asked, 1)
        try write(try claude("msg_other_2", session: "b", output: 1, minutesAgo: 4), to: other, appending: true)
        await ledger.changed([other.path])
        try await waitUntil { box.counted.requests == 6 }
        XCTAssertEqual(answers.asked, 1, "Nothing changed, so nothing was asked")

        answers.attribution.scheduledTurns["a"]?.append(ScheduledTurn(scheduleID: schedule, start: ago(3), end: nil))
        await ledger.scheduledTurnsChanged()
        try write(try claude("msg_run_3", session: "a", output: 7, minutesAgo: 2), to: main, appending: true)
        await ledger.changed([main.path])
        try await waitUntil { scheduled()?.requests == 3 }
        XCTAssertEqual(answers.asked, 2)

        answers.attribution.scheduledTurns["a"] = [ScheduledTurn(scheduleID: schedule, start: ago(20), end: ago(10)),
                                                   ScheduledTurn(scheduleID: schedule, start: ago(3), end: ago(1))]
        await ledger.scheduledTurnsChanged()
        try write(try claude("msg_after_2", session: "a", output: 9, minutesAgo: 0), to: main, appending: true)
        await ledger.changed([main.path])
        try await waitUntil { box.counted.requests == 8 }
        XCTAssertEqual(scheduled()?.requests, 3)
        XCTAssertEqual(scheduled()?.output, 57)
        XCTAssertEqual(answers.asked, 3)
        await ledger.stop()

        let reopened = TokenUsageLedger(directory: directory, roots: roots)
        let again = try await start(reopened)
        XCTAssertEqual(again.summaries.last?.schedules[.week]?[schedule.uuidString]?.output, 57)
        await reopened.stop()
    }

    func testALongHistoryCostsOnlyWhatChanged() async throws {
        var files: [URL] = []
        for file in 0..<400 {
            let url = claudeRoot.appending(path: "-work-app-\(file % 20)/session-\(file).jsonl")
            var text = ""
            for response in 0..<150 {
                text += try claude("msg_\(file)_\(response)", session: "s\(file)", output: 50,
                                   minutesAgo: Double(60 * 24 * (response % 20)) + 30)
            }
            try write(text, to: url)
            files.append(url)
        }
        let center = TokenUsageCenter(directory: root.appending(path: "usage"))
        let started = ContinuousClock.now
        center.setEnabled(true, roots: roots)
        try await waitUntil(timeout: .seconds(120)) { center.summary != nil }
        print("[token-usage] read 60,000 responses in \(ContinuousClock.now - started)")
        XCTAssertEqual(center.summary?.days.reduce(0) { $0 + $1.amount.requests }, 60_000)
        XCTAssertEqual(center.publications, 1)
        let ledger = try XCTUnwrap(center.ledger)
        let backfill = await ledger.bytesRead

        func counted() -> Int { center.summary?.days.reduce(0) { $0 + $1.amount.requests } ?? 0 }
        let before = counted()
        let counts = Invalidations { _ = center.summary }
        let switchOnly = Invalidations { _ = center.isEnabled }
        for step in 0..<5 {
            let added = try claude("msg_new_\(step)", session: "s7", output: 50, minutesAgo: 0)
            try write(added, to: files[7], appending: true)
            let before = await ledger.bytesRead
            await ledger.changed([files[7].path])
            let read = await ledger.bytesRead - before
            XCTAssertEqual(read, UInt64(added.utf8.count), "A new line read more than itself")
            try await waitUntil { center.publications == 2 + step }
        }
        try write(try line(["type": "user", "sessionId": "s7", "message": ["role": "user", "content": "thanks"]]),
                  to: files[7], appending: true)
        await ledger.changed([files[7].path])
        try await Task.sleep(for: .milliseconds(200))
        counts.stop(); switchOnly.stop()
        print("[token-usage] backfill \(backfill) bytes; publications \(center.publications), invalidations \(counts.count)")
        XCTAssertEqual(center.publications, 6)
        XCTAssertEqual(counts.count, 5)
        XCTAssertEqual(switchOnly.count, 0)
        XCTAssertEqual(counted(), before + 5)

        center.setEnabled(false, roots: roots)
        XCTAssertNil(center.summary)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "usage").path))
    }

    @MainActor final class ReleaseLog {
        var onMain: [Bool] = []
    }

    func testSummaryDeduplicationAndOffMainRelease() async throws {
        let file = claudeRoot.appending(path: "-work-app/session-dedupe.jsonl")
        try write(try claude("msg_1", session: "dedupe", output: 10), to: file)

        let rawLedger = TokenUsageLedger(directory: root.appending(path: "usage-raw"), roots: roots)
        let box = try await start(rawLedger)
        XCTAssertEqual(box.summaries.count, 1)
        await rawLedger.republish()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(box.summaries.count, 1, "Unchanged republish should be deduplicated inside TokenUsageLedger")
        await rawLedger.stop()

        let center = TokenUsageCenter(directory: root.appending(path: "usage-center"))
        let releases = ReleaseLog()
        let defaultRelease = center.releaseSummaryOffMain
        center.releaseSummaryOffMain = { work in
            defaultRelease {
                let onMain = Thread.isMainThread
                work()
                Task { @MainActor in releases.onMain.append(onMain) }
            }
        }
        center.setEnabled(true, roots: roots)
        try await waitUntil { center.publications == 1 }
        let ledger = try XCTUnwrap(center.ledger)

        await ledger.republish()
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(center.publications, 1)
        XCTAssertEqual(releases.onMain.count, 0)

        try write(try claude("msg_2", session: "dedupe", output: 20, minutesAgo: 1), to: file, appending: true)
        await ledger.changed([file.path])
        try await waitUntil { center.publications == 2 }
        try await waitUntil { releases.onMain.count == 1 }
        XCTAssertEqual(center.summary?.days.reduce(0) { $0 + $1.amount.requests }, 2)
        XCTAssertEqual(releases.onMain, [false])

        let now = Date()
        func largeSummary(extraRequests: Int, updatedAt: Date) -> TokenUsageSummary {
            var tasks: [TokenUsageSummary.Key: TokenUsageAmount] = [:]
            tasks.reserveCapacity(4_000)
            for index in 0..<4_000 {
                let key = TokenUsageSummary.Key(harness: .claudeCode, value: "session-\(index)",
                                                folder: "/work/project-\(index % 50)/workspace")
                var amount = TokenUsageAmount(freshInput: 100, cacheWrite: 20, cacheRead: 1_000,
                                              output: 50 + Int64(index == 0 ? extraRequests : 0),
                                              requests: 1 + (index == 0 ? extraRequests : 0))
                amount.kindCost = [.freshInput: 0.0004, .cacheRead: 0.0002, .output: 0.001]
                tasks[key] = amount
            }
            let day = TokenUsageDay(start: Calendar.current.startOfDay(for: now),
                                    amount: TokenUsageAmount(output: Int64(extraRequests), requests: 4_000 + extraRequests))
            return TokenUsageSummary(days: [day], groups: [.month: [.task: tasks]], updatedAt: updatedAt)
        }

        center.receive(largeSummary(extraRequests: 0, updatedAt: now))
        XCTAssertEqual(center.publications, 3)
        try await waitUntil { releases.onMain.count == 2 }
        XCTAssertEqual(releases.onMain, [false, false])

        center.receive(largeSummary(extraRequests: 0, updatedAt: now.addingTimeInterval(30)))
        XCTAssertEqual(center.publications, 3)
        try await waitUntil { releases.onMain.count == 3 }
        XCTAssertEqual(releases.onMain, [false, false, false])

        let updated = largeSummary(extraRequests: 1, updatedAt: now.addingTimeInterval(60))
        center.receive(updated)
        XCTAssertEqual(center.publications, 4)
        XCTAssertEqual(center.summary, updated)
        try await waitUntil { releases.onMain.count == 4 }
        XCTAssertEqual(releases.onMain, [false, false, false, false])

        center.setEnabled(false, roots: roots)
        XCTAssertNil(center.summary)
        try await waitUntil { releases.onMain.count == 5 }
        XCTAssertEqual(releases.onMain, [false, false, false, false, false])

        center.receive(largeSummary(extraRequests: 2, updatedAt: now.addingTimeInterval(90)))
        XCTAssertEqual(center.publications, 4)
        XCTAssertNil(center.summary)
        try await waitUntil { releases.onMain.count == 6 }
        XCTAssertEqual(releases.onMain, [false, false, false, false, false, false])
    }
}
