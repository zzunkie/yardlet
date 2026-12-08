import Foundation
import XCTest
@testable import NativeHarnessClient

final class ClaudeMCPElicitationTests: XCTestCase {
    private var schema: JSONValue {
        .object([
            "type": .string("object"),
            "properties": .object([
                "repo": .object(["type": .string("string"), "title": .string("Repository")]),
                "private": .object(["type": .string("boolean"), "title": .string("Private")]),
                "team": .object(["type": .string("string"), "enum": .array([.string("web"), .string("ios")])])
            ]),
            "required": .array([.string("repo")])
        ])
    }

    private func elicitation(_ id: String, mode: String? = nil, schema: JSONValue? = nil,
                             order: [String]? = nil) -> JSONValue {
        var request: [String: JSONValue] = [
            "subtype": .string("elicitation"),
            "mcp_server_name": .string("github"),
            "message": .string("Which repository should I create?")
        ]
        if let mode { request["mode"] = .string(mode) }
        if let schema { request["requested_schema"] = schema }
        if let order { request["property_order"] = .array(order.map(JSONValue.string)) }
        if mode == "url" { request["url"] = .string("https://example.com/sign-in?token=secret") }
        return .object(["type": .string("control_request"), "request_id": .string(id), "request": .object(request)])
    }

    func testTheFormIsReadInTheServersOrderAndOtherModesAreNot() throws {
        let form = ClaudeProtocol.elicitationForm(try XCTUnwrap(
            elicitation("e", schema: schema, order: ["team", "private", "repo"])["request"]))
        guard case let .mcpForm(read, order)? = form else { return XCTFail("the form was not read") }
        XCTAssertEqual(read, schema)
        XCTAssertEqual(order, ["team", "private", "repo"])
        let parsed = try CodexMCPElicitationForm.parse(read, order: order).get()
        XCTAssertEqual(parsed.fields.map(\.id), ["team", "private", "repo"])
        XCTAssertEqual(try CodexMCPElicitationForm.parse(read).get().fields.map(\.id), ["repo", "private", "team"])

        XCTAssertNotNil(ClaudeProtocol.elicitationForm(try XCTUnwrap(elicitation("e", mode: "form", schema: schema)["request"])))
        XCTAssertNil(ClaudeProtocol.elicitationForm(try XCTUnwrap(elicitation("e", mode: "url")["request"])))
        XCTAssertNil(ClaudeProtocol.elicitationForm(try XCTUnwrap(elicitation("e")["request"])))
        XCTAssertNil(ClaudeProtocol.elicitationForm(try XCTUnwrap(
            elicitation("e", schema: .object(["type": .string("array")]))["request"])))
    }

    func testTheAnswerCarriesContentOnlyWhenAccepted() {
        let accepted = ClaudeProtocol.elicitationResponse(requestID: "e1", action: .accept,
                                                          content: .object(["repo": .string("acme/web")]))
        XCTAssertEqual(accepted["type"]?.stringValue, "control_response")
        XCTAssertEqual(accepted["response"]?["subtype"]?.stringValue, "success")
        XCTAssertEqual(accepted["response"]?["request_id"]?.stringValue, "e1")
        XCTAssertEqual(accepted["response"]?["response"],
                       .object(["action": .string("accept"), "content": .object(["repo": .string("acme/web")])]))
        for action in [CodexMCPElicitationAction.decline, .cancel] {
            XCTAssertEqual(ClaudeProtocol.elicitationResponse(requestID: "e1", action: action)["response"]?["response"],
                           .object(["action": .string(action.rawValue)]))
        }
    }

    func testTheAdapterShowsTheFormAnswersItOnceAndDeclinesWhatItCannotShow() async throws {
        let (adapter, transport, handle, recorder, collector) = try await start()
        defer { collector.cancel() }

        await transport.emit(elicitation("url-1", mode: "url"))
        try await waitUntil { await transport.sentValues.count == 1 }
        let declined = await transport.sentValues.last
        XCTAssertEqual(declined?["response"]?["request_id"]?.stringValue, "url-1")
        XCTAssertEqual(declined?["response"]?["response"], .object(["action": .string("decline")]))

        await transport.emit(elicitation("form-1", schema: schema, order: ["team", "repo", "private"]))
        let request = try await waitForPermission(in: recorder, id: "form-1")
        XCTAssertEqual(request.title, "github")
        XCTAssertEqual(request.detail, "Which repository should I create?")
        XCTAssertTrue(request.requiresInAppAnswer)
        XCTAssertEqual(request.structured, .mcpForm(schema: schema, order: ["team", "repo", "private"]))
        await transport.emit(elicitation("form-1", schema: schema))

        try await adapter.respond(to: "form-1", answer: .form(action: .accept, content: .object(["repo": .string("acme/web")])),
                                  in: handle)
        let sent = await transport.sentValues
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.last?["response"]?["response"],
                       .object(["action": .string("accept"), "content": .object(["repo": .string("acme/web")])]))
        await transport.emit(elicitation("form-1", schema: schema))
        try await Task.sleep(for: .milliseconds(100))
        let shown = await recorder.permissions(id: "form-1")
        XCTAssertEqual(shown, 1)
        do {
            try await adapter.respond(to: "form-1", answer: .form(action: .cancel), in: handle)
            XCTFail("an answered form took a second answer")
        } catch HarnessAdapterError.invalidProviderEvent {}

        await transport.emit(elicitation("form-2", schema: schema))
        _ = try await waitForPermission(in: recorder, id: "form-2")
        try await adapter.respond(to: "form-2", decision: .deny, in: handle)
        let denied = await transport.sentValues.last
        XCTAssertEqual(denied?["response"]?["response"], .object(["action": .string("decline")]))
        await adapter.close(handle)
    }

    func testStoppingTheTurnCancelsAPendingForm() async throws {
        let (adapter, transport, handle, recorder, collector) = try await start()
        defer { collector.cancel() }

        await transport.emit(elicitation("form-1", schema: schema))
        _ = try await waitForPermission(in: recorder, id: "form-1")
        try await adapter.interrupt(handle)
        let cancel = await transport.sentValues.last
        XCTAssertEqual(cancel?["response"]?["request_id"]?.stringValue, "form-1")
        XCTAssertEqual(cancel?["response"]?["response"], .object(["action": .string("cancel")]))
        let subtypes = await transport.requestSubtypes
        XCTAssertEqual(subtypes.last, "interrupt")
        try await waitUntil { await recorder.expired().contains("form-1") }
        await adapter.close(handle)
    }

    func testTheFormAndItsAnswerCrossTheYHPRouteTheAppShips() async throws {
        let transport = FakeClaudeTransport()
        let routed = YHPProviderCompatibilityAdapter(
            adapter: ClaudeAdapter(executableURL: URL(filePath: "/tmp/fake-claude"), transportFactory: { _ in transport }),
            manifest: HarnessProtocolCompatibilityManifest.claude()
        )
        let handle = try await routed.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/workspace"), initialPrompt: nil))
        let recorder = ElicitationEventRecorder()
        let collector = Task { for await event in await routed.events(for: handle) { await recorder.append(event.payload) } }
        defer { collector.cancel() }

        await transport.emit(elicitation("form-yhp", schema: schema, order: ["team", "repo", "private"]))
        let request = try await waitForPermission(in: recorder, id: "form-yhp")
        XCTAssertEqual(request.structured, .mcpForm(schema: schema, order: ["team", "repo", "private"]))
        XCTAssertTrue(request.requiresInAppAnswer)
        try await routed.respond(to: "form-yhp", answer: .form(action: .accept, content: .object(["repo": .string("a/b")])),
                                 in: handle)
        let accepted = await transport.sentValues.last
        XCTAssertEqual(accepted?["response"]?["response"],
                       .object(["action": .string("accept"), "content": .object(["repo": .string("a/b")])]))

        await transport.emit(elicitation("form-yhp-2", schema: schema))
        _ = try await waitForPermission(in: recorder, id: "form-yhp-2")
        try await routed.respond(to: "form-yhp-2", answer: .form(action: .cancel), in: handle)
        let cancelled = await transport.sentValues.last
        XCTAssertEqual(cancelled?["response"]?["response"], .object(["action": .string("cancel")]))
        await routed.close(handle)
    }

    func testTheCardAnswersAClaudeFormThroughTheSharedFormRoute() throws {
        let request = PermissionRequest(id: "form-1", title: "github", detail: "Which repository?", command: nil,
                                        structured: .mcpForm(schema: schema, order: ["team", "repo", "private"]),
                                        requiresInAppAnswer: true)
        let card = TranscriptConversationProjection.conversationRequest(
            request, state: .pending, entry: TranscriptEntry(content: .permission(request, state: .pending)))
        guard case let .mcpForm(form)? = card.form else { return XCTFail("the card has no form") }
        XCTAssertEqual(form.fields.map(\.id), ["team", "repo", "private"])
        XCTAssertEqual(card.responses.map(\.route), [
            .answer(.form(action: .decline)), .answer(.form(action: .cancel)), .structured
        ])
        XCTAssertEqual(RemoteApprovalPolicy.choices(for: card)?.count, 3)

        let submit = try XCTUnwrap(card.responses.last)
        var input = ConversationRequestFormInput()
        XCTAssertNil(card.route(for: submit, input: input))
        input.fields = ["repo": .text("acme/web"), "team": .picked(["ios"])]
        XCTAssertEqual(card.route(for: submit, input: input),
                       .answer(.form(action: .accept, content: .object([
                           "repo": .string("acme/web"), "team": .string("ios"), "private": .bool(false)
                       ]))))

        let answered = TranscriptConversationProjection.conversationRequest(
            request, state: .allowed, entry: TranscriptEntry(content: .permission(request, state: .allowed)))
        XCTAssertEqual(answered.state, .answered)
        XCTAssertEqual(answered.stateTitle, L10n.string("Answered"))
        XCTAssertTrue(answered.responses.isEmpty)
    }

    @MainActor
    func testAPhoneAnswersAClaudeFormAsItAnswersACodexOne() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "claude-elicitation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let cli = root.appending(path: "claude-fixture")
        try Data("#!/bin/sh\nif [ \"$1\" = \"--version\" ]; then echo '2.1.337 (Claude Code)'; exit 0; fi\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("ClaudeMCPElicitation")))
        let transport = FakeClaudeTransport()
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry { _, url in
                YHPProviderCompatibilityAdapter(
                    adapter: ClaudeAdapter(executableURL: url, transportFactory: { _ in transport }),
                    manifest: HarnessProtocolCompatibilityManifest.claude())
            },
            preferences: defaults,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        let created = await model.createSession(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: cli, title: "Form")
        let task = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        let bridge = AppModelRemoteBridge(model: model)
        let taskID = task.id.uuidString

        await transport.emit(elicitation("form-1", schema: schema, order: ["team", "repo", "private"]))
        try await waitUntil { bridge.conversation(of: taskID)?.turns.last?.items.contains { $0.requestId == "form-1" } == true }
        let item = try XCTUnwrap(bridge.conversation(of: taskID)?.turns.last?.items.last { $0.requestId == "form-1" })
        XCTAssertEqual(item.requestKind, "form")
        XCTAssertEqual(item.formFields?.map(\.id), ["team", "repo", "private"])
        let submit = try XCTUnwrap(item.choices?.first { $0.role == "primary" })
        let missing = await bridge.perform(.chooseAnswer(taskID: taskID, requestID: "form-1", choice: submit.id))
        XCTAssertEqual(missing?.reason, .form)
        let submitted = await bridge.perform(.chooseAnswer(taskID: taskID, requestID: "form-1", choice: submit.id,
                                                           values: ["repo": .text("acme/web"), "team": .text("ios")]))
        XCTAssertNil(submitted)
        let accepted = await transport.sentValues.last
        XCTAssertEqual(accepted?["response"]?["request_id"]?.stringValue, "form-1")
        XCTAssertEqual(accepted?["response"]?["response"], .object([
            "action": .string("accept"),
            "content": .object(["repo": .string("acme/web"), "team": .string("ios"), "private": .bool(false)])
        ]))

        await transport.emit(elicitation("form-2", schema: schema))
        try await waitUntil { bridge.conversation(of: taskID)?.turns.last?.items.contains { $0.requestId == "form-2" } == true }
        let second = try XCTUnwrap(bridge.conversation(of: taskID)?.turns.last?.items.last { $0.requestId == "form-2" })
        let decline = try XCTUnwrap(second.choices?.first { $0.role == "destructive" })
        let declined = await bridge.perform(.chooseAnswer(taskID: taskID, requestID: "form-2", choice: decline.id))
        XCTAssertNil(declined)
        let sent = await transport.sentValues.last
        XCTAssertEqual(sent?["response"]?["response"], .object(["action": .string("decline")]))
    }

    private func start() async throws -> (ClaudeAdapter, FakeClaudeTransport, HarnessSessionHandle,
                                          ElicitationEventRecorder, Task<Void, Never>) {
        let transport = FakeClaudeTransport()
        let adapter = ClaudeAdapter(executableURL: URL(filePath: "/tmp/fake-claude"), transportFactory: { _ in transport })
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/workspace"), initialPrompt: nil))
        let recorder = ElicitationEventRecorder()
        let collector = Task { for await event in await adapter.events(for: handle) { await recorder.append(event.payload) } }
        return (adapter, transport, handle, recorder, collector)
    }

    private func waitForPermission(in recorder: ElicitationEventRecorder, id: String) async throws -> PermissionRequest {
        try await waitUntil { await recorder.permission(id: id) != nil }
        let request = await recorder.permission(id: id)
        return try XCTUnwrap(request)
    }
}

private actor ElicitationEventRecorder {
    private var payloads: [HarnessEventPayload] = []

    func append(_ payload: HarnessEventPayload) { payloads.append(payload) }

    func permission(id: String) -> PermissionRequest? {
        payloads.compactMap { payload -> PermissionRequest? in
            guard case let .permissionRequested(request) = payload, request.id == id else { return nil }
            return request
        }.last
    }

    func permissions(id: String) -> Int {
        payloads.filter { if case let .permissionRequested(request) = $0 { request.id == id } else { false } }.count
    }

    func expired() -> [String] {
        payloads.compactMap { if case let .permissionExpired(id) = $0 { id } else { nil } }
    }
}
