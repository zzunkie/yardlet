import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class CodeModeToolTests: XCTestCase {
    private func makeBroker(
        codeMode: CodeModePreference.Mode,
        connectors: (any ConnectorToolProviding)? = nil,
        connectorScope: ConnectorTaskScope? = nil,
        simulators: (any SimulatorToolHandling)? = nil,
        browserEnabled: Bool = false
    ) throws -> (AgentToolBroker, UUID, String, URL) {
        let dir = FileManager.default.temporaryDirectory.appending(path: "code-mode-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let broker = AgentToolBroker(
            environment: .init(
                executableURL: URL(filePath: "/usr/bin/true"),
                endpoint: dir.appending(path: "sock").path,
                privateDirectory: dir,
                isEnabled: { browserEnabled }
            ),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in BrowserAgentPage(cdp: ScriptedCDP()) })
        )
        broker.codeModeSetting = { codeMode }
        broker.connectors = connectors
        broker.simulators = simulators
        let sessionID = UUID()
        let launch = try XCTUnwrap(broker.agentToolServer(for: sessionID, workspaceRoots: [dir], connectorScope: connectorScope))
        let token = try XCTUnwrap(launch.environment[AgentToolEnvironment.token])
        return (broker, sessionID, token, dir)
    }

    func testModeDefaultsToAutoAndKeepsASwitchSavedBeforeIt() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("CodeModeMode")))
        let context = YardletSettingsContext(defaults: defaults)
        let setting = YardletSetting.agentCodeMode
        XCTAssertEqual(CodeModePreference.mode(in: defaults), .auto)
        XCTAssertEqual(setting.value(in: context), "auto")
        // The switch saved a value only once the person turned it, and Settings and the settings tools
        // read it right before it is converted. A saved `true` or `"on"` now reads as `.auto`.
        defaults.set(true, forKey: CodeModePreference.key)
        XCTAssertEqual(CodeModePreference.mode(in: defaults), .auto)
        defaults.set(false, forKey: CodeModePreference.key)
        XCTAssertEqual(setting.value(in: context), "off")
        defaults.set(true, forKey: CodeModePreference.key)
        CodeModePreference.convertSavedSwitch(in: defaults)
        XCTAssertEqual(defaults.string(forKey: CodeModePreference.key), "auto")
        defaults.set(false, forKey: CodeModePreference.key)
        XCTAssertEqual(CodeModePreference.mode(in: defaults), .off)
        CodeModePreference.convertSavedSwitch(in: defaults)
        XCTAssertEqual(defaults.string(forKey: CodeModePreference.key), "off")
        // The former "on" string also reads as auto, and `convertSavedSwitch` migrates it.
        defaults.set("on", forKey: CodeModePreference.key)
        XCTAssertEqual(CodeModePreference.mode(in: defaults), .auto)
        CodeModePreference.convertSavedSwitch(in: defaults)
        XCTAssertEqual(defaults.string(forKey: CodeModePreference.key), "auto")
        // A valid mode string is left alone.
        defaults.set("off", forKey: CodeModePreference.key)
        CodeModePreference.convertSavedSwitch(in: defaults)
        XCTAssertEqual(defaults.string(forKey: CodeModePreference.key), "off")
        XCTAssertEqual(YardletSettingCatalog.setting("agent_code_mode")?.choices.map(\.value), ["auto", "off"])
    }

    func testAutoDecidesByHarness() async throws {
        func listsCodeMode(_ harness: HarnessKind, connectorTools: Int) async throws -> Bool {
            let stub = ExperimentConnectorProvider(toolCount: connectorTools)
            let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                               connectorScope: ConnectorTaskScope(harness: harness))
            let listed = await broker.list(AgentToolCall(token: token, session: sessionID.uuidString, tool: "",
                                                         arguments: .object([:]), method: AgentToolCall.listMethod))
            return try XCTUnwrap(listed).tools.contains { $0["name"]?.stringValue == CodeModeToolCatalog.searchTools }
        }
        // Codex and Pi never use Code Mode (they have their own).
        let codex = try await listsCodeMode(.codex, connectorTools: 40)
        XCTAssertFalse(codex)
        let pi = try await listsCodeMode(.pi, connectorTools: 40)
        XCTAssertFalse(pi, "Pi reaches MCP tools from its own codemode scripts")
        XCTAssertFalse(CodeModePreference.isOn(.auto, harness: nil))
        // Every other harness gets Code Mode in Auto, regardless of connector count.
        let claudeNone = try await listsCodeMode(.claudeCode, connectorTools: 0)
        XCTAssertTrue(claudeNone)
        let claudeMany = try await listsCodeMode(.claudeCode, connectorTools: 40)
        XCTAssertTrue(claudeMany)
        let antigravityNone = try await listsCodeMode(.antigravityCLI, connectorTools: 0)
        XCTAssertTrue(antigravityNone)
        let antigravity = try await listsCodeMode(.antigravityCLI, connectorTools: 1)
        XCTAssertTrue(antigravity)
        let openCode = try await listsCodeMode(.openCode, connectorTools: 0)
        XCTAssertTrue(openCode)

        // Where Auto leaves it off, its tools are refused when called by name.
        for harness in [HarnessKind.codex, .pi] {
            let (broker, sessionID, token, _) = try makeBroker(
                codeMode: .auto, connectors: ExperimentConnectorProvider(toolCount: 10),
                connectorScope: ConnectorTaskScope(harness: harness))
            for tool in [CodeModeToolCatalog.searchTools, CodeModeToolCatalog.callTool] {
                let refused = await broker.handle(AgentToolCall(token: token, session: sessionID.uuidString, tool: tool,
                                                                arguments: .object(["tool": .string("test")])))
                XCTAssertEqual(refused.structuredContent?["error"]?["kind"]?.stringValue,
                               AgentToolFailure.Kind.refused.rawValue, "\(harness.rawValue) \(tool)")
            }
        }
    }

    func testOffByDefaultRefusesCodeModeToolsEvenWithEmptyArgumentsAndLeavesConnectorListFlat() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 25)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .off, connectors: stub)

        let listCall = AgentToolCall(
            token: token, session: sessionID.uuidString, tool: "",
            arguments: .object([:]), method: AgentToolCall.listMethod
        )
        let rawListed = await broker.list(listCall)
        let listed = try XCTUnwrap(rawListed)
        let names = Set(listed.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertFalse(names.contains(CodeModeToolCatalog.searchTools))
        XCTAssertFalse(names.contains(CodeModeToolCatalog.callTool))
        XCTAssertFalse(names.contains(CodeModeToolCatalog.runScript))
        XCTAssertTrue(names.contains("gmail_search_threads"))

        // Even with missing required `code`, OFF must return `.refused` without leaking schema validation.
        let refused = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object([:])
        ))
        XCTAssertTrue(refused.isError)
        XCTAssertEqual(refused.structuredContent?["error"]?["kind"]?.stringValue, AgentToolFailure.Kind.refused.rawValue)
    }

#if canImport(JavaScriptCore)
    func testCodeModeCollapsesSchemasChainsAndFiltersToolsAndEnforcesGuardrails() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 40)
        let (brokerOff, sessionOff, tokenOff, _) = try makeBroker(codeMode: .off, connectors: stub)
        let (brokerOn, sessionOn, tokenOn, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                                connectorScope: ConnectorTaskScope(harness: .claudeCode))

        let encoder = JSONEncoder()
        let rawFlatList = await brokerOff.list(AgentToolCall(
            token: tokenOff, session: sessionOff.uuidString, tool: "",
            arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let flatList = try XCTUnwrap(rawFlatList)
        let rawCodeList = await brokerOn.list(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: "",
            arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let codeList = try XCTUnwrap(rawCodeList)
        let flatSchemaBytes = try encoder.encode(ToolJSON.array(flatList.tools)).count
        let codeSchemaBytes = try encoder.encode(ToolJSON.array(codeList.tools)).count
        XCTAssertLessThan(codeSchemaBytes, flatSchemaBytes / 3, "Code Mode collapses flat connector schemas")

        // 1. Progressive discovery via search_yardlet_tools (summary, category, exact, unknown)
        let summarySearch = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object([:])
        ))
        XCTAssertFalse(summarySearch.isError)
        let summary = try json(of: summarySearch)
        XCTAssertEqual(summary["count"] as? Int, 40)
        XCTAssertNotNil(summary["hint"])
        let summaryTools = try XCTUnwrap(summary["tools"] as? [[String: Any]])
        XCTAssertEqual(summaryTools.count, 40)
        XCTAssertNil(summaryTools.first?["inputSchema"], "Many matches list without schemas")

        let categorySearch = try json(of: await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["category": .string("gmail")])
        )))
        XCTAssertEqual(categorySearch["count"] as? Int, 2)
        let gmailTools = try XCTUnwrap(categorySearch["tools"] as? [[String: Any]])
        XCTAssertEqual(gmailTools.first?["category"] as? String, "gmail")
        XCTAssertNotNil(gmailTools.first?["inputSchema"], "Few matches list with schemas")

        let querySearch = try json(of: await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["query": .string("full gmail thread")])
        )))
        XCTAssertEqual((querySearch["tools"] as? [[String: Any]])?.compactMap { $0["name"] as? String },
                       ["gmail_get_thread"])

        let noMatch = try json(of: await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["query": .string("no such tool anywhere")])
        )))
        XCTAssertEqual(noMatch["count"] as? Int, 0)
        XCTAssertEqual((noMatch["tools"] as? [Any])?.count, 0)
        XCTAssertFalse((noMatch["groups"] as? [Any] ?? []).isEmpty, "No match lists every group to widen the search")

        // A script gets the search as an object it can filter.
        let scriptedSearch = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string(
                "return callTool('search_yardlet_tools', { category: 'gmail' }).tools.map(t => t.name);")])
        ))
        XCTAssertFalse(scriptedSearch.isError, text(of: scriptedSearch))
        XCTAssertTrue(text(of: scriptedSearch).contains("gmail_search_threads"))
        XCTAssertTrue(codeList.tools.filter {
            CodeModeToolCatalog.definition(named: $0["name"]?.stringValue ?? "") != nil
        }.allSatisfy { $0["_meta"]?["anthropic/alwaysLoad"] == .bool(true) })

        let exactSearch = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["tool": .string("gmail_get_thread")])
        ))
        XCTAssertFalse(exactSearch.isError)
        XCTAssertTrue(text(of: exactSearch).contains("inputSchema"))
        XCTAssertFalse(text(of: exactSearch).contains("\"_meta\""))

        let unknownSearch = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["tool": .string("gmail_does_not_exist")])
        ))
        XCTAssertTrue(unknownSearch.isError)
        XCTAssertEqual(unknownSearch.structuredContent?["error"]?["kind"]?.stringValue, AgentToolFailure.Kind.unknownTool.rawValue)

        // 2. Multi-step filtering experiment: list 30 threads, fetch 5 urgent ones, return compact summary
        let began = Date()
        let script = """
        const listing = callTool("gmail_search_threads", { query: "is:unread" });
        const urgent = listing.threads.filter(t => t.labels.includes("URGENT")).slice(0, 5);
        const summary = urgent.map(t => {
            const detail = callTool("gmail_get_thread", { id: t.id });
            return { id: t.id, subject: detail.subject, owner: detail.owner, action: detail.actionItem };
        });
        return { scanned: listing.threads.length, urgentCount: summary.length, items: summary };
        """
        let runResult = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string(script)])
        ))
        let elapsedMs = Date().timeIntervalSince(began) * 1000
        XCTAssertFalse(runResult.isError, text(of: runResult))

        let codeResultBytes = text(of: runResult).utf8.count
        let rawBytes = stub.totalRawBytesReturned
        XCTAssertEqual(stub.callCount, 6)
        XCTAssertTrue(text(of: runResult).contains("\"urgentCount\":5"))
        XCTAssertLessThan(codeResultBytes, rawBytes / 10, "Distilled JS result is >10x smaller than raw MCP payloads")

        let schemaSavedPct = (1.0 - Double(codeSchemaBytes) / Double(flatSchemaBytes)) * 100
        let payloadSavedPct = (1.0 - Double(codeResultBytes) / Double(rawBytes)) * 100
        print(String(
            format: "CODE_MODE_BENCH schema=%d->%dB (-%.1f%%) payload=%d->%dB (-%.1f%%) calls=%d elapsed=%.1fms",
            flatSchemaBytes, codeSchemaBytes, schemaSavedPct, rawBytes, codeResultBytes, payloadSavedPct,
            stub.callCount, elapsedMs
        ))

        // 3. Guardrail: recursion refused & internal bridge globals hidden
        let recursive = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string("return callTool('run_yardlet_script', { code: 'return 1;' });")])
        ))
        XCTAssertTrue(recursive.isError)
        XCTAssertTrue(text(of: recursive).contains("Recursive"))

        let hiddenGlobals = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string("return { log: typeof globalThis.__yardletLog, call: typeof globalThis.__yardletCallTool };")])
        ))
        XCTAssertFalse(hiddenGlobals.isError)
        XCTAssertTrue(text(of: hiddenGlobals).contains("\"call\":\"undefined\""))
        XCTAssertTrue(text(of: hiddenGlobals).contains("\"log\":\"undefined\""))

        // 4. Guardrail: 20-call cap enforced
        let tooMany = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string("for (let i = 0; i < 25; i++) { callTool('gmail_search_threads', {}); } return true;")])
        ))
        XCTAssertTrue(tooMany.isError)
        XCTAssertTrue(text(of: tooMany).contains("maximum of 20"))

        // 5. Guardrail: credentials scrubbed in output, logs, AND thrown error structuredContent
        let secret = "sk-proj-abcdefghijklmnopqrstuvwxyz1234567890"
        let leaked = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string("console.log('\(secret)'); return { token: '\(secret)' };")])
        ))
        XCTAssertFalse(leaked.isError)
        XCTAssertFalse(text(of: leaked).contains(secret), "CredentialText must scrub keys from script output and logs")

        let thrownSecret = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string("throw new Error('leaked \(secret)');")])
        ))
        XCTAssertTrue(thrownSecret.isError)
        XCTAssertFalse(text(of: thrownSecret).contains(secret))
        let structuredError = thrownSecret.structuredContent?["error"]?["message"]?.stringValue ?? ""
        XCTAssertFalse(structuredError.contains(secret), "structuredContent error message must also be scrubbed")
    }
#endif

#if canImport(JavaScriptCore)
    func testBridgeSafetyMultibyteCapAndTimeoutOutcomeUnknown() async throws {
        // 1. Null/undefined/function arguments never crash JSC bridging
        let edgeArgs = await CodeModeRunner.run(
            code: """
            console.log(undefined, null, () => {});
            const r1 = callTool("echo_tool");
            const r2 = callTool("echo_tool", null);
            const r3 = callTool("echo_tool", { fn: () => {} });
            return { r1, r2, r3 };
            """,
            timeoutSeconds: 5
        ) { _, _ in .text(#"{"ok":true}"#) }
        XCTAssertFalse(edgeArgs.isError, text(of: edgeArgs))

        // Non-object args fail cleanly in JS instead of crashing
        let badArgs = await CodeModeRunner.run(
            code: #"return callTool("echo_tool", [1, 2, 3]);"#,
            timeoutSeconds: 5
        ) { _, _ in .text("{}") }
        XCTAssertTrue(badArgs.isError)
        XCTAssertTrue(text(of: badArgs).contains("JSON object"))

        // 2. Multibyte Korean output stays strictly within maxOutputBytes
        let korean = await CodeModeRunner.run(
            code: #"return "가나다라마바사".repeat(1200);"#,
            timeoutSeconds: 5
        ) { _, _ in .text("{}") }
        XCTAssertFalse(korean.isError)
        XCTAssertLessThanOrEqual(text(of: korean).utf8.count, CodeModeRunner.maxOutputBytes)
        XCTAssertTrue(text(of: korean).contains("truncated"))

        // 3. Slow tool timeout after a call started reports `.outcomeUnknown` with `.afterChecking`
        let timedOut = await CodeModeRunner.run(
            code: #"return callTool("slow_tool", {});"#,
            timeoutSeconds: 1
        ) { _, _ in
            try? await Task.sleep(for: .seconds(5))
            return .text("{}")
        }
        XCTAssertTrue(timedOut.isError)
        XCTAssertEqual(timedOut.structuredContent?["error"]?["kind"]?.stringValue, AgentToolFailure.Kind.outcomeUnknown.rawValue)
        XCTAssertEqual(timedOut.structuredContent?["error"]?["retry"]?.stringValue, AgentToolFailure.Retry.afterChecking.rawValue)
    }
#endif

#if canImport(JavaScriptCore)
    func testCodeModeRefusesWrappedSpawnTaskAndShowWidgetAndLeavesThemOutOfSearch() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 5)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode))
        let suggestions = RecordingSuggestions()
        broker.suggestions = suggestions

        // 1. `spawn_task` and `show_widget` are listed as direct tools (the harness draws the chip/view from the call).
        let rawList = await broker.list(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: "",
            arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let listed = try XCTUnwrap(rawList)
        let names = Set(listed.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertTrue(names.contains(TaskSuggestionToolCatalog.spawnTask))
        XCTAssertTrue(names.contains(WidgetToolCatalog.showWidget))
        XCTAssertTrue(names.contains(CodeModeToolCatalog.searchTools))
        XCTAssertTrue(names.contains(CodeModeToolCatalog.callTool))

        // 2. `search_yardlet_tools` leaves `spawn_task` and `show_widget` out so the agent doesn't try them via the script.
        //    `dismiss_task` stays, because it writes to the store directly and works through the wrapper.
        let summary = try json(of: await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object([:])
        )))
        let searchNames = Set((summary["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        XCTAssertFalse(searchNames.contains(TaskSuggestionToolCatalog.spawnTask),
                       "spawn_task must not surface in search_yardlet_tools; it only works as a direct call.")
        XCTAssertFalse(searchNames.contains(WidgetToolCatalog.showWidget),
                       "show_widget must not surface in search_yardlet_tools; it only works as a direct call.")
        XCTAssertTrue(searchNames.contains(TaskSuggestionToolCatalog.dismissTask))

        // 3. `callTool('spawn_task', ...)` inside a script answers `{isError: true, text: "...must be called
        //    directly..."}`; the suggestion handler is never called. The script itself succeeded, so the harness
        //    result is not an error — the refusal lives in the script's output.
        let spawnCode = """
        const result = callTool('spawn_task', { title: 'try', prompt: 'x', tldr: 'y' });
        return result;
        """
        let spawnFromScript = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string(spawnCode)])
        ))
        XCTAssertFalse(spawnFromScript.isError, text(of: spawnFromScript))
        let spawnText = text(of: spawnFromScript)
        XCTAssertTrue(spawnText.contains("spawn_task must be called directly"),
                      "expected refusal text in the script output: \(spawnText)")
        XCTAssertTrue(spawnText.contains("\"isError\":true"))

        // 4. `callTool('show_widget', ...)` inside a script is refused too.
        let widgetCode = """
        return callTool('show_widget', { title: 'x', widget_code: '<p>hi</p>' });
        """
        let widgetFromScript = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.runScript,
            arguments: .object(["code": .string(widgetCode)])
        ))
        XCTAssertFalse(widgetFromScript.isError, text(of: widgetFromScript))
        let widgetText = text(of: widgetFromScript)
        XCTAssertTrue(widgetText.contains("show_widget must be called directly"),
                      "expected refusal text in the script output: \(widgetText)")
        XCTAssertTrue(widgetText.contains("\"isError\":true"))

        // 5. `call_yardlet_tool` also refuses `spawn_task` and `show_widget`.
        let spawnViaCall = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.callTool,
            arguments: .object(["tool": .string("spawn_task"), "arguments": .object(["title": .string("t"), "prompt": .string("p"), "tldr": .string("s")])])
        ))
        XCTAssertTrue(spawnViaCall.isError)
        XCTAssertTrue(text(of: spawnViaCall).contains("spawn_task must be called directly"))

        let widgetViaCall = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.callTool,
            arguments: .object(["tool": .string("show_widget")])
        ))
        XCTAssertTrue(widgetViaCall.isError)
        XCTAssertTrue(text(of: widgetViaCall).contains("show_widget must be called directly"))

        // `dismiss_task` works through `call_yardlet_tool` (it writes to `TaskSuggestionStore` directly).
        // The suggestions handler never saw a spawn_task call (the wrapper refused before dispatch).
        XCTAssertEqual(suggestions.spawnCalls, 0)

        // 6. A direct `spawn_task` call still reaches the handler, which answers normally.
        let direct = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: TaskSuggestionToolCatalog.spawnTask,
            arguments: .object(["title": .string("try"), "prompt": .string("x"), "tldr": .string("y")])
        ))
        XCTAssertFalse(direct.isError, text(of: direct))
        XCTAssertEqual(suggestions.spawnCalls, 1)
    }
#endif

    func testAntigravityCompactScopeUsesCodeModeWhenEnabled() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 15)
        let scope = ConnectorTaskScope(harness: .antigravityCLI)
        let (brokerOn, sessionOn, tokenOn, _) = try makeBroker(codeMode: .auto, connectors: stub, connectorScope: scope,
                                                               browserEnabled: true)
        let rawList = await brokerOn.list(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: "",
            arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let list = try XCTUnwrap(rawList)
        let names = Set(list.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertTrue(names.contains(CodeModeToolCatalog.searchTools))
        XCTAssertTrue(names.contains(CodeModeToolCatalog.callTool))
        XCTAssertEqual(names.contains(CodeModeToolCatalog.runScript), CodeModePreference.isSupported)
        XCTAssertTrue(names.isDisjoint(with: AgentToolBroker.compactGatewayToolNames))
        let legacy = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: ConnectorGatewayToolCatalog.listTools, arguments: .object([:])))
        XCTAssertEqual(legacy.failure?.kind, .unknownTool)
        let exact = await brokerOn.handle(AgentToolCall(
            token: tokenOn, session: sessionOn.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["tool": .string(AgentToolCatalog.snapshot)])))
        let matches = try JSONDecoder().decode([ToolJSON].self, from: Data(text(of: exact).utf8))
        XCTAssertEqual(matches.first?["description"], AgentToolCatalog.definition(named: AgentToolCatalog.snapshot)?.json["description"])

        XCTAssertFalse(names.contains("gmail_search_threads"))
    }

    /// The search matches whole characters, as Foundation's `contains` did, and a summary shows the first line that
    /// is not empty, whichever line break ends it.
    func testSearchMatchesWholeCharactersAndSummarizesTheFirstLine() throws {
        func tool(_ name: String, _ description: String) -> ToolJSON {
            .object(["name": .string(name), "description": .string(description)])
        }
        func search(_ tools: [ToolJSON], query: String? = nil, category: String? = nil) throws -> [[String: Any]] {
            let found = try json(of: CodeModeToolCatalog.formatSearch(tools: tools, query: query, category: category,
                                                                       exactTool: nil))
            return found["tools"] as? [[String: Any]] ?? []
        }
        func names(_ tools: [ToolJSON], query: String? = nil, category: String? = nil) throws -> [String] {
            try search(tools, query: query, category: category).compactMap { $0["name"] as? String }
        }

        let tools = [
            tool("x_nfd", "cafe\u{301}"),
            tool("x_dot", "\u{130}"),
            tool("y_hangul", "[custom] 한글 일정"),
            tool("y_tag", "[Custom] Sync"),
            tool("z_cut", "Sync")
        ]
        // An ASCII query matches only on character boundaries: not `e` under a combining accent, nor `i` of `İ` lowercased.
        XCTAssertEqual(try names(tools, query: "e"), [])
        XCTAssertEqual(try names(tools, query: "i"), [])
        XCTAssertEqual(try names(tools, query: "caf"), ["x_nfd"])
        // Other queries are compared by character: a composed `é` matches a decomposed one.
        XCTAssertEqual(try names(tools, query: "caf\u{E9}"), ["x_nfd"])
        XCTAssertEqual(try names(tools, query: "한글"), ["y_hangul"])
        // A description's tag stands for a category, and a query narrows it further.
        XCTAssertEqual(try names(tools, category: "Custom"), ["y_hangul", "y_tag"])
        XCTAssertEqual(try names(tools, query: "sync", category: "custom"), ["y_tag"])
        XCTAssertEqual(try names(tools, query: "  ", category: " "), tools.map { $0["name"]?.stringValue ?? "" })

        let long = String(repeating: "a", count: 120)
        let lines = [
            ("\r\nFirst A\nsecond", "First A"),
            ("\nFirst B", "First B"),
            ("Line C\r\nmore", "Line C"),
            ("Line D\rmore", "Line D"),
            ("Line E\u{2028}more", "Line E"),
            ("Line F\u{85}more", "Line F"),
            ("   \nsecond", ""),
            ("\n\r\n", ""),
            ("  Padded G \t\nmore", "Padded G"),
            (long + "\nmore", String(repeating: "a", count: 100) + "…"),
            ("Plain", "Plain")
        ]
        XCTAssertGreaterThan(lines.count, CodeModeToolCatalog.detailedSchemaLimit)
        let summaries = try search(lines.enumerated().map { tool("t_\($0.offset)", $0.element.0) })
        XCTAssertEqual(summaries.compactMap { $0["description"] as? String }, lines.map(\.1))
    }

    func testCallYardletToolRefusesNestedGateToolsAndWrappers() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 5)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode))
        let nestedGates: [String] = [
            CodeModeToolCatalog.searchTools, CodeModeToolCatalog.callTool, CodeModeToolCatalog.runScript,
            SimulatorGatewayToolCatalog.callTool, ConnectorGatewayToolCatalog.callTool
        ]
        for gate in nestedGates {
            let result = await broker.handle(AgentToolCall(
                token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.callTool,
                arguments: .object(["tool": .string(gate)])
            ))
            XCTAssertTrue(result.isError, "\(gate) should be refused")
            XCTAssertTrue(text(of: result).contains("gate tool"), "\(gate): \(text(of: result))")
        }
    }

    func testCallYardletToolDispatchesToConnectorAndBrowserTools() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 5)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode))
        let result = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.callTool,
            arguments: .object(["tool": .string("gmail_search_threads"), "arguments": .object(["query": .string("test")])])
        ))
        XCTAssertFalse(result.isError, text(of: result))
        XCTAssertEqual(stub.callCount, 1)
    }

    func testDismissTaskWorksThroughCallYardletTool() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 5)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode))
        let suggestions = RecordingSuggestions()
        broker.suggestions = suggestions
        let result = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.callTool,
            arguments: .object(["tool": .string(TaskSuggestionToolCatalog.dismissTask),
                                "arguments": .object(["task_id": .string("task_xyz")])])
        ))
        XCTAssertFalse(result.isError, text(of: result))
    }

    func testCallYardletToolIsNotReadOnlyButReadOnlyTaskMayCallIt() throws {
        let definition = try XCTUnwrap(CodeModeToolCatalog.definition(named: CodeModeToolCatalog.callTool))
        XCTAssertFalse(definition.readOnly)
        XCTAssertTrue(AgentToolBroker.readOnlyTaskAlsoRuns.contains(CodeModeToolCatalog.callTool))
    }

    func testSemanticCategoryMappingForSessionAndScheduleTools() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 5)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode))
        let sessionStub = StubSessionToolHandler()
        let scheduleStub = StubScheduleToolHandler()
        broker.sessions = sessionStub
        broker.schedules = scheduleStub
        broker.sharesTerminal = { true }
        let sessionSearch = try json(of: await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["category": .string("session")])
        )))
        let sessionCount = sessionSearch["count"] as? Int ?? 0
        XCTAssertGreaterThan(sessionCount, 0, "session category should match session/task tools")
        let sessionTools = (sessionSearch["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(sessionTools.contains("list_tasks"))
        XCTAssertTrue(sessionTools.contains("create_task"))

        let scheduleSearch = try json(of: await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["category": .string("schedule")])
        )))
        let scheduleCount = scheduleSearch["count"] as? Int ?? 0
        XCTAssertGreaterThan(scheduleCount, 0, "schedule category should match schedule tools")
        let scheduleTools = (scheduleSearch["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertTrue(scheduleTools.contains("create_scheduled_task"))

        let settingsSearch = try json(of: await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["category": .string("settings")])
        )))
        let settingsTools = (settingsSearch["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertGreaterThan(settingsTools.count, 0, "settings category should match settings tools")
        XCTAssertTrue(settingsTools.contains("list_settings"))
        XCTAssertFalse(sessionTools.contains("list_settings"), "settings tools must not appear under session category")

        let terminalSearch = try json(of: await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.searchTools,
            arguments: .object(["category": .string("terminal")])
        )))
        let terminalTools = (terminalSearch["tools"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        XCTAssertGreaterThan(terminalTools.count, 0, "terminal category should match terminal tool")
        XCTAssertTrue(terminalTools.contains("read_terminal"))
        _ = (sessionStub, scheduleStub)
    }

    func testServerInstructionsGateGuidanceIsConditional() {
        let withGate = AgentToolCatalog.serverInstructions(services: ["Gmail"], codeMode: true)
        XCTAssertTrue(withGate.contains(CodeModeToolCatalog.searchTools))
        XCTAssertTrue(withGate.contains(CodeModeToolCatalog.callTool))

        let withoutGate = AgentToolCatalog.serverInstructions(services: ["Gmail"], codeMode: false)
        XCTAssertFalse(withoutGate.contains(CodeModeToolCatalog.searchTools))
        XCTAssertFalse(withoutGate.contains(CodeModeToolCatalog.callTool))

        let noScript = AgentToolCatalog.serverInstructions(services: [], codeMode: true, scriptIsSupported: false)
        XCTAssertFalse(noScript.contains(CodeModeToolCatalog.runScript))
        XCTAssertTrue(noScript.contains(CodeModeToolCatalog.callTool))
    }

#if canImport(JavaScriptCore)
    func testScriptBridgeRefusesGateToolsAndWrappers() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 5)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode))
        for gate in [CodeModeToolCatalog.callTool, SimulatorGatewayToolCatalog.callTool,
                     ConnectorGatewayToolCatalog.callTool] {
            let result = await broker.handle(AgentToolCall(
                token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.runScript,
                arguments: .object(["code": .string("return callTool('\(gate)', {});")])
            ))
            XCTAssertFalse(result.isError, "Script should succeed")
            XCTAssertTrue(text(of: result).contains("gate tool"), "\(gate)")
        }
    }
#endif

    func testFiveGateExactCountOnJSCAndFourWithout() async throws {
        let sim = ImageSimulatorStub()
        let stub = ExperimentConnectorProvider(toolCount: 15)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode),
                                                            simulators: sim, browserEnabled: true)
        let suggestions = RecordingSuggestions()
        broker.suggestions = suggestions
        let sessionStub = StubSessionToolHandler()
        let scheduleStub = StubScheduleToolHandler()
        broker.sessions = sessionStub
        broker.schedules = scheduleStub
        broker.sharesTerminal = { true }
        let rawList = await broker.list(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: "",
            arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let listed = try XCTUnwrap(rawList)
        let names = Set(listed.tools.compactMap { $0["name"]?.stringValue })
        var expected: Set<String> = [
            TaskSuggestionToolCatalog.spawnTask, WidgetToolCatalog.showWidget,
            CodeModeToolCatalog.searchTools, CodeModeToolCatalog.callTool
        ]
        #if canImport(JavaScriptCore)
        expected.insert(CodeModeToolCatalog.runScript)
        XCTAssertEqual(names, expected, "Five-gate: spawn_task, show_widget, search, call, run_script")
        #else
        XCTAssertEqual(names, expected, "Four-gate (no JSC): spawn_task, show_widget, search, call")
        XCTAssertFalse(names.contains(CodeModeToolCatalog.runScript))
        #endif
        XCTAssertEqual(names.count, expected.count)
        // The gated surfaces are behind search, not listed flat.
        XCTAssertFalse(names.contains(AgentToolCatalog.screenshot), "browser tools should be gated")
        XCTAssertFalse(names.contains(SimulatorToolCatalog.tap), "simulator tools should be gated")
        XCTAssertFalse(names.contains { $0.hasPrefix("gmail_") }, "connector tools should be gated")
        _ = (sim, stub, suggestions, sessionStub, scheduleStub)
    }

    func testCallYardletToolPassesThroughImages() async throws {
        let sim = ImageSimulatorStub()
        let stub = ExperimentConnectorProvider(toolCount: 5)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode),
                                                            simulators: sim)
        let result = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: CodeModeToolCatalog.callTool,
            arguments: .object(["tool": .string(SimulatorToolCatalog.screenshot)])
        ))
        XCTAssertFalse(result.isError, text(of: result))
        let image = result.content.compactMap {
            if case .image(let data, let mimeType) = $0 { return (data, mimeType) }; return nil
        }.first
        XCTAssertNotNil(image, "call_yardlet_tool must pass through .image content from the inner tool")
        XCTAssertEqual(image?.0, "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==")
        XCTAssertEqual(image?.1, "image/png")
        XCTAssertTrue(text(of: result).contains("Simulator"), "text companion should pass through too")
        _ = (sim, stub)
    }

    func testCallYardletToolWeighedByYardletOnWire() throws {
        let definition = try XCTUnwrap(CodeModeToolCatalog.definition(named: CodeModeToolCatalog.callTool))
        XCTAssertFalse(definition.readOnly, "call_yardlet_tool changes things")
        XCTAssertTrue(definition.weighedByYardlet, "Yardlet weighs each inner call, so the wire says readOnlyHint: true")
        let json = definition.json
        let annotations = json["annotations"]
        XCTAssertEqual(annotations?["readOnlyHint"], .bool(true),
                       "readOnlyHint on the wire must be true so the harness does not show its own card")
    }

    func testAutoToOffTransitionListsAllToolsFlat() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 15)
        let scope = ConnectorTaskScope(harness: .claudeCode)
        var currentMode = CodeModePreference.Mode.auto
        let dir = FileManager.default.temporaryDirectory.appending(path: "code-mode-transition-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let broker = AgentToolBroker(
            environment: .init(
                executableURL: URL(filePath: "/usr/bin/true"),
                endpoint: dir.appending(path: "sock").path,
                privateDirectory: dir,
                isEnabled: { false }
            ),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in BrowserAgentPage(cdp: ScriptedCDP()) })
        )
        broker.codeModeSetting = { currentMode }
        broker.connectors = stub
        let sessionID = UUID()
        let launch = try XCTUnwrap(broker.agentToolServer(for: sessionID, workspaceRoots: [dir], connectorScope: scope))
        let token = try XCTUnwrap(launch.environment[AgentToolEnvironment.token])

        // Auto: gated
        let rawAutoList = await broker.list(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: "",
            arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let autoList = try XCTUnwrap(rawAutoList)
        let autoNames = Set(autoList.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertTrue(autoNames.contains(CodeModeToolCatalog.searchTools))
        XCTAssertFalse(autoNames.contains("gmail_search_threads"))
        let autoFingerprint = autoList.fingerprint

        // Switch to Off at runtime
        currentMode = .off
        let rawOffList = await broker.list(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: "",
            arguments: .object([:]), method: AgentToolCall.listMethod
        ))
        let offList = try XCTUnwrap(rawOffList)
        let offNames = Set(offList.tools.compactMap { $0["name"]?.stringValue })
        XCTAssertFalse(offNames.contains(CodeModeToolCatalog.searchTools))
        XCTAssertFalse(offNames.contains(CodeModeToolCatalog.callTool))
        XCTAssertTrue(offNames.contains("gmail_search_threads"), "Off mode should list connector tools flat")
        XCTAssertNotEqual(autoFingerprint, offList.fingerprint, "Fingerprint must change when switching Code Mode")
    }

    func testAllToolNamesIncludesRunScriptOnAllPlatforms() {
        XCTAssertTrue(CodeModeToolCatalog.allToolNames.contains(CodeModeToolCatalog.searchTools))
        XCTAssertTrue(CodeModeToolCatalog.allToolNames.contains(CodeModeToolCatalog.callTool))
        XCTAssertTrue(CodeModeToolCatalog.allToolNames.contains(CodeModeToolCatalog.runScript),
                       "allToolNames includes runScript even on platforms without JSC, for name-based checks")
    }

    func testCodeModeUnknownToolSuggestsSearch() async throws {
        let stub = ExperimentConnectorProvider(toolCount: 5)
        let (broker, sessionID, token, _) = try makeBroker(codeMode: .auto, connectors: stub,
                                                            connectorScope: ConnectorTaskScope(harness: .claudeCode))
        let result = await broker.handle(AgentToolCall(
            token: token, session: sessionID.uuidString, tool: "gmail_nonexistent",
            arguments: .object([:])
        ))
        XCTAssertTrue(result.isError)
        XCTAssertTrue(text(of: result).contains(CodeModeToolCatalog.callTool),
                       "unknown tool with similar names should suggest call_yardlet_tool")
    }

    private func json(of result: AgentToolResult) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text(of: result).utf8)) as? [String: Any])
    }

    private func text(of result: AgentToolResult) -> String {
        result.content.compactMap { if case let .text(t) = $0 { return t }; return nil }.joined(separator: "\n")
    }
}

@MainActor
private final class RecordingSuggestions: TaskSuggestionToolHandling {
    var spawnCalls = 0
    func callTaskSuggestionTool(named name: String, arguments: ToolJSON, sessionID: UUID) async -> AgentToolResult {
        if name == TaskSuggestionToolCatalog.spawnTask { spawnCalls += 1 }
        return .text(TaskSuggestionToolCatalog.notedResult(taskID: "task_test", place: nil))
    }
}

@MainActor
private final class ExperimentConnectorProvider: ConnectorToolProviding {
    let toolCount: Int
    var callCount = 0
    var totalRawBytesReturned = 0

    init(toolCount: Int) { self.toolCount = toolCount }
    var offersTools: Bool { true }

    func connectorTools(for context: ConnectorToolContext) async -> [ToolJSON] {
        var list: [ToolJSON] = [
            makeTool("gmail_search_threads", "Search Gmail threads matching query and return metadata."),
            makeTool("gmail_get_thread", "Fetch full Gmail thread messages, headers, and HTML/text body.")
        ]
        for i in 2..<max(toolCount, 2) {
            let service = ["linear", "slack", "github", "notion", "calendar"][i % 5]
            list.append(makeTool(
                "\(service)_action_\(i)",
                "Perform \(service) operation \(i) with pagination, filters, sorting, and expanded metadata fields."
            ))
        }
        return Array(list.prefix(toolCount))
    }

    func callConnectorTool(named name: String, arguments: ToolJSON, for context: ConnectorToolContext) async -> AgentToolResult? {
        callCount += 1
        let json: String
        if name == "gmail_search_threads" {
            let threads = (1...30).map { idx -> [String: Any] in
                [
                    "id": "th_\(idx)",
                    "snippet": String(repeating: "Thread preview metadata and quoted history line \(idx). ", count: 6),
                    "labels": idx % 5 == 0 ? ["INBOX", "UNREAD", "URGENT"] : ["INBOX", "UNREAD"],
                    "headers": ["from": "sender\(idx)@example.test", "to": "team@example.test", "messageId": "<m\(idx)@example.test>"],
                    "sizeEstimate": 48_000 + idx * 100
                ]
            }
            let data = try! JSONSerialization.data(withJSONObject: ["threads": threads])
            json = String(data: data, encoding: .utf8)!
        } else if name == "gmail_get_thread" {
            let id = arguments["id"]?.stringValue ?? "unknown"
            let detail: [String: Any] = [
                "id": id,
                "subject": "Urgent release sign-off \(id)",
                "owner": "ops-\(id)",
                "actionItem": "Approve deployment window",
                "rawHeaders": Array(repeating: ["name": "Received", "value": "from mail.example.test by mx.example.test with ESMTPS"], count: 12),
                "body": String(repeating: "Full verbose HTML/plain email thread body, disclaimers, and quoted replies for \(id). ", count: 35)
            ]
            let data = try! JSONSerialization.data(withJSONObject: detail)
            json = String(data: data, encoding: .utf8)!
        } else {
            return nil
        }
        totalRawBytesReturned += json.utf8.count
        return .text(json)
    }

    private func makeTool(_ name: String, _ description: String) -> ToolJSON {
        .object([
            "name": .string(name),
            "description": .string(description),
            "_meta": .object(["internal": .bool(true)]),
            "inputSchema": .object([
                "type": .string("object"),
                "properties": .object([
                    "id": .object(["type": .string("string"), "description": .string("Resource identifier")]),
                    "query": .object(["type": .string("string"), "description": .string("Search query string")]),
                    "limit": .object(["type": .string("integer"), "description": .string("Maximum items to return")]),
                    "cursor": .object(["type": .string("string"), "description": .string("Pagination cursor from previous page")]),
                    "includeArchived": .object(["type": .string("boolean"), "description": .string("Include archived items")])
                ])
            ])
        ])
    }
}

@MainActor
private final class ImageSimulatorStub: SimulatorToolHandling {
    var simulatorSwitchIsOn: Bool { true }
    var simulatorPlatformIsUsable: Bool { true }
    func callSimulatorTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
        if name == SimulatorToolCatalog.screenshot {
            return AgentToolResult(content: [
                .image(data: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAACklEQVR4nGMAAQAABQABDQottAAAAABJRU5ErkJggg==",
                       mimeType: "image/png"),
                .text("Simulator screenshot of device.")
            ])
        }
        return .text("ok")
    }
}

@MainActor
private final class StubSessionToolHandler: SessionToolHandling {
    func callSessionTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
        .text("{}")
    }
    func allowsBrowserFile(_ path: String, callerID: UUID) async -> Bool { false }
}

@MainActor
private final class StubScheduleToolHandler: ScheduleToolHandling {
    func callScheduleTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
        .text("{}")
    }
}
