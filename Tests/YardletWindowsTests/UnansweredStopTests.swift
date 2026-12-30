import Foundation
import XCTest
@testable import NativeHarnessClient

final class UnansweredStopTests: XCTestCase {
    func testAStopThatIsNeverAnsweredEndsTheProgramAsAStop() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .milliseconds(100))
        let (handle, payloads) = try await runningTurn(adapter, transport)
        try await adapter.interrupt(handle)
        let told = await payloads.value
        XCTAssertFalse(told.contains { if case .error = $0 { true } else { false } })
        XCTAssertFalse(told.contains(.sessionStatusChanged(.failed)))
        XCTAssertTrue(told.contains(.turnStopped))
        XCTAssertTrue(told.contains(.turnCompleted))
        let ended = told.compactMap { payload -> HarnessActivity? in
            if case let .activityCompleted(activity) = payload { activity } else { nil }
        }
        XCTAssertEqual(ended.map(\.id), ["toolu_1"])
        XCTAssertEqual(ended.map(\.outcome), [.stopped])
        let stops = await transport.stopCount
        XCTAssertEqual(stops, 1)
        await adapter.close(handle)
    }

    func testTheConversationCanBeTakenUpAgainAfterwards() async throws {
        let first = SilentClaudeTransport(), second = SilentClaudeTransport()
        let transports = TransportsInTurn([first, second])
        let adapter = ClaudeAdapter(executableURL: URL(filePath: "C:/claude.exe"),
                                    transportFactory: { _ in transports.next() }, stopAnswerLimit: .milliseconds(100))
        let (handle, payloads) = try await runningTurn(adapter, first)
        try await adapter.interrupt(handle)
        _ = await payloads.value
        await adapter.close(handle)
        let resumed = try await adapter.resumeSession(providerSessionID: handle.providerSessionID,
                                                      localSessionID: handle.localSessionID, workspaceURL: handle.workspaceURL)
        try await adapter.send("Go on", to: resumed)
        let configuration = await second.configuration
        XCTAssertEqual(configuration?.resumesExistingSession, true)
        XCTAssertEqual(configuration?.providerSessionID, handle.providerSessionID)
        await adapter.close(resumed)
    }

    func testASecondStopMeanwhileEndsTheProgramOnce() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .milliseconds(200))
        let (handle, payloads) = try await runningTurn(adapter, transport)
        async let one: Void = adapter.interrupt(handle)
        async let two: Void = adapter.interrupt(handle)
        _ = try await (one, two)
        let told = await payloads.value
        XCTAssertEqual(told.filter { $0 == .turnStopped }.count, 1)
        let stops = await transport.stopCount
        XCTAssertEqual(stops, 1)
        await adapter.close(handle)
    }

    func testATurnThatEndsByItselfMeanwhileKeepsTheProgram() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .milliseconds(300))
        let (handle, _) = try await runningTurn(adapter, transport)
        let stop = Task { try await adapter.interrupt(handle) }
        try await waitUntil { await transport.interrupts == 1 }
        await transport.emit(#"{"type":"result","subtype":"success","is_error":false,"result":"Done.","session_id":"s"}"#)
        try await waitUntil { (try? await adapter.requireReadyForRewind(in: handle)) != nil }
        try await adapter.send("And now the README", to: handle)
        try await Task.sleep(for: .milliseconds(600))
        let stops = await transport.stopCount
        XCTAssertEqual(stops, 0)
        await adapter.close(handle)
        _ = await stop.result
    }

    func testAnAnsweredStopLeavesTheProgramRunning() async throws {
        let transport = SilentClaudeTransport(answersStop: true)
        let adapter = claude(transport, limit: .milliseconds(100))
        let (handle, _) = try await runningTurn(adapter, transport)
        try await adapter.interrupt(handle)
        try await Task.sleep(for: .milliseconds(300))
        let stops = await transport.stopCount
        XCTAssertEqual(stops, 0)
        await adapter.close(handle)
    }

    func testClosingTheTaskMeanwhileEndsTheWait() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .seconds(60))
        let (handle, _) = try await runningTurn(adapter, transport)
        let stop = Task { try await adapter.interrupt(handle) }
        try await waitUntil { await transport.interrupts == 1 }
        await adapter.close(handle)
        try await stop.value
    }

    func testAProgramThatDiesDuringATurnFailsItAndEndsTheEvents() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .seconds(60))
        let (handle, payloads) = try await runningTurn(adapter, transport)
        await transport.die()
        let told = await payloads.value
        XCTAssertEqual(told.filter { if case .error = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(told.last, .sessionStatusChanged(.failed))
        XCTAssertFalse(told.contains(.turnStopped))
        await adapter.close(handle)
    }

    func testTheReasonOfAProgramThatDiesIsTold() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .seconds(60))
        let (handle, payloads) = try await runningTurn(adapter, transport)
        await transport.die(ending: ClaudeProcessTransport.ending(code: 1, printed: "Invalid API key · Please run /login\n"))
        let words = await payloads.value.compactMap { if case let .error(message, _, _) = $0 { message } else { nil } }
        XCTAssertEqual(words.count, 1)
        let told = try XCTUnwrap(words.first)
        XCTAssertTrue(told.hasPrefix(L10n.string("Claude Code transport ended unexpectedly") + "\n"))
        XCTAssertTrue(told.hasSuffix("Invalid API key · Please run /login"))
        XCTAssertTrue(ProviderSignIn.asksToSignIn(told))
        await adapter.close(handle)
    }

    func testOnlyTheLastPrintedLinesOfAProgramAreTold() {
        func words(_ code: Int32, _ printed: String) -> String? {
            guard case let .processExited(told, message)? = ClaudeProcessTransport.ending(code: code, printed: printed) else { return nil }
            XCTAssertEqual(told, code)
            return message
        }
        XCTAssertNil(words(0, " \r\n"))
        XCTAssertEqual(words(-1_073_741_801, ""), "")
        XCTAssertEqual(words(0, "one\r\n\r\n  two \n"), "one\ntwo")
        XCTAssertEqual(words(1, (1...20).map { "line \($0)" }.joined(separator: "\n"))?.hasPrefix("line 13\n"), true)
        XCTAssertEqual(words(1, String(repeating: "가", count: 2000))?.count, 800)
    }

    func testAProgramThatDiesBetweenTurnsEndsTheEventsWithoutAnError() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .seconds(60))
        let (handle, payloads) = try await runningTurn(adapter, transport)
        await transport.emit(#"{"type":"result","subtype":"success","is_error":false,"result":"Done.","session_id":"s"}"#)
        try await waitUntil { (try? await adapter.requireReadyForRewind(in: handle)) != nil }
        await transport.die()
        let told = await payloads.value
        XCTAssertFalse(told.contains { if case .error = $0 { true } else { false } })
        XCTAssertFalse(told.contains(.sessionStatusChanged(.failed)))
        var late = 0
        for await _ in await adapter.events(for: handle) { late += 1 }
        XCTAssertGreaterThan(late, 0)
        await adapter.close(handle)
    }

    func testAProgramThatDiesWithItsBackgroundWorkFails() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .seconds(60))
        let (handle, payloads) = try await runningTurn(adapter, transport)
        await transport.emit(#"{"type":"system","subtype":"task_started","task_id":"t-shell","tool_use_id":"toolu_1","description":"swift test","task_type":"local_bash","is_backgrounded":true,"session_id":"s"}"#)
        await transport.emit(#"{"type":"result","subtype":"success","is_error":false,"result":"I report when it is done.","session_id":"s"}"#)
        await transport.die()
        let told = await payloads.value
        XCTAssertTrue(told.contains(.turnCompleted))
        XCTAssertEqual(told.filter { if case .error = $0 { true } else { false } }.count, 1)
        XCTAssertEqual(told.last, .sessionStatusChanged(.failed), "nobody would learn otherwise that the report never comes")
        await adapter.close(handle)
    }

    func testAProgramThatDiesAfterAStopCountsAsStopped() async throws {
        let transport = SilentClaudeTransport()
        let adapter = claude(transport, limit: .seconds(60))
        let (handle, payloads) = try await runningTurn(adapter, transport)
        let stop = Task { try await adapter.interrupt(handle) }
        try await waitUntil { await transport.interrupts == 1 }
        await transport.die()
        try await stop.value
        let told = await payloads.value
        XCTAssertEqual(told.filter { $0 == .turnStopped }.count, 1)
        XCTAssertFalse(told.contains { if case .error = $0 { true } else { false } })
        XCTAssertFalse(told.contains(.sessionStatusChanged(.failed)))
        await adapter.close(handle)
    }

    private func claude(_ transport: SilentClaudeTransport, limit: Duration) -> ClaudeAdapter {
        ClaudeAdapter(executableURL: URL(filePath: "C:/claude.exe"), transportFactory: { _ in transport },
                      stopAnswerLimit: limit)
    }

    private func runningTurn(_ adapter: ClaudeAdapter, _ transport: SilentClaudeTransport) async throws
        -> (HarnessSessionHandle, Task<[HarnessEventPayload], Never>) {
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: Foundation.UUID(), workspaceURL: URL(filePath: "C:/work"), initialPrompt: nil))
        let log = PayloadLog()
        let stream = await adapter.events(for: handle)
        let payloads = Task {
            for await event in stream { await log.append(event.payload) }
            return await log.payloads
        }
        try await adapter.send("Run the tests", to: handle)
        await transport.emit(#"{"type":"assistant","parent_tool_use_id":null,"session_id":"s","message":{"id":"m","role":"assistant","content":[{"type":"tool_use","id":"toolu_1","name":"Bash","input":{"command":"swift test"}}]}}"#)
        try await waitUntil {
            await log.payloads.contains { if case .activityStarted = $0 { true } else { false } }
        }
        return (handle, payloads)
    }

    private func waitUntil(_ condition: () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out")
    }
}

private actor PayloadLog {
    private(set) var payloads: [HarnessEventPayload] = []
    func append(_ payload: HarnessEventPayload) { payloads.append(payload) }
}

private final class TransportsInTurn: @unchecked Sendable {
    private let lock = NSLock()
    private var waiting: [SilentClaudeTransport]
    init(_ transports: [SilentClaudeTransport]) { waiting = transports }
    func next() -> SilentClaudeTransport { lock.withLock { waiting.removeFirst() } }
}

private actor SilentClaudeTransport: ClaudeTransport {
    private let stream: AsyncStream<ClaudeRawFrame>
    private let continuation: AsyncStream<ClaudeRawFrame>.Continuation
    private let answersStop: Bool
    private var held: [CheckedContinuation<JSONValue, Error>] = []
    private(set) var configuration: ClaudeLaunchConfiguration?
    private(set) var interrupts = 0
    private(set) var stopCount = 0
    private var ended: HarnessAdapterError?

    init(answersStop: Bool = false) {
        self.answersStop = answersStop
        (stream, continuation) = AsyncStream.makeStream(of: ClaudeRawFrame.self)
    }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws { self.configuration = configuration }

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        guard value["request"]?["subtype"]?.stringValue == "interrupt" else { return .object([:]) }
        interrupts += 1
        if answersStop { return .object([:]) }
        return try await withCheckedThrowingContinuation { held.append($0) }
    }

    func send(_ value: JSONValue) async throws {}

    func messages() async -> AsyncStream<ClaudeRawFrame> { stream }

    func stop() async {
        stopCount += 1
        die()
    }

    func ending() async -> HarnessAdapterError? { ended }

    func die(ending: HarnessAdapterError? = nil) {
        ended = ending
        for request in held { request.resume(throwing: HarnessAdapterError.processExited(code: 1, message: "stopped")) }
        held = []
        continuation.finish()
    }

    func emit(_ frame: String) {
        let data = Data(frame.utf8)
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        continuation.yield(ClaudeRawFrame(value: value, data: data))
    }
}
