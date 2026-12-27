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
