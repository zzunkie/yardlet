import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

final class WindowsEmbeddedPageTests: XCTestCase {
    private var folder = URL(filePath: "/")

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "pages-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder.appending(path: "work/out"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appending(path: "home"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func allowed(_ file: String) throws -> String {
        let work = folder.appending(path: "work", directoryHint: .isDirectory)
        return try CodexVisualizationPage.allowedFile(file, workspace: work, home: folder.appending(path: "home")).nativePath
    }

    func testAVisualizationIsReadFromTheTasksFolderOnly() throws {
        let work = folder.appending(path: "work").nativePath, chart = work + "\\out\\chart.html"
        for written in ["out/chart.html", "out\\chart.html", chart, chart.replacingOccurrences(of: "\\", with: "/"),
                        work + "\\x\\..\\out\\chart.html"] {
            XCTAssertEqual(try allowed(written), chart, written)
        }
        for written in ["..\\chart.html", "../work2/chart.html", folder.nativePath + "\\chart.html", "out\\chart.txt", "",
                        "\\\\server\\share\\chart.html", "//server/share/chart.html", "\\\\.\\pipe\\chart.html", "~\\chart.html"] {
            XCTAssertThrowsError(try allowed(written), written)
        }
    }

    func testAVisualizationIsReadFromCodexsOwnFolder() throws {
        let codex = folder.appending(path: "codex", directoryHint: .isDirectory)
        let file = codex.nativePath + "\\visualizations\\2026\\12\\24\\thread\\chart.html"
        XCTAssertThrowsError(try allowed(file))
        try FileManager.default.createDirectory(at: codex.appending(path: "sessions"), withIntermediateDirectories: true)
        XCTAssertEqual(try allowed(file), file)
        XCTAssertThrowsError(try allowed(codex.nativePath + "\\visualizations\\2026\\12\\day\\thread\\chart.html"))
    }

    func testAVisualizationWithoutATitleIsNamedByItsFile() {
        XCTAssertEqual(CodexVisualization.title(nil, file: "C:\\work\\out\\sales by month.html"), "sales by month")
        XCTAssertEqual(CodexVisualization.title(" ", file: "out/flow.html"), "flow")
        XCTAssertEqual(CodexVisualization.title("Flow", file: "out/flow.html"), "Flow")
    }

    func testOnlyThePairOfPagesIsAnswered() throws {
        let pages = MCPAppPages(scheme: "https", domain: ".invalid", html: "<p>hello</p>", policy: "default-src 'none'",
                                script: "go()")
        let other = MCPAppPages(scheme: "https", domain: ".invalid", html: "", policy: "")
        let outer = try XCTUnwrap(pages.answer(to: pages.outerURL)), view = try XCTUnwrap(pages.answer(to: pages.viewURL))
        XCTAssertEqual(String(decoding: view.body, as: UTF8.self), "<p>hello</p>")
        XCTAssertEqual(view.headers["Content-Security-Policy"], "default-src 'none'")
        let document = String(decoding: outer.body, as: UTF8.self), policy = try XCTUnwrap(outer.headers["Content-Security-Policy"])
        XCTAssertTrue(document.contains("src=\"\(pages.viewURL.absoluteString)\""))
        XCTAssertTrue(document.contains("sandbox=\"allow-scripts allow-same-origin\""))
        XCTAssertFalse(document.contains("hello"))
        XCTAssertTrue(policy.contains("frame-src https://\(try XCTUnwrap(pages.viewURL.host));"))
        XCTAssertFalse(policy.contains("script-src 'unsafe-inline'"))
        XCTAssertNotEqual(pages.outerURL.host, pages.viewURL.host)
        for url in [other.outerURL, other.viewURL, pages.viewURL.appending(path: "a.js"), URL(string: "https://example.com/")!,
                    URL(string: "http://\(try XCTUnwrap(pages.viewURL.host))/")!] {
            XCTAssertNil(pages.answer(to: url), url.absoluteString)
        }
        XCTAssertNil(pages.answer(to: nil))
    }

    func testAPageThatKeepsChangingItsHeightIsFollowedMoreAndMoreSlowly() {
        var heights = EmbeddedPageHeights(), now = ContinuousClock.now
        XCTAssertEqual(heights.wait(at: now), .zero)
        heights.changed(at: now)
        XCTAssertEqual(heights.wait(at: now), .milliseconds(33))
        XCTAssertEqual(heights.wait(at: now + .milliseconds(20)), .milliseconds(13))
        XCTAssertEqual(heights.wait(at: now + .milliseconds(40)), .zero)
        for _ in 0..<20 {
            now += .milliseconds(33)
            heights.changed(at: now)
        }
        XCTAssertEqual(heights.wait(at: now), .milliseconds(250))
        for _ in 0..<20 {
            now += .milliseconds(250)
            heights.changed(at: now)
        }
        XCTAssertEqual(heights.wait(at: now), .seconds(1))
        now += .seconds(1)
        heights.changed(at: now)
        XCTAssertEqual(heights.wait(at: now), .seconds(1), "Slowing it down does not count as calm")
        now += EmbeddedPageHeights.calm
        XCTAssertEqual(heights.wait(at: now), .zero)
        heights.changed(at: now)
        XCTAssertEqual(heights.wait(at: now), .milliseconds(33))
    }

    func testALinkToThePageItselfIsNoPageOfTheWeb() throws {
        let pages = MCPAppPages(scheme: "https", domain: EmbeddedPage.domain, html: "", policy: "")
        for url in [pages.viewURL, pages.outerURL, try XCTUnwrap(URL(string: "#part", relativeTo: pages.viewURL)).absoluteURL,
                    pages.viewURL.appending(path: "next.html"), URL(string: "file:///C:/a.html")!, URL(string: "https:")!] {
            XCTAssertFalse(EmbeddedPage.isOutside(url), url.absoluteString)
        }
        for address in ["https://example.com/a#part", "HTTP://EXAMPLE.COM", "https://invalid.example.com/"] {
            XCTAssertTrue(EmbeddedPage.isOutside(try XCTUnwrap(URL(string: address))), address)
        }
    }

    @MainActor
    private final class Heard {
        var links: [String] = []
        var drafts: [String] = []
        var states: [String] = []
        var heights: [Double] = []
        var answers: [ToolJSON] = []
        var isPressed = false
    }

    @MainActor
    func testAConnectorsViewOpensALinkOnlyAfterAPress() {
        let heard = Heard()
        let host = MCPAppBridge.Host(tool: nil, arguments: .object([:]), result: .object([:]), version: "1",
                                     callTool: { _, _ in .object([:]) }, readResource: { _ in .object([:]) },
                                     openLink: { heard.links.append($0.absoluteString) }, mayOpenLink: { heard.isPressed })
        let bridge = MCPAppBridge(host: host, context: MCPAppHostContext(isDark: false)) { heard.answers.append($0) }
        bridge.receive(#"{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{}}"#)
        let link = #"{"jsonrpc":"2.0","id":2,"method":"ui/open-link","params":{"url":"https://example.com/a"}}"#
        bridge.receive(link)
        XCTAssertEqual(heard.links, [])
        XCTAssertNotNil(heard.answers.last?["error"])
        heard.isPressed = true
        bridge.receive(link)
        XCTAssertEqual(heard.links, ["https://example.com/a"])
        XCTAssertNotNil(heard.answers.last?["result"])
    }

    @MainActor
    func testAVisualizationsMessagesAreCheckedBeforeTheyCount() {
        let heard = Heard()
        let bridge = CodexVisualizationBridge(openLink: { heard.links.append($0.absoluteString) },
                                              followUp: { heard.drafts.append($0) }, saveState: { heard.states.append($0) })
        bridge.onHeight = { heard.heights.append($0) }
        for message in [#"{"type":"height","height":-1}"#, #"{"type":"height","height":"120"}"#, "not a message"] {
            bridge.receive(message)
        }
        XCTAssertEqual(bridge.phase, .loading)
        bridge.receive(#"{"type":"height","height":120}"#)
        XCTAssertEqual(bridge.phase, .live)
        XCTAssertEqual(heard.heights, [120])
        for address in ["file:///C:/Windows/win.ini", "yardlet://task/1", "https://example.com/a", "https://example.com/b"] {
            bridge.receive("{\"type\":\"open-external\",\"href\":\"\(address)\"}")
        }
        XCTAssertEqual(heard.links, ["https://example.com/a"], "Only a page of the web, and one a second")
        let long = String(repeating: "a", count: CodexVisualizationPage.maximumStateLength + 1)
        for text in ["  ", "  Draw it again ", long] { bridge.receive("{\"type\":\"follow-up\",\"prompt\":\"\(text)\"}") }
        XCTAssertEqual(heard.drafts, ["Draw it again"])
        for state in ["[1]", "not json", #"{\"a\":1}"#, #"{\"a\":\""# + long + #"\"}"#] {
            bridge.receive("{\"type\":\"widget-state-write\",\"id\":1,\"state\":\"\(state)\"}")
        }
        XCTAssertEqual(heard.states, [#"{"a":1}"#])
    }
}
