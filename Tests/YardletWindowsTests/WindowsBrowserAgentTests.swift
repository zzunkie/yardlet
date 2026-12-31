import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
private final class AnsweringPage: BrowserAgentCDP {
    var eventLog: [(method: String, params: JSONValue)] = []
    var mainFrameID: String?
    var networkLog: BrowserNetworkLog? = BrowserNetworkLog()
    var sent: [(method: String, params: [String: JSONValue])] = []
    var answers: [String: @MainActor ([String: JSONValue]) throws -> JSONValue] = [:]

    func send(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue {
        sent.append((method, params))
        return try answers[method]?(params) ?? .object([:])
    }

    func params(of method: String) -> [[String: JSONValue]] { sent.filter { $0.method == method }.map(\.params) }
}

@MainActor
private final class SilentHost: BrowserHostConnection {
    var eventHandler: ((BrowserHostEvent) -> Void)?
    func send(_ command: BrowserHostCommand) {}
    func terminate() {}
}

@MainActor
final class WindowsBrowserAgentTests: XCTestCase {
    private let cdp = AnsweringPage()
    private lazy var page = BrowserAgentPage(cdp: cdp, tabID: 4)
    private let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil })

    private func run(_ tool: String, _ arguments: [String: JSONValue]) async -> (text: String, isError: Bool) {
        let result = await tools.run(tool, .object(arguments), on: page)
        return (result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n"), result.isError)
    }

    private func startRequest(_ id: String) {
        cdp.networkLog?.receive("Network.requestWillBeSent", .object([
            "requestId": .string(id), "type": .string("Fetch"), "timestamp": .number(1),
            "request": .object(["method": .string("GET"), "url": .string("https://example.test/\(id)")])
        ]), mainFrame: nil)
    }

    func testATabHandedOverByASubagentIsInItsTasksPanelUntilThePersonAnswers() throws {
        let host = UUID(), subagent = UUID(), neighbor = UUID()
        let client = BrowserHostClient { SilentHost() }
        let tabs = BrowserAgentTabs { client }
        let hostPage = try tabs.page(for: host, tabID: nil)
        let page = try tabs.page(for: subagent, tabID: nil)
        let neighborPage = try tabs.page(for: neighbor, tabID: nil)
        let tab = try XCTUnwrap(client.tabs(forSession: subagent).first)

        XCTAssertNotNil(page.handOff("로그인해 주세요."))
        client.lend(tab, to: host)
        XCTAssertEqual(client.tab(forSession: host)?.key, tab.key)
        XCTAssertTrue(client.tabs(forSession: subagent).isEmpty)
        XCTAssertEqual(try tabs.page(for: host, tabID: nil).tabID, hostPage.tabID)
        XCTAssertEqual(try tabs.tabs(for: host).tabs.map(\.id), [String(hostPage.tabID)])
        XCTAssertThrowsError(try tabs.page(for: host, tabID: String(tab.id)))
        XCTAssertThrowsError(try tabs.page(for: neighbor, tabID: String(tab.id)))
        XCTAssertEqual(try tabs.page(for: neighbor, tabID: nil).tabID, neighborPage.tabID)
        XCTAssertEqual(try tabs.page(for: subagent, tabID: nil).tabID, page.tabID)
        XCTAssertEqual(try tabs.page(for: subagent, tabID: String(tab.id)).tabID, page.tabID)

        _ = tabs.endAgentTurn(for: host, keepsHandoffs: true)
        XCTAssertEqual(tab.handoff?.outlivedTurn, false)
        client.takeBackSettledTabs()
        XCTAssertEqual(tab.session, host)
        tab.answerHandoff(.done)
        client.takeBackSettledTabs()
        XCTAssertEqual(tab.session, subagent)
        XCTAssertNil(tab.lentBy)
        XCTAssertEqual(client.tabs(forSession: host).map(\.id), [hostPage.tabID])

        client.lend(tab, to: host)
        client.closeTabs(forSession: subagent)
        XCTAssertTrue(tab.isClosed)
        XCTAssertEqual(client.tabs(forSession: host).map(\.id), [hostPage.tabID])
    }

    func testATaskWithoutATabOfItsOwnGetsAFreshOneBehindALentTab() throws {
        let host = UUID(), subagent = UUID()
        let client = BrowserHostClient { SilentHost() }
        let tabs = BrowserAgentTabs { client }
        let lentID = try tabs.page(for: subagent, tabID: nil).tabID
        let lent = try XCTUnwrap(client.tabs(forSession: subagent).first)
        _ = lent.handOff(reason: "로그인해 주세요.")
        client.lend(lent, to: host)

        XCTAssertTrue(try tabs.tabs(for: host).tabs.isEmpty)
        let own = try tabs.page(for: host, tabID: nil).tabID
        XCTAssertNotEqual(own, lentID)
        XCTAssertEqual(client.tab(forSession: host)?.id, lentID, "The panel stays on the lent tab")
        XCTAssertEqual(try tabs.page(for: host, tabID: nil).tabID, own)
        XCTAssertEqual(try tabs.tabs(for: host).tabs.map(\.id), [String(own)])
        XCTAssertTrue(try tabs.newTab(for: host, foreground: true).isActive)
        XCTAssertTrue(try tabs.select(String(own), for: host).isActive)
        XCTAssertEqual(client.tab(forSession: host)?.id, lentID)
        XCTAssertNil(tabs.personTab(for: host))
        XCTAssertThrowsError(try tabs.select(String(lentID), for: host))
        XCTAssertThrowsError(try tabs.close(String(lentID), for: host))
        XCTAssertEqual(try tabs.page(for: subagent, tabID: nil).tabID, lentID)
    }

    func testTheSavedTabsOfATaskComeBackBehindALentTab() throws {
        let host = UUID(), subagent = UUID()
        let client = BrowserHostClient { SilentHost() }
        let tabs = BrowserAgentTabs { client }
        client.rememberTabs(BrowserRememberedTabs(addresses: ["https://one.test/", "https://two.test/"], fronted: 1), forSession: host)
        _ = try tabs.page(for: subagent, tabID: nil)
        let lent = try XCTUnwrap(client.tabs(forSession: subagent).first)
        _ = lent.handOff(reason: "로그인해 주세요.")
        client.lend(lent, to: host)

        let page = try tabs.page(for: host, tabID: nil)
        let own = client.agentTabs(forSession: host)
        XCTAssertEqual(own.count, 2)
        XCTAssertEqual(page.tabID, own.last?.id)
        XCTAssertEqual(try tabs.page(for: host, tabID: nil).tabID, page.tabID)
        XCTAssertEqual(client.tab(forSession: host)?.id, lent.id)
    }

    func testATabIsLentAndGivenBackHoweverManyTabsThereAre() throws {
        let host = UUID(), subagent = UUID()
        let client = BrowserHostClient { SilentHost() }
        let tabs = BrowserAgentTabs { client }
        for _ in 0..<BrowserHostClient.maxTabsPerSession { _ = try tabs.newTab(for: host, foreground: false) }
        let id = try tabs.newTab(for: subagent, foreground: false).id
        let lent = try XCTUnwrap(client.tabs(forSession: subagent).first)

        client.lend(lent, to: host)
        XCTAssertEqual(lent.session, host)
        XCTAssertEqual(lent.lentBy, subagent)
        XCTAssertEqual(client.tabs(forSession: host).count, BrowserHostClient.maxTabsPerSession + 1)
        client.openFromPage("https://sign-in.test/", in: lent, background: false)
        XCTAssertEqual(client.agentTabs(forSession: subagent).count, 2, "A page the lent tab opens counts for its subagent")
        for _ in 2..<BrowserHostClient.maxTabsPerSession { _ = try tabs.newTab(for: subagent, foreground: false) }
        XCTAssertThrowsError(try tabs.newTab(for: subagent, foreground: false))
        XCTAssertThrowsError(try tabs.newTab(for: host, foreground: false))

        client.takeBackTabs(of: subagent)
        XCTAssertNil(lent.lentBy)
        XCTAssertEqual(lent.session, subagent)
        XCTAssertTrue(client.agentTabs(forSession: subagent).contains { String($0.id) == id })
        XCTAssertEqual(client.tabs(forSession: subagent).count, BrowserHostClient.maxTabsPerSession)
        XCTAssertEqual(client.tabs(forSession: host).count, BrowserHostClient.maxTabsPerSession)
    }

    func testALentTabThatOpensAgainIsKnownOnlyToItsSubagent() throws {
        let host = UUID(), subagent = UUID()
        let client = BrowserHostClient { SilentHost() }
        let tabs = BrowserAgentTabs { client }
        let old = try tabs.page(for: subagent, tabID: nil).tabID
        let lent = try XCTUnwrap(client.tabs(forSession: subagent).first)
        client.lend(lent, to: host)
        let again = try client.replace(lent, url: "about:blank")
        XCTAssertEqual(try tabs.resolve(String(old), for: subagent).id, String(again.id))
        XCTAssertThrowsError(try tabs.resolve(String(old), for: host))
        XCTAssertThrowsError(try tabs.resolve(String(again.id), for: host))
        XCTAssertTrue(client.agentUsedTab(forSession: subagent) === again)
        client.closeTab(again, as: .closedByPerson)
        XCTAssertEqual(client.departure(of: again.id)?.session, subagent)
        XCTAssertEqual(client.departure(of: again.id)?.departure, .closedByPerson)
    }

    func testALentTabGoesBackToItsSubagentWhenTheBrowserEnds() throws {
        let host = UUID(), subagent = UUID()
        let connection = SilentHost()
        let client = BrowserHostClient { connection }
        let tabs = BrowserAgentTabs { client }
        let own = try tabs.page(for: host, tabID: nil).tabID
        let old = try tabs.page(for: subagent, tabID: nil).tabID
        connection.eventHandler?(.address(tab: own, url: "https://own.test/"))
        connection.eventHandler?(.address(tab: old, url: "https://lent.test/"))
        let ownKey = try XCTUnwrap(client.tabs(forSession: host).first).key
        let lent = try XCTUnwrap(client.tabs(forSession: subagent).first)
        let panel = TaskWorkspaceState()
        panel.attachBrowser(client, session: host)
        client.lend(lent, to: host)
        XCTAssertEqual(Set(TaskSurfaceNavigationProjection.browserKeys(in: panel.panels)), [ownKey, lent.key])

        connection.eventHandler?(.terminated(reason: "gone"))
        XCTAssertEqual(client.rememberedTabs(forSession: host)?.addresses, ["https://own.test/"])
        XCTAssertEqual(client.rememberedTabs(forSession: subagent)?.addresses, ["https://lent.test/"])
        XCTAssertEqual(TaskSurfaceNavigationProjection.browserKeys(in: panel.panels), [ownKey])
        XCTAssertThrowsError(try tabs.resolve(String(old), for: host))
        let again = try tabs.resolve(String(old), for: subagent).id
        XCTAssertEqual(client.agentTabs(forSession: subagent).map { String($0.id) }, [again])
        XCTAssertEqual(client.agentTabs(forSession: subagent).map(\.key), [lent.key])
    }

    func testTheSavedTabsOfATaskOutliveWhatALentTabOpens() throws {
        let host = UUID(), subagent = UUID(), first = UUID(), second = UUID()
        let client = BrowserHostClient { SilentHost() }
        let tabs = BrowserAgentTabs { client }
        client.rememberTabs(BrowserRememberedTabs(addresses: ["https://one.test/", "https://two.test/"], keys: [first, second],
                                                  fronted: 0), forSession: host)
        let panel = TaskWorkspaceState()
        panel.attachBrowser(client, session: host)
        _ = try tabs.page(for: subagent, tabID: nil)
        let lent = try XCTUnwrap(client.tabs(forSession: subagent).first)
        client.lend(lent, to: host)
        client.openFromPage("https://sign-in.test/", in: lent, background: false)
        _ = try client.replace(lent, url: "about:blank")
        XCTAssertEqual(client.agentTabs(forSession: subagent).count, 2)
        XCTAssertEqual(client.rememberedTabs(forSession: host)?.keys, [first, second])

        let opened = try panel.openBrowserEngineTab(second, viewport: .offscreenDefault)
        XCTAssertEqual(opened?.key, second)
        XCTAssertEqual(client.agentTabs(forSession: host).map(\.key), [first, second])
        XCTAssertNil(client.rememberedTabs(forSession: host))
    }

    func testAWaitForAQuietNetworkEndsWithItsTab() async {
        tools.pollInterval = .milliseconds(10)
        startRequest("a")
        let started = ContinuousClock.now
        let waiting = Task { await self.run(AgentToolCatalog.waitFor, ["networkIdle": .bool(true), "timeout": .number(60)]) }
        try? await Task.sleep(for: .milliseconds(50))
        page.isClosed = { true }
        let closed = await waiting.value
        XCTAssertTrue(closed.isError)
        XCTAssertTrue(closed.text.hasPrefix("The browser tab closed."), closed.text)

        page.isClosed = { false }
        page.crash = { BrowserTabCrash(status: "crashed", code: 1, errorCode: "CRASHED") }
        let crashed = await run(AgentToolCatalog.waitFor, ["networkIdle": .bool(true), "timeout": .number(60)])
        XCTAssertTrue(crashed.isError)
        XCTAssertTrue(crashed.text.contains("This tab's page crashed"), crashed.text)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(30))
    }

    private func showField() {
        page.replaceRefs(["@e1": BrowserAgentSnapshot.Ref(node: 7)], eventMark: 0)
        cdp.answers["DOM.getContentQuads"] = { _ in
            .object(["quads": .array([.array([10, 20, 110, 20, 110, 60, 10, 60].map { .number($0) })])])
        }
        cdp.answers["DOM.resolveNode"] = { _ in .object(["object": .object(["objectId": .string("field")])]) }
    }

    private func answer(_ value: JSONValue) {
        cdp.answers["Runtime.callFunctionOn"] = { _ in .object(["result": .object(["value": value])]) }
    }

    func testAClickOnSomethingCoveredIsNotMade() async {
        tools.coverSettleTime = .milliseconds(10)
        showField()
        answer(.object(["cover": .string("<div id=\"veil\">")]))
        let covered = await run(AgentToolCatalog.click, ["ref": .string("@e1")])
        XCTAssertTrue(covered.isError)
        XCTAssertTrue(covered.text.hasPrefix("@e1 was not clicked: <div id=\"veil\"> covers it at (60, 40)"), covered.text)
        XCTAssertEqual(cdp.params(of: "Runtime.callFunctionOn").count, 2)
        XCTAssertTrue(cdp.params(of: "Input.dispatchMouseEvent").isEmpty)

        answer(.object(["cover": .string("")]))
        let outside = await run(AgentToolCatalog.click, ["ref": .string("@e1")])
        XCTAssertTrue(outside.text.contains("is outside the visible part of the page"), outside.text)

        let atPoint = await run(AgentToolCatalog.click, ["x": .number(60), "y": .number(40)])
        XCTAssertEqual(atPoint.text, "Clicked (60, 40) at (60, 40).")
        answer(.null)
        let clicked = await run(AgentToolCatalog.click, ["ref": .string("@e1")])
        XCTAssertEqual(clicked.text, "Clicked @e1 at (60, 40).")
    }

    func testTypingFollowsTheKeyboardFocusOrSaysThatItIsLost() async {
        showField()
        let words: [String: JSONValue] = ["ref": .string("@e1"), "text": .string("한글")]
        answer(.string("field"))
        let typed = await run(AgentToolCatalog.type, words)
        XCTAssertEqual(typed.text, "Typed 2 characters into @e1.")
        answer(.object(["moved": .string("<input id=\"search\">")]))
        let moved = await run(AgentToolCatalog.type, words)
        XCTAssertEqual(moved.text, "Typed 2 characters into <input id=\"search\">, which took the keyboard focus from @e1.")
        XCTAssertEqual(cdp.params(of: "Input.insertText").count, 2)

        for (holder, says) in [("", "no element has it now"), ("<button>", "<button> has it now")] {
            answer(.object(["lost": .string(holder)]))
            let lost = await run(AgentToolCatalog.type, words)
            XCTAssertTrue(lost.isError)
            XCTAssertTrue(lost.text.hasPrefix("Nothing was typed: @e1"), lost.text)
            XCTAssertTrue(lost.text.contains(says), lost.text)
        }
        XCTAssertEqual(cdp.params(of: "Input.insertText").count, 2)
    }

    func testControlOrMetaIsControl() async {
        let pressed = await run(AgentToolCatalog.pressKey, ["key": .string("ControlOrMeta+a")])
        XCTAssertFalse(pressed.isError, pressed.text)
        XCTAssertEqual(cdp.params(of: "Input.dispatchKeyEvent").first?["key"], .string("Control"))
        XCTAssertEqual(pressed.text, "Pressed ControlOrMeta+a.")
        let windowsKey = await run(AgentToolCatalog.pressKey, ["key": .string("Meta+a")])
        XCTAssertTrue(windowsKey.text.contains("Windows key"), windowsKey.text)
    }

    func testAToolIsAnsweredAtOnceWhenItsTabCannotOpen() async throws {
        let host = SilentHost(), client = BrowserHostClient(idleGrace: .seconds(60)) { host }
        let tab = try client.openTab(forSession: UUID(), url: "https://a.test", viewport: .offscreenDefault)
        let started = ContinuousClock.now
        let asked = Task { try await tab.devTools.send("Page.enable", timeout: .seconds(30)) }
        try await Task.sleep(for: .milliseconds(50))
        host.eventHandler?(.failed(message: "WebView2 gave no page", tab: tab.id))
        do {
            _ = try await asked.value
            XCTFail("a tab without a page answers nothing")
        } catch {
            XCTAssertEqual(error as? BrowserDevToolsError, .closed)
        }
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(10))
        XCTAssertEqual(tab.openFailure?.message, "WebView2 gave no page")
    }

    func testAPageThatFailedIsForgottenOnceTheTabLoadsAgain() throws {
        let host = SilentHost(), client = BrowserHostClient(idleGrace: .seconds(60)) { host }
        let tab = try client.openTab(forSession: UUID(), url: "https://a.test", viewport: .offscreenDefault)
        func tell(_ event: BrowserHostEvent) { host.eventHandler?(event) }
        func loading(_ isLoading: Bool) {
            tell(.loading(tab: tab.id, isLoading: isLoading, canGoBack: false, canGoForward: false))
        }
        func fail(_ code: Int) {
            loading(true)
            tell(.loadError(tab: tab.id, url: "https://a.test/", code: code, message: "ERR"))
            tell(.address(tab: tab.id, url: "https://a.test/"))
            loading(false)
        }
        fail(-105)
        XCTAssertEqual(tab.loadError, BrowserTabLoadError(address: "https://a.test/", code: -105, message: "ERR"))
        loading(true)
        XCTAssertNil(tab.loadError, "What loads now decides anew")
        tell(.loadEnd(tab: tab.id, url: "https://a.test/", status: 200))
        loading(false)
        XCTAssertNil(tab.loadError)
        fail(-3)
        XCTAssertNil(tab.loadError, "A load that was stopped is no failure")
        fail(-105)
        fail(-3)
        XCTAssertEqual(tab.loadError?.code, -105, "WebView2 tells the same failure of its own retry as a stop")
        loading(true)
        tell(.newDocument(tab: tab.id, url: "https://a.test/"))
        tell(.loadError(tab: tab.id, url: "https://a.test/", code: -3, message: "ERR"))
        XCTAssertNil(tab.loadError, "Another page has taken its place")
        loading(false)
        fail(-105)
        tell(.pageCrashed(tab: tab.id, reason: "gone"))
        XCTAssertNil(tab.loadError)
    }

    func testAnEmptiedRequestListStillKnowsWhatIsUnderWay() async {
        tools.pollInterval = .milliseconds(10)
        startRequest("a")
        cdp.networkLog?.clear()
        let busy = await run(AgentToolCatalog.waitFor, ["networkIdle": .bool(true), "timeout": .number(0.05)])
        XCTAssertTrue(busy.text.contains("1 XHR or fetch request is still in flight."), busy.text)
        cdp.networkLog?.browserReleased()
        XCTAssertEqual(cdp.networkLog?.inFlightCount, 0)
        XCTAssertNotNil(cdp.networkLog?.idleSince)
    }
}
