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

    /// A page whose height never stays put is pictured as it is at the limit.
    func testAPageThatKeepsGrowingIsPicturedAtTheLimit() async throws {
        let code = """
        <div id="bar" style="height:100px;background:#3b82f6"></div>
        <script>
        let height = 100;
        setInterval(() => { height = 100 + (height + 7) % 60; document.getElementById("bar").style.height = height + "px"; }, 50);
        </script>
        """
        let drawn = await WidgetSnapshotRenderer(timeLimit: .milliseconds(800)).render(code, isDark: false)
        let render = try XCTUnwrap(drawn)
        XCTAssertGreaterThanOrEqual(render.height, 100)
        XCTAssertNotNil(render.jpeg)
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
