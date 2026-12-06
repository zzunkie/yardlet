import Foundation
import XCTest
@testable import NativeHarnessClient

final class ClaudePermissionModeAnnouncementTests: XCTestCase {
    private let acceptEditsForSession: JSONValue = .object([
        "type": .string("setMode"),
        "mode": .string("acceptEdits"),
        "destination": .string("session")
    ])

    func testTheAnnouncementIsReadInTheSelectorsOwnValue() {
        XCTAssertEqual(
            ClaudeProtocol.announcedPermissionMode(in: announcement("acceptEdits")),
            "acceptEdits"
        )
        XCTAssertEqual(ClaudeProtocol.announcedPermissionMode(in: announcement("plan")), "plan")
        XCTAssertEqual(ClaudeProtocol.announcedPermissionMode(in: announcement("default")), "manual")

        XCTAssertNil(ClaudeProtocol.announcedPermissionMode(in: .object([
            "type": .string("system"),
            "subtype": .string("status"),
            "status": .string("compacting")
        ])))
        XCTAssertNil(ClaudeProtocol.announcedPermissionMode(in: .object([
            "type": .string("system"),
            "subtype": .string("init"),
            "permissionMode": .string("plan")
        ])))
    }

    func testTheInitializeAnswerIsReadInTheSelectorsOwnValue() {
        XCTAssertEqual(
            ClaudeProtocol.initialPermissionMode(in: .object([
                "current_permission_mode": .string("plan")
            ])),
            "plan"
        )
        XCTAssertEqual(
            ClaudeProtocol.initialPermissionMode(in: .object([
                "current_permission_mode": .string("default")
            ])),
            "manual"
        )
        XCTAssertEqual(
            ClaudeProtocol.initialPermissionMode(in: .object([
                "permissionMode": .string("acceptEdits")
            ])),
            "acceptEdits"
        )
        XCTAssertEqual(
            ClaudeProtocol.initialPermissionMode(in: .object([
                "permissionMode": .string("default")
            ])),
            "manual"
        )
        XCTAssertEqual(
            ClaudeProtocol.initialPermissionMode(in: .object([
                "current_permission_mode": .string("dontAsk"),
                "permissionMode": .string("plan")
            ])),
            "dontAsk"
        )
        XCTAssertNil(ClaudeProtocol.initialPermissionMode(in: .object([
            "current_permission_mode": .string("")
        ])))
        XCTAssertNil(ClaudeProtocol.initialPermissionMode(in: .object([:])))

        XCTAssertEqual(
            ClaudeProtocol.initialModel(in: .object(["current_model": .string("opus")])),
            "opus"
        )
        XCTAssertEqual(
            ClaudeProtocol.initialModel(in: .object(["model": .string("sonnet")])),
            "sonnet"
        )
        XCTAssertNil(ClaudeProtocol.initialModel(in: .object([:])))
    }

    func testTheSelectorStartsInTheModeTheInitializeAnswerReports() async throws {
        for (reported, expected) in [("plan", "plan"), ("default", "manual")] {
            let transport = InitializeAnsweringClaudeTransport(response: Self.initializeAnswer(
                permissionMode: reported
            ))
            let adapter = ClaudeAdapter(
                executableURL: URL(filePath: "/tmp/fake-claude"),
                transportFactory: { _ in transport }
            )
            let handle = try await adapter.resumeSession(
                providerSessionID: "resumed-\(reported)",
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/workspace")
            )
            let mode = try await Self.mode(of: adapter, in: handle)
            XCTAssertEqual(mode, expected, reported)
            await adapter.close(handle)
        }

        let transport = InitializeAnsweringClaudeTransport(response: Self.initializeAnswer(
            permissionMode: "acceptEdits",
            model: "opus"
        ))
        let routed = YHPProviderCompatibilityAdapter(
            adapter: ClaudeAdapter(
                executableURL: URL(filePath: "/tmp/fake-claude"),
                transportFactory: { _ in transport }
            ),
            manifest: HarnessProtocolCompatibilityManifest.claude()
        )
        let handle = try await routed.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/workspace"),
                initialPrompt: nil
            )
        )
        let state = try await routed.providerCapabilities(for: handle)
        XCTAssertEqual(Self.permissionMode(in: state), "acceptEdits")
        XCTAssertEqual(state.selectors.first { $0.id == "model" }?.currentValue, "opus")
        await routed.close(handle)
    }

    func testTheApprovalsSessionModeSwitchMovesTheSelectorWhenTheCLIAnnouncesIt() async throws {
        let transport = FakeClaudeTransport()
        let adapter = ClaudeAdapter(
            executableURL: URL(filePath: "/tmp/fake-claude"),
            transportFactory: { _ in transport }
        )
        let handle = try await adapter.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/workspace"),
                initialPrompt: nil
            )
        )
        let recorder = ModeAnnouncementRecorder()
        let collector = Task {
            for await event in await adapter.events(for: handle) {
                await recorder.append(event.payload)
            }
        }
        defer { collector.cancel() }
        let initial = try await Self.mode(of: adapter, in: handle)
        XCTAssertEqual(initial, "manual")

        await transport.emit(canUseTool(requestID: "edit-1", suggestions: [acceptEditsForSession]))
        _ = try await waitForPermission(in: recorder, id: "edit-1")
        try await adapter.respond(to: "edit-1", selectedActionID: "allow_session", in: handle)
        let afterChoice = try await Self.mode(of: adapter, in: handle)
        XCTAssertEqual(afterChoice, "manual")

        await transport.emit(announcement("acceptEdits"))
        try await waitForChangeCount(1, in: recorder)
        let announced = try await Self.mode(of: adapter, in: handle)
        XCTAssertEqual(announced, "acceptEdits")

        await transport.emit(announcement("acceptEdits"))
        await transport.emit(announcement("default"))
        try await waitForChangeCount(2, in: recorder)
        let manual = try await Self.mode(of: adapter, in: handle)
        XCTAssertEqual(manual, "manual")
        await adapter.close(handle)
    }

    func testAModeTheCLIAnnouncesBeforeItsHandshakeAnswersIsWhereTheSelectorStarts() async throws {
        let transport = HandshakeAnnouncingClaudeTransport(mode: "plan")
        let adapter = ClaudeAdapter(
            executableURL: URL(filePath: "/tmp/fake-claude"),
            transportFactory: { _ in transport }
        )
        let handle = try await adapter.resumeSession(
            providerSessionID: "resumed-in-plan",
            localSessionID: UUID(),
            workspaceURL: URL(filePath: "/tmp/workspace")
        )
        let resumed = try await Self.mode(of: adapter, in: handle)
        XCTAssertEqual(resumed, "plan")
        await adapter.close(handle)
    }

    func testTheAnnouncedModeCrossesTheYHPRouteTheAppShips() async throws {
        let transport = FakeClaudeTransport()
        let routed = YHPProviderCompatibilityAdapter(
            adapter: ClaudeAdapter(
                executableURL: URL(filePath: "/tmp/fake-claude"),
                transportFactory: { _ in transport }
            ),
            manifest: HarnessProtocolCompatibilityManifest.claude()
        )
        let handle = try await routed.createSession(
            CreateHarnessSessionRequest(
                localSessionID: UUID(),
                workspaceURL: URL(filePath: "/tmp/workspace"),
                initialPrompt: nil
            )
        )
        let recorder = ModeAnnouncementRecorder()
        let collector = Task {
            for await event in await routed.events(for: handle) {
                await recorder.append(event.payload)
            }
        }
        defer { collector.cancel() }

        await transport.emit(announcement("acceptEdits"))
        try await waitForChangeCount(1, in: recorder)
        let routedMode = try await Self.mode(of: routed, in: handle)
        XCTAssertEqual(routedMode, "acceptEdits")
        await routed.close(handle)
    }

    @MainActor
    func testTheComposerSelectorFollowsTheApprovalsModeSwitchThroughTheAppModel() async throws {
        let runtime = try makeVersionFixtureRuntime(output: "2.1.281 (Claude Code)")
        defer { try? FileManager.default.removeItem(at: runtime.root) }
        let transport = FakeClaudeTransport()
        let routed = YHPProviderCompatibilityAdapter(
            adapter: ClaudeAdapter(
                executableURL: runtime.executable,
                transportFactory: { _ in transport }
            ),
            manifest: HarnessProtocolCompatibilityManifest.claude()
        )
        let defaults = try XCTUnwrap(
            UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests"))
        )
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults),
            registry: HarnessRegistry { _, _ in routed }
        )
        await model.createSession(
            harness: .claudeCode,
            workspaceURL: URL(filePath: "/tmp/claude-mode-announcement"),
            runtimeExecutableURL: runtime.executable,
            title: "Mode announcement"
        )
        let session = try XCTUnwrap(model.store.selectedSession)
        await model.loadProviderCapabilities(for: session)
        XCTAssertEqual(
            model.providerCapabilitiesBySessionID[session.id].flatMap(Self.permissionMode(in:)),
            "manual"
        )

        await transport.emit(canUseTool(requestID: "edit-card", suggestions: [acceptEditsForSession]))
        var pending: PermissionRequest?
        let deadline = ContinuousClock.now + testWaitLimit
        while pending == nil, ContinuousClock.now < deadline {
            pending = model.transcriptBySessionID[session.id]?.lazy.compactMap { entry in
                guard case let .permission(request, .pending) = entry.content,
                      request.id == "edit-card" else { return nil }
                return request
            }.first
            if pending == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let request = try XCTUnwrap(pending)
        let modeSwitch = try XCTUnwrap(request.actions.first { $0.id == "allow_session" })
        await model.respond(to: request.id, action: modeSwitch, in: session)
        await transport.emit(announcement("acceptEdits"))

        let modeDeadline = ContinuousClock.now + testWaitLimit
        while ContinuousClock.now < modeDeadline,
              model.providerCapabilitiesBySessionID[session.id]
                .flatMap(Self.permissionMode(in:)) != "acceptEdits" {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(
            model.providerCapabilitiesBySessionID[session.id].flatMap(Self.permissionMode(in:)),
            "acceptEdits"
        )
        let savedDeadline = ContinuousClock.now + testWaitLimit
        while ContinuousClock.now < savedDeadline,
              model.store.sessions.first(where: { $0.id == session.id })?.providerOptions["permissionMode"] == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.store.sessions.first { $0.id == session.id }?.providerOptions["permissionMode"], "acceptEdits")
        await model.shutdown()
    }

    private static func permissionMode(in state: ProviderCapabilityState) -> String? {
        state.selectors.first { $0.id == "permissionMode" }?.currentValue
    }

    private static func mode(
        of provider: any ProviderCapabilityProviding,
        in handle: HarnessSessionHandle
    ) async throws -> String? {
        permissionMode(in: try await provider.providerCapabilities(for: handle))
    }

    private static func initializeAnswer(permissionMode: String, model: String? = nil) -> JSONValue {
        var answer: [String: JSONValue] = [
            "models": .array([
                .object([
                    "value": .string("default"),
                    "displayName": .string("Default (recommended)"),
                    "description": .string("Use the default model")
                ]),
                .object([
                    "value": .string("opus"),
                    "displayName": .string("Opus"),
                    "description": .string("Opus for complex work")
                ])
            ]),
            "current_permission_mode": .string(permissionMode),
            "pid": .integer(4242)
        ]
        if let model { answer["current_model"] = .string(model) }
        return .object(answer)
    }

    private func announcement(_ mode: String) -> JSONValue {
        .object([
            "type": .string("system"),
            "subtype": .string("status"),
            "status": .null,
            "permissionMode": .string(mode),
            "uuid": .string(UUID().uuidString.lowercased()),
            "session_id": .string("claude-session")
        ])
    }

    private func canUseTool(requestID: String, suggestions: [JSONValue]) -> JSONValue {
        .object([
            "type": .string("control_request"),
            "request_id": .string(requestID),
            "request": .object([
                "subtype": .string("can_use_tool"),
                "tool_name": .string("Edit"),
                "input": .object(["file_path": .string("/tmp/workspace/notes.md")]),
                "tool_use_id": .string("toolu-\(requestID)"),
                "permission_suggestions": .array(suggestions)
            ])
        ])
    }

    private func waitForPermission(
        in recorder: ModeAnnouncementRecorder,
        id: String,
        timeout: Duration = testWaitLimit
    ) async throws -> PermissionRequest {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let request = await recorder.permission(id: id) { return request }
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTFail("no permission request arrived")
        throw HarnessAdapterError.invalidProviderEvent("no permission request arrived")
    }

    private func waitForChangeCount(
        _ count: Int,
        in recorder: ModeAnnouncementRecorder,
        timeout: Duration = testWaitLimit
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        while await recorder.changeCount < count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(50))
        let observed = await recorder.changeCount
        XCTAssertEqual(observed, count)
    }

    private func makeVersionFixtureRuntime(output: String) throws -> (root: URL, executable: URL) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-claude-mode-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let executable = root.appending(path: "fixture-claude")
        let script = """
        #!/bin/sh
        printf '%s\\n' '\(output)'
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: executable.path(percentEncoded: false)
        )
        return (root, executable)
    }
}

private actor ModeAnnouncementRecorder {
    private var payloads: [HarnessEventPayload] = []

    func append(_ payload: HarnessEventPayload) { payloads.append(payload) }

    var changeCount: Int {
        payloads.filter { $0 == .providerCapabilitiesChanged }.count
    }

    func permission(id: String) -> PermissionRequest? {
        payloads.compactMap { payload -> PermissionRequest? in
            guard case let .permissionRequested(request) = payload,
                  request.id == id else { return nil }
            return request
        }.last
    }
}

private actor InitializeAnsweringClaudeTransport: ClaudeTransport {
    private let response: JSONValue
    private let stream: AsyncStream<ClaudeRawFrame>
    private let continuation: AsyncStream<ClaudeRawFrame>.Continuation

    init(response: JSONValue) {
        self.response = response
        let pair = AsyncStream<ClaudeRawFrame>.makeStream()
        self.stream = pair.stream
        self.continuation = pair.continuation
    }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        value["request"]?["subtype"]?.stringValue == "initialize" ? response : .object([:])
    }

    func send(_ value: JSONValue) async throws {}

    func messages() async -> AsyncStream<ClaudeRawFrame> { stream }

    func stop() async { continuation.finish() }
}

private actor HandshakeAnnouncingClaudeTransport: ClaudeTransport {
    private let mode: String
    private let stream: AsyncStream<ClaudeRawFrame>
    private let continuation: AsyncStream<ClaudeRawFrame>.Continuation

    init(mode: String) {
        self.mode = mode
        let pair = AsyncStream<ClaudeRawFrame>.makeStream()
        self.stream = pair.stream
        self.continuation = pair.continuation
    }

    func start(_ configuration: ClaudeLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: String) async throws -> JSONValue {
        guard value["request"]?["subtype"]?.stringValue == "initialize" else {
            return .object([:])
        }
        let frame: JSONValue = .object([
            "type": .string("system"),
            "subtype": .string("status"),
            "status": .null,
            "permissionMode": .string(mode),
            "uuid": .string(UUID().uuidString.lowercased()),
            "session_id": .string("resumed-in-plan")
        ])
        continuation.yield(ClaudeRawFrame(
            value: frame,
            data: (try? ClaudeWireCodec().encodeLine(frame)) ?? Data()
        ))
        try await Task.sleep(for: .milliseconds(100))
        return .object(["models": .array([])])
    }

    func send(_ value: JSONValue) async throws {}

    func messages() async -> AsyncStream<ClaudeRawFrame> { stream }

    func stop() async { continuation.finish() }
}
