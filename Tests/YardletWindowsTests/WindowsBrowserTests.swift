import Foundation
import WebView2Core
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsBrowserTests: XCTestCase {
    func testTheWebViewLibraryIsFoundWithoutARegistration() throws {
        let version = try CoreWebView2Environment.compareBrowserVersionString("120.0.0.0", "119.0.0.0")
        XCTAssertEqual(version, 1)
    }

    func testARuntimeOlderThanTheBindingsIsNotUsed() throws {
        XCTAssertTrue(WebPageRules.isRecentEnough(runtime: "159.0.4402.72"))
        XCTAssertTrue(WebPageRules.isRecentEnough(runtime: "160.0.4500.1 beta"))
        XCTAssertFalse(WebPageRules.isRecentEnough(runtime: "120.0.2210.91"))
        for unknown in ["", "159", "a.b.c.d"] { XCTAssertFalse(WebPageRules.isRecentEnough(runtime: unknown), unknown) }

        let list = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Windows/Bindings/projections.json")
        let text = try String(contentsOf: list, encoding: .utf8)
        XCTAssertTrue(text.contains("\"version\": \"1.0.\(WebPageRules.oldestRuntimeBuild)."), "the WebView2 package's build")
    }

    func testAddressesGoToThePageAnAppOrNowhere() {
        for address in ["https://example.com", "http://localhost:3000/a", "file:///C:/a.html", "about:blank", "data:text/html,a", ""] {
            XCTAssertEqual(WebPageRules.destination(of: address), .page, address)
        }
        for address in ["mailto:a@b.c", "zoommtg://join", "tel:123", "vscode://file/a"] {
            XCTAssertEqual(WebPageRules.destination(of: address), .app, address)
        }
        for address in ["edge://version", "chrome://version", "view-source:https://a", "javascript:alert(1)", "c:/a", "nothing"] {
            XCTAssertEqual(WebPageRules.destination(of: address), .refused, address)
        }
    }

    func testProfileNamesAreOnesWebViewTakes() {
        let id = UUID().uuidString
        let names = [nil, BrowserTabProfile(key: id, kind: .named), BrowserTabProfile(key: id, kind: .ephemeral), BrowserTabProfile(key: id)]
            .map { WebPageRules.profileName(of: $0) }
        XCTAssertEqual(names, ["Default", "Profile-\(id)", "Temporary-\(id)", "Task-\(id)"])
        for name in names {
            XCTAssertLessThanOrEqual(name.count, 64)
            XCTAssertTrue(name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }, name)
        }
    }

    func testLoadErrorsHaveChromiumsCodes() {
        XCTAssertEqual(WebPageRules.loadError(.operationCanceled, httpStatus: 0).code, -3)
        XCTAssertEqual(WebPageRules.loadError(.hostNameNotResolved, httpStatus: 0).code, -105)
        XCTAssertEqual(WebPageRules.loadError(.unknown, httpStatus: 404).code, -379)
        XCTAssertEqual(WebPageRules.loadError(.unknown, httpStatus: 0).code, -2)
    }

    func testDevToolsMessagesAreTheProtocolsOwn() async throws {
        var sent: [String] = []
        let client = BrowserDevToolsClient { sent.append($0); return true }
        let answer = Task { try await client.send("Runtime.evaluate", ["expression": .string("\"a\"")], session: "S") }
        while sent.isEmpty { await Task.yield() }
        let request = try XCTUnwrap(WebPageRules.devToolsRequest(sent[0]))
        XCTAssertEqual(request.method, "Runtime.evaluate")
        XCTAssertEqual(request.session, "S")
        XCTAssertTrue(request.params.contains("expression"))
        client.receive(WebPageRules.devToolsAnswer(request.id, result: "{\"value\":7}"))
        let value = try await answer.value
        XCTAssertEqual(value["value"]?.integerValue, 7)

        let failing = Task { try await client.send("DOM.describeNode") }
        while sent.count < 2 { await Task.yield() }
        let second = try XCTUnwrap(WebPageRules.devToolsRequest(sent[1]))
        XCTAssertNil(second.session)
        client.receive(WebPageRules.devToolsFailure(second.id, message: "no \"node\""))
        do {
            _ = try await failing.value
            XCTFail("It must fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no \\\"node\\\""), error.localizedDescription)
        }
        client.receive(WebPageRules.devToolsEvent("Page.loadEventFired", params: "{\"timestamp\":1}", session: ""))
        client.receive(WebPageRules.devToolsEvent("Page.loadEventFired", params: "", session: "S"))
        XCTAssertEqual(client.events.map(\.method), ["Page.loadEventFired"])
    }

    func testZoomGoesByTheBrowsersSteps() {
        XCTAssertEqual(WebPageZoom.after(.zoomIn, at: 100), 110)
        XCTAssertEqual(WebPageZoom.after(.zoomOut, at: 100), 90)
        XCTAssertEqual(WebPageZoom.after(.zoomIn, at: 500), 500)
        XCTAssertEqual(WebPageZoom.after(.zoomOut, at: 25), 25)
        XCTAssertEqual(WebPageZoom.after(.reset, at: 175), 100)
        XCTAssertEqual(WebPageZoom.metrics(width: 1000, height: 700, percent: 125),
                       "{\"width\":800,\"height\":560,\"deviceScaleFactor\":0,\"mobile\":false,\"scale\":1.25}")
        XCTAssertEqual(WebPageZoom.site(of: "https://Example.com/a"), "example.com")
        XCTAssertEqual(WebPageZoom.site(of: "file:///C:/a.html"), "file")
    }

    func testWhatASiteMayDoIsKeptByProfile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "SiteChoices.json")
        let named = BrowserTabProfile(key: "A", kind: .named), temporary = BrowserTabProfile(key: "B", kind: .ephemeral)
        let choices = WebPageSiteChoices(file: file)
        choices.setPopups(allowed: true, from: "https://example.com/page?a=1", profile: nil)
        choices.setPopups(allowed: true, from: "https://example.com", profile: temporary)
        choices.allowApp(scheme: "zoommtg", from: "https://example.com:443", profile: named)
        choices.setPopups(allowed: true, from: "file:///C:/a.html", profile: nil)
        StateFileWriter.shared.flush()
        let read = WebPageSiteChoices(file: file)
        XCTAssertTrue(read.allowsPopups(from: "https://EXAMPLE.com/other", profile: nil))
        XCTAssertFalse(read.allowsPopups(from: "http://example.com", profile: nil))
        XCTAssertFalse(read.allowsPopups(from: "https://example.com", profile: named))
        XCTAssertFalse(read.allowsPopups(from: "https://example.com", profile: temporary))
        XCTAssertFalse(read.allowsPopups(from: "file:///C:/a.html", profile: nil))
        XCTAssertTrue(read.opensApp(for: "zoommtg://join", from: "https://example.com", profile: named))
        XCTAssertFalse(read.opensApp(for: "zoommtg://join", from: "https://example.com", profile: nil))
        read.setPopups(allowed: false, from: "https://example.com", profile: nil)
        read.forget(profile: "Profile-A")
        XCTAssertFalse(read.allowsPopups(from: "https://example.com", profile: nil))
        XCTAssertFalse(read.opensApp(for: "zoommtg://join", from: "https://example.com", profile: named))
    }

    func testKeysInAPageAreTheBrowsers() {
        func press(_ letter: Character, shift: Bool = false, alt: Bool = false) -> TerminalKeys.Press {
            TerminalKeys.Press(key: Int32(letter.asciiValue ?? 0), control: true, shift: shift, alt: alt)
        }
        XCTAssertEqual(BrowserPanelCommand.of(press("L"), inPage: true), .focusAddress)
        XCTAssertEqual(BrowserPanelCommand.of(press("R", shift: true), inPage: true), .reloadIgnoringCache)
        XCTAssertEqual(BrowserPanelCommand.of(press("T", shift: true), inPage: true), .reopenClosedTab)
        XCTAssertEqual(BrowserPanelCommand.of(press("4"), inPage: true), .selectTab(4))
        XCTAssertEqual(BrowserPanelCommand.of(TerminalKeys.Press(key: 0x25, alt: true), inPage: true), .back)
        for own in [press("C"), press("V"), press("A"), press("Z"), press("J"), press("K"), press("B"), press("L", alt: true)] {
            XCTAssertNil(BrowserPanelCommand.of(own, inPage: true), "\(own)")
        }
        XCTAssertTrue(BrowserPanelCommand.staysInPage(press("B")))
        XCTAssertFalse(BrowserPanelCommand.staysInPage(press("K")))
    }

    func testKeysBesideThePageLeaveTheWindowItsOwn() {
        func press(_ key: Int32, control: Bool = true) -> TerminalKeys.Press { TerminalKeys.Press(key: key, control: control) }
        XCTAssertEqual(BrowserPanelCommand.of(press(0x54), inPage: false), .newTab)
        XCTAssertEqual(BrowserPanelCommand.of(press(0x74, control: false), inPage: false), .reload)
        XCTAssertNil(BrowserPanelCommand.of(press(0x34), inPage: false))
        XCTAssertNil(BrowserPanelCommand.of(press(0x09), inPage: false))
        XCTAssertNil(BrowserPanelCommand.of(press(0x30), inPage: false))
    }

    func testAnotherAppIsNamedAsWindowsNamesIt() {
        let apps = WindowsExternalApps()
        XCTAssertNotNil(apps.appName(for: URL(string: "https://example.com")!))
        XCTAssertNil(apps.appName(for: URL(string: "yardlet-no-such-scheme:a")!))
        XCTAssertNil(apps.appName(for: URL(string: "\(WindowsLinkProtocol.scheme)://pair")!))
    }
}
