import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsEventJournalTests: XCTestCase {
    func testALaterSubscriberReadsTheSameEventsAndStillLearnsHowTheTurnEnded() async throws {
        let harness = LineHarness()
        let adapter = YHPCompatibilityAdapter(adapter: harness, manifest: HarnessProtocolCompatibilityManifest.claude())
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/lines"), initialPrompt: nil))
        await harness.emit(.activityCompleted(HarnessActivity(id: "call", kind: "Read", title: "Read", output: "words")),
                           line: #"{"type":"user"}"#, in: handle)
        await harness.emit(.turnCompleted, line: #"{"type":"result","is_error":true,"result":"overloaded"}"#, in: handle)

        let first = await collect(adapter.events(for: handle), through: .turnCompleted)
        XCTAssertEqual(first.suffix(2).map { $0.rawProviderEvent != nil }, [true, true])
        let later = await collect(adapter.events(for: handle), through: .turnCompleted)
        XCTAssertEqual(later.map(\.withoutProviderData), first.map(\.withoutProviderData))
        XCTAssertEqual(later.suffix(2).map { $0.rawProviderEvent != nil }, [false, true])
        XCTAssertEqual(later.last.map(HarnessBotTurnReading.outcome), .failed("overloaded"))
        await adapter.close(handle)
    }

    private func collect(_ stream: AsyncStream<HarnessEventEnvelope>,
                         through last: HarnessEventPayload) async -> [HarnessEventEnvelope] {
        var events: [HarnessEventEnvelope] = []
        for await event in stream {
            events.append(event)
            if event.payload == last { break }
        }
        return events
    }
}

private actor LineHarness: HarnessAdapter {
    nonisolated let kind = HarnessKind.claudeCode
    private var channel = HarnessEventChannel()

    func emit(_ payload: HarnessEventPayload, line: String, in session: HarnessSessionHandle) {
        channel.emit(payload, for: session.localSessionID, rawProviderEvent: Data(line.utf8))
    }

    func handle(for id: UUID) -> HarnessSessionHandle {
        HarnessSessionHandle(harness: kind, localSessionID: id, providerSessionID: "lines", workspaceURL: URL(filePath: "/tmp/lines"))
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        throw HarnessAdapterError.capabilityUnavailable("probe")
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        handle(for: request.localSessionID)
    }

    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
        handle(for: localSessionID)
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {}
    func interrupt(_ session: HarnessSessionHandle) async throws {}
    func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        channel.subscribe(to: session.localSessionID)
    }

    func close(_ session: HarnessSessionHandle) async { channel.close(session.localSessionID) }
}
