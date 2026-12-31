import Foundation
import XCTest
@testable import NativeHarnessClient

private actor SilentAgent: ACPTransport {
    private var prompts: [CheckedContinuation<JSONValue, any Error>] = []
    private var sessions = 0
    private(set) var cancels = 0
    private(set) var stops = 0

    var asked: Int { prompts.count }

    func start(_ configuration: ACPLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: Int64) async throws -> JSONValue {
        switch value["method"]?.stringValue {
        case "initialize":
            return .object(["protocolVersion": .integer(1), "agentCapabilities": .object(["loadSession": .bool(true)])])
        case "session/new":
            sessions += 1
            return .object(["sessionId": .string("session-\(sessions)")])
        case "session/prompt":
            return try await withCheckedThrowingContinuation { prompts.append($0) }
        default:
            return .object([:])
        }
    }

    func send(_ value: JSONValue) async throws {
        if value["method"]?.stringValue == "session/cancel" { cancels += 1 }
    }

    func answer(_ index: Int) {
        prompts.remove(at: index).resume(returning: .object(["stopReason": .string("cancelled")]))
    }

    func messages() async -> AsyncStream<ACPRawFrame> { AsyncStream { _ in } }

    func stop() async {
        stops += 1
        for prompt in prompts { prompt.resume(throwing: CancellationError()) }
        prompts = []
    }
}

private actor Heard {
    private(set) var payloads: [HarnessEventPayload] = []
    func append(_ payload: HarnessEventPayload) { payloads.append(payload) }
}

final class WindowsUnansweredStopTests: XCTestCase {
    private func waitUntil(line: UInt = #line, _ isDone: () async -> Bool) async throws {
        for _ in 0..<2_000 {
            if await isDone() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Not reached in time", line: line)
    }

    private func adapter(_ agent: SilentAgent, limit: Duration) -> ACPAdapter {
        ACPAdapter(kind: .hermes, executableURL: URL(filePath: "C:/no/hermes.exe"), launchArguments: ["acp"],
                   transportFactory: { agent }, stopAnswerLimit: limit)
    }

    private func session(_ adapter: ACPAdapter, in folder: String = "one") async throws -> HarnessSessionHandle {
        try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: Foundation.UUID(), workspaceURL: URL(filePath: "C:/no/\(folder)"), initialPrompt: nil))
    }

    private func listen(_ adapter: ACPAdapter, to session: HarnessSessionHandle) async -> Heard {
        let heard = Heard(), events = await adapter.events(for: session)
        Task { for await event in events { await heard.append(event.payload) } }
        return heard
    }

    func testAStopAnAgentNeverAnswersEndsItsProgram() async throws {
        let agent = SilentAgent(), adapter = adapter(agent, limit: .milliseconds(50))
        let session = try await session(adapter), heard = await listen(adapter, to: session)
        try await adapter.send("Long job", to: session)
        try await waitUntil { await agent.asked == 1 }
        try await adapter.interrupt(session)
        try await waitUntil { await agent.stops == 1 }
        try await waitUntil { await heard.payloads.contains(.turnStopped) }
        let cancels = await agent.cancels, payloads = await heard.payloads
        XCTAssertEqual(cancels, 1)
        XCTAssertFalse(payloads.contains(.sessionStatusChanged(.failed)))
    }

    func testAnAnsweredStopKeepsTheProgramAndTheNextTurnHasItsOwnLimit() async throws {
        let agent = SilentAgent(), adapter = adapter(agent, limit: .seconds(600))
        let session = try await session(adapter), heard = await listen(adapter, to: session)
        for turn in 1...2 {
            try await adapter.send("Job \(turn)", to: session)
            try await waitUntil { await agent.asked == 1 }
            try await adapter.interrupt(session)
            await agent.answer(0)
            try await waitUntil { await heard.payloads.filter { $0 == .turnCompleted }.count == turn }
        }
        let stops = await agent.stops
        XCTAssertEqual(stops, 0)
        await adapter.close(session)
    }

    func testAProgramThatAnotherTaskWorksInIsEndedOnlyOnceThatTaskIsDone() async throws {
        let agent = SilentAgent(), adapter = adapter(agent, limit: .milliseconds(50))
        let stopped = try await session(adapter), other = try await session(adapter, in: "two")
        let heard = await listen(adapter, to: other)
        try await adapter.send("Long job", to: stopped)
        try await waitUntil { await agent.asked == 1 }
        try await adapter.send("Other job", to: other)
        try await waitUntil { await agent.asked == 2 }
        try await adapter.interrupt(stopped)
        try await Task.sleep(for: .milliseconds(300))
        let early = await agent.stops
        XCTAssertEqual(early, 0)
        await agent.answer(1)
        try await waitUntil { await heard.payloads.contains(.turnCompleted) }
        try await waitUntil { await agent.stops == 1 }
    }
}
