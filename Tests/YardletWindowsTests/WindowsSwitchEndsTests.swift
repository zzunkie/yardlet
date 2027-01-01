import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsSwitchEndsTests: XCTestCase {
    private let handed = YardletContextEnvelope(source: HarnessSwitchContext.source, sections: [
        .init(id: "handoff", title: "Earlier", body: "Fixed calc.py")]).text

    private func routed(_ server: ScriptedCodex) -> YHPCodexCompatibilityAdapter {
        YHPCodexCompatibilityAdapter(
            adapter: CodexAdapter(executableURL: URL(filePath: #"C:\none\codex.exe"#), transport: server, namesNewThreads: true),
            manifest: HarnessProtocolCompatibilityManifest.codex())
    }

    func testAThreadThatTakesATaskOverGetsTheTasksNameWithoutAskingForOne() async throws {
        for title in ["계산기", nil] {
            let server = ScriptedCodex()
            let adapter = routed(server)
            let handle = try await adapter.createSession(CreateHarnessSessionRequest(
                localSessionID: UUID(), workspaceURL: URL(filePath: #"C:\work"#), initialPrompt: nil, title: title))
            try await adapter.submit(CodexComposerDraft(inputs: [.text(handed), .text("이어서 해 주세요")]), submission: .start, to: handle)
            if title != nil { try await waitUntil { await server.asked("thread/name/set").count == 1 } }
            try await Task.sleep(for: .milliseconds(50))
            let names = await server.asked("thread/name/set").map { $0.params["name"]?.stringValue }
            XCTAssertEqual(names, title.map { [$0] } ?? [])
            let turns = await server.asked("turn/start").count
            XCTAssertEqual(turns, 1)
        }
    }

    func testOnlyAHandedRecordIsLeftOutOfTheQuestionForAName() {
        XCTAssertNil(CodexThreadTitle.request(from: [.text(handed), .text("Go on")]))
        let back = YardletContextEnvelope(source: HarnessSwitchContext.deltaSource, sections: [
            .init(id: "handoff", title: "Meanwhile", body: "Nothing")]).text
        XCTAssertNil(CodexThreadTitle.request(from: [.text(back + "\n\nGo on")]))
        XCTAssertEqual(CodexThreadTitle.request(from: [.text("Go on")]), "Go on")
    }

    func testAThreadThatWasNeverSavedCountsAsNotDelivered() async {
        for (message, verdict) in [("no rollout found for thread id thread-1", SwitchDeliveryVerdict.notDelivered),
                                   ("thread not loaded: thread-1", .notDelivered),
                                   ("thread thread-1 is not materialized yet; includeTurns is unavailable before first user message",
                                    .notDelivered), ("the disk is full", .uncertain)] {
            let server = ScriptedCodex()
            await server.refuse("thread/read", saying: message)
            let found = await SwitchDeliveryProbe(codex: routed(server), antigravity: AntigravityConversationStore(
                root: FileManager.default.temporaryDirectory)).verdict(of: sent, sessionID: "thread-1")
            XCTAssertEqual(found, verdict, message)
        }
    }

    func testAJournalKeepsTheWholeMessageAndReadsOlderOnes() throws {
        let message = CodexComposerDraft(inputs: [.text("Look"), .localImage(URL(filePath: #"C:\work\plan.png"#), detail: .auto)])
        var whole = sent
        whole.message = message
        XCTAssertEqual(try JSONDecoder().decode(PendingSwitchSend.self, from: JSONEncoder().encode(whole)).written, message)
        let older = try JSONDecoder().decode(PendingSwitchSend.self, from: JSONEncoder().encode(sent))
        XCTAssertNil(older.message)
        XCTAssertEqual(older.written, CodexComposerDraft("Use plan A"))
    }

    func testAnAdapterTellsWhetherItsProgramHasEnded() async throws {
        let server = ScriptedCodex()
        let adapter = routed(server)
        _ = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: #"C:\work"#), initialPrompt: nil))
        let before = await adapter.programHasEnded
        XCTAssertFalse(before)
        await server.end()
        try await waitUntil { await adapter.programHasEnded }
    }

    private var sent: PendingSwitchSend {
        PendingSwitchSend(
            targetHarness: .codex, targetProviderSessionID: "thread-1",
            targetStorageLocation: TaskStorageLocation(scope: .native, connection: nil,
                                                       runtimeExecutableURL: URL(filePath: #"C:\none\codex.exe"#),
                                                       workspaceURL: URL(filePath: #"C:\work"#)),
            clientMessageUUID: UUID().uuidString.lowercased(), promptFingerprint: "x", startedAt: Date(),
            receivedFirstReply: false, messageText: "Use plan A")
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<2_000 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Nothing happened in twenty seconds")
    }
}

private actor ScriptedCodex: CodexTransport {
    private let frames = AsyncStream<CodexRawFrame>.makeStream()
    private var requests: [CodexRPCRequest] = []
    private var refusals: [String: String] = [:]

    func asked(_ method: String) -> [CodexRPCRequest] { requests.filter { $0.method == method } }

    func refuse(_ method: String, saying message: String) { refusals[method] = message }

    func end() { frames.continuation.finish() }

    func start() async throws {}

    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage {
        requests.append(request)
        if let message = refusals[request.method] {
            throw CodexRPCRequestFailure(requestID: 1, payload: .object(["code": .integer(-32600), "message": .string(message)]))
        }
        return CodexRPCIncomingMessage(id: request.id, method: nil, params: nil, result: .object([
            "platformOs": .string("windows"), "thread": .object(["id": .string("thread-1")]),
            "turn": .object(["id": .string("turn-1")]), "data": .array([])
        ]), error: nil, emittedAtMs: nil)
    }

    func sendResponse(_ response: CodexRPCResponse) async throws {}
    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws {}
    func notifications() async -> AsyncStream<CodexRawFrame> { frames.stream }
    func ending() async -> HarnessAdapterError? { nil }
    func stop() async { end() }
}
