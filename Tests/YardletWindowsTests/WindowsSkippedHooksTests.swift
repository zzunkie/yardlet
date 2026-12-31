import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsSkippedHooksTests: XCTestCase {
    private var folder = URL(filePath: "C:/")
    private var toldNotices: ToldNotices!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "hooks-\(Foundation.UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        toldNotices = ToldNotices(defaults: WindowsPreferences.open(
            in: folder, movingFrom: UserDefaults(suiteName: "empty-\(Foundation.UUID().uuidString)")!)!)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testOnlyEnabledHooksNobodyReviewedCount() {
        XCTAssertNil(CodexSkippedHooks(nil))
        XCTAssertNil(CodexSkippedHooks(.object(["data": .array([])])))
        XCTAssertNil(CodexSkippedHooks(Self.list([
            Self.hook("a", "trusted"), Self.hook("b", "managed"), Self.hook("c", "untrusted", enabled: false), Self.hook("d", "later")
        ])))
        let skipped = CodexSkippedHooks(Self.list([
            Self.hook("a", "trusted"), Self.hook("b", "untrusted"), Self.hook("c", "modified"), Self.hook("b", "untrusted")
        ]))
        XCTAssertEqual(skipped?.count, 2)
    }

    func testTheSameHooksHaveTheSameMark() {
        let first = CodexSkippedHooks(Self.list([Self.hook("a", "untrusted"), Self.hook("b", "untrusted")]))
        let turned = CodexSkippedHooks(Self.list([Self.hook("b", "modified"), Self.hook("a", "untrusted")]))
        let changed = CodexSkippedHooks(Self.list([Self.hook("a", "untrusted"), Self.hook("b", "untrusted", hash: "new")]))
        XCTAssertEqual(first?.mark, turned?.mark)
        XCTAssertNotEqual(first?.mark, changed?.mark)
    }

    func testToldNoticesAreKeptForEachTaskAndLimited() {
        let task = Foundation.UUID()
        XCTAssertNil(toldNotices.state(of: .skippedHooks, for: task))
        toldNotices.note("one", of: .skippedHooks, for: task)
        toldNotices.note("two", of: .skippedHooks, for: task)
        XCTAssertEqual(ToldNotices(defaults: toldNotices.defaults).state(of: .skippedHooks, for: task), "two")
        XCTAssertNil(toldNotices.state(of: .untrustedFolder, for: task))
        XCTAssertNil(toldNotices.state(of: .skippedHooks, for: Foundation.UUID()))
        for _ in 0..<ToldNotices.limit { toldNotices.note("", of: .untrustedFolder, for: Foundation.UUID()) }
        XCTAssertNil(toldNotices.state(of: .skippedHooks, for: task))
        XCTAssertEqual(toldNotices.defaults.stringArray(forKey: ToldNotices.key)?.count, ToldNotices.limit)
    }

    func testATaskIsToldOnceUntilTheHooksChange() async throws {
        let task = Foundation.UUID()
        let hooks = Self.list([Self.hook("a", "untrusted"), Self.hook("b", "modified")])
        let server = HookedCodex(hooks: hooks)
        let first = try await turn(server, task)
        XCTAssertEqual(first, [L10n.format("Codex skips %lld hooks that haven't been reviewed.", Int64(2))])
        let folders = await server.askedFolders
        XCTAssertEqual(folders, [[#"C:\work"#]])

        let again = try await turn(HookedCodex(hooks: hooks), task, tells: false)
        XCTAssertEqual(again, [])
        let elsewhere = try await turn(HookedCodex(hooks: hooks), Foundation.UUID())
        XCTAssertEqual(elsewhere.count, 1)
        let changed = try await turn(HookedCodex(hooks: Self.list([Self.hook("a", "untrusted")])), task)
        XCTAssertEqual(changed, [L10n.string("Codex skips a hook that hasn't been reviewed.")])
    }

    func testASecondMessageDoesNotAskAgain() async throws {
        let server = HookedCodex(hooks: Self.list([Self.hook("a", "untrusted")]))
        _ = try await turn(server, Foundation.UUID(), messages: 2)
        let asked = await server.askedFolders
        XCTAssertEqual(asked.count, 1)
    }

    func testAnOlderCodexSaysNothing() async throws {
        let told = try await turn(HookedCodex(hooks: nil), Foundation.UUID(), tells: false)
        XCTAssertEqual(told, [])
    }

    func testAnAnswerThatNeverComesHoldsNoMessageBack() async throws {
        let server = HookedCodex(hooks: Self.list([]), answers: false)
        let adapter = codex(server)
        let handle = try await adapter.createSession(request(Foundation.UUID()))
        try await adapter.send("Build it", to: handle)
        try await adapter.send("Test it", to: handle)
        try await waitUntil { await server.askedFolders.count == 1 }
        let turns = await server.turns
        XCTAssertEqual(turns, 2)
        await server.answer()
        await adapter.close(handle)
    }

    func testASideChatIsNotAsked() async throws {
        let server = HookedCodex(hooks: Self.list([Self.hook("a", "untrusted")]))
        let adapter = codex(server)
        let task = Foundation.UUID()
        let keepsNone = await adapter.keepNoHistory(for: task)
        XCTAssertTrue(keepsNone)
        let handle = try await adapter.createSession(request(task))
        try await adapter.send("Build it", to: handle)
        try await Task.sleep(for: .milliseconds(200))
        let asked = await server.askedFolders
        XCTAssertEqual(asked, [])
        await adapter.close(handle)
    }

    private func codex(_ server: HookedCodex) -> CodexAdapter {
        CodexAdapter(executableURL: URL(filePath: #"C:\none\codex.exe"#), transport: server, saysSkippedHooks: true,
                     toldNotices: toldNotices)
    }

    private func request(_ task: UUID) -> CreateHarnessSessionRequest {
        CreateHarnessSessionRequest(localSessionID: task, workspaceURL: URL(filePath: #"C:\work"#), initialPrompt: nil)
    }

    func testAnAnswerAfterTheTurnIsToldInTheNextOneAndNotAgain() async throws {
        let task = Foundation.UUID()
        let hooks = Self.list([Self.hook("a", "untrusted")])
        let server = HookedCodex(hooks: hooks, answers: false)
        let adapter = codex(server)
        let handle = try await adapter.createSession(request(task))
        await server.startTurn()
        try await waitUntil { try await adapter.presentationState(for: handle).activeTurnID != nil }
        try await adapter.send("Build it", to: handle)
        try await waitUntil { await server.askedFolders.count == 1 }
        await server.endTurn()
        try await waitUntil { try await adapter.presentationState(for: handle).activeTurnID == nil }
        await server.answer()
        try await waitUntil { try await adapter.presentationState(for: handle).pendingNotices.count == 1 }
        XCTAssertNil(toldNotices.state(of: .skippedHooks, for: task))
        await server.startTurn("turn-2")
        try await waitUntil { try await adapter.presentationState(for: handle).activeTurnID == "turn-2" }
        let shown = try await notices(of: adapter, handle)
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(toldNotices.state(of: .skippedHooks, for: task), CodexSkippedHooks(hooks)?.mark)
        await adapter.close(handle)
        let again = try await turn(HookedCodex(hooks: hooks), task, tells: false)
        XCTAssertEqual(again, [])
    }

    private func notices(of adapter: CodexAdapter, _ handle: HarnessSessionHandle) async throws -> [String] {
        let items = try await adapter.presentationState(for: handle).thread?.turns.last?.items ?? []
        return items.compactMap { if case let .notice(notice) = $0.content { notice.message } else { nil } }
    }

    private func turn(_ server: HookedCodex, _ task: UUID, messages: Int = 1, tells: Bool = true) async throws -> [String] {
        let adapter = codex(server)
        let handle = try await adapter.createSession(request(task))
        await server.startTurn()
        try await waitUntil { try await adapter.presentationState(for: handle).activeTurnID != nil }
        for _ in 0..<messages { try await adapter.send("Build it", to: handle) }
        try await waitUntil { await server.answered == 1 }
        if tells {
            try await waitUntil { try await !notices(of: adapter, handle).isEmpty }
        } else {
            try await Task.sleep(for: .milliseconds(200))
        }
        let told = try await notices(of: adapter, handle)
        await adapter.close(handle)
        return told
    }

    private static func hook(_ key: String, _ trust: String, enabled: Bool = true, hash: String = "h") -> JSONValue {
        .object(["key": .string(key), "trustStatus": .string(trust), "enabled": .bool(enabled), "currentHash": .string(hash)])
    }

    private static func list(_ hooks: [JSONValue]) -> JSONValue {
        .object(["data": .array([.object(["cwd": .string(#"C:\work"#), "hooks": .array(hooks)])])])
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out")
    }
}

private actor HookedCodex: CodexTransport {
    private let frames = AsyncStream<CodexRawFrame>.makeStream()
    private let hooks: JSONValue?
    private let answers: Bool
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private(set) var askedFolders: [[String]] = []
    private(set) var answered = 0
    private(set) var turns = 0

    init(hooks: JSONValue?, answers: Bool = true) {
        self.hooks = hooks
        self.answers = answers
    }

    func start() async throws {}

    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage {
        var result: JSONValue = .object([
            "platformOs": .string("windows"), "thread": .object(["id": .string("thread-1")]),
            "turn": .object(["id": .string("turn-1")])
        ])
        if request.method == "turn/start" { turns += 1 }
        if request.method == "hooks/list" {
            askedFolders.append(request.params["cwds"]?.arrayValue?.compactMap(\.stringValue) ?? [])
            if !answers { await withCheckedContinuation { waiting.append($0) } }
            answered += 1
            guard let hooks else { throw HarnessAdapterError.invalidProviderEvent("Method not found") }
            result = hooks
        }
        return CodexRPCIncomingMessage(id: request.id, method: nil, params: nil, result: result, error: nil, emittedAtMs: nil)
    }

    func answer() {
        for one in waiting { one.resume() }
        waiting = []
    }

    func startTurn(_ id: String = "turn-1") { say("turn/started", id, "inProgress") }

    func endTurn(_ id: String = "turn-1") { say("turn/completed", id, "completed") }

    private func say(_ method: String, _ id: String, _ status: String) {
        let turn: JSONValue = .object(["id": .string(id), "status": .string(status), "items": .array([])])
        frames.continuation.yield(CodexRawFrame(message: CodexRPCIncomingMessage(
            id: nil, method: method, params: .object(["threadId": .string("thread-1"), "turn": turn]), result: nil,
            error: nil, emittedAtMs: nil), data: Data("{}".utf8)))
    }

    func sendResponse(_ response: CodexRPCResponse) async throws {}

    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws {}

    func notifications() async -> AsyncStream<CodexRawFrame> { frames.stream }

    func stop() async { frames.continuation.finish() }
}
