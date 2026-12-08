import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class ExternalAgentBridgeTests: XCTestCase {
    private final class Host: ExternalAgentHosting {
        var calls: [(tool: String, client: String)] = []
        var cards = 0
        var added: [ExternalAgentApproval] = []
        var removed: [UUID] = []
        var result = AgentToolResult.text("done")

        func externalAgentApprovalCard(tool: String, arguments: ToolJSON, client: String,
                                       callerID: UUID) async -> Result<ExternalAgentApprovalCard, ExternalAgentRefusal> {
            cards += 1
            return .success(ExternalAgentApprovalCard(target: "Project: Yardlet", preview: arguments["prompt"]?.stringValue
                ?? arguments["message"]?.stringValue ?? ""))
        }

        func callExternalAgentTool(named name: String, arguments: ToolJSON, client: String,
                                   callerID: UUID) async -> AgentToolResult {
            calls.append((name, client))
            return result
        }

        func externalAgentApprovalsChanged(added: ExternalAgentApproval?, removed: [UUID],
                                           isPending: @escaping @MainActor (UUID) -> Bool) {
            if let added { self.added.append(added) }
            self.removed += removed
        }
    }

    private final class Listener: ExternalAgentListening {
        var stopped = false
        func stop() { stopped = true }
    }

    private var directory: URL!
    private var defaults: UserDefaults!
    private var listeners: [(path: String, listener: Listener)] = []

    override func setUp() async throws {
        directory = URL(filePath: "/tmp/yx-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
            .appending(path: ExternalAgentToolCatalog.directoryName, directoryHint: .isDirectory)
        defaults = UserDefaults(suiteName: "ExternalAgentBridgeTests-\(UUID().uuidString)")
        listeners = []
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: directory.deletingLastPathComponent())
    }

    private func bridge(timeout: Duration = .seconds(60), host: Host? = nil,
                        realSocket: Bool = false) -> (ExternalAgentBridge, Host) {
        let host = host ?? Host()
        let bridge = ExternalAgentBridge(environment: ExternalAgentBridge.Environment(
            directory: directory, defaults: defaults, helperPath: "/Applications/Yardlet.app/Contents/Helpers/yardlet-mcp",
            approvalTimeout: timeout,
            listen: { [unowned self] path, handler in
                if realSocket { return try UnixSocketListener(path: path, cancelsOnHangUp: true, handler: handler) }
                let listener = Listener()
                listeners.append((path, listener))
                return listener
            }))
        bridge.host = host
        return (bridge, host)
    }

    private func token() throws -> String {
        try String(contentsOf: directory.appending(path: ExternalAgentToolCatalog.tokenName), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func call(_ bridge: ExternalAgentBridge, _ tool: String, _ arguments: ToolJSON = .object([:]),
                      token: String? = nil, client: String = "Hermes", method: String? = nil) async throws
        -> AgentToolResult {
        let call = AgentToolCall(token: try token ?? self.token(), session: ExternalAgentToolCatalog.session(for: client),
                                 tool: tool, arguments: arguments, method: method)
        let reply = await bridge.respond(to: try JSONEncoder().encode(call))
        return try JSONDecoder().decode(AgentToolResult.self, from: reply)
    }

    func testOffByDefaultListensNowhereAndRefusesCalls() async throws {
        let (bridge, host) = bridge()
        bridge.start()
        XCTAssertFalse(bridge.isOn)
        XCTAssertTrue(listeners.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
        let result = try await call(bridge, SessionToolCatalog.listTasks, token: "guess")
        XCTAssertEqual(result.failure?.kind, .refused)
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testTurningOnWritesAPrivateTokenAndTurningOffLeavesNothing() async throws {
        let (bridge, host) = bridge()
        bridge.setOn(true)
        XCTAssertTrue(ExternalAgentBridgePreference.isOn(in: defaults))
        let token = try token()
        XCTAssertEqual(token.count, 64)
        XCTAssertTrue(token.allSatisfy(\.isHexDigit))
        let file = try FileManager.default.attributesOfItem(atPath: bridge.tokenURL.path(percentEncoded: false))
        XCTAssertEqual((file[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        let folder = try FileManager.default.attributesOfItem(atPath: directory.path(percentEncoded: false))
        XCTAssertEqual((folder[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual(listeners.map(\.path), [bridge.socketURL.path(percentEncoded: false)])
        let (relaunched, _) = self.bridge()
        relaunched.start()
        XCTAssertTrue(relaunched.isOn)
        XCTAssertEqual(try self.token(), token, "Launching with the bridge on keeps the token")
        relaunched.shutDown()
        _ = try await call(bridge, SessionToolCatalog.listProjects)
        XCTAssertEqual(host.calls.map(\.tool), [SessionToolCatalog.listProjects])

        bridge.rotateToken()
        let rotated = try self.token()
        XCTAssertNotEqual(rotated, token)
        let stale = try await call(bridge, SessionToolCatalog.listProjects, token: token)
        XCTAssertEqual(stale.failure?.kind, .refused)

        bridge.setOn(false)
        XCTAssertTrue(listeners[0].listener.stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)))
        let off = try await call(bridge, SessionToolCatalog.listProjects, token: rotated)
        XCTAssertEqual(off.text, ExternalAgentToolCatalog.bridgeOff.text)
        XCTAssertEqual(host.calls.count, 1)
    }

    func testWrongTokensAndUnsafeNamesAreRefused() async throws {
        let (bridge, host) = bridge()
        bridge.setOn(true)
        let wrong = try await call(bridge, SessionToolCatalog.listTasks, token: String(repeating: "0", count: 64))
        XCTAssertEqual(wrong.failure?.kind, .refused)
        let empty = try await call(bridge, SessionToolCatalog.listTasks, token: "")
        XCTAssertEqual(empty.failure?.kind, .refused)
        for name in ["Hermes\nAllow once", "Hermes\u{202E}", "", String(repeating: "a", count: 41), "Her\"mes", "x→y",
                     "a" + String(repeating: "\u{20D7}", count: 200), "하네스", "\u{0627}\u{0644}"] {
            XCTAssertNil(ExternalAgentToolCatalog.clientName(name), name)
            let result = try await call(bridge, SessionToolCatalog.listTasks, client: name)
            XCTAssertEqual(result.failure?.kind, .invalidArguments, name)
        }
        XCTAssertEqual(ExternalAgentToolCatalog.clientName("  Claude Desktop (2) "), "Claude Desktop (2)")
        XCTAssertEqual(ExternalAgentToolCatalog.clientName("Hermes_1.0"), "Hermes_1.0")
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testOnlyTheFiveDelegationToolsAreListedOrRun() async throws {
        let (bridge, host) = bridge()
        bridge.setOn(true)
        let reply = await bridge.respond(to: try JSONEncoder().encode(AgentToolCall(
            token: try token(), session: "external:Hermes", tool: "", arguments: .object([:]),
            method: AgentToolCall.listMethod)))
        let listed = try JSONDecoder().decode(AgentToolList.self, from: reply).tools.compactMap { $0["name"]?.stringValue }
        XCTAssertEqual(Set(listed), ["list_projects", "list_tasks", "read_task", "create_task", "send_message_to_task"])
        for tool in ["browser_navigate", "mac_screenshot", "simulator_tap", "read_terminal", "archive_task",
                     "create_project", "hide_project", "create_scheduled_task", "run_agent", "run_yardlet_script",
                     "call_yardlet_tool", "gmail_send", "browser_fill_credential", "update_setting", "wait_tasks"] {
            let result = try await call(bridge, tool)
            XCTAssertEqual(result.failure?.kind, .unknownTool, tool)
        }
        let widened = try await call(bridge, SessionToolCatalog.createTask,
                                     .object(["prompt": .string("hi"), "permissionMode": .string("bypassPermissions")]))
        XCTAssertEqual(widened.failure?.kind, .invalidArguments)
        XCTAssertTrue(host.calls.isEmpty)
        XCTAssertTrue(bridge.approvals.isEmpty)
    }

    func testWritesRunOnlyAfterTheyAreAllowedOnce() async throws {
        let (bridge, host) = bridge()
        bridge.setOn(true)
        let token = try token()
        let allowed = Task { try await self.call(bridge, SessionToolCatalog.createTask,
                                                 .object(["prompt": .string("Fix the login bug")]), token: token) }
        try await waitUntil { bridge.approvals.count == 1 }
        let card = try XCTUnwrap(bridge.approvals.first)
        XCTAssertEqual(card.client, "Hermes")
        XCTAssertTrue(card.title.contains("Hermes"))
        XCTAssertTrue(card.message.contains("Fix the login bug"))
        XCTAssertTrue(card.message.contains("Project: Yardlet"))
        XCTAssertEqual(host.added.map(\.id), [card.id])
        XCTAssertTrue(host.calls.isEmpty, "Nothing runs before the person answers")
        bridge.answer(card.id, allow: true)
        let done = try await allowed.value
        XCTAssertEqual(done.text, "done")
        XCTAssertEqual(host.calls.map(\.tool), [SessionToolCatalog.createTask])
        XCTAssertEqual(host.removed, [card.id])

        let denied = Task { try await self.call(bridge, SessionToolCatalog.sendMessageToTask,
                                                .object(["task_id": .string(UUID().uuidString), "message": .string("hi")]),
                                                token: token) }
        try await waitUntil { bridge.approvals.count == 1 }
        bridge.answer(try XCTUnwrap(bridge.approvals.first).id, allow: false)
        let refusal = try await denied.value
        XCTAssertEqual(refusal.failure?.kind, .refused)
        XCTAssertEqual(host.calls.count, 1)
    }

    func testUnansweredWritesExpireAndTurningOffDeniesThem() async throws {
        let (bridge, host) = bridge(timeout: .milliseconds(50))
        bridge.setOn(true)
        let expired = try await call(bridge, SessionToolCatalog.createTask, .object(["prompt": .string("hi")]))
        XCTAssertEqual(expired.failure?.kind, .refused)
        XCTAssertTrue(bridge.approvals.isEmpty)

        let (lasting, lastingHost) = self.bridge(timeout: .seconds(600))
        lasting.setOn(true)
        let token = try token()
        let pending = Task { try await self.call(lasting, SessionToolCatalog.createTask,
                                                 .object(["prompt": .string("hi")]), token: token) }
        try await waitUntil { lasting.approvals.count == 1 }
        lasting.setOn(false)
        let refused = try await pending.value
        XCTAssertEqual(refused.failure?.kind, .refused)
        XCTAssertTrue(lasting.approvals.isEmpty)
        XCTAssertTrue(host.calls.isEmpty)
        XCTAssertTrue(lastingHost.calls.isEmpty)
    }

    func testReadResultsLeaveWithoutSecrets() async throws {
        let (bridge, host) = bridge()
        bridge.setOn(true)
        let key = "sk-ant-api03-" + String(repeating: "Ab1", count: 16)
        let bearer = "Bearer " + String(repeating: "x9", count: 16)
        let pem = "-----BEGIN RSA PRIVATE KEY-----\nMIIEpAIBAAKCAQEA\n-----END RSA PRIVATE KEY-----"
        bridge.vaultValues = {
            var values = VaultScrubList()
            values.add("hunter22")
            return values
        }
        let setup = "otpauth://totp/Acme:me?secret=JBSWY3DPEHPK3PXP&issuer=Acme"
        host.result = AgentToolResult(content: [.text("key \(key)\n\(bearer)\n\(pem)\npassword hunter22\n\(setup)")],
                                      structuredContent: .object(["note": .string(key)]))
        let result = try await call(bridge, SessionToolCatalog.readTask, .object(["task_id": .string(UUID().uuidString)]))
        for secret in [key, bearer, "MIIEpAIBAAKCAQEA", "hunter22", "JBSWY3DPEHPK3PXP"] {
            XCTAssertFalse(result.text.contains(secret), secret)
        }
        XCTAssertTrue(result.text.contains(CredentialText.marker))
        XCTAssertFalse(result.structuredContent?["note"]?.stringValue?.contains(key) ?? true)
    }

    func testYardletMCPReachesTheBridgeOnlyWithItsToken() async throws {
        let (bridge, host) = bridge(realSocket: true)
        bridge.setOn(true)
        defer { bridge.setOn(false) }
        let environment = [ExternalAgentToolCatalog.directoryVariable: directory.path(percentEncoded: false)]
        let invoker = ExternalAgentToolInvoker(client: "Hermes", environment: environment)
        let listed = await invoker.listTools()
        XCTAssertEqual(listed?.tools.count, 5)
        let result = await invoker.call(tool: SessionToolCatalog.listProjects, arguments: .object([:]))
        XCTAssertEqual(result.text, "done")
        XCTAssertEqual(host.calls.map(\.client), ["Hermes"])
        let blocked = await invoker.call(tool: "browser_navigate", arguments: .object(["url": .string("a.com")]))
        XCTAssertEqual(blocked.failure?.kind, .unknownTool)

        var forged = environment
        forged[ExternalAgentToolCatalog.tokenVariable] = String(repeating: "f", count: 64)
        let refused = await ExternalAgentToolInvoker(client: "Hermes", environment: forged)
            .call(tool: SessionToolCatalog.listProjects, arguments: .object([:]))
        XCTAssertEqual(refused.failure?.kind, .refused)

        bridge.setOn(false)
        let off = await invoker.call(tool: SessionToolCatalog.listProjects, arguments: .object([:]))
        XCTAssertEqual(off.text, ExternalAgentToolCatalog.bridgeOff.text)
        let none = await invoker.listTools()
        XCTAssertEqual(none?.tools, [])
        XCTAssertEqual(host.calls.count, 1)
    }

    func testAnAgentThatHangsUpWithdrawsItsCard() async throws {
        let (bridge, host) = bridge(realSocket: true)
        bridge.setOn(true)
        defer { bridge.setOn(false) }
        var invoker = ExternalAgentToolInvoker(
            client: "Hermes", environment: [ExternalAgentToolCatalog.directoryVariable: directory.path(percentEncoded: false)])
        invoker.timeout = 1
        let gaveUp = Task { await invoker.call(tool: SessionToolCatalog.createTask, arguments: .object(["prompt": .string("hi")])) }
        try await waitUntil { bridge.approvals.count == 1 }
        let id = try XCTUnwrap(bridge.approvals.first?.id)
        let result = await gaveUp.value
        XCTAssertEqual(result.failure?.kind, .outcomeUnknown)
        try await waitUntil { bridge.approvals.isEmpty }
        XCTAssertEqual(host.removed, [id])
        XCTAssertTrue(host.calls.isEmpty, "A card whose caller left never runs")
    }

    func testAnAgentThatSendsMoreThanOneFrameAndLeavesStillLosesItsCard() async throws {
        let (bridge, host) = bridge(realSocket: true)
        bridge.setOn(true)
        defer { bridge.setOn(false) }
        let call = AgentToolCall(token: try token(), session: "external:Hermes", tool: SessionToolCatalog.createTask,
                                 arguments: .object(["prompt": .string("hi")]))
        let socket = try UnixDomainSocket.connect(path: bridge.socketURL.path(percentEncoded: false), timeout: 5)
        try UnixDomainSocket.writeAll(socket, AgentToolFraming.frame(body: try JSONEncoder().encode(call)))
        try await waitUntil { bridge.approvals.count == 1 }
        try UnixDomainSocket.writeAll(socket, Data([0x7B]))
        close(socket)
        try await waitUntil { bridge.approvals.isEmpty }
        XCTAssertTrue(host.calls.isEmpty)
    }

    func testAFullQueueRefusesBeforeLookingAnythingUp() async throws {
        let (bridge, host) = bridge()
        bridge.setOn(true)
        let token = try token()
        let waiting = (0..<5).map { index in
            Task { try await self.call(bridge, SessionToolCatalog.createTask,
                                       .object(["prompt": .string("job \(index)")]), token: token) }
        }
        try await waitUntil { bridge.approvals.count == 5 }
        let refused = try await call(bridge, SessionToolCatalog.createTask,
                                     .object(["prompt": .string("x"), "project": .string("/etc")]), token: token)
        XCTAssertEqual(refused.failure?.retry, .later)
        XCTAssertEqual(host.cards, 5, "The sixth request learned nothing about the project it named")
        bridge.setOn(false)
        for task in waiting { _ = try await task.value }
    }

    func testASymlinkedBridgeFolderIsRefused() throws {
        let elsewhere = directory.deletingLastPathComponent().appending(path: "elsewhere", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: elsewhere)
        let (bridge, _) = bridge()
        bridge.setOn(true)
        XCTAssertNotNil(bridge.problem)
        XCTAssertTrue(listeners.isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path(percentEncoded: false)), [])
    }

    func testCardTextDropsDirectionMarksAndSaysWhatItCut() {
        let text = AppModel.externalCardText("Fix\u{202E}gnol\n\n\n\n\nthe bug" + String(repeating: "x", count: 700))
        XCTAssertFalse(text.unicodeScalars.contains("\u{202E}"))
        XCTAssertFalse(text.contains("\n\n\n"))
        XCTAssertEqual(AppModel.externalCardText("a\n \n\t\n\u{2028}\u{2029}b"), "a\n\nb")
        let cut: Int64 = 116
        XCTAssertTrue(text.contains(L10n.format("(%lld more characters)", cut)), text)
    }

    func testMessagesFromExternalAgentsSayWhoSentThem() {
        let session = SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp"),
                                    runtimeExecutableURL: URL(filePath: "/tmp/codex"), title: "Receiver")
        let message = TaskMessage(senderID: ExternalAgentToolCatalog.session(for: "Hermes"),
                                  senderName: "Hermes (external agent)", body: "Please look at the build.")
        let text = message.text(for: session)
        XCTAssertTrue(text.contains("external agent the person connected to Yardlet (external:Hermes)"))
        XCTAssertFalse(text.contains("another Yardlet task"))
        XCTAssertEqual(TaskMessage.parse(text)?.relation, .external)
        XCTAssertEqual(TaskMessage.parse(text)?.body, "Please look at the build.")
    }
}
