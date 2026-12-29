import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class BrowserAgentTabToolsTests: XCTestCase {
    private final class FakeHostConnection: BrowserHostConnection {
        var eventHandler: ((BrowserHostEvent) -> Void)?
        var sent: [BrowserHostCommand] = []
        var answersDevTools = false
        var answer: (@MainActor (BrowserTabID, String) -> JSONValue)?
        func send(_ command: BrowserHostCommand) {
            sent.append(command)
            guard case .devTools(let tab, let message) = command,
                  let request = try? JSONDecoder().decode(JSONValue.self, from: Data(message.utf8)),
                  let id = request["id"]?.integerValue else { return }
            let result: JSONValue
            if let answer {
                result = MainActor.assumeIsolated { answer(tab, request["method"]?.stringValue ?? "") }
            } else if answersDevTools {
                result = .object([:])
            } else {
                return
            }
            let reply = String(decoding: (try? JSONEncoder().encode(JSONValue.object(["id": .integer(id), "result": result]))) ?? Data(),
                               as: UTF8.self)
            let asksCertificate = request["method"]?.stringValue == "Security.enable"
            let trusted = #"{"method":"\#(VaultPageCertificate.event)","params":{"visibleSecurityState":{"certificateSecurityState":{}}}}"#
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    if asksCertificate { self?.eventHandler?(.devTools(tab: tab, message: .text(trusted))) }
                    self?.eventHandler?(.devTools(tab: tab, message: .text(reply)))
                }
            }
        }
        func terminate() {}
    }

    private let connection = FakeHostConnection()
    private var client: BrowserHostClient!
    private var tools: BrowserAgentTools!
    private var tabs: BrowserAgentTabs!
    private let task = UUID()

    override func setUp() async throws {
        let connection = connection
        client = BrowserHostClient(idleGrace: .seconds(60)) { connection }
        client.rendererCheckWait = .milliseconds(50)
        let client = client!
        tabs = BrowserAgentTabs { client }
        tools = BrowserAgentTools(usesMacEditingCommands: true, tabs: tabs)
    }

    private func run(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> AgentToolResult {
        await tools.run(tool: tool, arguments: .object(arguments), sessionID: task)
    }

    private func text(_ result: AgentToolResult) -> String {
        result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
    }

    private func listing() async throws -> JSONValue {
        let result = await run(AgentToolCatalog.tabList)
        XCTAssertFalse(result.isError)
        let json = try XCTUnwrap(text(result).split(separator: "\n").first)
        return try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
    }

    func testTheCatalogOffersTheTabToolsAndATabOnEveryPageTool() {
        XCTAssertEqual(AgentToolCatalog.tabToolNames,
                       ["browser_tab_list", "browser_tab_new", "browser_tab_select", "browser_tab_close"])
        for tool in AgentToolCatalog.browserTools where !AgentToolCatalog.tabToolNames.contains(tool.name) && tool.name != AgentToolCatalog.batch {
            XCTAssertNotNil(tool.inputSchema["properties"]?["tabId"], "\(tool.name) takes a tabId")
        }
        XCTAssertTrue(AgentToolCatalog.batchableNames.contains(AgentToolCatalog.tabNew), "a batch can open and switch tabs")
        XCTAssertEqual(AgentToolCatalog.definition(named: AgentToolCatalog.tabList)?.readOnly, true)
        for name in AgentToolCatalog.tabToolNames.union([AgentToolCatalog.snapshot]) {
            guard let tool = AgentToolCatalog.definition(named: name) else { return XCTFail(name) }
            XCTAssertTrue(tool.description.contains("never sees"), name)
            XCTAssertTrue(AntigravityCompactTools.compact(tool).description.contains("ever show"), name)
        }
        for tool in AgentToolCatalog.browserTools + [VaultToolCatalog.tool] {
            guard let tabID = tool.inputSchema["properties"]?["tabId"] else { continue }
            XCTAssertTrue(tabID["description"]?.stringValue?.contains("never sees") == true, tool.name)
            XCTAssertTrue(AntigravityCompactTools.compact(tool).inputSchema["properties"]?["tabId"]?["description"]?
                .stringValue?.contains("never shown") == true, tool.name)
        }
    }

    func testListingNewSelectingAndClosingTabs() async throws {
        let empty = try await listing()
        XCTAssertEqual(empty["tabs"]?.arrayValue?.count, 0)
        XCTAssertNil(empty["profile"], "a browser without profiles says nothing about them")
        client.profileSummary = { _ in BrowserProfileSummary(kind: .named, name: "Client") }
        let named = try await listing()
        XCTAssertEqual(named["profile"], .object(["kind": .string("named"), "name": .string("Client")]))
        client.profileSummary = { _ in BrowserProfileSummary(kind: .ephemeral) }
        let privateProfile = try await listing()
        XCTAssertEqual(privateProfile["profile"], .object(["kind": .string("ephemeral")]))
        client.profileSummary = nil
        let emptyText = text(await run(AgentToolCatalog.tabList))
        XCTAssertTrue(emptyText.contains("no browser tab yet"))

        let first = try BrowserAgentTabs { [client] in client }.page(for: task, tabID: nil)
        connection.eventHandler?(.address(tab: first.tabID, url: "https://example.com/private/path?q=1"))

        let opened = await run(AgentToolCatalog.tabNew)
        XCTAssertFalse(opened.isError)
        XCTAssertTrue(text(opened).contains("behind the active tab"))
        XCTAssertTrue(text(opened).hasSuffix(AgentToolCatalog.tabIDNote), "a result that gives a tab id says it is the tools' own")
        let tabs = client.tabs(forSession: task)
        XCTAssertEqual(tabs.count, 2)
        XCTAssertEqual(client.tab(forSession: task)?.id, first.tabID, "background by default")

        let list = try await listing()
        XCTAssertEqual(list["panelOpen"]?.boolValue, false)
        XCTAssertEqual(list["tabs"]?.arrayValue?.first?["origin"]?.stringValue, "https://example.com", "origin only")
        XCTAssertEqual(list["tabs"]?.arrayValue?.first?["isActive"]?.boolValue, true)
        XCTAssertEqual(list["tabs"]?.arrayValue?.last?["origin"]?.stringValue, "about:blank")
        let closedPanel = text(await run(AgentToolCatalog.tabList))
        XCTAssertTrue(closedPanel.contains("panel is closed"))
        XCTAssertTrue(closedPanel.hasSuffix(AgentToolCatalog.tabIDNote), closedPanel)

        let second = String(tabs[1].id)
        let selected = await run(AgentToolCatalog.tabSelect, ["tabId": .string(second)])
        XCTAssertEqual(text(selected), "tabId \"\(second)\" (about:blank) is now the active tab.")
        XCTAssertTrue(client.tab(forSession: task) === tabs[1])

        let foreground = await run(AgentToolCatalog.tabNew, ["foreground": .bool(true)])
        XCTAssertTrue(text(foreground).contains("It is the active tab"))
        XCTAssertTrue(client.tab(forSession: task) === client.tabs(forSession: task).last)

        let closedID = String(client.tabs(forSession: task)[2].id)
        let closed = await run(AgentToolCatalog.tabClose, ["tabId": .string(closedID)])
        XCTAssertEqual(text(closed), "Closed tabId \"\(closedID)\" (about:blank). tabId \"\(second)\" (about:blank) is now the active tab.")

        let firstID = String(client.tabs(forSession: task)[0].id)
        let tabsNow = "This task's tabs now: tabId \"\(firstID)\" (https://example.com), tabId \"\(second)\" (about:blank, active)."
        let missing = await run(AgentToolCatalog.tabSelect, ["tabId": .string("999")])
        XCTAssertTrue(missing.isError)
        XCTAssertEqual(text(missing), "This task has no tabId \"999\", and no tab of this task has had that id since Yardlet started. "
                       + tabsNow)
        XCTAssertEqual(missing.failure, AgentToolFailure(.notFound, retry: .withChanges, details: [
            "tabId": .string("999"), "tabs": .array([.string(firstID), .string(second)])
        ]))
        let gone = await run(AgentToolCatalog.snapshot, ["tabId": .string(closedID)])
        XCTAssertEqual(text(gone), "tabId \"\(closedID)\" is closed: browser_tab_close closed it. " + tabsNow)
        let otherTasksTab = try client.openTab(forSession: TaskWorkspaceStore.mailID, url: "about:blank", viewport: .offscreenDefault)
        let withMail = try await listing()
        XCTAssertEqual(withMail["tabs"]?.arrayValue?.count, 2, "the agent's list leaves the mailbox's tab out")
        let foreign = await run(AgentToolCatalog.tabClose, ["tabId": .string(String(otherTasksTab.id))])
        XCTAssertTrue(foreign.isError, "another panel's tab is not this task's to close")
        XCTAssertTrue(text(foreign).hasPrefix("This task has no tabId \"\(otherTasksTab.id)\""), text(foreign))
        XCTAssertFalse(otherTasksTab.isClosed)

        connection.eventHandler?(.terminated(reason: "crashed"))
        XCTAssertTrue(client.tabs(forSession: task).isEmpty)
        let reopened = await run(AgentToolCatalog.tabSelect, ["tabId": .string(firstID)])
        XCTAssertFalse(reopened.isError, text(reopened))
        let now = try XCTUnwrap(client.tabs(forSession: task).first)
        XCTAssertNotEqual(String(now.id), firstID)
        XCTAssertTrue(text(reopened).hasPrefix("tabId \"\(firstID)\" is now tabId \"\(now.id)\": the browser host ended, and it was opened "
                                               + "again in its place as the same tab of the task's browser panel."), text(reopened))
        XCTAssertTrue(text(reopened).contains("tabId \"\(now.id)\" (about:blank) is now the active tab"), text(reopened))
    }

    func testAPageToolActsOnTheTabItNames() async throws {
        _ = await run(AgentToolCatalog.tabNew, ["foreground": .bool(true)])
        _ = await run(AgentToolCatalog.tabNew)
        let tabs = client.tabs(forSession: task)
        let background = tabs[1]
        connection.sent = []
        tools.commandTimeout = .milliseconds(50)
        _ = await run(AgentToolCatalog.navigate, ["url": .string("https://example.com"), "tabId": .string(String(background.id))])
        let devTools = connection.sent.compactMap { if case .devTools(let tab, let message) = $0 { (tab, message) } else { nil } }
        XCTAssertFalse(devTools.isEmpty)
        XCTAssertTrue(devTools.allSatisfy { $0.0 == background.id }, "the named background tab, not the active one")
        XCTAssertTrue(connection.sent.contains(.visibility(tab: background.id, isHidden: false)) || background.isShown,
                      "a background tab the agent drives paints")
    }

    func testABatchCanOpenATabAndActInIt() async throws {
        let result = await run(AgentToolCatalog.batch, ["actions": .array([
            .object(["name": .string(AgentToolCatalog.tabNew), "input": .object(["foreground": .bool(true)])]),
            .object(["name": .string(AgentToolCatalog.tabList), "input": .object([:])])
        ])])
        XCTAssertFalse(result.isError, text(result))
        XCTAssertTrue(text(result).contains("1. browser_tab_new"))
        XCTAssertTrue(text(result).contains("2. browser_tab_list"))
        XCTAssertEqual(client.tabs(forSession: task).count, 1)
    }

    func testTheTabLimitComesBackAsAToolError() async {
        for _ in 0..<BrowserHostClient.maxTabsPerSession { _ = await run(AgentToolCatalog.tabNew) }
        let tenth = await run(AgentToolCatalog.tabNew)
        XCTAssertTrue(tenth.isError)
        XCTAssertTrue(text(tenth).contains("already has 9 browser tabs"), text(tenth))
    }

    func testOriginsKeepOnlySchemeHostAndPort() {
        XCTAssertEqual(BrowserAgentTabs.origin(of: "http://localhost:3000/app?x=1"), "http://localhost:3000")
        XCTAssertEqual(BrowserAgentTabs.origin(of: "about:blank"), "about:blank")
        XCTAssertEqual(BrowserAgentTabs.origin(of: "data:text/html,hi"), "data:")
        XCTAssertEqual(BrowserAgentTabs.origin(of: "file:///Users/me/a.html"), "file:")
    }

    func testAToolSaysAPasskeyDialogWaitsAndTheAgentCanCloseIt() async throws {
        let page = try BrowserAgentTabs { [client] in client }.page(for: task, tabID: nil)
        connection.answersDevTools = true
        func closes() -> [BrowserHostCommand] {
            connection.sent.filter { if case .closeChromiumWindows = $0 { true } else { false } }
        }
        func inputSent(since count: Int) -> Bool {
            connection.sent.dropFirst(count).contains { if case .devTools(_, let message) = $0 { message.contains("\"Input.") } else { false } }
        }
        let other = try BrowserAgentTabs { [client] in client }.page(for: UUID(), tabID: nil)
        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["패스키"], kinds: ["passkey"], ids: [9], tabs: [other.tabID]))
        let quiet = text(await run(AgentToolCatalog.consoleMessages))
        XCTAssertFalse(quiet.contains("passkey"), quiet)
        let notOurs = await run(AgentToolCatalog.handleDialog, ["accept": .bool(false)])
        XCTAssertTrue(text(notOurs).contains("No JavaScript dialog is open"), text(notOurs))
        XCTAssertTrue(closes().isEmpty, "another task's window stays open")
        let unblocked = text(await run(AgentToolCatalog.click, ["x": .number(10), "y": .number(10)]))
        XCTAssertFalse(unblocked.contains("was not sent"), "another task's window is over its own tab: \(unblocked)")

        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["패스키", "패스키 없음"], kinds: ["passkey", "passkey"],
                                                 ids: [9, 10], tabs: [other.tabID, page.tabID]))
        let listed = text(await run(AgentToolCatalog.tabList))
        XCTAssertFalse(listed.contains("passkey dialog"), "the tab tools do not act on a page")
        let consoleResult = text(await run(AgentToolCatalog.consoleMessages))
        XCTAssertTrue(consoleResult.contains("passkey dialog “패스키 없음” is open over tabId \"\(page.tabID)\""), consoleResult)
        XCTAssertFalse(consoleResult.contains("“패스키”"), "only this task's window: \(consoleResult)")
        XCTAssertTrue(consoleResult.contains("browser_handoff shows the tab to the person"), consoleResult)
        XCTAssertTrue(consoleResult.contains("browser_handle_dialog with accept false"), consoleResult)

        let sentBefore = connection.sent.count
        let refusedClick = await run(AgentToolCatalog.click, ["x": .number(10), "y": .number(10)])
        XCTAssertTrue(refusedClick.isError)
        XCTAssertTrue(text(refusedClick).hasPrefix("The click was not sent to tabId \"\(page.tabID)\". Chromium's passkey dialog “패스키 없음”"),
                      text(refusedClick))
        XCTAssertTrue(text(refusedClick).contains("browser_handle_dialog with accept false closes it"), text(refusedClick))
        XCTAssertTrue(text(refusedClick).contains("browser_handoff shows the tab to the person"), text(refusedClick))
        for (tool, arguments) in [(AgentToolCatalog.type, ["ref": JSONValue.string("@e1"), "text": .string("x")]),
                                  (AgentToolCatalog.pressKey, ["key": .string("Enter")]), (AgentToolCatalog.scroll, [:])] {
            let refused = await run(tool, arguments)
            XCTAssertTrue(refused.isError && text(refused).contains("was not sent to tabId \"\(page.tabID)\""), "\(tool): \(text(refused))")
        }
        XCTAssertFalse(inputSent(since: sentBefore), "no input reaches the tab")
        let read = await run(AgentToolCatalog.evaluate, ["function": .string("() => 1")])
        XCTAssertFalse(text(read).contains("was not sent"), text(read))

        let accept = await run(AgentToolCatalog.handleDialog, ["accept": .bool(true)])
        XCTAssertTrue(accept.isError, "only the person can complete a passkey request")
        XCTAssertTrue(closes().isEmpty)

        let close = await run(AgentToolCatalog.handleDialog, ["accept": .bool(false)])
        XCTAssertFalse(close.isError, text(close))
        XCTAssertTrue(text(close).contains("NotAllowedError"))
        XCTAssertEqual(closes(), [.closeChromiumWindows(tabs: [page.tabID])], "the host closes this task's window alone")

        connection.eventHandler?(.chromiumWindow(isShown: false, titles: nil))
        XCTAssertTrue(client.chromiumWindowTitles.isEmpty)

        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["로그인"], kinds: ["signIn"], ids: [11], tabs: [page.tabID]))
        let signIn = text(await run(AgentToolCatalog.consoleMessages))
        XCTAssertTrue(signIn.contains("sign-in window for the site's HTTP authentication “로그인” is open"), signIn)
        XCTAssertFalse(signIn.contains("passkey"), signIn)

        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["Print"], kinds: ["print"], ids: [12], tabs: [-1]))
        let unmentioned = text(await run(AgentToolCatalog.consoleMessages))
        XCTAssertFalse(unmentioned.contains("print dialog"), unmentioned)
        let printing = await run(AgentToolCatalog.handleDialog, ["accept": .bool(false)])
        XCTAssertTrue(text(printing).contains("No JavaScript dialog is open"), text(printing))
        XCTAssertTrue(text(printing).contains("which tab opened it is not known"), text(printing))
        XCTAssertEqual(closes().count, 1, "no agent closes a window whose tab is not known")
        connection.eventHandler?(.chromiumWindow(isShown: false, titles: nil))
    }

    func testThePanelStaysOnTheTabThePersonIsUsing() async throws {
        let connection = connection
        connection.answersDevTools = true
        let client = BrowserHostClient(personUseWindow: .seconds(2)) { connection }
        let tools = BrowserAgentTools(usesMacEditingCommands: true, tabs: BrowserAgentTabs { client })
        let task = task
        func run(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> String {
            text(await tools.run(tool: tool, arguments: .object(arguments), sessionID: task))
        }
        let person = try client.openTab(forSession: task, url: "https://example.com", viewport: .offscreenDefault)
        connection.eventHandler?(.address(tab: person.id, url: "https://example.com/inbox"))
        client.attachPanel(to: person)
        person.send(.mouse(tab: person.id, input: BrowserMouseInput(kind: .down, x: 10, y: 10, button: .left)))

        let opened = await run(AgentToolCatalog.tabNew, ["foreground": .bool(true)])
        let own = try XCTUnwrap(client.tabs(forSession: task).last)
        XCTAssertTrue(client.tab(forSession: task) === person, "the panel keeps the person's tab")
        XCTAssertTrue(client.agentTab(forSession: task) === own)
        XCTAssertTrue(opened.contains("stays on tabId \"\(person.id)\" (https://example.com), which the person is using"), opened)
        connection.sent = []
        let read = await run(AgentToolCatalog.consoleMessages)
        let calls = connection.sent.compactMap { if case .devTools(let tab, _) = $0 { tab } else { nil } }
        XCTAssertFalse(calls.isEmpty)
        XCTAssertTrue(calls.allSatisfy { $0 == own.id }, "a tool without a tabId acts on the agent's own tab")
        XCTAssertFalse(read.contains("The person is using this tab"), read)
        let onTheirs = await run(AgentToolCatalog.consoleMessages, ["tabId": .string(String(person.id))])
        XCTAssertTrue(onTheirs.contains("The person is using this tab") && onTheirs.contains("browser_handoff"), onTheirs)
        let selected = await run(AgentToolCatalog.tabSelect, ["tabId": .string(String(own.id))])
        XCTAssertTrue(client.tab(forSession: task) === person && selected.contains("your active tab"), selected)

        try await Task.sleep(for: .milliseconds(2300))
        _ = await run(AgentToolCatalog.tabSelect, ["tabId": .string(String(own.id))])
        XCTAssertTrue(client.tab(forSession: task) === own, "once the person stops, the panel follows the agent")
    }

    func testATabTheAgentHoldsStaysItsUntilThePersonTakesControl() async throws {
        let connection = connection
        connection.answersDevTools = true
        let client = BrowserHostClient(personUseWindow: .seconds(1)) { connection }
        let tools = BrowserAgentTools(usesMacEditingCommands: true, tabs: BrowserAgentTabs { client })
        let task = task
        func run(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> String {
            text(await tools.run(tool: tool, arguments: .object(arguments), sessionID: task))
        }
        let tab = try client.openTab(forSession: task, url: "https://example.com", viewport: .offscreenDefault)
        client.attachPanel(to: tab)
        let id = String(tab.id)

        let held = await run(AgentToolCatalog.consoleMessages, ["tabId": .string(id)])
        XCTAssertTrue(tab.isAgentHolding && !held.contains("The person is using this tab"), held)
        client.setPanelKeyboard(true, on: tab)
        XCTAssertNil(client.personUse(of: tab), "the keyboard alone does not take a tab the agent holds")
        XCTAssertTrue(tab.isAgentHolding)

        let handoff = Task { await run(AgentToolCatalog.handoff, ["reason": .string("Pass the check.")]) }
        try await waitUntil { tab.handoff != nil }
        XCTAssertFalse(tab.isAgentHolding, "a handoff lifts the hold")
        tab.answerHandoff(.done)
        XCTAssertTrue(tab.isAgentHolding, "the hold is back once the handoff is answered")
        _ = await handoff.value
        connection.eventHandler?(.chromiumWindow(isShown: true, titles: ["패스키"], kinds: ["passkey"], ids: [21], tabs: [tab.id]))
        XCTAssertFalse(tab.isAgentHolding, "Chromium's passkey window lifts the hold")
        connection.eventHandler?(.chromiumWindow(isShown: false, titles: nil))
        XCTAssertTrue(tab.isAgentHolding, "the hold is back once the window goes")

        tab.takeControl()
        XCTAssertTrue(!tab.isAgentHolding && client.personUse(of: tab) != nil)
        try await Task.sleep(for: .milliseconds(1200))
        let reading = await run(AgentToolCatalog.consoleMessages, ["tabId": .string(id)])
        XCTAssertFalse(tab.isAgentHolding, "past personUseWindow, the page still has the keyboard of the person who took it")
        XCTAssertTrue(reading.contains("The person is using this tab"), reading)
        client.setPanelKeyboard(false, on: tab)
        _ = await run(AgentToolCatalog.consoleMessages, ["tabId": .string(id)])
        XCTAssertTrue(tab.isAgentHolding, "once the person leaves the page, the agent's next call holds it again")

        client.endAgentTurn(forSession: task)
        XCTAssertFalse(tab.isAgentHolding, "the hold ends with the agent's turn, before its emulation is undone")
    }

    func testAHandoffRecordsItsPagesOriginAndCodeFieldAndAPhonesCodeEndsItInOneLine() async throws {
        final class Started: BrowserHandoffPresenting {
            var codes: [BrowserHandoffCode?] = []
            func handoffStarted(session: UUID, tabKey: UUID?, reason: String, notice: String, code: BrowserHandoffCode?) {
                codes.append(code)
            }
            func handoffEnded(notice: String) {}
            func handoffWaitCeiling(for session: UUID) -> Duration { .seconds(600) }
        }
        var origin = "https://github.com"
        connection.answer = { _, method in
            switch method {
            case "Page.getFrameTree":
                .object(["frameTree": .object(["frame": .object(["id": .string("main"), "loaderId": .string("L1"), "securityOrigin": .string(origin),
                                                                  "url": .string(origin + "/sessions/two-factor")])])])
            case "Page.createIsolatedWorld": .object(["executionContextId": .integer(7)])
            case "Runtime.evaluate": .object(["result": .object(["type": .string("boolean"), "value": .bool(true)])])
            default: .object([:])
            }
        }
        let started = Started()
        tools.handoffs = started
        _ = try tabs.page(for: task, tabID: nil)
        let tab = try XCTUnwrap(client.tab(forSession: task))
        let call = Task { await run(AgentToolCatalog.handoff, ["reason": .string("Enter the code GitHub sent.")]) }
        try await waitUntil { started.codes.count == 1 }
        XCTAssertEqual(started.codes.first??.origin, "https://github.com")
        XCTAssertEqual(started.codes.first??.field, true)
        tab.answerHandoff(.codeEntered(site: "github.com"))
        let said = text(await call.value)
        XCTAssertTrue(said.hasPrefix("Entered verification code from phone (github.com). "), said)
        XCTAssertTrue(said.contains("not shown to you"), said)
        tab.endHandoff()

        origin = "http://github.example"
        let plain = Task { await run(AgentToolCatalog.handoff, ["reason": .string("Enter the code."), "timeout": .integer(0)]) }
        try await waitUntil { started.codes.count == 2 }
        XCTAssertNil(started.codes.last ?? nil, "a page not over https takes no code from the phone")
        _ = await plain.value
    }

    func testAHandoffEndsWhenThePersonSendsAMessageInstead() async throws {
        connection.answersDevTools = true
        _ = try tabs.page(for: task, tabID: nil)
        let tab = try XCTUnwrap(client.tab(forSession: task))
        let call = Task { await run(AgentToolCatalog.handoff, ["reason": .string("Sign in with your security key.")]) }
        try await waitUntil { tab.handoff != nil }
        tab.answerHandoff(.personSentMessage)
        let result = await call.value
        XCTAssertFalse(result.isError)
        XCTAssertTrue(text(result).hasPrefix("The person sent you a message instead of doing this in the tab"), text(result))
        XCTAssertTrue(text(result).contains(PersonsMessageAnswer.followUp), text(result))
        XCTAssertNil(tab.handoff, "the tab is the agent's again")
    }

    func testAHandoffOutlivesATurnThatEndsReady() async throws {
        connection.answersDevTools = true
        _ = try tabs.page(for: task, tabID: nil)
        let tab = try XCTUnwrap(client.tab(forSession: task))
        var ended: [BrowserHandoff.Answer] = []
        client.onHandoffEndedAfterTurn = { _, _, answer in ended.append(answer) }
        func handOff() async throws -> Task<AgentToolResult, Never> {
            let call = Task { await self.run(AgentToolCatalog.handoff, ["reason": .string("Pass the check."),
                                                                         "text": .string("Welcome")]) }
            try await waitUntil { tab.handoff != nil && tab.handoff?.outlivedTurn == false }
            return call
        }
        func pageReads() -> Int { connection.sent.filter { if case .devTools = $0 { true } else { false } }.count }

        let kept = try await handOff()
        await tools.taskTurnEnded(task, keepsHandoffs: true)
        let returned = text(await kept.value)
        XCTAssertTrue(returned.hasPrefix("Your turn ended before the person answered"), returned)
        XCTAssertEqual(tab.handoff?.outlivedTurn, true)
        XCTAssertNil(tab.handoff?.answer, "the bar stays for the person")
        XCTAssertEqual(client.personWait(of: tab)?.kind, .handoff)
        let reads = pageReads()
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertEqual(pageReads(), reads, "nothing reads the page for text once the turn has ended")
        tab.answerHandoff(.done)
        XCTAssertEqual(ended, [.done])
        XCTAssertNil(tab.handoff)

        let taken = try await handOff()
        await tools.taskTurnEnded(task, keepsHandoffs: false)
        let takenBack = text(await taken.value)
        XCTAssertTrue(takenBack.hasPrefix("The task's turn ended before the person answered"), takenBack)
        XCTAssertNil(tab.handoff)
        XCTAssertEqual(ended, [.done], "a call read that one")

        let overtaken = try await handOff()
        tools.endTurn(task, keepsHandoffs: true)
        tab.answerHandoff(.declined)
        let next = tab.handOff(reason: "Pay.")
        let overtakenText = text(await overtaken.value)
        XCTAssertTrue(overtakenText.contains("the handoff has ended since"), overtakenText)
        XCTAssertEqual(tab.handoff?.id, next.handoff.id)
        XCTAssertNil(tab.handoff?.answer, "the next turn's handoff still waits")
        XCTAssertEqual(ended, [.done, .declined])
        tab.endHandoff()

        let closed = try await handOff()
        await tools.taskTurnEnded(task, keepsHandoffs: true)
        _ = await closed.value
        tab.close()
        XCTAssertEqual(ended, [.done, .declined, .turnEnded])

        _ = try tabs.page(for: task, tabID: nil)
        let reopened = try XCTUnwrap(client.tab(forSession: task))
        let lost = Task { await self.run(AgentToolCatalog.handoff, ["reason": .string("Pass the check.")]) }
        try await waitUntil { reopened.handoff != nil }
        await tools.taskTurnEnded(task, keepsHandoffs: true)
        _ = await lost.value
        connection.eventHandler?(.terminated(reason: "crashed"))
        XCTAssertEqual(ended, [.done, .declined, .turnEnded, .turnEnded])
        XCTAssertNil(reopened.handoff)
    }

    func testAHandoffAnsweredAfterTheTurnContinuesTheIdleTask() async throws {
        connection.answersDevTools = true
        let adapter = FakeHarnessAdapter(kind: .claudeCode)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("HandoffAfterTurn")))
        let client = self.client!
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
                             runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
                             registry: HarnessRegistry { _, _ in adapter }, preferences: defaults,
                             restoresIndexOnLaunch: false, browserClient: { client })
        let created = await model.createSession(harness: .claudeCode, workspaceURL: URL(filePath: "/tmp/handoff-after-turn"),
                                                runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Sign in")
        let session = try XCTUnwrap(created)
        let tools = BrowserAgentTools(usesMacEditingCommands: true, tabs: tabs)
        tools.handoffs = model
        model.followBrowserWaits(of: client)
        let turnEnds = TurnEnds { id, keeps in
            tools.endTurn(id, keepsHandoffs: keeps)
            Task { await tools.endTurnEmulation(id) }
        }
        model.agentTools = turnEnds
        _ = try tabs.page(for: session.id, tabID: nil)
        let tab = try XCTUnwrap(client.tab(forSession: session.id))
        client.carriesFilledValue = { $0.contains("filled-secret") }
        connection.eventHandler?(.address(tab: tab.id, url: "https://example.com/welcome?code=filled-secret"))
        connection.eventHandler?(.title(tab: tab.id, title: "otpauth://totp/Example?secret=JBSWY3DPEHPK3PXP"))
        let download = Task { await model.askPersonOutsideCall(title: "Allow this task's download?", detail: "a.zip",
                                                               callerID: session.id) }
        try await waitUntil { model.sessionTools.approvals(for: session.id).count == 1 }

        func handOffAndEndTurn(as status: SessionStatus, cause: TurnEndCause = .providerStatus) async throws -> String {
            let call = Task { await tools.run(tool: AgentToolCatalog.handoff, arguments: .object(["reason": .string("Sign in.")]),
                                              sessionID: session.id) }
            try await waitUntil { tab.handoff?.outlivedTurn == false && model.browserHandoffWaits[session.id] != nil }
            await model.turnEnded(session.id, as: status, cause: cause)
            return text(await call.value)
        }
        func prompts() async -> [String] { await adapter.sentPrompts }

        let call = Task { await tools.run(tool: AgentToolCatalog.handoff, arguments: .object(["reason": .string("Sign in.")]),
                                          sessionID: session.id) }
        try await waitUntil { tab.handoff?.outlivedTurn == false && model.browserHandoffWaits[session.id] != nil }
        await model.turnEnded(session.id, as: .ready, cause: .providerStatus)
        XCTAssertEqual(tab.handoff?.outlivedTurn, true, "kept by the time the turn's end returns, before a next turn can start")
        let kept = text(await call.value)
        XCTAssertTrue(kept.hasPrefix("Your turn ended before the person answered"), kept)
        XCTAssertEqual(turnEnds.keeps, [true])
        XCTAssertEqual(model.browserHandoffWaits[session.id]?.count, 1, "the wait and its notification stay")
        let card = try XCTUnwrap(model.sessionTools.approvals(for: session.id).first, "the download's card stays up")
        XCTAssertTrue(model.sessionTools.answer(card.id, allow: true))
        let downloadAllowed = await download.value
        XCTAssertTrue(downloadAllowed)
        tab.answerHandoff(.done)
        XCTAssertNil(model.browserHandoffWaits[session.id])
        try await waitUntil { await prompts().count == 1 }
        let first = await prompts().first
        let message = try XCTUnwrap(first)
        XCTAssertTrue(message.contains("pressed Done") && message.contains("https://example.com"), message)
        XCTAssertFalse(message.contains("filled-secret") || message.contains("JBSWY3DPEHPK3PXP"), message)
        guard case .browserHandoffDone? = YardletSystemNotice.parse(message) else {
            return XCTFail("sent as a Yardlet notice, not as the person's words: \(message)")
        }

        _ = try await handOffAndEndTurn(as: .ready)
        model.endBrowserWaitsForPersonsMessage(in: session.id)
        XCTAssertNil(tab.handoff, "the person's own message ends it")
        XCTAssertNil(model.browserHandoffWaits[session.id])

        _ = try await handOffAndEndTurn(as: .ready)
        await model.send("Go on.", to: session)
        XCTAssertNil(tab.handoff, "the next turn ends it")
        XCTAssertNil(model.browserHandoffWaits[session.id])

        model.continuations.stoppedByPerson.insert(session.id)
        let stopped = try await handOffAndEndTurn(as: .ready)
        model.continuations.stoppedByPerson.remove(session.id)
        XCTAssertTrue(stopped.hasPrefix("The task's turn ended before the person answered"), stopped)
        let failed = try await handOffAndEndTurn(as: .failed, cause: .providerError)
        XCTAssertTrue(failed.hasPrefix("The task's turn ended before the person answered"), failed)
        XCTAssertNil(tab.handoff)
        try await waitUntil { model.browserHandoffWaits[session.id] == nil }
        let sent = await prompts()
        XCTAssertEqual(sent.count, 2, "only the Done and the person's Go on went: \(sent)")
        await model.shutdown()
    }

    func testThePageTheAgentLoadedIsThereAtItsNextTurn() async throws {
        let connection = connection
        let client = BrowserHostClient(idleGrace: .milliseconds(30), agentVisibleWindow: .milliseconds(20)) { connection }
        let tabs = BrowserAgentTabs { client }
        let first = try tabs.page(for: task, tabID: nil)
        connection.eventHandler?(.address(tab: first.tabID, url: "https://www.facebook.com/login/"))
        try await Task.sleep(for: .milliseconds(200))
        let tab = try XCTUnwrap(client.tab(forSession: task))
        client.attachPanel(to: tab)
        client.detachPanel(from: tab)
        try await Task.sleep(for: .milliseconds(200))
        let opensBefore = connection.sent.filter { if case .open = $0 { true } else { false } }.count

        let next = try tabs.page(for: task, tabID: nil)
        XCTAssertTrue(next === first, "the same page object, so the same tab")
        XCTAssertEqual(client.tab(forSession: task)?.currentURL, "https://www.facebook.com/login/")
        XCTAssertFalse(tab.isClosed)
        XCTAssertEqual(connection.sent.filter { if case .open = $0 { true } else { false } }.count, opensBefore,
                       "no new tab between turns")
        XCTAssertTrue(client.isHostRunning)
    }

    func testAFillAsksFirstWhereAScriptTheAgentRanMayReachThroughLinkedWindows() async throws {
        let item = VaultItem(name: "Example", sites: ["example.com"], username: "ada", policy: .always)
        var asked = 0
        tools.vault = VaultCenter(environment: VaultCenter.Environment(
            secrets: InMemoryVaultSecretStore([item.id: VaultSecret(password: "correct-horse-battery")]),
            repository: InMemoryVaultRepository(items: [item]), hmac: MacVault.hmac, isAllowedBuild: true,
            confirm: { _ in asked += 1; return false }, defaults: .vaultTests()))
        var documents: [BrowserTabID: String] = [:]
        var duringScript: @MainActor () -> Void = {}
        connection.answer = { tab, method in
            switch method {
            case "Page.getFrameTree":
                return .object(["frameTree": .object(["frame": .object([
                    "id": .string("main-\(tab)"), "loaderId": .string(documents[tab] ?? "\(tab)-blank"),
                    "url": .string("https://www.example.com/login"), "securityOrigin": .string("https://www.example.com")
                ])])])
            case "Runtime.evaluate":
                let script = duringScript
                DispatchQueue.main.async { MainActor.assumeIsolated { script() } }
                return .object(["result": .object(["type": .string("number"), "value": .integer(1)])])
            case "Page.createIsolatedWorld":
                return .object(["executionContextId": .integer(7)])
            case "DOM.resolveNode":
                return .object(["object": .object(["objectId": .string("field")])])
            case "Runtime.callFunctionOn":
                return .object(["result": .object(["type": .string("boolean"), "value": .bool(true)])])
            default:
                return .object([:])
            }
        }
        func load(_ tab: BrowserTabID, _ document: String) {
            documents[tab] = document
            connection.eventHandler?(.newDocument(tab: tab, url: "https://www.example.com/login"))
        }
        func script(in tab: BrowserTabID, session: UUID) async {
            let result = await tools.run(tool: AgentToolCatalog.evaluate, arguments: .object([
                "function": .string("() => 1"), "tabId": .string(String(tab))]), sessionID: session)
            XCTAssertFalse(result.isError, text(result))
            duringScript = {}
        }
        func fillAsks(_ tab: BrowserTabID, session: UUID) async throws -> Bool {
            let page = try tabs.page(for: session, tabID: String(tab))
            page.replaceRefs(["@e1": .init(node: 3, session: nil)], eventMark: page.cdp.eventLog.count)
            let before = asked
            let result = await tools.run(tool: VaultToolCatalog.fillCredential, arguments: .object([
                "ref": .string("@e1"), "tabId": .string(String(tab))]), sessionID: session)
            guard asked > before else { return false }
            XCTAssertTrue(result.isError && text(result).contains("ran your own scripts"), text(result))
            return true
        }

        let opener = try tabs.page(for: task, tabID: nil).tabID
        load(opener, "opener-1")
        let popup: BrowserTabID = 1 << 30
        duringScript = { [connection] in
            connection.eventHandler?(.popupOpened(tab: popup, opener: opener, url: "https://www.example.com/login", background: false))
        }
        await script(in: opener, session: task)
        XCTAssertTrue(client.tabs(forSession: task).contains { $0.id == popup }, "the window opened while the script ran")
        load(popup, "popup-1")
        let inScriptWindow = try await fillAsks(popup, session: task)
        XCTAssertTrue(inScriptWindow, "a window the script opened")
        connection.eventHandler?(.newWindow(tab: opener, url: "https://www.example.com/login", background: true, userGesture: true))
        let later = try XCTUnwrap(client.tabs(forSession: task).first { ![opener, popup].contains($0.id) }).id
        load(later, "later-1")
        let afterScriptWindow = try await fillAsks(later, session: task)
        XCTAssertTrue(afterScriptWindow, "a window it opened after it returned")
        load(opener, "opener-2")
        let afterOpenerLeft = try await fillAsks(popup, session: task)
        XCTAssertTrue(afterOpenerLeft, "the window after the tab that ran the script moved on")
        let openerAgain = try await fillAsks(opener, session: task)
        XCTAssertTrue(openerAgain, "the opener's next document, which the window's code can reach")
        connection.eventHandler?(.closed(tab: opener))
        load(popup, "popup-2")
        let afterOpenerClosed = try await fillAsks(popup, session: task)
        XCTAssertTrue(afterOpenerClosed, "the other window it opened still reaches this one")
        connection.eventHandler?(.closed(tab: later))
        load(popup, "popup-3")
        let alone = try await fillAsks(popup, session: task)
        XCTAssertFalse(alone, "no tab that a script reached links to the window any more")

        let other = UUID()
        let signIn = try tabs.page(for: other, tabID: nil).tabID
        load(signIn, "sign-in-1")
        let window: BrowserTabID = (1 << 30) + 1
        connection.eventHandler?(.popupOpened(tab: window, opener: signIn, url: "https://www.example.com/help", background: false))
        load(window, "window-1")
        await script(in: window, session: other)
        load(signIn, "sign-in-2")
        let openerOfScriptedWindow = try await fillAsks(signIn, session: other)
        XCTAssertTrue(openerOfScriptedWindow, "the opener's next document")
    }
}

@MainActor
private final class TurnEnds: AgentToolLaunchProviding {
    private(set) var keeps: [Bool] = []
    private let ended: (UUID, Bool) -> Void

    init(_ ended: @escaping (UUID, Bool) -> Void) { self.ended = ended }

    func agentToolServer(for localSessionID: UUID, workspaceRoots: [URL],
                         connectorScope: ConnectorTaskScope?) -> AgentToolServerLaunch? { nil }
    func releaseAgentTools(for localSessionID: UUID) {}
    func taskTurnEnded(_ localSessionID: UUID, keepsBrowserHandoffs: Bool) {
        keeps.append(keepsBrowserHandoffs)
        ended(localSessionID, keepsBrowserHandoffs)
    }
}
