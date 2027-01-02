import XCTest
import YardletAgentTools
import YardletRemote
@testable import NativeHarnessClient

@MainActor
private final class MadeUpPage: WebPagePrinting {
    let tab: BrowserTabID
    var lastUse: ContinuousClock.Instant?
    var printAsked: ContinuousClock.Instant?
    var isPrinting = false
    var isHeld = false
    var followsPrints = true
    var documentTitle = ""
    var printTitle: String?

    init(_ tab: BrowserTabID) { self.tab = tab }

    func askWhetherHeld(_ isHeld: @escaping @MainActor () -> Void) {
        if self.isHeld { isHeld() }
    }

    func askPrintTitle(of target: String, _ answer: @escaping @MainActor (String) -> Void) {
        if let printTitle { answer(printTitle) }
    }
}

@MainActor
private final class ListeningHost: BrowserHostConnection {
    var eventHandler: ((BrowserHostEvent) -> Void)?
    private(set) var closed: [[BrowserTabID]?] = []
    var onClose: () -> Void = {}

    func send(_ command: BrowserHostCommand) {
        guard case .closeChromiumWindows(let tabs) = command else { return }
        closed.append(tabs)
        onClose()
    }

    func terminate() {}
}

@MainActor
private final class StillPage: BrowserAgentCDP {
    var eventLog: [(method: String, params: JSONValue)] = []
    var mainFrameID: String?
    var networkLog: BrowserNetworkLog?
    private(set) var asked = 0

    func send(_ method: String, _ params: [String: JSONValue], timeout: Duration) async throws -> JSONValue {
        asked += 1
        try await Task.sleep(for: .seconds(30))
        return .object([:])
    }
}

@MainActor
final class WindowsBrowserPrintTests: XCTestCase {
    private var pages: [MadeUpPage] = []
    private var changes = 0
    private var lastID = 0
    private lazy var prints = WebPagePrints { [unowned self] in
        lastID += 1
        return lastID
    } pages: { [unowned self] in
        pages
    } changed: { [unowned self] in
        changes += 1
    }

    private func target(_ id: String, _ address: String, type: String = "page") -> String {
        #"{"targetInfo":{"attached":false,"targetId":"\#(id)","title":"Invoice","type":"\#(type)","url":"\#(address)"}}"#
    }

    private func settle(_ isDone: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<1_000 {
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Not reached in time", line: line)
    }

    func testOnlyAPrintWindowCountsAsOne() {
        XCTAssertEqual(WebPagePrintWindow.opened(target("P", "edge://print/")), "P")
        XCTAssertEqual(WebPagePrintWindow.opened(target("P", "chrome://print/")), "P")
        XCTAssertNil(WebPagePrintWindow.opened(target("P", "", type: "other")))
        XCTAssertNil(WebPagePrintWindow.opened(target("P", "chrome-untrusted://print/1/0/print.pdf", type: "iframe")))
        XCTAssertNil(WebPagePrintWindow.opened(target("P", "https://example.com/?next=edge://print/")))
        XCTAssertNil(WebPagePrintWindow.opened(target("P", "https://example.com/")))
        XCTAssertNil(WebPagePrintWindow.opened(""))
        XCTAssertEqual(WebPagePrintWindow.closed(#"{"targetId":"P"}"#), "P")
        XCTAssertNil(WebPagePrintWindow.closed(""))
    }

    func testAPrintWindowOfAnotherPartOfTheAppIsNotABrowserPages() {
        let context = UUID().uuidString
        let params = #"{"targetInfo":{"targetId":"P","type":"page","url":"edge://print/","browserContextId":"\#(context)"}}"#
        XCTAssertEqual(WebPagePrintWindow.context(params), context)
        XCTAssertNil(WebPagePrintWindow.context(target("P", "edge://print/")))
        WebPagePrints.leaveOut(context)
        prints.received("Target.targetCreated", params)
        XCTAssertTrue(prints.windows.isEmpty)
        prints.received("Target.targetCreated", target("Q", "edge://print/"))
        XCTAssertEqual(Array(prints.windows.keys), ["Q"])
    }

    func testAPrintWindowIsTheOneOfThePageItHoldsUp() async throws {
        pages = [MadeUpPage(3), MadeUpPage(4), MadeUpPage(5)]
        prints.received("Target.targetCreated", target("P", "", type: "other"))
        XCTAssertTrue(prints.windows.isEmpty)
        pages[1].isHeld = true
        prints.received("Target.targetInfoChanged", target("P", "edge://print/"))
        prints.received("Target.targetInfoChanged", target("P", "edge://print/"))
        XCTAssertTrue(prints.told.isEmpty, "it is told once its page is known")
        try await settle { !prints.told.isEmpty }
        XCTAssertEqual(prints.told.map(\.tab), [4])
        XCTAssertEqual(pages.map(\.isPrinting), [false, true, false])
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(prints.targets(over: [4]).map(\.target), ["P"])
        XCTAssertTrue(prints.targets(over: [3]).isEmpty)
        XCTAssertEqual(prints.targets(over: nil).count, 1)

        pages[2].isHeld = true
        prints.received("Target.targetCreated", target("Q", "edge://print/"))
        try await settle { prints.told.count == 2 }
        XCTAssertEqual(prints.told.map(\.tab), [4, 5], "a second window is another page's")

        prints.received("Target.targetDestroyed", #"{"targetId":"P"}"#)
        XCTAssertEqual(prints.told.map(\.tab), [5])
        XCTAssertFalse(pages[1].isPrinting)
        prints.received("Target.targetDestroyed", #"{"targetId":"another"}"#)
        XCTAssertEqual(changes, 3)
        prints.forget(5)
        XCTAssertTrue(prints.windows.isEmpty)
        XCTAssertEqual(changes, 4)
    }

    func testAPageToldToPrintIsNotLookedFor() async throws {
        pages = [MadeUpPage(3), MadeUpPage(4)]
        pages[0].isHeld = true
        pages[1].printAsked = .now
        prints.received("Target.targetCreated", target("P", "edge://print/"))
        try await settle { !prints.told.isEmpty }
        XCTAssertEqual(prints.told.map(\.tab), [4])
        XCTAssertNil(pages[1].printAsked, "the next window is not its own again")
    }

    func testOfTwoPagesThatStandStillTheOneUsedLastPrints() async throws {
        pages = [MadeUpPage(3), MadeUpPage(4), MadeUpPage(5)]
        for page in pages { page.isHeld = true }
        pages[0].lastUse = .now - .seconds(20)
        pages[1].lastUse = .now
        prints.received("Target.targetCreated", target("P", "edge://print/"))
        try await settle { !prints.told.isEmpty }
        XCTAssertEqual(prints.told.map(\.tab), [4])
    }

    func testAPopupThatPrintsItselfIsToldInPlaceOfItsOpener() async throws {
        pages = [MadeUpPage(3), MadeUpPage(4)]
        for page in pages { page.isHeld = true }
        pages[0].lastUse = .now
        pages[0].documentTitle = "Orders"
        pages[1].documentTitle = "Invoice 12"
        pages[0].printTitle = "edge://print"
        prints.received("Target.targetCreated", target("P", "edge://print/"))
        try await Task.sleep(for: .milliseconds(5))
        XCTAssertTrue(prints.told.isEmpty)
        pages[0].printTitle = "Invoice 12"
        try await settle { !prints.told.isEmpty }
        XCTAssertEqual(prints.told.map(\.tab), [4], "both stand still, and the window has the title of the page it prints")
    }

    func testNothingIsLookedForOnceTheBrowserHasEnded() async throws {
        pages = [MadeUpPage(3)]
        prints.received("Target.targetCreated", target("P", "edge://print/"))
        prints.forgetAll()
        pages[0].isHeld = true
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(prints.told.isEmpty)
        XCTAssertFalse(pages[0].isPrinting)
        XCTAssertEqual(changes, 0)
    }

    func testAPrintWindowOfNoKnownPageIsToldWithoutOne() async throws {
        pages = [MadeUpPage(3)]
        prints.received("Target.targetCreated", target("P", "edge://print/"))
        try await settle { !prints.told.isEmpty }
        XCTAssertEqual(prints.told.map(\.tab), [nil])
        XCTAssertEqual(prints.targets(over: [BrowserHostClient.unknownWindowTab]).map(\.target), ["P"])
        XCTAssertTrue(prints.targets(over: [3]).isEmpty)
        prints.forgetUnnamed()
        XCTAssertTrue(prints.windows.isEmpty)
        XCTAssertEqual(changes, 2)
    }

    func testAPrintWindowThatNamesItsTabIsItsTabsAloneAndIsClosedThere() throws {
        let connection = ListeningHost(), session = UUID()
        let client = BrowserHostClient { connection }
        let first = try client.openTab(forSession: session, url: "https://example.com/invoice", viewport: .offscreenDefault)
        let second = try client.newTab(forSession: session, url: "https://example.com/other", viewport: .offscreenDefault,
                                       select: true)
        second.notePersonInput()
        func shown(_ tabs: [BrowserTabID]) {
            connection.eventHandler?(.chromiumWindow(isShown: !tabs.isEmpty, titles: tabs.map { _ in "Print" },
                                                     kinds: tabs.map { _ in "print" }, ids: tabs.indices.map { $0 + 7 }, tabs: tabs))
        }
        shown([first.id])
        XCTAssertTrue(client.printsDialog(first))
        XCTAssertFalse(client.printsDialog(second), "the tab used last did not print")
        XCTAssertNil(client.printTab)
        XCTAssertNil(client.personWait(of: first))
        XCTAssertFalse(client.cancelPrintDialog(of: second))
        XCTAssertTrue(client.cancelPrintDialog(of: first))
        XCTAssertEqual(connection.closed, [[first.id]])
        shown([first.id, BrowserHostClient.unknownWindowTab])
        XCTAssertTrue(client.printsDialog(second), "a window of no tab is still taken for the tab used last")
        XCTAssertTrue(client.cancelPrintDialog(of: second))
        XCTAssertEqual(connection.closed.last, [BrowserHostClient.unknownWindowTab])
        shown([])
        XCTAssertFalse(client.printsDialog(first))
        XCTAssertFalse(client.printsDialog(second))
        XCTAssertFalse(client.cancelPrintDialog(of: first))
    }

    func testAnAgentsCallEndsWhenItsPagePrints() async throws {
        let cdp = StillPage(), page = BrowserAgentPage(cdp: cdp, tabID: 4)
        let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { nil })
        var ended: (any Error)?
        Task {
            do { _ = try await tools.send(page, "Input.dispatchMouseEvent") } catch { ended = error }
        }
        try await settle { cdp.asked == 1 }
        page.receive(.chromiumWindow(isShown: true, titles: ["Print"], kinds: ["print"], ids: [1], tabs: [5]))
        page.receive(.chromiumWindow(isShown: true, titles: ["Sign in"], kinds: ["signIn"], ids: [2], tabs: [4]))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNil(ended)
        page.receive(.chromiumWindow(isShown: true, titles: ["Print"], kinds: ["print"], ids: [3], tabs: [4]))
        try await settle { ended != nil }
        XCTAssertTrue(ended is BrowserAgentDialogOpened)
        let words = BrowserAgentTools.describeBrowserDialog([BrowserChromiumWindow(title: "Print", kind: .print, id: 3, tab: 4)])
        XCTAssertTrue(words.hasPrefix("The browser's print preview “Print” is open over tabId \"4\""), words)
    }

    func testAnAgentClosesThePreviewItsInputOpenedAndNotThePersons() async throws {
        let connection = ListeningHost(), session = UUID()
        let client = BrowserHostClient { connection }
        let tab = try client.openTab(forSession: session, url: "https://example.com/invoice", viewport: .offscreenDefault)
        let tools = BrowserAgentTools(usesMacEditingCommands: false, tabs: BrowserAgentTabs { client })
        let page = BrowserAgentPage(cdp: StillPage(), tabID: tab.id)
        var told: [BrowserHostEvent] = []
        let listening = tab.addEventObserver { if case .chromiumWindow = $0 { told.append($0) } }
        defer { tab.removeEventObserver(listening) }
        func show(_ ids: [Int]) {
            connection.eventHandler?(.chromiumWindow(isShown: !ids.isEmpty, titles: ids.map { _ in "Print" },
                                                     kinds: ids.map { _ in "print" }, ids: ids, tabs: ids.map { _ in tab.id }))
        }
        func answer() async -> (words: String, isError: Bool) {
            let result = await tools.run("browser_handle_dialog", .object(["accept": .bool(false)]), on: page, sessionID: session)
            return (result.content.map { if case .text(let text) = $0 { text } else { "" } }.joined(separator: " "), result.isError)
        }

        tab.notePersonInput()
        show([1])
        XCTAssertEqual(client.chromiumWindows.map(\.isPersons), [true])
        XCTAssertTrue(told.isEmpty, "no call of the agent ends for it")
        tab.noteAgentInput()
        show([1])
        XCTAssertEqual(client.chromiumWindows.map(\.isPersons), [true], "what the agent does later doesn't make it the agent's")
        let refused = await answer()
        XCTAssertTrue(refused.isError)
        XCTAssertTrue(refused.words.contains("only the person closes it"), refused.words)
        XCTAssertFalse(refused.words.contains("accept false closes it"), refused.words)
        XCTAssertTrue(connection.closed.isEmpty)
        XCTAssertTrue(client.cancelPrintDialog(of: tab), "the device that opened it still can")
        show([])

        connection.onClose = { Task { @MainActor in show([]) } }
        show([2])
        XCTAssertEqual(client.chromiumWindows.map(\.isPersons), [false])
        XCTAssertEqual(told.count, 1)
        let closed = await answer()
        XCTAssertFalse(closed.isError, closed.words)
        XCTAssertTrue(closed.words.hasPrefix("Closed the browser's print preview “Print”"), closed.words)
        XCTAssertTrue(client.chromiumWindows.isEmpty, "it says so only when the preview has gone")
        XCTAssertEqual(connection.closed.last, [tab.id])
    }
}
