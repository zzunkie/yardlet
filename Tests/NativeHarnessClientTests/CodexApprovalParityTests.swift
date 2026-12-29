import Foundation
import XCTest
@testable import NativeHarnessClient

final class CodexApprovalParityTests: XCTestCase {

    func testEachPermissionSendsWhatTheCodexAppSends() {
        let expected: [(CodexRunLocation, String?, String?, String?)] = [
            (.askForApproval, ":workspace", "on-request", "user"),
            (.approveForMe, ":workspace", "on-request", "guardian_subagent"),
            (.dangerFullAccess, ":danger-full-access", "never", "user"),
            (.readOnly, ":read-only", "on-request", "user"),
            (.custom, nil, nil, nil)
        ]
        let url = URL(filePath: "/tmp/w")
        for (location, profile, policy, reviewer) in expected {
            for request in [
                CodexProtocol.startThread(id: 1, workspaceURL: url, runLocation: location),
                CodexProtocol.resumeThread(id: 2, threadID: "thread", workspaceURL: url, runLocation: location),
                CodexProtocol.startTurn(id: 3, threadID: "thread", prompt: "go", runLocation: location)
            ] {
                XCTAssertEqual(request.params["permissions"]?.stringValue, profile, "\(location) \(request.method)")
                XCTAssertEqual(request.params["approvalPolicy"]?.stringValue, policy, "\(location) \(request.method)")
                XCTAssertEqual(request.params["approvalsReviewer"]?.stringValue, reviewer, "\(location) \(request.method)")
                XCTAssertNil(request.params["sandbox"])
                XCTAssertNil(request.params["sandboxPolicy"])
            }
        }
        XCTAssertEqual(CodexProtocol.startTurn(id: 4, threadID: "thread", prompt: "go").params["permissions"]?.stringValue,
                       ":workspace")
    }

    @MainActor
    func testATasksSavedPermissionIsItsLevelAndItsChildsOnCodex() {
        for stored in [nil, "automatic", "workspaceWrite", "nonsense"] {
            XCTAssertEqual(CodexRunLocation.restored(from: [CodexRunLocation.storageKey: stored].compactMapValues { $0 }),
                           .askForApproval, stored ?? "nil")
        }
        XCTAssertEqual(CodexRunLocation.restored(from: [CodexRunLocation.storageKey: "readOnly"]), .readOnly)
        XCTAssertEqual(CodexRunLocation.restored(from: [CodexRunLocation.storageKey: "approveForMe"]), .approveForMe)
        XCTAssertNil(CodexRunLocation.askForApproval.storedValue)
        let saved = [CodexRunLocation.storageKey: CodexRunLocation.dangerFullAccess.rawValue]
        XCTAssertEqual(CodexRunLocation.restored(from: saved), .dangerFullAccess)
        XCTAssertEqual(TaskPermissionLevel.level(harness: .codex, options: [CodexRunLocation.storageKey: "approveForMe"]),
                       .standard)
        XCTAssertEqual(CodexRunLocation.approveForMe.freedom, ClaudePermissionMode.freedom(ClaudePermissionMode.auto))

        var session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/w"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "Codex")
        XCTAssertEqual(TaskPermissionLevel.level(of: session), .standard)
        session.providerOptions = saved
        XCTAssertEqual(TaskPermissionLevel.level(of: session), .elevated)

        XCTAssertEqual(AppModel.inheritedOptions(saved, harness: .codex, chosen: [:])[CodexRunLocation.storageKey],
                       CodexRunLocation.dangerFullAccess.rawValue)
    }

    func testTheSavedPermissionGoesIntoTheResumeAndEveryTurn() async throws {
        let transport = FakeCodexTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "thread/resume": [.object(["thread": .object(["id": .string("thread-full")])])],
            "thread/items/list": [.object(["data": .array([])])],
            "turn/start": [.object(["turn": .object(["id": .string("turn-full")])])]
        ])
        let adapter = YHPCodexCompatibilityAdapter(
            adapter: CodexAdapter(executableURL: URL(filePath: "/tmp/codex"), transport: transport),
            manifest: HarnessProtocolCompatibilityManifest.codex())
        let localID = UUID()
        await adapter.setLaunchOptions([CodexRunLocation.storageKey: "approveForMe"], for: localID)
        let handle = try await adapter.resumeSession(providerSessionID: "thread-full", localSessionID: localID,
                                                     workspaceURL: URL(filePath: "/tmp/w"))
        try await adapter.send("again", to: handle)

        let requests = await transport.requests
        for method in ["thread/resume", "turn/start"] {
            let request = try XCTUnwrap(requests.first { $0.method == method })
            XCTAssertEqual(request.params["permissions"]?.stringValue, ":workspace", method)
            XCTAssertEqual(request.params["approvalPolicy"]?.stringValue, "on-request", method)
            XCTAssertEqual(request.params["approvalsReviewer"]?.stringValue, "guardian_subagent", method)
        }
        await adapter.close(handle)
    }

    func testATurnThatMayWriteGetsItsThreadsVisualizationFolder() async throws {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appending(path: "yardlet-visualization-folders-\(UUID().uuidString)")
        defer { try? manager.removeItem(at: root) }
        let home = root.appending(path: "codex")
        try manager.createDirectory(at: home, withIntermediateDirectories: true)
        let folders = CodexVisualizationFolders(codexHome: home, listURL: root.appending(path: "yardlet/visualization-folders.txt"))
        let thread = "01a1f0fe-e8c0-7abc-8def-0123456789ab"
        XCTAssertEqual(CodexVisualizationFolders.date(threadID: thread), "2026/11/18")
        XCTAssertNil(CodexVisualizationFolders.date(threadID: "4b0d4c7e-2a4e-4f5a-9a77-4cbe1c1a3f10"), "Not a UUIDv7")
        let folder = try XCTUnwrap(folders.folder(threadID: thread))
        XCTAssertEqual(folder.path(percentEncoded: false), home.appending(path: "visualizations/2026/11/18/\(thread)/").path(percentEncoded: false))

        let transport = FakeCodexTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "thread/resume": [.object(["thread": .object(["id": .string(thread)])])],
            "thread/items/list": [.object(["data": .array([])])],
            "turn/start": ["turn-1", "turn-2", "turn-3"].map { .object(["turn": .object(["id": .string($0)])]) },
            "thread/delete": [.object([:])]
        ])
        let adapter = CodexAdapter(executableURL: URL(filePath: "/tmp/codex"), transport: transport,
                                   visualizationFolders: folders)
        let workspace = URL(filePath: "/tmp/w")
        let handle = try await adapter.resumeSession(providerSessionID: thread, localSessionID: UUID(), workspaceURL: workspace)
        func end(_ turn: String) async throws {
            await transport.emit(method: "turn/completed", params: .object([
                "threadId": .string(thread), "turn": .object(["id": .string(turn), "status": .string("completed")])]))
            try await waitUntil { await adapter.activeTurnID(for: handle) == nil }
        }
        func roots() async -> JSONValue? {
            await transport.requests.last { $0.method == "turn/start" }?.params["runtimeWorkspaceRoots"]
        }

        try await adapter.send("Chart it.", to: handle)
        let sent = await roots()
        XCTAssertEqual(sent, .array([.string("/tmp/w"), .string(folder.standardizedFileURL.path(percentEncoded: false))]))
        XCTAssertTrue(manager.fileExists(atPath: folder.path(percentEncoded: false)))
        try await end("turn-1")
        XCTAssertFalse(manager.fileExists(atPath: home.appending(path: "visualizations").path(percentEncoded: false)))

        try await adapter.send("Chart it again.", to: handle)
        try "<p>chart</p>".write(to: folder.appending(path: "chart.html"), atomically: true, encoding: .utf8)
        try await end("turn-2")
        XCTAssertTrue(manager.fileExists(atPath: folder.appending(path: "chart.html").path(percentEncoded: false)))

        try await adapter.selectRunLocation(.readOnly, for: handle)
        try await adapter.send("Explain it.", to: handle)
        let readOnly = await roots()
        XCTAssertNil(readOnly)

        let other = try XCTUnwrap(folders.folder(threadID: "01a1f0fe-e8c0-7abc-8def-0123456789ac"))
        try manager.createDirectory(at: other, withIntermediateDirectories: true)
        folders.remove(threadID: "01a1f0fe-e8c0-7abc-8def-0123456789ac")
        try await adapter.deleteThread(handle)
        XCTAssertFalse(manager.fileExists(atPath: folder.path(percentEncoded: false)))
        XCTAssertTrue(manager.fileExists(atPath: other.path(percentEncoded: false)))
        XCTAssertFalse(manager.fileExists(atPath: folders.listURL.path(percentEncoded: false)), "Nothing left listed")
        await adapter.close(handle)
    }

    @MainActor
    func testChoosingAPermissionKeepsItWithTheTask() async throws {
        let adapter = FakeHarnessAdapter(kind: .codex)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests")))
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults),
                             registry: HarnessRegistry { _, _ in adapter })
        let created = await model.createSession(harness: .codex, workspaceURL: URL(filePath: "/tmp/run-location"),
                                                runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "Full access")
        let task = try XCTUnwrap(created)
        await model.selectCodexRunLocation(.dangerFullAccess, for: task)

        let saved = try XCTUnwrap(model.store.sessions.first { $0.id == task.id })
        XCTAssertEqual(saved.providerOptions[CodexRunLocation.storageKey], "dangerFullAccess")
        XCTAssertEqual(model.composerCodexCapabilities(for: saved).selectedRunLocation, .dangerFullAccess)
        XCTAssertEqual(model.sessionToolPermission(of: saved), .elevated)
        await model.selectCodexRunLocation(.askForApproval, for: saved)
        XCTAssertNil(model.store.sessions.first { $0.id == task.id }?.providerOptions[CodexRunLocation.storageKey])
        await model.shutdown()
    }

    private func elicitation(connector: String, persist: JSONValue?, thread: String = "thread",
                             turn: String = "turn") -> CodexServerRequestState {
        var meta: [String: JSONValue] = [
            "codex_approval_kind": .string("mcp_tool_call"),
            "connector_id": .string(connector),
            "tool_name": .string("js"),
            "tool_params": .object(["app": .string("com.naver.Whale")])
        ]
        if let persist { meta["persist"] = persist }
        return CodexServerRequestState(
            id: "s:1", method: "mcpServer/elicitation/request", kind: .mcpElicitation,
            threadID: thread, turnID: turn, itemID: nil,
            params: .object([
                "threadId": .string(thread), "turnId": .string(turn), "serverName": .string("cua_repl"),
                "mode": .string("form"), "message": .string("Allow Computer Use to use \"Whale\"?"),
                "requestedSchema": .object(["type": .string("object"), "properties": .object([:])]),
                "_meta": .object(meta)
            ]),
            resolution: .pending)
    }

    private func results(_ responses: [ConversationRequestResponse]) -> [JSONValue?] {
        responses.map { response in
            guard case let .codex(answer) = response.route else { return nil }
            return answer.result(for: "mcpServer/elicitation/request")
        }
    }

    func testComputerUseAsksOnceForTheConversationOrForGood() {
        let responses = CodexRequestResponseProjection.responses(
            for: elicitation(connector: "computer-use", persist: .array([.string("session"), .string("always")])))
        XCTAssertEqual(responses.map(\.title),
                       [L10n.string("Deny"), L10n.string("Always allow"), L10n.string("Allow this conversation")])
        XCTAssertEqual(responses.map(\.role), [.destructive, .secondary, .primary])
        XCTAssertEqual(results(responses), [
            .object(["action": .string("decline")]),
            .object(["action": .string("accept"), "content": .object([:]),
                     "_meta": .object(["persist": .string("always")])]),
            .object(["action": .string("accept"), "content": .object([:]),
                     "_meta": .object(["persist": .string("session")])])
        ])

        let sessionOnly = CodexRequestResponseProjection.responses(
            for: elicitation(connector: "computer-use", persist: .string("session")))
        XCTAssertEqual(sessionOnly.map(\.title), [L10n.string("Deny"), L10n.string("Allow this conversation")])
    }

    func testAnotherToolApprovalAllowsOnceByDefault() {
        let responses = CodexRequestResponseProjection.responses(
            for: elicitation(connector: "github", persist: .array([.string("session")])))
        XCTAssertEqual(responses.map(\.title),
                       [L10n.string("Deny"), L10n.string("Allow this conversation"), L10n.string("Allow once")])
        XCTAssertEqual(responses.map(\.role), [.destructive, .secondary, .primary])
        XCTAssertEqual(results(responses).last, .object(["action": .string("accept"), "content": .object([:])]))

        let noPersist = CodexRequestResponseProjection.responses(for: elicitation(connector: "github", persist: nil))
        XCTAssertEqual(noPersist.map(\.title), [L10n.string("Deny"), L10n.string("Allow once")])
    }

    @MainActor
    func testAYardletConnectorApprovalNamesTheAccountTheCallActsIn() {
        ConnectorToolLabels.shared.update([ConnectorRecord(
            name: "Gmail", slug: "gmail", serverURL: URL(string: "https://gmail.googleapis.com/gmail/v1/")!,
            status: .connected, tools: [.object(["name": .string("send_message")])], presetID: "gmail", localService: .gmail, account: "person@example.test")])
        defer { ConnectorToolLabels.shared.update([]) }
        func approval(server: String, account: String?) -> CodexServerRequestState {
            var parameters: [String: JSONValue] = ["to": .string("bob@example.com")]
            parameters["account"] = account.map(JSONValue.string)
            return CodexServerRequestState(
                id: "s:3", method: "mcpServer/elicitation/request", kind: .mcpElicitation,
                threadID: "thread", turnID: "turn", itemID: nil,
                params: .object([
                    "threadId": .string("thread"), "turnId": .string("turn"), "serverName": .string(server),
                    "mode": .string("form"), "message": .string("Allow the yardlet MCP server to run tool \"gmail_send_message\"?"),
                    "requestedSchema": .object(["type": .string("object"), "properties": .object([:])]),
                    "_meta": .object(["codex_approval_kind": .string("mcp_tool_call"), "tool_name": .string("gmail_send_message"),
                                      "tool_params": .object(parameters)])
                ]),
                resolution: .pending)
        }
        XCTAssertEqual(CodexRequestResponseProjection.request(approval(server: "yardlet", account: "work@example.test")).detail,
                       L10n.format("Account: %@", "work@example.test"))
        XCTAssertNil(CodexRequestResponseProjection.request(approval(server: "yardlet", account: nil)).detail)
        XCTAssertNil(CodexRequestResponseProjection.request(approval(server: "gmail", account: "work@example.test")).detail,
                     "Another server's tool is its own")
    }

    func testAnElicitationThatIsNotAToolApprovalKeepsItsAnswers() {
        let request = CodexServerRequestState(
            id: "s:2", method: "mcpServer/elicitation/request", kind: .mcpElicitation,
            threadID: "thread", turnID: nil, itemID: nil,
            params: .object(["mode": .string("form"), "message": .string("Pick one"),
                             "requestedSchema": .object(["type": .string("object"), "properties": .object([:])])]),
            resolution: .pending)
        XCTAssertEqual(CodexRequestResponseProjection.responses(for: request).map(\.title),
                       [L10n.string("Decline"), L10n.string("Cancel"), L10n.string("Submit")])
    }

    func testThePersistChoiceReachesCodexThroughTheYHPRoute() async throws {
        let transport = FakeCodexTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "thread/start": [.object(["thread": .object(["id": .string("thread-cua")])])]
        ])
        let adapter = YHPCodexCompatibilityAdapter(
            adapter: CodexAdapter(executableURL: URL(filePath: "/tmp/codex"), transport: transport),
            manifest: HarnessProtocolCompatibilityManifest.codex())
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/w"), initialPrompt: nil))
        let presentation = try await adapter.presentationStates(for: handle)
        let watcher = Task { for await _ in presentation {} }
        defer { watcher.cancel() }
        let params = try XCTUnwrap(elicitation(connector: "computer-use", persist: .array([.string("session")]),
                                               thread: "thread-cua").params)
        await transport.emitServerRequest(id: .integer(7), method: "mcpServer/elicitation/request", params: params)
        try await waitUntil { (try? await adapter.presentationState(for: handle))?.serverRequestsByID["i:7"] != nil }

        try await adapter.respond(to: "i:7", response: CodexMCPToolApproval.accept("session"), in: handle)
        let sent = await transport.sentResponses.last?.result
        XCTAssertEqual(sent, .object(["action": .string("accept"), "content": .object([:]),
                                      "_meta": .object(["persist": .string("session")])]))
        await adapter.close(handle)
    }

    func testStoppingDeclinesWhatWaitsBeforeTheTurnIsInterrupted() async throws {
        let transport = FakeCodexTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "thread/start": [.object(["thread": .object(["id": .string("thread-stop")])])],
            "turn/start": [.object(["turn": .object(["id": .string("turn-stop")])])],
            "turn/interrupt": [.object([:])]
        ])
        let adapter = YHPCodexCompatibilityAdapter(
            adapter: CodexAdapter(executableURL: URL(filePath: "/tmp/codex"), transport: transport),
            manifest: HarnessProtocolCompatibilityManifest.codex())
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/w"), initialPrompt: nil))
        let presentation = try await adapter.presentationStates(for: handle)
        let watcher = Task { for await _ in presentation {} }
        defer { watcher.cancel() }
        try await adapter.send("use Whale", to: handle)
        let params = try XCTUnwrap(elicitation(connector: "computer-use", persist: .array([.string("session")]),
                                               thread: "thread-stop", turn: "turn-stop").params)
        await transport.emitServerRequest(id: .integer(8), method: "mcpServer/elicitation/request", params: params)
        await transport.emitServerRequest(id: .integer(9), method: "item/commandExecution/requestApproval", params: .object([
            "threadId": .string("thread-stop"), "turnId": .string("turn-stop"), "command": .string("open -a Whale")
        ]))
        try await waitUntil {
            let state = try? await adapter.presentationState(for: handle)
            return state?.serverRequestsByID["i:8"] != nil && state?.serverRequestsByID["i:9"] != nil
        }

        await transport.suspendNextRequest("turn/interrupt")
        let stop = Task { try await adapter.interrupt(handle) }
        try await waitUntil { await transport.isRequestSuspended }
        let answered = await transport.sentResponses.map(\.result)
        XCTAssertEqual(answered.count, 2)
        XCTAssertTrue(answered.contains(.object(["action": .string("decline")])))
        XCTAssertTrue(answered.contains(.object(["decision": .string("decline")])))
        await transport.releaseSuspendedRequest()
        try await stop.value
        let state = try await adapter.presentationState(for: handle)
        XCTAssertEqual(state.serverRequestsByID["i:8"]?.resolution, .resolved(.object(["action": .string("decline")])))
        XCTAssertEqual(CodexRequestResponseProjection.state(try XCTUnwrap(state.serverRequestsByID["i:9"]).resolution),
                       .denied)
        await adapter.close(handle)
    }

    @MainActor
    func testTheComposerSaysAQuestionOrFormIsDeclinedFromTheDockedRequests() throws {
        for (method, kind) in [("item/tool/requestUserInput", CodexServerRequestKind.toolUserInput),
                               ("mcpServer/elicitation/request", .mcpElicitation)] {
            let turn = CodexTurnState(id: "t", status: .inProgress, startedAt: nil, completedAt: nil,
                durationMilliseconds: nil, itemsView: .full, items: [], itemsNextCursor: nil, plan: nil, tokenUsage: nil,
                error: nil, raw: .object([:]))
            let state = CodexTaskState(
                thread: CodexThreadState(id: "thread", sessionID: "thread", name: nil, preview: "", workspacePath: nil,
                    cliVersion: nil, modelProvider: nil, parentThreadID: nil, forkedFromID: nil, status: .idle,
                    canAcceptDirectInput: true, createdAt: nil, updatedAt: nil, turns: [turn], turnsNextCursor: nil,
                    turnsBackwardsCursor: nil, itemsBackwardsCursor: nil, raw: .object([:])),
                serverRequestsByID: ["r": CodexServerRequestState(id: "r", method: method, kind: kind, threadID: "thread",
                    turnID: "t", itemID: nil, params: nil, resolution: .pending)])
            let docked = CodexConversationProjection.pendingRequests(in: state).map(DockedRequestWait.init)
            XCTAssertEqual(docked.map(\.id), ["r"], method)
            XCTAssertEqual(ApprovalWaitSend(harness: .codex, docked: docked, isBoundForm: { _ in false }),
                           .declinesAndSteers, method)
        }
        XCTAssertNil(ApprovalWaitSend(harness: .codex, docked: [], isBoundForm: { _ in true }))
    }

    @MainActor
    func testThePersonsMessageSteersIntoTheTurnAndThenDeclinesWhatWaits() async throws {
        for (routed, mode) in [(false, FollowUpMode.steer), (true, .steer), (false, .queue)] {
            let fixture = try CommandFixture(routed: routed)
            defer { fixture.cleanup() }
            let model = fixture.model, transport = fixture.transport, id = fixture.session.id
            model.preferences.set(mode.rawValue, forKey: FollowUpMode.preferenceKey)
            defer { model.preferences.removeObject(forKey: FollowUpMode.preferenceKey) }
            await transport.enqueue(method: "turn/steer", result: .object(["turnId": .string("turn-1")]))
            await model.submitCodex(CodexComposerDraft(inputs: [.text("Clean the build")]), action: .automatic,
                                    to: fixture.session)
            await transport.emit(method: "turn/started", params: .object(["threadId": .string("original"),
                "turn": .object(["id": .string("turn-1"), "status": .string("inProgress"), "items": .array([])])]))
            try await waitUntil { model.codexPresentationBySessionID[id]?.activeTurnID == "turn-1" }
            await transport.emitServerRequest(id: .integer(9), method: "item/commandExecution/requestApproval", params: .object([
                "threadId": .string("original"), "turnId": .string("turn-1"), "itemId": .string("cmd-1"),
                "command": .string("rm -rf build")
            ]))
            try await waitUntil {
                model.store.sessions.first.map { model.pendingApprovals(in: $0).count } == 1
            }

            await transport.suspendNextRequest("turn/steer")
            let task = try XCTUnwrap(model.store.sessions.first)
            let send = Task {
                await model.sendPersonsCodexDraft(CodexComposerDraft(inputs: [.text("What does it delete?")]),
                                                  action: .automatic, to: task)
            }
            try await waitUntil { await transport.isRequestSuspended }
            let early = await transport.sentResponses
            XCTAssertTrue(early.isEmpty, "routed: \(routed): nothing is answered before the message is in the turn")
            await transport.releaseSuspendedRequest()
            await send.value
            let answered = await transport.sentResponses.map(\.result)
            XCTAssertEqual(answered, [.object(["decision": .string("decline")])], "routed: \(routed)")
            let steer = await transport.requests.last { $0.method == "turn/steer" }
            XCTAssertEqual(steer?.params["input"]?.arrayValue?.first?["text"], .string("What does it delete?"))
            try await waitUntil { model.store.sessions.first.map { model.pendingApprovals(in: $0).isEmpty } == true }
            await model.shutdown()
        }
    }

    @MainActor
    func testAMessageThatComesBackAnswersNothing() async throws {
        let fixture = try CommandFixture(routed: false)
        defer { fixture.cleanup() }
        let model = fixture.model, transport = fixture.transport, id = fixture.session.id
        await model.submitCodex(CodexComposerDraft(inputs: [.text("Clean the build")]), action: .automatic,
                                to: fixture.session)
        await transport.emit(method: "turn/started", params: .object(["threadId": .string("original"),
            "turn": .object(["id": .string("turn-1"), "status": .string("inProgress"), "items": .array([])])]))
        try await waitUntil { model.codexPresentationBySessionID[id]?.activeTurnID == "turn-1" }
        await transport.emitServerRequest(id: .integer(9), method: "item/commandExecution/requestApproval", params: .object([
            "threadId": .string("original"), "turnId": .string("turn-1"), "itemId": .string("cmd-1"),
            "command": .string("rm -rf build")
        ]))
        try await waitUntil { model.store.sessions.first.map { model.pendingApprovals(in: $0).count } == 1 }

        await model.sendPersonsCodexDraft(CodexComposerDraft(inputs: [.text("What does it delete?")]), action: .automatic,
                                          to: try XCTUnwrap(model.store.sessions.first))
        let answered = await transport.sentResponses
        XCTAssertTrue(answered.isEmpty, "the agent never read the message, so its request still waits")
        XCTAssertEqual(model.pendingApprovals(in: try XCTUnwrap(model.store.sessions.first)).count, 1)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: id).text, "What does it delete?")
        await model.shutdown()
    }

    func testStoppingWithOnlyARequestLeftAnswersItInsteadOfFailing() async throws {
        let transport = FakeCodexTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "thread/start": [.object(["thread": .object(["id": .string("thread-idle")])])]
        ])
        let adapter = CodexAdapter(executableURL: URL(filePath: "/tmp/codex"), transport: transport)
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/w"), initialPrompt: nil))
        var params = try XCTUnwrap(elicitation(connector: "computer-use", persist: nil).params?.objectValue)
        params["threadId"] = .string("thread-idle")
        params["turnId"] = .null
        await transport.emitServerRequest(id: .integer(3), method: "mcpServer/elicitation/request", params: .object(params))
        try await waitUntil { (try? await adapter.presentationState(for: handle))?.serverRequestsByID["i:3"] != nil }

        try await adapter.interrupt(handle)
        let answered = await transport.sentResponses.map(\.result)
        XCTAssertEqual(answered, [.object(["action": .string("decline")])])
        let methods = await transport.requestMethods
        XCTAssertFalse(methods.contains("turn/interrupt"))

        try await adapter.interrupt(handle)
        do {
            try await adapter.respond(to: "i:3", response: .mcpElicitation(action: .accept), in: handle)
            XCTFail("An answered request was answered again")
        } catch is HarnessRequestAlreadyAnswered {}
        let sentAfter = await transport.sentResponses.count
        XCTAssertEqual(sentAfter, 1)
        let state = try await adapter.presentationState(for: handle)
        XCTAssertEqual(state.serverRequestsByID["i:3"]?.resolution, .resolved(.object(["action": .string("decline")])))
        do {
            try await adapter.respond(to: "i:99", response: .mcpElicitation(action: .accept), in: handle)
            XCTFail("An unknown request was answered")
        } catch {}
        await adapter.close(handle)
    }

    func testAStopThatArrivesAfterTheTurnEndedIsNotAFailure() async throws {
        let transport = FakeCodexTransport(responses: [
            "initialize": [.object(["platformOs": .string("macos")])],
            "thread/start": [.object(["thread": .object(["id": .string("thread-late")])])],
            "turn/start": ["turn-1", "turn-2", "turn-3"].map { .object(["turn": .object(["id": .string($0)])]) }
        ], errorResponses: ["turn/interrupt": [
            .object(["code": .integer(-32600), "message": .string("no active turn to interrupt")]),
            .object(["code": .integer(-32600), "message": .string("expected active turn id turn-3 but found turn-4")])
        ]])
        let adapter = CodexAdapter(executableURL: URL(filePath: "/tmp/codex"), transport: transport)
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: "/tmp/w"), initialPrompt: nil))
        try await adapter.send("run it", to: handle)
        await transport.emitServerRequest(id: .integer(4), method: "item/commandExecution/requestApproval", params: .object([
            "threadId": .string("thread-late"), "turnId": .string("turn-1"), "command": .string("sleep 60"),
            "availableDecisions": .array([.string("accept"), .string("cancel")])
        ]))
        try await waitUntil { (try? await adapter.presentationState(for: handle))?.serverRequestsByID["i:4"] != nil }
        try await adapter.respond(to: "i:4", response: .command(.cancel), in: handle)
        await transport.emit(method: "turn/completed", params: .object([
            "threadId": .string("thread-late"),
            "turn": .object(["id": .string("turn-1"), "status": .string("interrupted"), "error": .null, "items": .array([])])
        ]))
        try await waitUntil { await adapter.activeTurnID(for: handle) == nil }

        try await adapter.interrupt(handle)
        do {
            try await adapter.respond(to: "i:4", response: .command(.cancel), in: handle)
            XCTFail("The answer was taken a second time")
        } catch is HarnessRequestAlreadyAnswered {}
        let interrupts = await transport.requestMethods.filter { $0 == "turn/interrupt" }
        XCTAssertTrue(interrupts.isEmpty)
        let answers = await transport.sentResponses.count
        XCTAssertEqual(answers, 1)

        try await adapter.send("again", to: handle)
        try await adapter.interrupt(handle)
        try await adapter.send("once more", to: handle)
        do {
            try await adapter.interrupt(handle)
            XCTFail("A refused stop was not reported")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("expected active turn id"))
        }
        await adapter.close(handle)
    }
}
