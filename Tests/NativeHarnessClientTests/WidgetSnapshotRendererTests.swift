import AppKit
import WebKit
import XCTest
@testable import NativeHarnessClient
@testable import YardletAgentTools

/// A `show_widget` view drawn off screen for the model, in the conversation's sandbox (`WidgetSnapshotRenderer`).
@MainActor
final class WidgetSnapshotRendererTests: XCTestCase {
    func testAViewIsPicturedWithItsSizeAndTheme() async throws {
        let code = """
        <div style="height:240px;display:grid;place-items:center;background:var(--y-surface)">
          <svg width="160" height="120" viewBox="0 0 160 120"><rect x="10" y="10" width="140" height="100" rx="12"
            fill="#3b82f6"/></svg>
        </div>
        """
        for isDark in [false, true] {
            let drawn = await WidgetSnapshotRenderer().render(code, isDark: isDark)
            let render = try XCTUnwrap(drawn)
            XCTAssertEqual(render.width, Int(WidgetSnapshotRenderer.width))
            XCTAssertEqual(render.height, 240, "The page's own height")
            XCTAssertEqual(render.isDark, isDark)
            XCTAssertEqual(render.errors, [])
            let jpeg = try XCTUnwrap(render.jpeg)
            try jpeg.write(to: try WindowlessRender.directory("chat-media-qa").appending(path: "widget-snapshot-\(isDark ? "dark" : "light").jpg"))
            XCTAssertLessThanOrEqual(jpeg.count, WidgetSnapshotRenderer.maximumImageBytes)
            XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8], "A JPEG")
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: jpeg))
            XCTAssertEqual(CGFloat(bitmap.pixelsWide) / CGFloat(bitmap.pixelsHigh), WidgetSnapshotRenderer.width / 240,
                           accuracy: 0.02)
            // The middle of the picture is the blue rectangle the page drew, not an empty page.
            let middle = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?
                .usingColorSpace(.sRGB))
            XCTAssertGreaterThan(middle.blueComponent, 0.8, "\(middle)")
            XCTAssertLessThan(middle.redComponent, 0.4, "\(middle)")

            let result = WidgetToolCatalog.result(rendered: render)
            XCTAssertTrue(result.text.contains(WidgetToolCatalog.resultSignature), result.text)
            XCTAssertTrue(result.text.contains("\(render.width) × 240 pt in the \(isDark ? "dark" : "light") theme"),
                          result.text)
            XCTAssertTrue(result.content.contains(.image(data: jpeg.base64EncodedString(), mimeType: "image/jpeg")))
        }
    }

    func testAViewsScriptErrorsAreTold() async throws {
        let code = """
        <p>Broken chart</p>
        <script>
        console.error("chart data missing", { rows: 0 });
        Promise.reject(new TypeError("no rows"));
        drawChart();
        </script>
        """
        let drawn = await WidgetSnapshotRenderer().render(code, isDark: false)
        let render = try XCTUnwrap(drawn)
        XCTAssertTrue(render.errors.contains { $0.contains("console.error: chart data missing {\"rows\":0}") }, "\(render.errors)")
        XCTAssertTrue(render.errors.contains { $0.contains("ReferenceError") && $0.contains("drawChart") }, "\(render.errors)")
        XCTAssertTrue(render.errors.contains { $0.contains("Unhandled promise rejection: TypeError: no rows") }, "\(render.errors)")
        XCTAssertNotNil(render.jpeg, "A broken page is still pictured")
        let text = WidgetToolCatalog.result(rendered: render).text
        XCTAssertTrue(text.contains("drawChart"), text)
    }

    /// A page that keeps changing is pictured, at the latest as it is at the limit.
    func testAPageThatKeepsChangingIsPictured() async throws {
        let code = """
        <div id="bar" style="height:100px;background:#3b82f6"></div>
        <script>
        let height = 100;
        setInterval(() => { height = 100 + (height + 7) % 60; document.getElementById("bar").style.height = height + "px"; }, 50);
        </script>
        """
        let drawn = await WidgetSnapshotRenderer(timeLimit: .milliseconds(1_500)).render(code, isDark: false)
        let render = try XCTUnwrap(drawn)
        XCTAssertGreaterThanOrEqual(render.height, 100)
        XCTAssertNotNil(render.jpeg)
    }

    /// A page taller than the conversation shows is pictured at the shown height and said to be clipped; a page that
    /// reports a made-up height cannot overflow it.
    func testATallPageIsClippedAndAMadeUpHeightIsBounded() async throws {
        let tall = await WidgetSnapshotRenderer().render("<div style=\"height:1500px;background:#3b82f6\"></div>",
                                                         isDark: false)
        let render = try XCTUnwrap(tall)
        XCTAssertEqual(render.height, 1_500)
        let bitmap = try XCTUnwrap(render.jpeg.flatMap(NSBitmapImageRep.init(data:)))
        XCTAssertEqual(CGFloat(bitmap.pixelsWide) / CGFloat(bitmap.pixelsHigh),
                       WidgetSnapshotRenderer.width / WidgetSnapshotRenderer.maximumHeight, accuracy: 0.02)
        XCTAssertTrue(WidgetToolCatalog.result(rendered: render).text.contains("taller than the 1200 pt"))

        // The page rewrites what its bridge posts, as any script in it could.
        let forged = """
        <p>Forged</p>
        <script>
        const post = MessagePort.prototype.postMessage;
        MessagePort.prototype.postMessage = function (message, ...rest) {
          if (message && message.type === "height") { message = { type: "height", height: 1e20 }; }
          return post.call(this, message, ...rest);
        };
        </script>
        """
        let drawn = await WidgetSnapshotRenderer().render(forged, isDark: false)
        let bounded = try XCTUnwrap(drawn)
        XCTAssertEqual(bounded.height, Int(WidgetSnapshotRenderer.maximumReportedHeight))
    }

    /// A load the view's policy blocks is told as an error.
    func testABlockedLoadIsTold() async throws {
        let drawn = await WidgetSnapshotRenderer().render(
            "<p>Logo</p><img src=\"https://example.com/logo.png\" alt=\"\">", isDark: false)
        let render = try XCTUnwrap(drawn)
        XCTAssertTrue(render.errors.contains { $0.contains("Blocked by the view's policy (img-src)")
            && $0.contains("example.com") }, "\(render.errors)")
    }

    /// A cancelled drawing ends at once and leaves nothing.
    func testACancelledDrawingEndsAtOnceAndLeavesNothing() async throws {
        let renderer = WidgetSnapshotRenderer(timeLimit: .seconds(60))
        let drawing = Task { await renderer.render("<p>Busy</p><script>while (true) {}</script>", isDark: false) }
        try await waitUntil { renderer.webView != nil }
        weak var webView = renderer.webView
        let start = ContinuousClock.now
        drawing.cancel()
        let render = await drawing.value
        XCTAssertNil(render)
        XCTAssertLessThan(ContinuousClock.now - start, .seconds(10), "Cancelling does not wait for the limit")
        XCTAssertNil(renderer.webView)
        try await waitUntil(message: "The web view is released") { webView == nil }
    }

    /// A page that hangs ends at the limit, with the web view and its window gone, and the answer falls back
    /// to words.
    func testAPageThatHangsEndsAtTheLimitAndLeavesNothing() async throws {
        let renderer = WidgetSnapshotRenderer(timeLimit: .milliseconds(800))
        let drawing = Task { await renderer.render("<p>Busy</p><script>while (true) {}</script>", isDark: false) }
        try await waitUntil { renderer.webView != nil }
        weak var webView = renderer.webView
        let render = await drawing.value
        XCTAssertNil(render)
        XCTAssertNil(renderer.webView)
        try await waitUntil(message: "The web view is released") { webView == nil }
        let fallback = WidgetToolCatalog.result(rendered: nil)
        XCTAssertFalse(fallback.isError)
        XCTAssertTrue(fallback.text.hasPrefix(WidgetToolCatalog.result), fallback.text)
        XCTAssertEqual(fallback.content.count, 1)
    }
}
