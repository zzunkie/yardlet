import Foundation
import os
import XCTest
@testable import NativeHarnessClient

final class YHPCompatibilityAdapterTests: XCTestCase {
    func testCursorDirectAndYHPRoutesProduceEquivalentLifecycle() async throws {
        let fixture = try makeCursorFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let direct = StructuredHeadlessAdapter(
            kind: .cursorAgent,
            executableURL: fixture.executable
        )
        let routed = YHPCompatibilityAdapter(
            adapter: StructuredHeadlessAdapter(
                kind: .cursorAgent,
                executableURL: fixture.executable
            ),
            manifest: HarnessProtocolCompatibilityManifest.structuredHeadless(.cursorAgent),
            interruptEventPolicy: .synthesizeCanceled
        )

        let directRuntime = try await direct.probeRuntime()
        let routedRuntime = try await routed.probeRuntime()
        XCTAssertEqual(routedRuntime, directRuntime)

        let localSessionID = UUID()
        let directEvents = try await runCompletedTurn(
            adapter: direct,
            localSessionID: localSessionID,
            workspaceURL: fixture.root
        )
        let routedEvents = try await runCompletedTurn(
            adapter: routed,
            localSessionID: localSessionID,
            workspaceURL: fixture.root
        )

        XCTAssertEqual(routedEvents.map(\.payload), directEvents.map(\.payload))
        XCTAssertEqual(
            routedEvents.map { $0.rawProviderEvent != nil },
            directEvents.map { $0.rawProviderEvent != nil }
        )
        XCTAssertEqual(routedEvents.map(\.sequence), Array(0..<UInt64(routedEvents.count)))
    }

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

    func testCursorDirectAndYHPInterruptRoutesReturnToReadyWithoutSyntheticLegacyEvent() async throws {
        let fixture = try makeCursorFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }

        let direct = StructuredHeadlessAdapter(
            kind: .cursorAgent,
            executableURL: fixture.executable
        )
        let routed = YHPCompatibilityAdapter(
            adapter: StructuredHeadlessAdapter(
                kind: .cursorAgent,
                executableURL: fixture.executable
            ),
            manifest: HarnessProtocolCompatibilityManifest.structuredHeadless(.cursorAgent),
            interruptEventPolicy: .synthesizeCanceled
        )

        let localSessionID = UUID()
        let directPayloads = try await runInterruptedTurn(
            adapter: direct,
            localSessionID: localSessionID,
            workspaceURL: fixture.root
        )
        let routedPayloads = try await runInterruptedTurn(
            adapter: routed,
            localSessionID: localSessionID,
            workspaceURL: fixture.root
        )
        XCTAssertEqual(routedPayloads, directPayloads)
    }

    func testRegistryDefaultsEveryBuiltInToYHPAndKeepsExplicitLegacyRollback() async {
        let executable = URL(filePath: "/tmp/yardlet-routing-fixture")
        let productRegistry = HarnessRegistry()
        let codex = await productRegistry.adapter(for: .codex, executableURL: executable)
        let cursor = await productRegistry.adapter(for: .cursorAgent, executableURL: executable)
        let antigravity = await productRegistry.adapter(
            for: .antigravityCLI,
            executableURL: executable
        )
        let unsupported = await productRegistry.adapter(
            for: HarnessKind(rawValue: "routing-fixture-unsupported"),
            executableURL: executable
        )

        XCTAssertTrue(codex is YHPCodexCompatibilityAdapter)
        XCTAssertTrue(cursor is YHPProviderCompatibilityAdapter)
        XCTAssertTrue(antigravity is YHPProviderCompatibilityAdapter)
        let openCode = await productRegistry.adapter(
            for: .openCode,
            executableURL: executable
        )
        XCTAssertTrue(openCode is YHPProviderCompatibilityAdapter)
        let pi = await productRegistry.adapter(for: .pi, executableURL: executable)
        XCTAssertTrue(pi is YHPProviderCompatibilityAdapter)
        let claude = await productRegistry.adapter(for: .claudeCode, executableURL: executable)
        XCTAssertTrue(claude is YHPProviderCompatibilityAdapter)
        XCTAssertTrue(unsupported is UnsupportedHarnessAdapter)

        let rollbackRegistry = HarnessRegistry(routingPolicy: .legacy)
        let legacyCodex = await rollbackRegistry.adapter(
            for: .codex,
            executableURL: executable
        )
        let legacyCursor = await rollbackRegistry.adapter(
            for: .cursorAgent,
            executableURL: executable
        )
        XCTAssertTrue(legacyCodex is CodexAdapter)
        XCTAssertTrue(legacyCursor is StructuredHeadlessAdapter)
        let legacyOpenCode = await rollbackRegistry.adapter(
            for: .openCode,
            executableURL: executable
        )
        XCTAssertTrue(legacyOpenCode is ACPAdapter)
        let legacyPi = await rollbackRegistry.adapter(for: .pi, executableURL: executable)
        XCTAssertTrue(legacyPi is PiRPCAdapter)
        let legacyClaude = await rollbackRegistry.adapter(
            for: .claudeCode,
            executableURL: executable
        )
        XCTAssertTrue(legacyClaude is ClaudeAdapter)

        let agy = FileManager.default.temporaryDirectory.appending(path: "yardlet-routing-agy-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: agy.path(percentEncoded: false), contents: Data())
        defer { try? FileManager.default.removeItem(at: agy) }
        for version in ["1.4.12", "1.4.11", nil] {
            let registry = HarnessRegistry(routingPolicy: .legacy,
                                           versions: RuntimeVersionCache(defaults: nil, read: { _ in version }))
            let adapter = await registry.adapter(for: .antigravityCLI, executableURL: agy)
            XCTAssertTrue(adapter is ACPAdapter, version ?? "unread")
        }

        let reads = OSAllocatedUnfairLock(initialState: 0)
        let registry = HarnessRegistry(routingPolicy: .legacy, versions: RuntimeVersionCache(defaults: nil, read: { _ in
            reads.withLock { reads in
                reads += 1
                return reads == 1 ? "1.4.10" : "1.5.7"
            }
        }))
        let old = await registry.adapter(for: .antigravityCLI, executableURL: agy)
        XCTAssertTrue(old is UnsupportedHarnessAdapter)
        do {
            _ = try await old.createSession(CreateHarnessSessionRequest(localSessionID: UUID(), workspaceURL: agy,
                                                                       initialPrompt: nil))
            XCTFail("A version before agy acp starts no conversation")
        } catch {
            XCTAssertEqual(error.localizedDescription, AntigravityTransport.updateMessage(version: "1.4.10"))
        }
        FileManager.default.createFile(atPath: agy.path(percentEncoded: false), contents: Data("updated".utf8))
        let updated = await registry.adapter(for: .antigravityCLI, executableURL: agy)
        XCTAssertTrue(updated is ACPAdapter)
        let kept = await registry.adapter(for: .antigravityCLI, executableURL: agy)
        XCTAssertTrue(kept === updated)
        XCTAssertEqual(reads.withLock { $0 }, 2)
    }

    private func runCompletedTurn(
        adapter: any HarnessAdapter,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> [HarnessEventEnvelope] {
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: localSessionID,
            workspaceURL: workspaceURL,
            initialPrompt: nil
        ))
        let recorder = YHPCompatibilityEventRecorder()
        let collector = Task {
            for await event in await adapter.events(for: handle) {
                await recorder.append(event)
            }
        }

        try await adapter.send("hello", to: handle)
        try await waitUntil {
            let told = await recorder.events.map(\.payload)
            return told.contains(.turnCompleted) && told.last == .sessionStatusChanged(.ready)
        }
        let events = await recorder.events
        await adapter.close(handle)
        collector.cancel()
        return events
    }

    private func runInterruptedTurn(
        adapter: any HarnessAdapter,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> [HarnessEventPayload] {
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: localSessionID,
            workspaceURL: workspaceURL,
            initialPrompt: nil
        ))
        let recorder = YHPCompatibilityEventRecorder()
        let collector = Task {
            for await event in await adapter.events(for: handle) {
                await recorder.append(event)
            }
        }

        try await adapter.send("slow", to: handle)
        try await waitUntil {
            await recorder.events.contains { $0.payload == .sessionStatusChanged(.running) }
        }
        try await adapter.interrupt(handle)
        try await waitUntil {
            let payloads = await recorder.events.map(\.payload)
            return payloads.filter { $0 == .sessionStatusChanged(.ready) }.count >= 2
        }
        let payloads = await recorder.events.map(\.payload)
        await adapter.close(handle)
        collector.cancel()
        return payloads
    }

    private func makeCursorFixture() throws -> (root: URL, executable: URL) {
        let root = FileManager.default.temporaryDirectory.appending(
            path: "yardlet-yhp-routing-\(UUID().uuidString)",
            directoryHint: .isDirectory
        )
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appending(path: "fixture-cursor")
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
          printf '%s\\n' 'fixture 1.0.0'
          exit 0
        fi
        if [ "$1" = "create-chat" ]; then
          printf '%s\\n' '00000000-0000-0000-0000-000000000721'
          exit 0
        fi
        if [ "$6" = "slow" ] || [ "$5" = "slow" ]; then
          trap 'exit 130' INT TERM
          while :; do sleep 1; done
        fi
        printf '%s\\n' '{"type":"system","subtype":"init","session_id":"00000000-0000-0000-0000-000000000721"}'
        printf '%s\\n' '{"type":"assistant","message":{"content":[{"type":"text","text":"hello"}]}}'
        printf '%s\\n' '{"type":"result","subtype":"success","session_id":"00000000-0000-0000-0000-000000000721"}'
        """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755],
            ofItemAtPath: executable.path(percentEncoded: false)
        )
        return (root, executable)
    }

    func testALaterSubscriberOfTheBridgeReadsTheNewest500Events() async throws {
        let harness = LineHarness()
        let bridge = LegacyHarnessProtocolBridge(adapter: harness, manifest: HarnessProtocolCompatibilityManifest.claude())
        let id = UUID()
        _ = try await bridge.handle(HarnessProtocolRequest(
            id: "create", method: .sessionCreate,
            typedParams: HarnessProtocolCreateSessionParams(
                localSessionID: id,
                config: HarnessProtocolSessionConfig(workspacePath: "/tmp/lines", modelID: nil, modeID: nil,
                                                     featureValues: [:], extensionValues: [:]),
                initialPrompt: [])))
        let handle = await harness.handle(for: id)
        let live = await bridge.events(for: id)
        var events = live.makeAsyncIterator(), told: [HarnessProtocolEventEnvelope] = []
        await harness.emit(.assistantDelta("0"), line: "{}", in: handle)
        while told.count < 2, let event = await events.next() { told.append(event) }
        for index in 1..<1_200 { await harness.emit(.assistantDelta("\(index)"), line: "{}", in: handle) }
        while told.count < 1_201, let event = await events.next() { told.append(event) }
        XCTAssertEqual(told.map(\.sequence), Array(0...1_200))
        var later: [HarnessProtocolEventEnvelope] = []
        for await event in await bridge.events(for: id).prefix(500) { later.append(event) }
        XCTAssertEqual(later, told.suffix(500).map(\.onceTold))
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

private actor YHPCompatibilityEventRecorder {
    private(set) var events: [HarnessEventEnvelope] = []
    func append(_ event: HarnessEventEnvelope) { events.append(event) }
}
