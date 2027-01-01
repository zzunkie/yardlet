import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsEndedAgentTests: XCTestCase {
    private let ending = HarnessAdapterError.ending(code: 3, printed: "Starting\nError: no model\nbye")
    private let told = HarnessAdapterError.processExited(code: 3, message: "Starting\nError: no model\nbye").localizedDescription

    func testAnACPAgentThatEndsDuringATurnTellsItsReason() async throws {
        for ending in [ending, nil] {
            let agent = EndingAgent()
            let adapter = ACPAdapter(kind: .openCode, executableURL: URL(filePath: #"C:\none\opencode.exe"#), transportFactory: { agent })
            let words = try await errors(of: adapter) { await agent.die(ending) }
            XCTAssertEqual(words, [ending == nil ? connectionEnded(.openCode) : told])
        }
    }

    func testMuseThatEndsDuringATurnTellsItsReason() async throws {
        for ending in [ending, nil] {
            let agent = EndingAgent()
            let adapter = MuseAdapter(executableURL: URL(filePath: #"C:\none\muse.exe"#), transport: agent)
            let words = try await errors(of: adapter) { await agent.die(ending) }
            XCTAssertEqual(words, [ending == nil ? connectionEnded(.museCode) : told])
        }
    }

    func testPiThatEndsDuringATurnTellsItsReason() async throws {
        for ending in [ending, nil] {
            let agent = EndingPi()
            let adapter = PiRPCAdapter(kind: .pi, executableURL: URL(filePath: #"C:\none\pi.exe"#), transportFactory: { _ in agent })
            let words = try await errors(of: adapter) { await agent.die(ending) }
            XCTAssertEqual(words, [ending == nil ? connectionEnded(.pi) : told])
        }
    }

    func testCodexThatEndsDuringATurnTellsItsReasonOnOneCard() async throws {
        for ending in [ending, nil] {
            let server = EndingCodex()
            let adapter = CodexAdapter(executableURL: URL(filePath: #"C:\none\codex.exe"#), transport: server)
            let handle = try await adapter.createSession(request)
            let payloads = await collected(adapter, handle)
            await server.startTurn()
            try await waitUntil { try await adapter.presentationState(for: handle).activeTurnID != nil }
            await server.die(ending)
            let words = errors(in: await payloads.value)
            XCTAssertEqual(words, [ending == nil ? connectionEnded(.codex) : told])
            let state = try await adapter.presentationState(for: handle)
            XCTAssertEqual(CodexTurnErrorPresentation(state.thread?.turns.last?.error)?.text, words.first)
            XCTAssertNil(TaskErrorNotice.message(words.first, harness: .codex, entries: [TranscriptEntry(content: .user(text: "Build it"))],
                                                 codexTaskState: state))
        }
    }

    func testCursorsFinishedAnswerStaysFinishedWhateverItsProgramEndsWith() {
        func words(_ status: Int32, _ printed: String, _ reachedResult: Bool) -> String? {
            StructuredHeadlessAdapter.failure(status: status, printed: printed, reachedResult: reachedResult)
        }
        XCTAssertNil(words(1, "Error: late", true))
        XCTAssertNil(words(0, "", true))
        XCTAssertEqual(words(1, "Error: early", false), HarnessAdapterError.processExited(code: 1, message: "Error: early").localizedDescription)
        XCTAssertEqual(words(0, "", false), L10n.string("Harness process exited without a terminal result"))
        XCTAssertEqual(words(0, "Error: early", false), "Error: early")
        XCTAssertEqual(words(0, "a warning", false), L10n.string("Harness process exited without a terminal result"))
        XCTAssertEqual(words(4, "", false), L10n.format("Harness process exited (%@)", "4"))
    }

    func testATaskThatIsClosedDuringATurnTellsNoReason() async throws {
        let agent = EndingAgent(), pi = EndingPi(), server = EndingCodex()
        let adapters: [any HarnessAdapter] = [
            ACPAdapter(kind: .openCode, executableURL: URL(filePath: #"C:\none\opencode.exe"#), transportFactory: { agent }),
            PiRPCAdapter(kind: .pi, executableURL: URL(filePath: #"C:\none\pi.exe"#), transportFactory: { _ in pi }),
            CodexAdapter(executableURL: URL(filePath: #"C:\none\codex.exe"#), transport: server)
        ]
        await agent.endWhenStopped(ending)
        await pi.endWhenStopped(ending)
        await server.endWhenStopped(ending)
        for adapter in adapters {
            let handle = try await adapter.createSession(request)
            let payloads = await collected(adapter, handle)
            if adapter.kind == .codex { await server.startTurn() } else { try await adapter.send("Build it", to: handle) }
            await adapter.close(handle)
            let words = errors(in: await payloads.value)
            XCTAssertEqual(words, [], adapter.kind.rawValue)
        }
    }

    func testPiThatEndsWhileItIsStoppedCountsAsStopped() async throws {
        for holdsPrompt in [false, true] {
            let agent = EndingPi()
            await agent.holdStops(andPrompts: holdsPrompt)
            let adapter = PiRPCAdapter(kind: .pi, executableURL: URL(filePath: #"C:\none\pi.exe"#), transportFactory: { _ in agent })
            let handle = try await adapter.createSession(request)
            let payloads = await collected(adapter, handle)
            try await adapter.send("Build it", to: handle)
            if holdsPrompt { try await waitUntil { await agent.waitingCount == 1 } }
            let stop = Task { try await adapter.interrupt(handle) }
            try await waitUntil { await agent.stops == 1 }
            await agent.die(ending)
            try await stop.value
            assertStopped(await payloads.value)
        }
    }

    func testPiThatEndsInTheTurnAfterAStopTellsItsReason() async throws {
        let agent = EndingPi()
        let adapter = PiRPCAdapter(kind: .pi, executableURL: URL(filePath: #"C:\none\pi.exe"#), transportFactory: { _ in agent })
        let handle = try await adapter.createSession(request)
        let payloads = await collected(adapter, handle)
        try await adapter.send("Build it", to: handle)
        try await adapter.interrupt(handle)
        try await adapter.send("Now test it", to: handle)
        await agent.die(ending)
        assertFailed(await payloads.value)
    }

    func testMuseThatEndsWhileItIsStoppedCountsAsStopped() async throws {
        let agent = EndingAgent()
        await agent.holdStops()
        let adapter = MuseAdapter(executableURL: URL(filePath: #"C:\none\muse.exe"#), transport: agent)
        let handle = try await adapter.createSession(request)
        let payloads = await collected(adapter, handle)
        try await adapter.send("Build it", to: handle)
        let stop = Task { try await adapter.interrupt(handle) }
        try await waitUntil { await agent.stops == 1 }
        await agent.die(ending)
        try await stop.value
        assertStopped(await payloads.value)
    }

    func testMuseThatEndsAfterItRefusedAStopTellsItsReason() async throws {
        let agent = EndingAgent()
        await agent.refuseStops()
        let adapter = MuseAdapter(executableURL: URL(filePath: #"C:\none\muse.exe"#), transport: agent)
        let handle = try await adapter.createSession(request)
        let payloads = await collected(adapter, handle)
        try await adapter.send("Build it", to: handle)
        do {
            try await adapter.interrupt(handle)
            XCTFail("A refused stop is told")
        } catch {}
        await agent.die(ending)
        assertFailed(await payloads.value)
    }

    func testOnlyTheCodexTaskThatIsStoppedCountsAsStopped() async throws {
        let server = EndingCodex()
        await server.holdStops()
        let adapter = CodexAdapter(executableURL: URL(filePath: #"C:\none\codex.exe"#), transport: server)
        let stopped = try await adapter.createSession(request), other = try await adapter.createSession(request)
        let stoppedPayloads = await collected(adapter, stopped), otherPayloads = await collected(adapter, other)
        await server.startTurn("turn-1", in: stopped.providerSessionID)
        await server.startTurn("turn-2", in: other.providerSessionID)
        try await waitUntil { try await adapter.presentationState(for: other).activeTurnID != nil }
        let stop = Task { try await adapter.interrupt(stopped) }
        try await waitUntil { await server.stops == 1 }
        await server.die(ending)
        try await stop.value
        assertStopped(await stoppedPayloads.value)
        assertFailed(await otherPayloads.value)
        let stoppedTurn = try await adapter.presentationState(for: stopped).thread?.turns.last
        XCTAssertEqual(stoppedTurn?.status, .interrupted)
        XCTAssertNil(stoppedTurn?.error)
        let otherTurn = try await adapter.presentationState(for: other).thread?.turns.last
        XCTAssertEqual(otherTurn?.status, .failed)
        XCTAssertEqual(CodexTurnErrorPresentation(otherTurn?.error)?.text, told)
    }

    func testAStopStartsNoCodexOfItsOwn() async {
        let transport = CodexProcessTransport(executableURL: URL(filePath: #"C:\none\codex.exe"#))
        do {
            _ = try await transport.request(CodexProtocol.interruptTurn(id: 1, threadID: "thread-1", turnID: "turn-1"))
            XCTFail("Nothing runs that could be stopped")
        } catch {
            XCTAssertEqual(error as? HarnessAdapterError,
                           .processExited(code: -1, message: L10n.string("Codex App Server is not running")))
        }
    }

    func testCodexThatEndsInTheTurnAfterAStopTellsItsReason() async throws {
        let server = EndingCodex()
        let adapter = CodexAdapter(executableURL: URL(filePath: #"C:\none\codex.exe"#), transport: server)
        let handle = try await adapter.createSession(request)
        let payloads = await collected(adapter, handle)
        await server.startTurn()
        try await waitUntil { try await adapter.presentationState(for: handle).activeTurnID == "turn-1" }
        try await adapter.interrupt(handle)
        await server.endTurn()
        await server.startTurn("turn-2")
        try await waitUntil { try await adapter.presentationState(for: handle).activeTurnID == "turn-2" }
        await server.die(ending)
        assertFailed(await payloads.value)
        let turns = try await adapter.presentationState(for: handle).thread?.turns
        XCTAssertEqual(turns?.map(\.status), [.interrupted, .failed])
    }

    func testAnACPAgentThatEndsWhileItIsStoppedCountsAsStopped() async throws {
        for losesStop in [false, true] {
            let agent = EndingAgent()
            await agent.holdStops(losing: losesStop)
            let adapter = ACPAdapter(kind: .openCode, executableURL: URL(filePath: #"C:\none\opencode.exe"#), transportFactory: { agent })
            let handle = try await adapter.createSession(request)
            let payloads = await collected(adapter, handle)
            try await adapter.send("Build it", to: handle)
            try await waitUntil { await agent.waitingCount == 1 }
            try await adapter.interrupt(handle)
            await agent.die(ending)
            assertStopped(await payloads.value)
        }
    }

    func testAnACPAgentThatEndsInTheTurnAfterAStopTellsItsReason() async throws {
        let agent = EndingAgent()
        let adapter = ACPAdapter(kind: .openCode, executableURL: URL(filePath: #"C:\none\opencode.exe"#), transportFactory: { agent })
        let handle = try await adapter.createSession(request)
        let payloads = await collected(adapter, handle)
        try await adapter.send("Build it", to: handle)
        try await waitUntil { await agent.waitingCount == 1 }
        try await adapter.interrupt(handle)
        try await waitUntil { (try? await adapter.send("Now test it", to: handle)) != nil }
        try await waitUntil { await agent.waitingCount == 1 }
        await agent.die(ending)
        assertFailed(await payloads.value)
    }

    func testAntigravityThatEndedWhileItWorkedByItselfCountsAsStopped() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "ended-agy-\(UUID().uuidString)", directoryHint: .isDirectory)
        let logs = root.appending(path: "brain/session-1/.system_generated/logs", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = logs.appending(path: "transcript_full.jsonl")
        try Data().write(to: log)
        let agent = EndingAgent(), told = ToldPayloads()
        let adapter = ACPAdapter(kind: .antigravityCLI, executableURL: URL(filePath: #"C:\none\agy.exe"#), launchArguments: ["acp"],
                                 conversationStore: AntigravityConversationStore(root: root),
                                 agentTurnReadInterval: .milliseconds(5), transportFactory: { agent })
        let handle = try await adapter.createSession(request)
        let stream = await adapter.events(for: handle)
        let collector = Task { for await event in stream { await told.add(event.payload) } }
        try await adapter.send("Build it", to: handle)
        try await waitUntil { await agent.waitingCount == 1 }
        await agent.endPrompts()
        try await waitUntil { await told.all.contains(.turnCompleted) }
        let line = #"{"step_index":10,"source":"SYSTEM","type":"SYSTEM_MESSAGE","status":"DONE","created_at":"2026-11-07T13:33:14Z","content":"Done."}"#
        try Data((line + "\n").utf8).write(to: log)
        try await waitUntil { await told.all.last == .sessionStatusChanged(.running) }
        await agent.holdStops(losing: true)
        try await adapter.interrupt(handle)
        await agent.die(ending)
        await collector.value
        let all = await told.all
        XCTAssertEqual(errors(in: all), [])
        XCTAssertFalse(all.contains(.sessionStatusChanged(.failed)))
        XCTAssertEqual(Array(all.suffix(2)), [.turnCompleted, .sessionStatusChanged(.ready)])
        XCTAssertEqual(all.filter { $0 == .turnCompleted }.count, 2)
    }

    private var request: CreateHarnessSessionRequest {
        CreateHarnessSessionRequest(localSessionID: UUID(), workspaceURL: URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory),
                                    initialPrompt: nil)
    }

    private func connectionEnded(_ kind: HarnessKind) -> String { L10n.format("Connection to %@ ended.", kind.displayName) }

    private func errors(of adapter: any HarnessAdapter, after end: () async -> Void) async throws -> [String] {
        let handle = try await adapter.createSession(request)
        let payloads = await collected(adapter, handle)
        try await adapter.send("Build it", to: handle)
        await end()
        let all = await payloads.value
        XCTAssertEqual(all.last, .sessionStatusChanged(.failed))
        return errors(in: all)
    }

    private func assertStopped(_ payloads: [HarnessEventPayload], line: UInt = #line) {
        XCTAssertEqual(errors(in: payloads), [], line: line)
        XCTAssertFalse(payloads.contains(.sessionStatusChanged(.failed)), line: line)
        XCTAssertEqual(payloads.filter { $0 == .turnStopped }.count, 1, line: line)
    }

    private func assertFailed(_ payloads: [HarnessEventPayload], line: UInt = #line) {
        XCTAssertEqual(errors(in: payloads), [told], line: line)
        XCTAssertFalse(payloads.contains(.turnStopped), line: line)
    }

    private func collected(_ adapter: any HarnessAdapter, _ handle: HarnessSessionHandle) async -> Task<[HarnessEventPayload], Never> {
        let stream = await adapter.events(for: handle)
        return Task {
            var all: [HarnessEventPayload] = []
            for await event in stream { all.append(event.payload) }
            return all
        }
    }

    private func errors(in payloads: [HarnessEventPayload]) -> [String] {
        payloads.compactMap { if case let .error(message, _, _) = $0 { message } else { nil } }
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<500 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Nothing happened in five seconds")
    }
}

private actor ToldPayloads {
    private(set) var all: [HarnessEventPayload] = []

    func add(_ payload: HarnessEventPayload) { all.append(payload) }
}

private actor EndingAgent: ACPTransport, MuseTransport {
    private let frames = AsyncStream<ACPRawFrame>.makeStream()
    private var prompts: [CheckedContinuation<JSONValue, Error>] = []
    private var ended: HarnessAdapterError?
    private var endOfStop: HarnessAdapterError?
    private var holdsStops = false
    private var losesStops = false
    private var refusesStops = false
    private(set) var stops = 0

    var waitingCount: Int { prompts.count }

    func holdStops(losing losesStops: Bool = false) {
        holdsStops = true
        self.losesStops = losesStops
    }

    func refuseStops() { refusesStops = true }

    func endPrompts() {
        for prompt in prompts { prompt.resume(returning: .object(["stopReason": .string("end_turn")])) }
        prompts = []
    }

    func start(_ configuration: ACPLaunchConfiguration) async throws {}

    func start(_ configuration: MuseLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: Int64) async throws -> JSONValue {
        switch value["method"]?.stringValue {
        case "initialize":
            return .object(["protocolVersion": .integer(1), "agentCapabilities": .object([:]), "schema": .object(["version": .integer(1)])])
        case "session/new": return .object(["sessionId": .string("session-1")])
        case "session/start": return .object(["session": .object(["sessionId": .string("session-1"), "status": .string("idle")])])
        case "turn/start": return .object(["status": .string("accepted"), "turnId": .string("turn-1")])
        case "turn/interrupt":
            stops += 1
            if holdsStops { return try await withCheckedThrowingContinuation { prompts.append($0) } }
            return .object(["status": .string(refusesStops ? "rejected" : "accepted"), "turnId": .string("turn-1")])
        case "session/prompt": return try await withCheckedThrowingContinuation { prompts.append($0) }
        default: return .object([:])
        }
    }

    func requestWithoutTimeout(_ value: JSONValue, id: Int64) async throws -> JSONValue { try await request(value, id: id) }

    func send(_ value: JSONValue) async throws {
        guard value["method"]?.stringValue == "session/cancel" else { return }
        if losesStops { throw HarnessAdapterError.processExited(code: 3, message: "") }
        guard !holdsStops else { return }
        for prompt in prompts { prompt.resume(returning: .object(["stopReason": .string("cancelled")])) }
        prompts = []
    }

    func messages() async -> AsyncStream<ACPRawFrame> { frames.stream }

    func ending() async -> HarnessAdapterError? { ended }

    func endWhenStopped(_ ending: HarnessAdapterError?) { endOfStop = ending }

    func stop() async { die(ended ?? endOfStop) }

    func die(_ ending: HarnessAdapterError?) {
        ended = ending
        for prompt in prompts { prompt.resume(throwing: ending ?? .processExited(code: 0, message: "")) }
        prompts = []
        frames.continuation.finish()
    }
}

private actor EndingPi: PiRPCTransport {
    private let frames = AsyncStream<PiRPCRawFrame>.makeStream()
    private var ended: HarnessAdapterError?
    private var endOfStop: HarnessAdapterError?
    private var held: Set<String> = []
    private var waiting: [CheckedContinuation<JSONValue, Error>] = []
    private(set) var stops = 0

    var waitingCount: Int { waiting.count }

    func holdStops(andPrompts holdsPrompts: Bool) { held = holdsPrompts ? ["abort", "prompt"] : ["abort"] }

    func start(_ configuration: PiRPCLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        let type = value["type"]?.stringValue ?? ""
        if type == "abort" { stops += 1 }
        if held.contains(type) { return try await withCheckedThrowingContinuation { waiting.append($0) } }
        return .object(["data": .object(["sessionFile": .string(#"C:\work\session.jsonl"#), "agentInvoked": .bool(true)])])
    }

    func send(_ value: JSONValue) async throws {}

    func messages() async -> AsyncStream<PiRPCRawFrame> { frames.stream }

    func ending() async -> HarnessAdapterError? { ended }

    func endWhenStopped(_ ending: HarnessAdapterError?) { endOfStop = ending }

    func stop() async { die(ended ?? endOfStop) }

    func die(_ ending: HarnessAdapterError?) {
        ended = ending
        for request in waiting { request.resume(throwing: ending ?? .processExited(code: 0, message: "")) }
        waiting = []
        frames.continuation.finish()
    }
}

private actor EndingCodex: CodexTransport {
    private let frames = AsyncStream<CodexRawFrame>.makeStream()
    private var ended: HarnessAdapterError?
    private var endOfStop: HarnessAdapterError?
    private var threads = 0
    private var holdsStops = false
    private var waiting: [CheckedContinuation<CodexRPCIncomingMessage, Error>] = []
    private(set) var stops = 0

    func holdStops() { holdsStops = true }

    func start() async throws {}

    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage {
        if request.method == "thread/start" { threads += 1 }
        if request.method == "turn/interrupt" {
            stops += 1
            if holdsStops { return try await withCheckedThrowingContinuation { waiting.append($0) } }
        }
        return CodexRPCIncomingMessage(id: request.id, method: nil, params: nil, result: .object([
            "platformOs": .string("windows"), "thread": .object(["id": .string("thread-\(max(threads, 1))")])
        ]), error: nil, emittedAtMs: nil)
    }

    func startTurn(_ turnID: String = "turn-1", in threadID: String = "thread-1") {
        tell("turn/started", turnID, "inProgress", in: threadID)
    }

    func endTurn() { tell("turn/completed", "turn-1", "interrupted", in: "thread-1") }

    private func tell(_ method: String, _ turnID: String, _ status: String, in threadID: String) {
        let turn: JSONValue = .object(["id": .string(turnID), "status": .string(status), "items": .array([])])
        frames.continuation.yield(CodexRawFrame(message: CodexRPCIncomingMessage(
            id: nil, method: method, params: .object(["threadId": .string(threadID), "turn": turn]), result: nil, error: nil,
            emittedAtMs: nil), data: Data("{}".utf8)))
    }

    func sendResponse(_ response: CodexRPCResponse) async throws {}

    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws {}

    func notifications() async -> AsyncStream<CodexRawFrame> { frames.stream }

    func ending() async -> HarnessAdapterError? { ended }

    func endWhenStopped(_ ending: HarnessAdapterError?) { endOfStop = ending }

    func stop() async { die(ended ?? endOfStop) }

    func die(_ ending: HarnessAdapterError?) {
        ended = ending
        for request in waiting { request.resume(throwing: ending ?? .processExited(code: 0, message: "")) }
        waiting = []
        frames.continuation.finish()
    }
}
