import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

@MainActor
final class BrowserUnresponsiveTests: XCTestCase {
    private final class FakeConnection: BrowserHostConnection {
        var eventHandler: ((BrowserHostEvent) -> Void)?
        var sent: [BrowserHostCommand] = []
        var answers = false
        var withholds: (String) -> Bool = { _ in false }
        func send(_ command: BrowserHostCommand) {
            sent.append(command)
            guard answers, case .devTools(let tab, let message) = command, !withholds(message),
                  let object = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any],
                  let id = object["id"] as? Int else { return }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.eventHandler?(.devTools(tab: tab, message: #"{"id":\#(id),"result":{}}"#)) }
            }
        }
        func terminate() {}
    }

    private let connection = FakeConnection()
    private func makeClient() -> BrowserHostClient {
        let client = BrowserHostClient(idleGrace: .seconds(60)) { [unowned self] in self.connection }
        client.rendererCheckWait = .milliseconds(500)
        return client
    }

    func testAPageThatDoesNotRespondUntilItAnswersAndWaitOrReloadKeepItsTab() async throws {
        let client = makeClient()
        let task = UUID()
        let workspace = TaskWorkspaceStore(browserClient: { client }).state(for: task)
        var heard = 0
        _ = client.addTabsObserver(forSession: task) { heard += 1 }
        let first = try client.newTab(forSession: task, url: "https://a.test/", viewport: .offscreenDefault, select: false)
        let stuck = try client.newTab(forSession: task, url: "https://b.test/", viewport: .offscreenDefault, select: true)
        let third = try client.newTab(forSession: task, url: "https://c.test/", viewport: .offscreenDefault, select: false)
        workspace.setPanels(TaskSurfaceNavigationProjection.showing(TaskSurfaceNavigationProjection.browserTabID(stuck.key),
                                                                    in: workspace.panels))
        let panels = workspace.panels

        heard = 0
        connection.eventHandler?(.responsiveness(tab: stuck.id, isResponsive: false))
        XCTAssertEqual(stuck.unresponsive, .hangMonitor)
        XCTAssertEqual(heard, 1)
        connection.eventHandler?(.responsiveness(tab: stuck.id, isResponsive: true))
        XCTAssertNil(stuck.unresponsive)

        _ = try? await stuck.devTools.send("Page.navigate", ["url": .string("https://b.test/x")], timeout: .milliseconds(30))
        XCTAssertNil(stuck.unresponsive)
        let renderer = await stuck.rendererAnswered(after: "Page.navigate")
        XCTAssertNil(renderer, "nothing was checked")
        _ = try? await stuck.devTools.send("Runtime.evaluate", ["expression": .string("1")], timeout: .milliseconds(30))
        let busy = await stuck.rendererAnswered(after: "Runtime.evaluate")
        XCTAssertEqual(busy, false)
        XCTAssertEqual(stuck.unresponsive, .unanswered(method: "Runtime.evaluate"))
        connection.answers = true
        _ = try await stuck.devTools.send("DOM.getDocument", [:], timeout: .seconds(2))
        XCTAssertNil(stuck.unresponsive, "the page answers again")
        connection.withholds = { $0.contains(#""awaitPromise":true"#) }
        _ = try? await stuck.devTools.send("Runtime.evaluate", ["expression": .string("new Promise(() => {})"),
                                                                "awaitPromise": .bool(true)], timeout: .milliseconds(30))
        let late = await stuck.rendererAnswered(after: "Runtime.evaluate")
        XCTAssertEqual(late, true)
        XCTAssertNil(stuck.unresponsive, "a late promise is no page that does not respond")
        connection.withholds = { _ in false }
        connection.answers = false
        func event(_ json: String) { connection.eventHandler?(.devTools(tab: stuck.id, message: json)) }
        event(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"M","url":"https://b.test/"}}}"#)
        event(#"{"method":"Page.frameStartedNavigating","params":{"frameId":"M","url":"https://b.test/slow"}}"#)
        connection.eventHandler?(.navigationRequest(tab: stuck.id))
        _ = try? await stuck.devTools.send("Runtime.evaluate", ["expression": .string("1")], timeout: .milliseconds(30))
        let held = await stuck.rendererAnswered(after: "Runtime.evaluate")
        XCTAssertNil(held, "nothing was checked")
        XCTAssertNil(stuck.unresponsive, "a page its navigation holds is no page that does not respond")
        XCTAssertEqual(stuck.navigationRequestSent, true)
        event(#"{"method":"Page.frameStartedNavigating","params":{"frameId":"M","url":"https://b.test/other"}}"#)
        XCTAssertEqual(stuck.navigationRequestSent, false, "the navigation that replaced it has not sent its own")
        _ = try? await stuck.devTools.send("Runtime.evaluate", ["expression": .string("1")], timeout: .milliseconds(30))
        let unloading = await stuck.rendererAnswered(after: "Runtime.evaluate")
        XCTAssertEqual(unloading, false)
        XCTAssertEqual(stuck.unresponsive, .unanswered(method: "Runtime.evaluate"))
        event(#"{"method":"Page.frameNavigated","params":{"frame":{"id":"M","url":"https://b.test/other"}}}"#)
        connection.answers = true
        _ = try await stuck.devTools.send("DOM.getDocument", [:], timeout: .seconds(2))
        connection.answers = false
        XCTAssertNil(stuck.unresponsive)

        connection.eventHandler?(.responsiveness(tab: stuck.id, isResponsive: false))
        connection.eventHandler?(.pageCrashed(tab: stuck.id, reason: "SIGTRAP", status: "crashed", code: 5))
        XCTAssertNil(stuck.unresponsive)
        XCTAssertEqual(stuck.crash, BrowserTabCrash(status: "crashed", code: 5, errorCode: "SIGTRAP"))
        connection.eventHandler?(.loading(tab: stuck.id, isLoading: true, canGoBack: true, canGoForward: false))
        XCTAssertNil(stuck.crash)

        connection.eventHandler?(.responsiveness(tab: stuck.id, isResponsive: false))
        connection.sent = []
        client.waitForPage(stuck)
        XCTAssertEqual(connection.sent, [.unresponsive(tab: stuck.id, action: .wait)])
        XCTAssertNil(stuck.unresponsive)

        connection.eventHandler?(.responsiveness(tab: stuck.id, isResponsive: false))
        connection.sent = []
        let replacement = try client.replace(stuck, url: "https://b.test/")
        XCTAssertEqual(connection.sent.prefix(2), [.unresponsive(tab: stuck.id, action: .terminate), .close(tab: stuck.id)])
        XCTAssertTrue(stuck.isClosed)
        XCTAssertEqual(replacement.key, stuck.key)
        XCTAssertEqual(client.tabs(forSession: task).map(\.id), [first.id, replacement.id, third.id])
        XCTAssertTrue(client.tab(forSession: task) === replacement)
        XCTAssertEqual(workspace.panels, panels)
        XCTAssertNil(try client.reopenClosedTab(forSession: task, viewport: .offscreenDefault))

        typealias Pane = BrowserHostPaneController
        XCTAssertEqual(Pane.status(isUnresponsive: true, isCrashed: true, hasError: true, isLoading: true, hasTab: true),
                       L10n.string("Not responding"))
        XCTAssertEqual(Pane.status(isUnresponsive: false, isCrashed: true, hasError: true, isLoading: true, hasTab: true),
                       L10n.string("Crashed"))
        XCTAssertEqual(Pane.status(isUnresponsive: false, hasError: true, isLoading: true, hasTab: true), L10n.string("Unavailable"))
        XCTAssertEqual(Pane.status(isUnresponsive: false, hasError: false, isLoading: true, hasTab: true), L10n.string("Loading"))
        XCTAssertEqual(Pane.status(isUnresponsive: false, hasError: false, isLoading: false, hasTab: true), L10n.string("Ready"))
        XCTAssertNil(Pane.status(isUnresponsive: false, hasError: false, isLoading: false, hasTab: false))
    }

    func testTheAgentHearsItsTabIsNotRespondingAndBrowserNavigateOpensItAgain() async throws {
        let client = makeClient()
        let task = UUID()
        let tools = BrowserAgentTools(usesMacEditingCommands: true, tabs: BrowserAgentTabs { client })
        tools.commandTimeout = .milliseconds(80)
        tools.loadTimeout = .milliseconds(120)
        func text(_ result: AgentToolResult) -> String {
            result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        }

        connection.answers = true
        connection.withholds = { !$0.contains("Page.getNavigationHistory") }
        let busy = await tools.run(tool: AgentToolCatalog.evaluate, arguments: .object(["function": .string("() => 1")]),
                                   sessionID: task)
        let tab = try XCTUnwrap(client.tab(forSession: task))
        XCTAssertTrue(busy.isError)
        XCTAssertTrue(text(busy).contains("This tab's page is not responding: its renderer did not answer Page.enable in time, "
                                          + "nor a call it answers at once right after."), text(busy))
        XCTAssertFalse(text(busy).contains("main thread"), "only what was checked")
        XCTAssertTrue(text(busy).contains("browser_navigate opens a page again in its place; browser_tab_close closes the tab."))
        XCTAssertFalse(text(busy).localizedCaseInsensitiveContains("should"), "facts and tools, no instructions")
        let listing = text(await tools.run(tool: AgentToolCatalog.tabList, arguments: .object([:]), sessionID: task))
        XCTAssertTrue(listing.contains(#""responding":false"#), listing)
        XCTAssertTrue(listing.contains("Not responding: tabId \"\(tab.id)\""), listing)

        connection.withholds = { _ in false }
        let moved = await tools.run(tool: AgentToolCatalog.navigate, arguments: .object(["url": .string("https://app.test/")]),
                                    sessionID: task)
        let replacement = try XCTUnwrap(client.tab(forSession: task))
        XCTAssertFalse(replacement === tab)
        XCTAssertEqual(replacement.key, tab.key)
        XCTAssertTrue(text(moved).hasPrefix("The page of tabId \"\(tab.id)\" was not responding"), text(moved))
        XCTAssertTrue(text(moved).contains(#"as tabId "\#(replacement.id)""#))
        let after = text(await tools.run(tool: AgentToolCatalog.tabList, arguments: .object([:]), sessionID: task))
        XCTAssertTrue(after.contains(#""responding":true"#), after)
        XCTAssertFalse(after.contains("Not responding"))

        let old = String(tab.id)
        let viaOld = text(await tools.run(tool: AgentToolCatalog.batch, arguments: .object(["actions": .array([
            .object(["name": .string(AgentToolCatalog.evaluate), "input": .object(["function": .string("() => 1"), "tabId": .string(old)])])
        ])]), sessionID: task))
        XCTAssertTrue(viaOld.contains("1. browser_evaluate: tabId \"\(old)\" is now tabId \"\(replacement.id)\": its page was not responding, "
                                      + "and it was opened again in its place"), viaOld)

        connection.withholds = { $0.contains(#""awaitPromise":true"#) }
        let pendingResult = await tools.run(tool: AgentToolCatalog.evaluate, arguments: .object([
            "function": .string("() => new Promise(() => {})")]), sessionID: task)
        let pending = text(pendingResult)
        connection.withholds = { _ in false }
        XCTAssertEqual(pendingResult.failure?.kind, .outcomeUnknown, "the function may still finish in the page")
        XCTAssertEqual(pendingResult.failure?.retry, .afterChecking)
        XCTAssertTrue(pending.contains("The function did not finish within 0.1 seconds. The page answered another call right "
                                       + "after, so its renderer is not stuck"), pending)
        XCTAssertFalse(pending.contains("not responding"), pending)
        XCTAssertNil(replacement.unresponsive)

        connection.eventHandler?(.pageCrashed(tab: replacement.id, reason: "SIGTRAP", status: "crashed", code: 5))
        let crashed = text(await tools.run(tool: AgentToolCatalog.evaluate, arguments: .object(["function": .string("() => 1")]),
                                           sessionID: task))
        XCTAssertTrue(crashed.contains("This tab's page crashed: its renderer ended (error code SIGTRAP)."), crashed)
        XCTAssertFalse(crashed.localizedCaseInsensitiveContains("should"))
        let crashList = text(await tools.run(tool: AgentToolCatalog.tabList, arguments: .object([:]), sessionID: task))
        XCTAssertTrue(crashList.contains("Crashed: tabId \"\(replacement.id)\" (SIGTRAP)"), crashList)
        XCTAssertFalse(crashList.contains("Not responding"))
    }

    func testATabTheHostCouldNotOpenSaysWhyAndOpensAgainInItsPlace() async throws {
        let client = makeClient()
        let task = UUID()
        let tools = BrowserAgentTools(usesMacEditingCommands: true, tabs: BrowserAgentTabs { client })
        tools.commandTimeout = .milliseconds(200)
        tools.loadTimeout = .milliseconds(120)
        func text(_ result: AgentToolResult) -> String {
            result.content.compactMap { if case .text(let text) = $0 { text } else { nil } }.joined(separator: "\n")
        }
        let reason = "The browser already has 256 tabs open across tasks, its most; closing a tab in this or another task "
            + "makes room for this one"
        let tab = try client.openTab(forSession: task, url: "about:blank", viewport: .offscreenDefault)
        let other = try client.newTab(forSession: UUID(), url: "about:blank", viewport: .offscreenDefault, select: false)
        connection.eventHandler?(.failed(message: reason, tab: tab.id, limit: 256))
        connection.eventHandler?(.failed(message: "The browser host could not start"))
        XCTAssertEqual(tab.openFailure, BrowserTabOpenFailure(message: reason, limit: 256))
        XCTAssertNil(other.openFailure, "a failure of the whole host opened no tab less")
        XCTAssertEqual(BrowserHostPaneController.message(for: tab.openFailure!),
                       L10n.string("The browser has too many tabs open. Close a tab in this or another task, then try again."))

        connection.sent = []
        let started = ContinuousClock.now
        let refused = await tools.run(tool: AgentToolCatalog.evaluate, arguments: .object(["function": .string("() => 1")]),
                                      sessionID: task)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(1))
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(text(refused).hasPrefix("This tab could not open: \(reason). It has no page."), text(refused))
        XCTAssertFalse(text(refused).contains("not running"), "the browser runs; only this tab has no page")
        XCTAssertFalse(connection.sent.contains { if case .devTools = $0 { true } else { false } })
        let listing = text(await tools.run(tool: AgentToolCatalog.tabList, arguments: .object([:]), sessionID: task))
        XCTAssertTrue(listing.contains(#""responding":false"#), listing)
        XCTAssertTrue(listing.contains("Could not open: tabId \"\(tab.id)\" (\(reason))"), listing)
        XCTAssertFalse(listing.contains("Not responding"), listing)

        connection.answers = true
        let moved = await tools.run(tool: AgentToolCatalog.navigate, arguments: .object(["url": .string("https://app.test/")]),
                                    sessionID: task)
        let replacement = try XCTUnwrap(client.tab(forSession: task))
        XCTAssertFalse(replacement === tab)
        XCTAssertEqual(replacement.key, tab.key)
        XCTAssertNil(replacement.openFailure)
        XCTAssertTrue(text(moved).hasPrefix(#"tabId "\#(tab.id)" could not open (\#(reason)); the tab was opened again in its place as tabId "\#(replacement.id)"."#),
                      text(moved))
    }
}
