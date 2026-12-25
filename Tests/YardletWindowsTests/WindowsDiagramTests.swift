import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDiagramTests: XCTestCase {
    private final class Renderer: MermaidRendering {
        var drawn: [String] = []
        var tornDown = 0
        var isBusy = false
        var delay: Duration = .milliseconds(20)
        var holds = false
        var failure: MermaidDiagrams.Result?

        func draw(_ key: MermaidDiagrams.Key) async -> MermaidDiagrams.Result {
            XCTAssertFalse(isBusy, "one diagram at a time")
            isBusy = true
            drawn.append(key.source)
            try? await Task.sleep(for: delay)
            while holds { try? await Task.sleep(for: .milliseconds(5)) }
            isBusy = false
            if let failure { return failure }
            guard key.source != "broken" else { return .failed }
            return .diagram(MermaidDiagram(png: Data(count: 100), size: CGSize(width: 10, height: 5)))
        }

        func tearDown() { tornDown += 1 }
    }

    private func key(_ source: String, isDark: Bool = false) -> MermaidDiagrams.Key {
        MermaidDiagrams.Key(source: source, isDark: isDark)
    }

    private func isDiagram(_ result: MermaidDiagrams.Result?) -> Bool {
        if case .diagram? = result { true } else { false }
    }

    func testADiagramIsDrawnOnceForItsSourceAndAppearance() async {
        let renderer = Renderer()
        let diagrams = MermaidDiagrams { renderer }
        let (a, dark, broken) = (key("a"), key("a", isDark: true), key("broken"))
        async let first = diagrams.result(for: a)
        async let second = diagrams.result(for: a)
        async let third = diagrams.result(for: dark)
        async let fourth = diagrams.result(for: broken)
        let results = await [first, second, third, fourth]
        XCTAssertEqual(results.map { isDiagram($0) }, [true, true, true, false])
        XCTAssertEqual(renderer.drawn.sorted(), ["a", "a", "broken"])
        XCTAssertNotNil(diagrams.cached(broken))
        _ = await diagrams.result(for: broken)
        XCTAssertEqual(diagrams.renderCount, 3)
    }

    func testADiagramNobodyWaitsForIsNotDrawn() async {
        let renderer = Renderer()
        renderer.holds = true
        let diagrams = MermaidDiagrams { renderer }
        let (shown, passed) = (key("shown"), key("passed"))
        async let first = diagrams.result(for: shown)
        while renderer.drawn.isEmpty { await Task.yield() }
        let leaving = Task { await diagrams.result(for: passed) }
        await Task.yield()
        leaving.cancel()
        let left = await leaving.value
        renderer.holds = false
        let kept = await first
        XCTAssertTrue(isDiagram(kept))
        XCTAssertNil(left)
        XCTAssertEqual(renderer.drawn, ["shown"])
    }

    func testTheRendererGoesWhenItIsStuckAndWhenItIsIdle() async throws {
        let renderer = Renderer()
        renderer.delay = .seconds(30)
        let limits = MermaidDiagrams.Limits(render: .milliseconds(50), idle: .milliseconds(50))
        let diagrams = MermaidDiagrams(limits: limits) { renderer }
        let stuck = await diagrams.result(for: key("stuck"))
        XCTAssertFalse(isDiagram(stuck))
        XCTAssertEqual(renderer.tornDown, 1)
        for _ in 0..<1_500 where renderer.tornDown < 2 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(renderer.tornDown, 2)
        let long = await diagrams.result(for: key(String(repeating: "a", count: 50_001)))
        XCTAssertFalse(isDiagram(long))
        XCTAssertEqual(renderer.drawn, ["stuck"])
    }

    func testADrawingThatDidNotEndIsTriedOnceMore() async {
        let renderer = Renderer()
        renderer.delay = .seconds(30)
        let diagrams = MermaidDiagrams(limits: MermaidDiagrams.Limits(render: .seconds(1))) { renderer }
        let (stuck, slow) = (key("stuck"), key("slow"))
        for _ in 1...2 {
            XCTAssertNil(diagrams.cached(stuck))
            let result = await diagrams.result(for: stuck)
            XCTAssertFalse(isDiagram(result))
            renderer.isBusy = false
        }
        XCTAssertNotNil(diagrams.cached(stuck))
        _ = await diagrams.result(for: stuck)
        _ = await diagrams.result(for: slow)
        XCTAssertEqual(renderer.drawn, ["stuck", "stuck", "slow"])
        renderer.isBusy = false
        renderer.delay = .zero
        let drawn = await diagrams.result(for: slow)
        XCTAssertTrue(isDiagram(drawn))
        XCTAssertTrue(isDiagram(diagrams.cached(slow)))
    }

    func testADiagramIsAskedForAgainWhenThereWasNoPage() async {
        let renderer = Renderer()
        let diagrams = MermaidDiagrams { renderer }
        renderer.failure = .unavailable
        for _ in 1...3 { _ = await diagrams.result(for: key("a")) }
        XCTAssertEqual(renderer.drawn, ["a", "a", "a"])
        XCTAssertNil(diagrams.cached(key("a")))
        renderer.failure = nil
        let drawn = await diagrams.result(for: key("a"))
        XCTAssertTrue(isDiagram(drawn))
        _ = await diagrams.result(for: key("a"))
        XCTAssertEqual(diagrams.renderCount, 4)
    }

    func testAPictureIsTwiceItsSizeUntilItWouldHoldTooManyPixels() throws {
        let small = try XCTUnwrap(MermaidPage.Measured(["width": 479.5, "height": 181.4, "scale": 2]))
        XCTAssertEqual(small.size, CGSize(width: 480, height: 182))
        XCTAssertEqual(small.pictureScale(longestSide: 16_000), 2)
        let large = try XCTUnwrap(MermaidPage.Measured(["width": 8_000, "height": 8_000]))
        XCTAssertEqual(large.pictureScale(), 0.5)
        let long = try XCTUnwrap(MermaidPage.Measured(["width": 100, "height": 32_000]))
        XCTAssertEqual(long.pictureScale(longestSide: 16_000), 0.5)
        XCTAssertNil(MermaidPage.Measured(["error": "Parse error"]))
        XCTAssertNil(MermaidPage.Measured(["width": 0, "height": 10]))
    }

    func testTheAppCarriesMermaidAndItsPageFetchesNothing() async throws {
        let read = await MermaidPage.script()
        let script = try XCTUnwrap(read)
        XCTAssertEqual(script.utf8.count { $0 != 0x0D }, 3_572_661)
        XCTAssertTrue(MermaidPage.document(statesPolicy: true).contains("content=\"default-src 'none'; script-src 'none'"))
        XCTAssertFalse(MermaidPage.document().contains("Content-Security-Policy"))
    }

    func testFindSaysWhichBlockHoldsItsMatch() {
        let key = ConversationFindSegmentKey.block([2])
        XCTAssertTrue(FindableTexts.isHere(key, query: "A", active: ConversationFindLocation(key: key, occurrence: 0)))
        XCTAssertFalse(FindableTexts.isHere(key, query: nil, active: ConversationFindLocation(key: key, occurrence: 0)))
        XCTAssertFalse(FindableTexts.isHere(key, query: "A", active: ConversationFindLocation(key: .block([1]), occurrence: 0)))
        XCTAssertFalse(FindableTexts.isHere(key, query: "A", active: nil))
    }
}
