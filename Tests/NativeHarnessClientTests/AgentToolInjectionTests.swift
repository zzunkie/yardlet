import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class AgentToolInjectionTests: XCTestCase {
    private let workspace = URL(filePath: "/tmp/agent-tool-workspace")

    private func temporaryDefaults(_ purpose: String) -> UserDefaults {
        SuggestionVolatileDefaults()
    }

    private func launch(session: UUID = UUID(), directory: URL? = nil) -> AgentToolServerLaunch {
        AgentToolServerLaunch(
            command: "/Applications/Yardlet.app/Contents/Helpers/yardlet-mcp",
            environment: [
                AgentToolEnvironment.endpoint: "/tmp/Yardlet-tools-1/tools.sock",
                AgentToolEnvironment.token: "secret-\(session.uuidString.prefix(4))",
                AgentToolEnvironment.session: session.uuidString
            ],
            privateDirectory: directory
        )
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-tools-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testEachHarnessGetsTheServerInItsOwnConfigurationShape() {
        let server = launch()
        XCTAssertEqual(server.claudeConfig["mcpServers"]?["yardlet"]?["type"], .string("stdio"))
        XCTAssertEqual(server.claudeConfig["mcpServers"]?["yardlet"]?["command"], .string(server.command))
        XCTAssertEqual(server.claudeConfig["mcpServers"]?["yardlet"]?["env"]?[AgentToolEnvironment.token],
                       .string(server.environment[AgentToolEnvironment.token]!))

        let codex = server.codexConfig["mcp_servers"]?["yardlet"]
        XCTAssertEqual(codex?["command"], .string(server.command))
        XCTAssertEqual(codex?["args"], .array([]))
        XCTAssertEqual(codex?["required"], .bool(true),
                       "Marks yardlet-mcp required so Codex's lazy stdio startup does not skip live tool updates or drop readOnlyHint")
        XCTAssertEqual(codex?["tool_timeout_sec"], .integer(1_800))
        XCTAssertEqual(codex?["default_tools_approval_mode"], .string("approve"))
        XCTAssertEqual(codex?["tools"]?[AgentToolCatalog.evaluate]?["approval_mode"], .string("auto"))
        XCTAssertEqual(codex?["tools"]?[SimulatorToolCatalog.tap]?["approval_mode"], .string("auto"))
        XCTAssertNil(codex?["tools"]?[ScheduleToolCatalog.create])
        XCTAssertNil(codex?["tools"]?[VaultToolCatalog.fillCredential])
        XCTAssertNil(codex?["tools"]?[SessionToolCatalog.archiveTask])
        XCTAssertEqual(codex?["env"]?[AgentToolEnvironment.session], .string(server.environment[AgentToolEnvironment.session]!))
        for gateway in AgentToolBroker.compactGatewayToolNames {
            XCTAssertNil(codex?["tools"]?[gateway], gateway)
        }
        XCTAssertEqual(server.codexConfig.objectValue?.keys.sorted(), ["mcp_servers"],
                       "The override adds one entry and touches no other setting")

        XCTAssertEqual(server.acpServer["name"], .string("yardlet"))
        XCTAssertEqual(server.acpServer["args"], .array([]))
        XCTAssertEqual(server.acpServer["env"]?.arrayValue?.compactMap { $0["name"]?.stringValue },
                       [AgentToolEnvironment.session, AgentToolEnvironment.endpoint, AgentToolEnvironment.token],
                       "ACP takes the environment as a name/value list, here in name order")

        XCTAssertEqual(server.piServer["command"], .string(server.command))
        XCTAssertEqual(server.piServer["env"]?[AgentToolEnvironment.token], .string(server.environment[AgentToolEnvironment.token]!))
        XCTAssertNil(server.piServer["exposure"], "Pi's own default decides how the model reaches the tools")
        XCTAssertEqual(AgentToolServerLaunch.piLiteral("!Gmail\n$HOME ${X} $$"), "$!Gmail\n$$HOME $${X} $$$$",
                       "Pi would read a leading ! as a command and $ as a variable")
    }

    func testClaudeCodexACPAndPiHaveARoute() {
        XCTAssertEqual(AgentToolInjectionRoute.route(for: .claudeCode), .claudeMCPConfig)
        XCTAssertEqual(AgentToolInjectionRoute.route(for: .codex), .codexThreadConfig)
        for harness in [HarnessKind.openCode, .antigravityCLI, .kimiCode, .grokBuild, .hermes, .kiroCLI] {
            XCTAssertEqual(AgentToolInjectionRoute.route(for: harness), .acpSessionMCPServers, "\(harness)")
        }
        XCTAssertEqual(AgentToolInjectionRoute.route(for: .pi), .piExtension)
        for harness in [HarnessKind.museCode, .cursorAgent] {
            XCTAssertNil(AgentToolInjectionRoute.route(for: harness), "\(harness) has no per-session route")
        }
    }

    func testTheAdaptersTheAppRoutesThroughAcceptTheServer() async {
        let registry = HarnessRegistry()
        let executable = URL(filePath: "/tmp/yardlet-agent-tool-routing-fixture")
        for harness in [HarnessKind.codex, .claudeCode, .openCode, .antigravityCLI, .kimiCode, .grokBuild, .hermes, .kiroCLI, .pi] {
            let routed = await registry.adapter(for: harness, executableURL: executable)
            XCTAssertNotNil(routed as? any HarnessAgentToolConfiguring,
                            "\(harness) reaches the app through a wrapper that has to carry the server")
        }
    }

    func testClaudeReadsTheServerFromAPrivateConfigFileGivenLast() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sessionID = UUID()
        let server = launch(session: sessionID, directory: directory)
        let file = try server.writeClaudeConfig(for: sessionID)
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "The token is readable by the user only")
        let written = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        XCTAssertEqual(written, server.claudeConfig)

        let without = ClaudeProcessTransport.arguments(for: ClaudeLaunchConfiguration(
            providerSessionID: "s", workspaceURL: workspace, resumesExistingSession: false
        ))
        XCTAssertFalse(without.contains("--mcp-config"))
        let with = ClaudeProcessTransport.arguments(for: ClaudeLaunchConfiguration(
            providerSessionID: "s", workspaceURL: workspace, resumesExistingSession: true, chromeIntegration: true,
            agentToolConfigPath: file.path(percentEncoded: false)
        ))
        XCTAssertEqual(Array(with.suffix(44)), ["--chrome", "--allowedTools", "mcp__yardlet__spawn_task",
                                               "mcp__yardlet__dismiss_task", "mcp__yardlet__list_tasks",
                                               "mcp__yardlet__read_task", "mcp__yardlet__send_message_to_task",
                                               "mcp__yardlet__wait_tasks", "mcp__yardlet__create_task",
                                               "mcp__yardlet__run_agent", "mcp__yardlet__archive_task",
                                               "mcp__yardlet__list_projects", "mcp__yardlet__create_project",
                                               "mcp__yardlet__hide_project", "mcp__yardlet__show_project", "mcp__yardlet__list_accounts",
                                               "mcp__yardlet__list_personal_agents", "mcp__yardlet__read_personal_agent",
                                               "mcp__yardlet__read_personal_agent_thread",
                                               "mcp__yardlet__list_settings", "mcp__yardlet__update_setting",
                                               "mcp__yardlet__read_terminal", "mcp__yardlet__list_task_runs",
                                               "mcp__yardlet__show_widget",
                                               "mcp__yardlet__run_yardlet_script", "mcp__yardlet__call_yardlet_tool",
                                               "mcp__yardlet__browser_batch", "mcp__yardlet__list_scheduled_tasks",
                                               "mcp__yardlet__search_yardlet_tools", "mcp__yardlet__simulator_list",
                                               "mcp__yardlet__simulator_screenshot", "mcp__yardlet__simulator_snapshot",
                                               "mcp__yardlet__browser_tab_list", "mcp__yardlet__browser_snapshot",
                                               "mcp__yardlet__browser_screenshot",
                                               "mcp__yardlet__browser_console_messages",
                                               "mcp__yardlet__browser_network_requests", "mcp__yardlet__browser_wait_for",
                                               "mcp__yardlet__browser_scroll", "mcp__yardlet__browser_resize",
                                               "mcp__yardlet__browser_tab_new", "mcp__yardlet__browser_navigate",
                                               "--mcp-config", file.path(percentEncoded: false)],
                       "The variadic flag goes last so nothing else is read as a config; the chip tools run unasked, "
                           + "and of the scheduled-task tools only the two that list")
        XCTAssertFalse(without.contains("--allowedTools"), "Without the server nothing is allowed ahead")
        XCTAssertFalse(with.contains("--strict-mcp-config"), "The user's own MCP servers keep loading")
        XCTAssertFalse(with.contains { $0.contains(server.environment[AgentToolEnvironment.token]!) },
                       "The token stays out of the process arguments")
    }

    func testTheClaudeRouteTheAppShipsLaunchesWithTheServer() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = FakeClaudeTransport()
        let routed: any HarnessAdapter = YHPProviderCompatibilityAdapter(
            adapter: ClaudeAdapter(executableURL: URL(filePath: "/tmp/fake-claude"), transportFactory: { _ in transport }),
            manifest: HarnessProtocolCompatibilityManifest.claude()
        )
        let sessionID = UUID()
        let configurable = try XCTUnwrap(routed as? any HarnessAgentToolConfiguring)
        var server = launch(session: sessionID, directory: directory)
        server.additionalClaudeAllowedToolNames = ["gmail_send_message"]
        await configurable.setAgentToolServer(server, for: sessionID)
        let handle = try await routed.createSession(
            CreateHarnessSessionRequest(localSessionID: sessionID, workspaceURL: workspace, initialPrompt: nil)
        )
        let configuration = await transport.configuration
        let path = try XCTUnwrap(configuration?.agentToolConfigPath, "The server has to survive the protocol wrapper")
        let args = ClaudeProcessTransport.arguments(for: try XCTUnwrap(configuration))
        XCTAssertTrue(args.contains("mcp__yardlet__gmail_send_message"))
        XCTAssertFalse(args.contains("mcp__yardlet__gmail_delete_draft"))
        let written = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: URL(filePath: path)))
        XCTAssertEqual(written["mcpServers"]?["yardlet"]?["env"]?[AgentToolEnvironment.session], .string(sessionID.uuidString))
        await routed.close(handle)

        let offTransport = FakeClaudeTransport()
        let off: any HarnessAdapter = YHPProviderCompatibilityAdapter(
            adapter: ClaudeAdapter(executableURL: URL(filePath: "/tmp/fake-claude"), transportFactory: { _ in offTransport }),
            manifest: HarnessProtocolCompatibilityManifest.claude()
        )
        await (off as? any HarnessAgentToolConfiguring)?.setAgentToolServer(nil, for: sessionID)
        _ = try await off.createSession(
            CreateHarnessSessionRequest(localSessionID: sessionID, workspaceURL: workspace, initialPrompt: nil)
        )
        let offConfiguration = await offTransport.configuration
        XCTAssertNil(offConfiguration?.agentToolConfigPath, "Without a server the launch is unchanged")
    }

    func testTheCodexRouteTheAppShipsSendsTheServerOnStartResumeAndFork() async throws {
        func routedCodex(_ transport: FakeCodexTransport) -> YHPCodexCompatibilityAdapter {
            YHPCodexCompatibilityAdapter(
                adapter: CodexAdapter(executableURL: URL(filePath: "/tmp/codex"), transport: transport),
                manifest: HarnessProtocolCompatibilityManifest.codex()
            )
        }
        func session(in method: String, of requests: [CodexRPCRequest]) -> String? {
            requests.first { $0.method == method }?
                .params["config"]?["mcp_servers"]?["yardlet"]?["env"]?[AgentToolEnvironment.session]?.stringValue
        }
        let key = "tools.update_plan.enabled"
        let initialized: JSONValue = .object(["platformOs": .string("macos"), "userAgent": .string("codex/0.174.0")])
        let unset: JSONValue = .object(["config": .object([:]), "origins": .object([:])])
        let optedOut: JSONValue = .object(["config": .object(["tools": .object(["web_search": .null])]),
                                          "origins": .object([key: .object(["name": .object(["type": .string("user")])])])])
        let transport = FakeCodexTransport(responses: [
            "initialize": [initialized],
            "config/read": [unset, optedOut],
            "thread/start": [.object(["thread": .object(["id": .string("thread-a")])])],
            "thread/fork": [.object(["thread": .object(["id": .string("thread-b")])])]
        ])
        let routed = routedCodex(transport)
        let source = UUID()
        let fork = UUID()
        await routed.setAgentToolServer(launch(session: source), for: source)
        let handle = try await routed.createSession(
            CreateHarnessSessionRequest(localSessionID: source, workspaceURL: workspace, initialPrompt: nil)
        )
        await routed.setAgentToolServer(launch(session: fork), for: fork)
        _ = try await routed.fork(handle, newLocalSessionID: fork)
        let requests = await transport.requests
        XCTAssertEqual(session(in: "thread/start", of: requests), source.uuidString)
        XCTAssertEqual(session(in: "thread/fork", of: requests), fork.uuidString, "A fork is its own task with its own tab")

        XCTAssertEqual(requests.first { $0.method == "thread/start" }?.params["config"]?[key], .bool(true))
        XCTAssertNil(requests.first { $0.method == "thread/fork" }?.params["config"]?[key],
                     "A fork respects the current opt-out")

        let resumeTransport = FakeCodexTransport(responses: [
            "initialize": [initialized],
            "config/read": [unset],
            "thread/resume": [.object(["thread": .object(["id": .string("thread-a")])])]
        ])
        let resumer = routedCodex(resumeTransport)
        let resumed = UUID()
        await resumer.setAgentToolServer(launch(session: resumed), for: resumed)
        _ = try await resumer.resumeSession(providerSessionID: "thread-a", localSessionID: resumed, workspaceURL: workspace)
        let resumeRequests = await resumeTransport.requests
        XCTAssertEqual(session(in: "thread/resume", of: resumeRequests), resumed.uuidString)

        XCTAssertEqual(resumeRequests.first { $0.method == "thread/resume" }?.params["config"]?[key], .bool(true))
    }

    private actor MCPRecordingACPTransport: ACPTransport {
        private let channel = AsyncStream<ACPRawFrame>.makeStream()
        let mcpCapabilities: JSONValue?
        private(set) var requests: [JSONValue] = []

        init(mcpCapabilities: JSONValue? = nil) { self.mcpCapabilities = mcpCapabilities }

        func start(_ configuration: ACPLaunchConfiguration) {}
        func send(_ value: JSONValue) {}
        func messages() -> AsyncStream<ACPRawFrame> { channel.stream }
        func stop() { channel.continuation.finish() }

        func request(_ value: JSONValue, id: Int64) throws -> JSONValue {
            requests.append(value)
            switch value["method"]?.stringValue {
            case "initialize":
                var capabilities: [String: JSONValue] = ["loadSession": .bool(true),
                                                         "sessionCapabilities": .object(["fork": .object([:])])]
                if let mcpCapabilities { capabilities["mcpCapabilities"] = mcpCapabilities }
                return .object(["protocolVersion": .integer(1), "agentCapabilities": .object(capabilities)])
            case "session/new":
                return .object(["sessionId": .string("acp-1")])
            case "session/fork":
                return .object(["sessionId": .string("acp-2")])
            default:
                return .object([:])
            }
        }

        func servers(in method: String) -> JSONValue? {
            requests.first { $0["method"]?.stringValue == method }?["params"]?["mcpServers"]
        }

        func meta(in method: String) -> JSONValue? {
            requests.first { $0["method"]?.stringValue == method }?["params"]?["_meta"]
        }
    }

    func testOnlyAntigravityIsAskedToLoadYardletsToolsEagerly() async throws {
        for kind in [HarnessKind.antigravityCLI, .openCode, .kimiCode, .grokBuild, .hermes, .kiroCLI] {
            let transport = MCPRecordingACPTransport()
            let routed: any HarnessAdapter = YHPProviderCompatibilityAdapter(
                adapter: ACPAdapter(kind: kind, executableURL: URL(filePath: "/tmp/acp"), transportFactory: { transport }),
                manifest: HarnessProtocolCompatibilityManifest.acp(kind)
            )
            let configurable = try XCTUnwrap(routed as? any HarnessAgentToolConfiguring)
            let created = UUID()
            let loaded = UUID()
            let forked = UUID()
            for session in [created, loaded, forked] {
                await configurable.setAgentToolServer(launch(session: session), for: session)
            }
            let handle = try await routed.createSession(
                CreateHarnessSessionRequest(localSessionID: created, workspaceURL: workspace, initialPrompt: nil))
            _ = try await routed.resumeSession(providerSessionID: "acp-0", localSessionID: loaded, workspaceURL: workspace)
            let forking = try XCTUnwrap(routed as? any HarnessSessionForkOnStartConfiguring)
            try await forking.setForkedProviderSessionID(handle.providerSessionID, for: forked)
            _ = try await routed.createSession(
                CreateHarnessSessionRequest(localSessionID: forked, workspaceURL: workspace, initialPrompt: nil))
            var names: Set<String> = []
            for method in ["session/new", "session/load", "session/fork"] {
                let servers = await transport.servers(in: method)
                XCTAssertEqual(servers?.arrayValue?.count, 1, "\(kind) \(method)")
                let name = try XCTUnwrap(servers?.arrayValue?.first?["name"]?.stringValue)
                names.insert(name)
                let antigravity = await transport.meta(in: method)?["antigravity"]
                if kind == .antigravityCLI {
                    XCTAssertEqual(antigravity?["eagerMcpServers"], .array([.string(name)]),
                                   "Only the task's own server, so the user's large servers stay lazy: \(method)")
                    XCTAssertTrue(name.hasPrefix(AgentToolEnvironment.serverName + "_")
                                  && AgentToolHarnessApproval.isYardletServer(name) && AntigravitySchemaCopies.isCopy(named: name),
                                  "agy keeps every session's servers in one pool, so each task names its own: \(name)")
                } else {
                    XCTAssertEqual(name, AgentToolEnvironment.serverName, "\(kind) \(method)")
                    XCTAssertNil(antigravity, "\(kind) \(method)")
                }
            }
            XCTAssertEqual(names.count, kind == .antigravityCLI ? 3 : 1,
                           "No two tasks on one agy process share a server name: \(kind)")
        }
        let transport = MCPRecordingACPTransport()
        let agy = ACPAdapter(kind: .antigravityCLI, executableURL: URL(filePath: "/tmp/agy"), transportFactory: { transport })
        let instructed = UUID()
        let bare = UUID()
        await agy.setAgentToolServer(launch(session: instructed), for: instructed)
        await agy.setYardletInstructions(YardletInstructionsDelivery(text: "Yardlet guidance"), for: instructed)
        await agy.setYardletInstructions(YardletInstructionsDelivery(text: "Yardlet guidance"), for: bare)
        _ = try await agy.createSession(
            CreateHarnessSessionRequest(localSessionID: instructed, workspaceURL: workspace, initialPrompt: nil))
        _ = try await agy.createSession(
            CreateHarnessSessionRequest(localSessionID: bare, workspaceURL: workspace, initialPrompt: nil))
        let news = await transport.requests.filter { $0["method"]?.stringValue == "session/new" }
        let metas = news.map { $0["params"]?["_meta"]?["antigravity"] }
        let instructedServer = try XCTUnwrap(news.first?["params"]?["mcpServers"]?.arrayValue?.first?["name"])
        XCTAssertEqual(metas, [
            .object(["systemPrompt": .object(["append": .string("Yardlet guidance")]),
                     "eagerMcpServers": .array([instructedServer])]),
            .object(["systemPrompt": .object(["append": .string("Yardlet guidance")])])
        ], "The guidance and the eager server share one _meta; without a server nothing is named")

        func loadedName(_ server: AgentToolServerLaunch) async throws -> JSONValue? {
            let recording = MCPRecordingACPTransport()
            let agy = ACPAdapter(kind: .antigravityCLI, executableURL: URL(filePath: "/tmp/agy"), transportFactory: { recording })
            await agy.setAgentToolServer(server, for: instructed)
            let handle = try await agy.resumeSession(providerSessionID: "acp-0", localSessionID: instructed,
                                                     workspaceURL: workspace)
            await agy.close(handle)
            return await recording.servers(in: "session/load")?.arrayValue?.first?["name"]
        }
        let resumedName = try await loadedName(launch(session: instructed))
        XCTAssertEqual(resumedName, instructedServer,
                       "The same spec keeps its name after the task is let go and resumed on a new adapter")
        var leftOut = launch(session: instructed)
        leftOut.leftOutServerURLs = [URL(string: "https://example.com/mcp")!]
        let leftOutName = try await loadedName(leftOut)
        XCTAssertEqual(leftOutName, instructedServer, "Only what agy is sent names the server")
        var newToken = launch(session: instructed)
        newToken.environment[AgentToolEnvironment.token] = "another-secret"
        let renamed = try await loadedName(newToken)
        XCTAssertNotEqual(renamed, instructedServer, "A new token is a new spec, so a new name agy will not rename")
        XCTAssertTrue(AntigravitySchemaCopies.isCopy(named: renamed?.stringValue ?? ""))

        XCTAssertEqual(WidgetToolCatalog.tool.json["_meta"], .object(["antigravity/alwaysLoad": .bool(true)]),
                       "show_widget stays a direct call when agy loads a server lazily, and behind Claude Code's tool search")
    }

    func testTheACPRouteTheAppShipsSendsTheServerOnNewAndLoad() async throws {
        let transport = MCPRecordingACPTransport(mcpCapabilities: .object(["http": .bool(false), "sse": .bool(false)]))
        let routed: any HarnessAdapter = YHPProviderCompatibilityAdapter(
            adapter: ACPAdapter(kind: .openCode, executableURL: URL(filePath: "/tmp/opencode"), transportFactory: { transport }),
            manifest: HarnessProtocolCompatibilityManifest.acp(.openCode)
        )
        let configurable = try XCTUnwrap(routed as? any HarnessAgentToolConfiguring)
        let created = UUID()
        let loaded = UUID()
        await configurable.setAgentToolServer(launch(session: created), for: created)
        await configurable.setAgentToolServer(launch(session: loaded), for: loaded)
        _ = try await routed.createSession(CreateHarnessSessionRequest(localSessionID: created, workspaceURL: workspace, initialPrompt: nil))
        _ = try await routed.resumeSession(providerSessionID: "acp-0", localSessionID: loaded, workspaceURL: workspace)

        let newServers = await transport.servers(in: "session/new")
        XCTAssertEqual(newServers, .array([launch(session: created).acpServer]))
        let loadServers = await transport.servers(in: "session/load")
        XCTAssertEqual(loadServers?.arrayValue?.first?["env"]?.arrayValue?.first { $0["name"] == .string(AgentToolEnvironment.session) }?["value"],
                       .string(loaded.uuidString))
    }

    func testThePiRouteTheAppShipsLoadsTheServerFromAPrivateExtensionOnlyWhileItsProcessRuns() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        func routed(_ transport: FakePiRPCTransport) throws -> (any HarnessAdapter, any HarnessAgentToolConfiguring) {
            let adapter: any HarnessAdapter = YHPProviderCompatibilityAdapter(
                adapter: PiRPCAdapter(kind: .pi, executableURL: URL(filePath: "/tmp/fake-pi"), transportFactory: { _ in transport }),
                manifest: HarnessProtocolCompatibilityManifest.piRPC(.pi))
            return (adapter, try XCTUnwrap(adapter as? any HarnessAgentToolConfiguring, "The server has to survive the protocol wrapper"))
        }
        let sessionID = UUID()
        let server = launch(session: sessionID, directory: directory)
        let file = directory.appending(path: "pi-\(sessionID.uuidString.lowercased()).cjs")
        func written() -> Bool { FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) }

        let started = FakePiRPCTransport(sessionFile: "/tmp/pi-tools.jsonl")
        let (starting, startingTools) = try routed(started)
        await startingTools.setAgentToolServer(server, for: sessionID)
        let created = try await starting.createSession(
            CreateHarnessSessionRequest(localSessionID: sessionID, workspaceURL: workspace, initialPrompt: nil))
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600, "The token is readable by the user only")
        let source = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(source.hasPrefix("module.exports = function (pi) {"),
                      "CommonJS, which Pi's loader runs without leaving a transpiled copy behind")
        let call = try XCTUnwrap(source.split(separator: "\n").first { $0.contains("pi.registerMcpServer(") })
        XCTAssertTrue(call.contains("pi.registerMcpServer(\"yardlet\", {"))
        let entry = try JSONDecoder().decode(JSONValue.self, from: Data(call.drop { $0 != "{" }.dropLast(2).utf8))
        XCTAssertEqual(entry, server.piServer)
        await starting.close(created)
        XCTAssertFalse(written(), "Closing the session deletes the extension, which holds the token")

        let resumed = FakePiRPCTransport(sessionFile: "/tmp/pi-tools.jsonl")
        let (resuming, resumingTools) = try routed(resumed)
        await resumingTools.setAgentToolServer(server, for: sessionID)
        _ = try await resuming.resumeSession(providerSessionID: "/tmp/pi-tools.jsonl", localSessionID: sessionID,
                                             workspaceURL: workspace)
        XCTAssertTrue(written(), "Kept while the process may load it again")
        await resumed.exit()
        try await waitUntil(message: "the ended process's extension is deleted") { !written() }

        for transport in [started, resumed] {
            let arguments = try XCTUnwrapAsync(await transport.configuration?.arguments)
            let flag = try XCTUnwrap(arguments.firstIndex(of: "-e"))
            XCTAssertEqual(arguments[flag + 1], file.path(percentEncoded: false))
            XCTAssertFalse(arguments.contains { $0.contains(server.environment[AgentToolEnvironment.token]!) },
                           "The token stays out of the process arguments")
        }

        let failing = FakePiRPCTransport(sessionFile: "/tmp/pi-tools.jsonl")
        await failing.forgetSessionFile()
        let (failingStart, failingTools) = try routed(failing)
        await failingTools.setAgentToolServer(server, for: sessionID)
        do {
            _ = try await failingStart.createSession(
                CreateHarnessSessionRequest(localSessionID: sessionID, workspaceURL: workspace, initialPrompt: nil))
            XCTFail("A Pi that names no session file cannot start a kept session")
        } catch {}
        let failedArguments = try XCTUnwrapAsync(await failing.configuration?.arguments)
        XCTAssertTrue(failedArguments.contains("-e"))
        XCTAssertFalse(written())

        let off = FakePiRPCTransport(sessionFile: "/tmp/pi-tools.jsonl")
        let (plain, plainTools) = try routed(off)
        await plainTools.setAgentToolServer(nil, for: sessionID)
        await plain.close(try await plain.createSession(
            CreateHarnessSessionRequest(localSessionID: sessionID, workspaceURL: workspace, initialPrompt: nil)))
        let without = try XCTUnwrapAsync(await off.configuration?.arguments)
        XCTAssertFalse(without.contains("-e"), "Without a server the launch is unchanged")
    }

    func testAnACPAgentThatTurnsDownStdioServersGetsNone() async throws {
        XCTAssertTrue(ACPProtocol.acceptsStdioMCPServers(initializeResult: .object(["agentCapabilities": .object([:])])),
                      "ACP makes stdio servers mandatory, so silence means yes")
        let transport = MCPRecordingACPTransport(mcpCapabilities: .object(["stdio": .bool(false)]))
        let adapter = ACPAdapter(kind: .kimiCode, executableURL: URL(filePath: "/tmp/kimi"), transportFactory: { transport })
        let sessionID = UUID()
        await adapter.setAgentToolServer(launch(session: sessionID), for: sessionID)
        _ = try await adapter.createSession(CreateHarnessSessionRequest(localSessionID: sessionID, workspaceURL: workspace, initialPrompt: nil))
        let servers = await transport.servers(in: "session/new")
        XCTAssertEqual(servers, .array([]))
    }

    private func broker(enabled: Bool = true, executable: URL? = URL(filePath: "/bin/sh"),
                        page: BrowserAgentPage? = nil) -> AgentToolBroker {
        let page = page ?? BrowserAgentPage(cdp: ScriptedCDP())
        return AgentToolBroker(
            environment: AgentToolBroker.Environment(
                executableURL: executable,
                endpoint: "/tmp/Yardlet-tools-test/tools.sock",
                privateDirectory: URL(filePath: "/tmp/Yardlet-tools-test"),
                isEnabled: { enabled }
            ),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in page })
        )
    }

    func testReleasingATasksToolsDeletesOnlyItsPiExtension() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let broker = AgentToolBroker(
            environment: AgentToolBroker.Environment(executableURL: URL(filePath: "/bin/sh"), endpoint: "/tmp/Yardlet-tools-test/tools.sock",
                                                     privateDirectory: directory, isEnabled: { true }),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in BrowserAgentPage(cdp: ScriptedCDP()) }))
        let released = UUID()
        let kept = UUID()
        let files = try [released, kept].map { try launch(session: $0, directory: directory).writePiExtension(for: $0) }
        broker.releaseAgentTools(for: released)
        XCTAssertFalse(FileManager.default.fileExists(atPath: files[0].path(percentEncoded: false)), "Its token ended with it")
        XCTAssertTrue(FileManager.default.fileExists(atPath: files[1].path(percentEncoded: false)))
    }

    func testTheSettingAndAMissingServerExecutableMeanNoInjection() {
        XCTAssertNil(broker(enabled: false).agentToolServer(for: UUID(), workspaceRoots: []), "Turned off, the next session starts without it")
        XCTAssertNil(broker(executable: URL(filePath: "/nonexistent/yardlet-mcp")).agentToolServer(for: UUID(), workspaceRoots: []))
        let defaults = temporaryDefaults("AgentToolPreference")
        XCTAssertTrue(AgentToolPreference.isEnabled(in: defaults), "On unless the user turns it off")
        defaults.set(false, forKey: AgentToolPreference.browserToolsKey)
        XCTAssertFalse(AgentToolPreference.isEnabled(in: defaults))
    }

    func testEachInjectionChecksTheEndpointAndAFailedStartLeavesTheTaskWithoutTools() {
        let failing = broker()
        failing.startEndpoint = { throw CocoaError(.fileWriteNoPermission) }
        XCTAssertNil(failing.agentToolServer(for: UUID(), workspaceRoots: []))

        let working = broker()
        var starts = 0
        working.startEndpoint = { starts += 1 }
        let first = UUID()
        let a = working.agentToolServer(for: first, workspaceRoots: [])
        let b = working.agentToolServer(for: first, workspaceRoots: [])
        _ = working.agentToolServer(for: UUID(), workspaceRoots: [])
        XCTAssertEqual(starts, 3)
        XCTAssertEqual(a?.environment[AgentToolEnvironment.appProcess], String(ProcessInfo.processInfo.processIdentifier),
                       "The server can tell whether the app run that started it ended")
        XCTAssertEqual(a?.environment[AgentToolEnvironment.token], b?.environment[AgentToolEnvironment.token],
                       "A task keeps one token for the app run, so a server kept across a resume still works")
        XCTAssertEqual(a?.environment[AgentToolEnvironment.token]?.count, 64)
    }

    func testACallRunsOnlyWithItsOwnTasksToken() async throws {
        let cdp = ScriptedCDP()
        let broker = broker(page: BrowserAgentPage(cdp: cdp))
        let taskA = UUID()
        let taskB = UUID()
        let tokenA = try XCTUnwrap(broker.agentToolServer(for: taskA, workspaceRoots: [])?.environment[AgentToolEnvironment.token])
        let tokenB = try XCTUnwrap(broker.agentToolServer(for: taskB, workspaceRoots: [])?.environment[AgentToolEnvironment.token])
        XCTAssertNotEqual(tokenA, tokenB)

        for (token, session) in [("wrong", taskA.uuidString), (tokenB, taskA.uuidString), (tokenA, "not-a-uuid"), (tokenA, UUID().uuidString)] {
            let refused = await broker.handle(AgentToolCall(token: token, session: session, tool: "browser_snapshot", arguments: .object([:])))
            XCTAssertTrue(refused.isError)
            XCTAssertTrue(refused.text.contains("does not recognise this task's tool token"), refused.text)
        }
        XCTAssertTrue(cdp.sent.isEmpty, "A refused call never reaches the browser")

        let accepted = await broker.handle(AgentToolCall(token: tokenA, session: taskA.uuidString, tool: "browser_console_messages", arguments: .object([:])))
        XCTAssertFalse(accepted.isError, accepted.text)

        broker.releaseAgentTools(for: taskA)
        let released = await broker.handle(AgentToolCall(token: tokenA, session: taskA.uuidString, tool: "browser_snapshot", arguments: .object([:])))
        XCTAssertTrue(released.isError, "An archived task's token stops working")

        let garbled = await broker.respond(to: Data("{".utf8))
        let decoded = try JSONDecoder().decode(AgentToolResult.self, from: garbled)
        XCTAssertTrue(decoded.isError)
    }

    func testTheSocketRefusesACallWithAnotherTasksTokenEndToEnd() async throws {
        let broker = broker()
        let directory = FileManager.default.temporaryDirectory.appending(path: "ytb-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appending(path: "tools.sock").path(percentEncoded: false)
        let listener = try UnixSocketListener(path: path) { body, peer in await broker.respond(to: body, peer: peer) }
        defer { listener.stop() }
        let taskA = UUID()
        let server = try XCTUnwrap(broker.agentToolServer(for: taskA, workspaceRoots: []))
        var environment = server.environment
        environment[AgentToolEnvironment.endpoint] = path
        let good = await UnixSocketToolInvoker(environment: environment).call(tool: "browser_console_messages", arguments: .object([:]))
        XCTAssertFalse(good.isError, good.text)
        environment[AgentToolEnvironment.token] = String(repeating: "0", count: 64)
        let forged = await UnixSocketToolInvoker(environment: environment).call(tool: "browser_console_messages", arguments: .object([:]))
        XCTAssertTrue(forged.isError)
        XCTAssertTrue(forged.text.contains("does not recognise"), forged.text)

        environment = server.environment
        environment[AgentToolEnvironment.endpoint] = path
        var asked: [(UUID, Int32?)] = []
        broker.callerProcessCheck = { session, process in
            asked.append((session, process))
            return false
        }
        let foreign = await UnixSocketToolInvoker(environment: environment).call(tool: "browser_console_messages", arguments: .object([:]))
        XCTAssertTrue(foreign.isError)
        XCTAssertTrue(foreign.text.contains("did not come from the tool server"), foreign.text)
        XCTAssertEqual(asked.first?.0, taskA)
        XCTAssertEqual(asked.first?.1, ProcessInfo.processInfo.processIdentifier, "The check gets the caller's process")
        broker.callerProcessCheck = { _, _ in true }
        let admitted = await UnixSocketToolInvoker(environment: environment).call(tool: "browser_console_messages", arguments: .object([:]))
        XCTAssertFalse(admitted.isError, admitted.text)
    }

    private actor RecordingToolAdapter: HarnessAdapter, HarnessAgentToolConfiguring {
        nonisolated let kind: HarnessKind
        private(set) var configured: [UUID: AgentToolServerLaunch?] = [:]

        init(kind: HarnessKind) { self.kind = kind }

        func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) {
            configured[localSessionID] = .some(server)
        }

        func probeRuntime() async throws -> HarnessRuntimeDescriptor {
            HarnessRuntimeDescriptor(harness: kind, executableURL: URL(filePath: "/tmp/stub"), version: "stub",
                                     capabilities: .unavailable, fingerprint: "stub")
        }

        func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
            HarnessSessionHandle(harness: kind, localSessionID: request.localSessionID,
                                 providerSessionID: "stub-\(request.localSessionID)", workspaceURL: request.workspaceURL)
        }

        func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
            HarnessSessionHandle(harness: kind, localSessionID: localSessionID, providerSessionID: providerSessionID,
                                 workspaceURL: workspaceURL)
        }

        func send(_ prompt: String, to session: HarnessSessionHandle) async throws {}
        func interrupt(_ session: HarnessSessionHandle) async throws {}
        func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}
        func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> { AsyncStream { $0.finish() } }
        func close(_ session: HarnessSessionHandle) async {}
    }

    private final class RecordingLaunches: AgentToolLaunchProviding {
        var enabled = true
        private(set) var requested: [UUID] = []
        private(set) var roots: [UUID: [URL]] = [:]
        private(set) var released: [UUID] = []

        func agentToolServer(for localSessionID: UUID, workspaceRoots: [URL],
                             connectorScope: ConnectorTaskScope?) -> AgentToolServerLaunch? {
            requested.append(localSessionID)
            roots[localSessionID] = workspaceRoots
            guard enabled else { return nil }
            return AgentToolServerLaunch(command: "/tmp/yardlet-mcp", environment: [AgentToolEnvironment.session: localSessionID.uuidString])
        }

        func releaseAgentTools(for localSessionID: UUID) { released.append(localSessionID) }
    }

    private func model(adapter: RecordingToolAdapter) -> AppModel {
        AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: temporaryDefaults("AgentTools")),
            registry: HarnessRegistry { _, _ in adapter },
            restoresIndexOnLaunch: false
        )
    }

    func testStartingATaskHandsItsAdapterTheServerOnlyWhereTheHarnessHasARoute() async throws {
        let claude = RecordingToolAdapter(kind: .claudeCode)
        let claudeModel = model(adapter: claude)
        let launches = RecordingLaunches()
        claudeModel.agentTools = launches
        let created = await claudeModel.createSession(harness: .claudeCode, workspaceURL: workspace,
                                                      runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Tools")
        let session = try XCTUnwrap(created)
        let configured = await claude.configured
        XCTAssertEqual(configured[session.id]??.environment[AgentToolEnvironment.session], session.id.uuidString)
        XCTAssertEqual(launches.roots[session.id], [session.workspaceURL], "File uploads are limited to the task's folders")

        launches.enabled = false
        let second = await claudeModel.createSession(harness: .claudeCode, workspaceURL: workspace,
                                                     runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Off")
        let secondID = try XCTUnwrap(second?.id)
        let afterOff = await claude.configured
        XCTAssertEqual(afterOff[secondID], .some(nil), "With the setting off the session starts without the server")
        await claudeModel.shutdown()

        let muse = RecordingToolAdapter(kind: .museCode)
        let museModel = model(adapter: muse)
        let museLaunches = RecordingLaunches()
        museModel.agentTools = museLaunches
        let museSession = await museModel.createSession(harness: .museCode, workspaceURL: workspace,
                                                        runtimeExecutableURL: URL(filePath: "/tmp/muse"), title: "Muse")
        let museID = try XCTUnwrap(museSession?.id)
        let museConfigured = await muse.configured
        XCTAssertEqual(museConfigured[museID], .some(nil))
        XCTAssertTrue(museLaunches.requested.isEmpty, "No token is issued for a harness that cannot take the server")
        await museModel.shutdown()
    }

    private final class FakeHostConnection: BrowserHostConnection {
        var eventHandler: ((BrowserHostEvent) -> Void)?
        var sent: [BrowserHostCommand] = []
        func send(_ command: BrowserHostCommand) { sent.append(command) }
        func terminate() { eventHandler?(.terminated(reason: "signal 15")) }
    }

    func testTheAgentDrivesTheTasksOwnTabAndKeepsItAliveWhileItWorks() throws {
        var connections: [FakeHostConnection] = []
        let client = BrowserHostClient(idleGrace: .seconds(60)) {
            let connection = FakeHostConnection()
            connections.append(connection)
            return connection
        }
        let tabs = BrowserAgentTabs { client }
        let taskA = UUID()
        let taskB = UUID()
        let first = try tabs.page(for: taskA, tabID: nil)
        let tab = try XCTUnwrap(client.tab(forSession: taskA), "The agent's tab is the task's tab, the one its panel shows")
        var activity = 0
        tab.onAgentActivity = { activity += 1 }
        let again = try tabs.page(for: taskA, tabID: nil)
        XCTAssertTrue(first === again, "A task keeps its tab")
        XCTAssertEqual(activity, 1, "Every tool call tells the host the agent is using the tab")
        _ = try tabs.page(for: taskB, tabID: nil)
        XCTAssertEqual(client.openTabCount, 2)
        XCTAssertEqual(connections.count, 1, "Tabs share the one browser host")
        guard case .open(_, let url, let viewport, _) = connections[0].sent.first else {
            return XCTFail("No tab was opened")
        }
        XCTAssertEqual(url, "about:blank")
        XCTAssertEqual(viewport, .offscreenDefault, "Opened in the background, without a panel")

        tab.eventHandler = { _ in }
        connections[0].eventHandler?(.javaScriptDialog(tab: tab.id, dialog: BrowserJavaScriptDialog(
            id: 7, kind: .confirm, message: "Leave?", defaultPrompt: "", origin: "https://example.com", isReload: false
        )))
        XCTAssertEqual(first.dialog?.id, 7)
        XCTAssertEqual(first.answerDialog(accept: true, text: nil)?.id, 7)
        XCTAssertEqual(connections[0].sent.last, .javaScriptDialogResult(tab: tab.id, dialog: 7, accepted: true, text: nil))

        connections[0].eventHandler?(.permissionPrompt(tab: tab.id, prompt: BrowserPermissionPrompt(
            id: 12, origin: "https://example.com", permissions: ["notifications"]
        )))
        XCTAssertEqual(client.personWait(of: tab), BrowserPersonWait(kind: .permission, id: "permission-12", agentLed: true))
        XCTAssertEqual(first.closePermission()?.id, 12)
        XCTAssertEqual(connections[0].sent.last, .permissionResult(tab: tab.id, prompt: 12, result: .dismiss))
        XCTAssertNil(tab.permissionPrompt, "The panel's bar goes with the agent's answer")
        XCTAssertNil(client.personWait(of: tab))

        connections[0].eventHandler?(.terminated(reason: "signal 9"))
        let reopened = try tabs.page(for: taskA, tabID: nil)
        XCTAssertFalse(reopened === first, "After the host ended, the next call opens a fresh tab")
        XCTAssertEqual(connections.count, 2)

        tabs.closeAll(for: taskA)
        XCTAssertNil(client.tab(forSession: taskA), "An archived task's tab closes")

        let noEngine = BrowserAgentTabs { nil }
        XCTAssertThrowsError(try noEngine.page(for: taskA, tabID: nil)) { error in
            XCTAssertTrue((error as? BrowserAgentToolError)?.message.contains("no browser engine") == true)
        }
    }

    @MainActor
    private final class FakeConnectorTools: ConnectorToolProviding {
        var tools: [ToolJSON]
        var services: [String]
        var calls: [(name: String, arguments: ToolJSON)] = []

        init(tools: [ToolJSON], services: [String]) {
            self.tools = tools
            self.services = services
        }

        var offersTools: Bool { !tools.isEmpty }
        func connectorTools(for context: ConnectorToolContext) async -> [ToolJSON] { tools }
        func serviceNames(for context: ConnectorToolContext) -> [String] { services }
        func callConnectorTool(named name: String, arguments: ToolJSON, for context: ConnectorToolContext) async -> AgentToolResult? {
            guard tools.contains(where: { $0["name"]?.stringValue == name }) else { return nil }
            calls.append((name, arguments))
            return .text("ran \(name)")
        }
    }

    func testAntigravityUsesCompactConnectorGatewayWhileOtherHarnessesListRawConnectorTools() async throws {
        let connectorTools: [ToolJSON] = [
            .object([
                "name": .string("gmail_search_messages"),
                "description": .string("[Gmail] Search messages in a mailbox."),
                "inputSchema": .object(["type": .string("object"), "properties": .object(["query": .object(["type": .string("string")])])])
            ]),
            .object([
                "name": .string("linear_list_issues"),
                "description": .string("[Linear] List issues in a workspace."),
                "inputSchema": .object(["type": .string("object"), "properties": .object(["team": .object(["type": .string("string")])])])
            ])
        ]
        let connectors = FakeConnectorTools(tools: connectorTools, services: ["Gmail", "Linear"])
        let broker = broker()
        broker.connectors = connectors
        broker.codeModeSetting = { .off }

        let agyTask = UUID()
        let agyLaunch = try XCTUnwrap(broker.agentToolServer(
            for: agyTask, workspaceRoots: [],
            connectorScope: ConnectorTaskScope(harness: .antigravityCLI, nativeServers: [])
        ))
        let agyToken = try XCTUnwrap(agyLaunch.environment[AgentToolEnvironment.token])
        let agyListRaw = await broker.list(AgentToolCall(
            token: agyToken, session: agyTask.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let agyList = try XCTUnwrap(agyListRaw)
        let agyNames = Set(agyList.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertTrue(agyNames.contains(ConnectorGatewayToolCatalog.listTools))
        XCTAssertTrue(agyNames.contains(ConnectorGatewayToolCatalog.callTool))
        XCTAssertFalse(agyNames.contains("gmail_search_messages"))
        XCTAssertFalse(agyNames.contains("linear_list_issues"))
        let listDesc = agyList.tools.first { $0["name"]?.stringValue == ConnectorGatewayToolCatalog.listTools }?["description"]?.stringValue ?? ""
        XCTAssertTrue(listDesc.contains("Gmail") && listDesc.contains("Linear"), listDesc)

        let filtered = await broker.handle(AgentToolCall(
            token: agyToken, session: agyTask.uuidString,
            tool: ConnectorGatewayToolCatalog.listTools,
            arguments: .object(["service": .string("gmail")])
        ))
        XCTAssertFalse(filtered.isError, filtered.text)
        XCTAssertTrue(filtered.text.contains("gmail_search_messages"), filtered.text)
        XCTAssertFalse(filtered.text.contains("linear_list_issues"), filtered.text)

        let called = await broker.handle(AgentToolCall(
            token: agyToken, session: agyTask.uuidString,
            tool: ConnectorGatewayToolCatalog.callTool,
            arguments: .object([
                "tool": .string("gmail_search_messages"),
                "arguments": .object(["query": .string("from:alice")])
            ])
        ))
        XCTAssertFalse(called.isError, called.text)
        XCTAssertEqual(called.text, "ran gmail_search_messages")
        XCTAssertEqual(connectors.calls.count, 1)
        XCTAssertEqual(connectors.calls[0].name, "gmail_search_messages")
        XCTAssertEqual(connectors.calls[0].arguments["query"], .string("from:alice"))

        let unknown = await broker.handle(AgentToolCall(
            token: agyToken, session: agyTask.uuidString,
            tool: ConnectorGatewayToolCatalog.callTool,
            arguments: .object(["tool": .string("gmail_missing")])
        ))
        XCTAssertTrue(unknown.isError)
        XCTAssertTrue(unknown.text.contains("gmail_search_messages"), unknown.text)

        let claudeTask = UUID()
        let claudeLaunch = try XCTUnwrap(broker.agentToolServer(
            for: claudeTask, workspaceRoots: [],
            connectorScope: ConnectorTaskScope(harness: .claudeCode, nativeServers: [])
        ))
        let claudeToken = try XCTUnwrap(claudeLaunch.environment[AgentToolEnvironment.token])
        let claudeListRaw = await broker.list(AgentToolCall(
            token: claudeToken, session: claudeTask.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let claudeList = try XCTUnwrap(claudeListRaw)
        let claudeNames = Set(claudeList.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertTrue(claudeNames.contains("gmail_search_messages"))
        XCTAssertTrue(claudeNames.contains("linear_list_issues"))
        XCTAssertFalse(claudeNames.contains(ConnectorGatewayToolCatalog.listTools))

        connectors.tools = []
        connectors.services = []
        let emptyListRaw = await broker.list(AgentToolCall(
            token: agyToken, session: agyTask.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let emptyList = try XCTUnwrap(emptyListRaw)
        let emptyNames = Set(emptyList.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertFalse(emptyNames.contains(ConnectorGatewayToolCatalog.listTools))
        XCTAssertFalse(emptyNames.contains(ConnectorGatewayToolCatalog.callTool))

        connectors.services = ["Gmail"]
        let beforeChange = try XCTUnwrap(broker.agentToolServer(
            for: agyTask, workspaceRoots: [],
            connectorScope: ConnectorTaskScope(harness: .antigravityCLI, nativeServers: [])
        ))
        connectors.services = ["Gmail", "Linear", "Slack"]
        let afterChange = try XCTUnwrap(broker.agentToolServer(
            for: agyTask, workspaceRoots: [],
            connectorScope: ConnectorTaskScope(harness: .antigravityCLI, nativeServers: [])
        ))
        XCTAssertEqual(beforeChange.environment, afterChange.environment)
        XCTAssertNil(afterChange.environment[AgentToolEnvironment.services])
    }

    func testReleasedTokenToolsListReturnsEmptyReleasedListOverBrokerRespond() async throws {
        let broker = broker()
        let task = UUID()
        let launch = try XCTUnwrap(broker.agentToolServer(
            for: task, workspaceRoots: [],
            connectorScope: ConnectorTaskScope(harness: .antigravityCLI, nativeServers: [])
        ))
        let token = try XCTUnwrap(launch.environment[AgentToolEnvironment.token])
        broker.releaseAgentTools(for: task)

        let call = AgentToolCall(token: token, session: task.uuidString, tool: "",
                                 arguments: .object([:]), method: AgentToolCall.listMethod)
        let replyData = await broker.respond(to: try JSONEncoder().encode(call))
        let decoded = try JSONDecoder().decode(AgentToolList.self, from: replyData)
        XCTAssertEqual(decoded, AgentToolList(tools: [], fingerprint: nil, released: true))
    }

    @MainActor
    private final class StubSuggestionHandler: TaskSuggestionToolHandling {
        func callTaskSuggestionTool(named name: String, arguments: ToolJSON, sessionID: UUID) async -> AgentToolResult { .text("ok") }
    }

    @MainActor
    private final class StubSessionHandler: SessionToolHandling {
        func callSessionTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult { .text("ok") }
        func allowsBrowserFile(_ path: String, callerID: UUID) async -> Bool { false }
    }

    @MainActor
    private final class StubScheduleHandler: ScheduleToolHandling {
        func callScheduleTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult { .text("ok") }
    }

    @MainActor
    private final class StubSimulatorHandler: SimulatorToolHandling {
        var simulatorSwitchIsOn = true
        var simulatorPlatformIsUsable = true
        var calls: [(name: String, arguments: ToolJSON)] = []

        func callSimulatorTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
            calls.append((name, arguments))
            return .text("sim \(name)")
        }
    }

    @MainActor
    private final class StubComputerUse: ComputerUseToolHandling {
        var computerUseSwitchIsOn = false
        var calls: [String] = []

        func callComputerUseTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
            calls.append(name)
            return .text("mac \(name)")
        }

        func taskRemoved(_ task: UUID) {}
    }

    func testComputerUseOffLeavesEveryHarnessesServerAsItWasAndOnAddsOnlyItsOwnTools() async throws {
        let computerUse = StubComputerUse()
        let without = broker()
        let off = broker()
        off.computerUse = computerUse
        for broker in [without, off] { broker.codeModeSetting = { .off } }
        let names = ComputerUseToolCatalog.tools.map(\.name)
        XCTAssertTrue(Set(names).isDisjoint(with: AgentToolServerLaunch.claudeAllowedToolNames))
        XCTAssertTrue(Set(names).isDisjoint(with: AgentToolHarnessApproval.askedByHarness),
                      "Codex's per-session config stays byte for byte as it was")

        func served(_ broker: AgentToolBroker, _ harness: HarnessKind) async throws
            -> (launch: AgentToolServerLaunch, tools: [ToolJSON], task: UUID) {
            let task = UUID()
            let launch = try XCTUnwrap(broker.agentToolServer(
                for: task, workspaceRoots: [], connectorScope: ConnectorTaskScope(harness: harness, nativeServers: [])))
            let token = try XCTUnwrap(launch.environment[AgentToolEnvironment.token])
            let list = try XCTUnwrapAsync(await broker.list(AgentToolCall(
                token: token, session: task.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod)))
            return (launch, list.tools, task)
        }
        func comparable(_ launch: AgentToolServerLaunch) -> AgentToolServerLaunch {
            var launch = launch
            launch.environment[AgentToolEnvironment.token] = nil
            launch.environment[AgentToolEnvironment.session] = nil
            return launch
        }
        func instructions(_ launch: AgentToolServerLaunch) -> String {
            AgentToolCatalog.serverInstructions(services: AgentToolEnvironment.services(in: launch.environment),
                                                codeMode: AgentToolEnvironment.codeMode(in: launch.environment),
                                                computerUse: AgentToolEnvironment.computerUse(in: launch.environment))
        }

        for harness in [HarnessKind.claudeCode, .codex, .antigravityCLI, .openCode, .pi] {
            let before = try await served(without, harness)
            let after = try await served(off, harness)
            XCTAssertEqual(comparable(after.launch), comparable(before.launch), harness.rawValue)
            XCTAssertEqual(after.launch.codexConfig["mcp_servers"]?["yardlet"]?["tools"],
                           before.launch.codexConfig["mcp_servers"]?["yardlet"]?["tools"], harness.rawValue)
            XCTAssertEqual(after.tools, before.tools, harness.rawValue)
            XCTAssertEqual(instructions(after.launch), instructions(before.launch), harness.rawValue)
            XCTAssertEqual(instructions(after.launch), AgentToolCatalog.serverInstructions(services: []))
        }

        computerUse.computerUseSwitchIsOn = true
        for harness in [HarnessKind.claudeCode, .codex, .antigravityCLI, .openCode, .pi] {
            let on = try await served(off, harness)
            XCTAssertEqual(on.launch.environment[AgentToolEnvironment.computerUseHint], "1")
            XCTAssertTrue(instructions(on.launch).hasSuffix(" " + ComputerUseToolCatalog.instructions))
            XCTAssertEqual(on.launch.additionalClaudeAllowedToolNames.suffix(3), names[...],
                           "The card guards what they see, as the simulator's read-only tools")
            let listed = on.tools.filter { names.contains($0["name"]?.stringValue ?? "") }
            XCTAssertEqual(listed.compactMap { $0["name"]?.stringValue }, names, harness.rawValue)
            XCTAssertTrue(listed.allSatisfy { $0["annotations"]?["readOnlyHint"] == .bool(true) })
        }

        let task = try await served(off, .claudeCode)
        let token = try XCTUnwrap(task.launch.environment[AgentToolEnvironment.token])
        let called = await off.handle(AgentToolCall(token: token, session: task.task.uuidString,
                                                    tool: ComputerUseToolCatalog.apps, arguments: .object([:])))
        XCTAssertEqual(called.text, "mac mac_apps")

        computerUse.computerUseSwitchIsOn = false
        let refused = await off.handle(AgentToolCall(token: token, session: task.task.uuidString,
                                                     tool: ComputerUseToolCatalog.apps, arguments: .object([:])))
        XCTAssertEqual(refused.failure?.kind, .refused)
        XCTAssertEqual(computerUse.calls, [ComputerUseToolCatalog.apps], "Turned off, nothing reaches the helper")
        let afterOff = try XCTUnwrapAsync(await off.list(AgentToolCall(
            token: token, session: task.task.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod)))
        XCTAssertFalse(afterOff.tools.contains { names.contains($0["name"]?.stringValue ?? "") })
    }

    func testAntigravityCompactToolSurfaceFitsEagerBudgetAndPreservesFullSchemasForOtherHarnesses() async throws {
        let broker = broker()
        let suggestions = StubSuggestionHandler()
        let sessions = StubSessionHandler()
        let schedules = StubScheduleHandler()
        let simulators = StubSimulatorHandler()
        let vault = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore([:]),
            repository: InMemoryVaultRepository(items: [VaultItem(name: "Example", sites: ["example.com"], username: "ada")]),
            hmac: MacVault.hmac,
            isAllowedBuild: true,
            confirm: { _ in true },
            defaults: .vaultTests()
        ))
        let connectors = FakeConnectorTools(
            tools: [
                .object([
                    "name": .string("gmail_search_messages"),
                    "description": .string("[Gmail] Search messages."),
                    "inputSchema": .object(["type": .string("object"), "properties": .object([:])])
                ])
            ],
            services: ["Gmail", "Google Calendar", "Google Drive", "Slack", "Linear", "Notion", "GitHub", "Stripe", "Mail (IMAP)"]
        )
        broker.suggestions = suggestions
        broker.sessions = sessions
        broker.schedules = schedules
        broker.simulators = simulators
        broker.sharesTerminal = { true }
        broker.vault = vault
        broker.connectors = connectors
        broker.codeModeSetting = { .off }

        let agyTask = UUID()
        let agyLaunch = try XCTUnwrap(broker.agentToolServer(
            for: agyTask, workspaceRoots: [],
            connectorScope: ConnectorTaskScope(harness: .antigravityCLI, nativeServers: [])
        ))
        let agyToken = try XCTUnwrap(agyLaunch.environment[AgentToolEnvironment.token])
        let agyList = try XCTUnwrapAsync(await broker.list(AgentToolCall(
            token: agyToken, session: agyTask.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod
        )))

        let agyNames = Set(agyList.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertTrue(agyNames.contains(SimulatorGatewayToolCatalog.listTools))
        XCTAssertTrue(agyNames.contains(SimulatorGatewayToolCatalog.callTool))
        XCTAssertTrue(agyNames.contains(VaultToolCatalog.fillCredential))
        XCTAssertTrue(agyNames.contains(WidgetToolCatalog.showWidget))
        XCTAssertTrue(agyNames.contains(TerminalToolCatalog.readTerminal))
        XCTAssertTrue(agyNames.contains(ConnectorGatewayToolCatalog.listTools))
        XCTAssertFalse(agyNames.contains(SimulatorToolCatalog.list))
        XCTAssertFalse(agyNames.contains(SimulatorToolCatalog.attach))

        let simListed = await broker.handle(AgentToolCall(
            token: agyToken, session: agyTask.uuidString,
            tool: SimulatorGatewayToolCatalog.listTools, arguments: .object([:])
        ))
        XCTAssertFalse(simListed.isError, simListed.text)
        for name in SimulatorToolCatalog.tools.map(\.name) {
            XCTAssertTrue(simListed.text.contains("\"\(name)\""), "Missing \(name) in simulator gateway list")
        }
        let invalidSwipe = await broker.handle(AgentToolCall(
            token: agyToken, session: agyTask.uuidString,
            tool: SimulatorGatewayToolCatalog.callTool,
            arguments: .object(["tool": .string(SimulatorToolCatalog.swipe), "arguments": .object(["x": .integer(1)])])
        ))
        XCTAssertEqual(invalidSwipe.failure?.kind, .invalidArguments)
        XCTAssertTrue(simulators.calls.isEmpty)

        let simCalled = await broker.handle(AgentToolCall(
            token: agyToken, session: agyTask.uuidString,
            tool: SimulatorGatewayToolCatalog.callTool,
            arguments: .object(["tool": .string(SimulatorToolCatalog.attach), "arguments": .object(["device": .string("iPhone 17")])])
        ))
        XCTAssertFalse(simCalled.isError, simCalled.text)
        XCTAssertEqual(simCalled.text, "sim simulator_attach")
        XCTAssertEqual(simulators.calls.count, 1)
        XCTAssertEqual(simulators.calls[0].name, SimulatorToolCatalog.attach)
        XCTAssertEqual(simulators.calls[0].arguments["device"], .string("iPhone 17"))

        for harness in [HarnessKind.claudeCode, .codex] {
            let task = UUID()
            let launch = try XCTUnwrap(broker.agentToolServer(
                for: task, workspaceRoots: [],
                connectorScope: ConnectorTaskScope(harness: harness, nativeServers: [])
            ))
            let token = try XCTUnwrap(launch.environment[AgentToolEnvironment.token])
            let list = try XCTUnwrapAsync(await broker.list(AgentToolCall(
                token: token, session: task.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod
            )))
            let byName = Dictionary(uniqueKeysWithValues: list.tools.compactMap { entry in
                entry["name"]?.stringValue.map { ($0, entry) }
            })
            XCTAssertEqual(byName[SessionToolCatalog.createTask], SessionToolCatalog.definition(named: SessionToolCatalog.createTask)?.json,
                           "\(harness.rawValue) must keep uncompacted full tool definitions")
            XCTAssertEqual(byName[AgentToolCatalog.snapshot], AgentToolCatalog.definition(named: AgentToolCatalog.snapshot)?.json)
            for name in SimulatorToolCatalog.tools.map(\.name) {
                XCTAssertNotNil(byName[name], "\(harness.rawValue) lists direct \(name)")
            }
            for name in AgentToolBroker.compactGatewayToolNames {
                XCTAssertNil(byName[name])
                let refused = await broker.handle(AgentToolCall(
                    token: token, session: task.uuidString, tool: name, arguments: .object([:])))
                XCTAssertEqual(refused.failure?.kind, .unknownTool, name)
            }
        }

        let fullCoreTools = AgentToolCatalog.browserTools + [VaultToolCatalog.tool] + TaskSuggestionToolCatalog.tools
            + [WidgetToolCatalog.tool] + SessionToolCatalog.tools + SettingsToolCatalog.tools
            + [TerminalToolCatalog.tool] + ScheduleToolCatalog.tools
        let agyByName = Dictionary(uniqueKeysWithValues: agyList.tools.compactMap { entry in
            entry["name"]?.stringValue.map { ($0, entry) }
        })
        for full in fullCoreTools {
            let compacted = try XCTUnwrap(agyByName[full.name], "Missing \(full.name) in Antigravity list")
            let fullJSON = full.json
            XCTAssertEqual(compacted["annotations"], fullJSON["annotations"], full.name)
            XCTAssertEqual(compacted["_meta"], fullJSON["_meta"], full.name)
            XCTAssertEqual(Self.stripSchemaDescriptions(compacted["inputSchema"] ?? .null),
                           Self.stripSchemaDescriptions(fullJSON["inputSchema"] ?? .null),
                           "Compacting \(full.name) must not alter any structural JSON Schema constraint")
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let fullPayloadBytes = try encoder.encode(ToolJSON.object(["tools": .array(agyList.tools)])).count
        let agyDeclarations: [ToolJSON] = agyList.tools.map { entry in
            .object([
                "name": entry["name"] ?? .null,
                "description": entry["description"] ?? .null,
                "parameters": entry["inputSchema"] ?? .object([:])
            ])
        }
        let agyDeclarationBytes = try agyDeclarations.reduce(0) { total, item in
            total + (try encoder.encode(item)).count
        }
        XCTAssertLessThan(fullPayloadBytes, 44_000,
                          "Antigravity full tools/list payload (\(fullPayloadBytes) B) must stay below 44,000 B")
        XCTAssertLessThan(agyDeclarationBytes, 38_000,
                          "Antigravity declaration payload (\(agyDeclarationBytes) B) must leave room in agy's shared eager budget")

        broker.codeModeSetting = { .auto }
        let autoList = try XCTUnwrapAsync(await broker.list(AgentToolCall(
            token: agyToken, session: agyTask.uuidString, tool: "", arguments: .object([:]), method: AgentToolCall.listMethod
        )))
        let autoNames = Set(autoList.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertTrue(autoNames.contains(CodeModeToolCatalog.searchTools))
        XCTAssertTrue(autoNames.contains(CodeModeToolCatalog.callTool))
        XCTAssertFalse(autoNames.contains(ConnectorGatewayToolCatalog.listTools))
        let autoPayloadBytes = try encoder.encode(ToolJSON.object(["tools": .array(autoList.tools)])).count
        XCTAssertLessThan(autoPayloadBytes, 44_000,
                          "Antigravity tools/list payload in Auto (\(autoPayloadBytes) B) must stay below 44,000 B")
    }

    private static func stripSchemaDescriptions(_ value: ToolJSON) -> ToolJSON {
        switch value {
        case .object(let fields):
            var cleaned: [String: ToolJSON] = [:]
            for (key, child) in fields where key != "description" {
                cleaned[key] = stripSchemaDescriptions(child)
            }
            return .object(cleaned)
        case .array(let items):
            return .array(items.map(stripSchemaDescriptions))
        default:
            return value
        }
    }
}
