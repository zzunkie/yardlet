import XCTest
@testable import NativeHarnessClient

final class WindowsPageScrollTests: XCTestCase {
    func testAPageHandsOverItsWheelAndKeys() {
        XCTAssertEqual(PageScroll(message: "w-120.5"), .by(-120.5))
        XCTAssertEqual(PageScroll(message: "w90000"), .by(2_000))
        XCTAssertEqual(PageScroll(message: "kPageDown"), .key(.pageDown))
        XCTAssertEqual(PageScroll(message: "kHome"), .key(.home))
        for text in ["", "w", "wnan", "winf", "kEnter", "k", "h120", "1{}"] { XCTAssertNil(PageScroll(message: text), text) }
    }

    func testEachKeyScrollsAsItDoesInAList() {
        func target(_ key: PageScroll.Key, from start: Double = 1_000) -> Double {
            PageScroll.key(key).target(from: start, viewport: 600, end: 3_000)
        }
        XCTAssertEqual([PageScroll.Key.up, .down, .pageUp, .pageDown, .home, .end].map { target($0) }, [960, 1_040, 440, 1_560, 0, 3_000])
        XCTAssertEqual(target(.pageUp, from: 100), 0)
        XCTAssertEqual(target(.pageDown, from: 2_900), 3_000)
        XCTAssertEqual(PageScroll.by(-50).target(from: 20, viewport: 600, end: 3_000), 0)
        XCTAssertEqual(PageScroll.key(.end).target(from: 0, viewport: 600, end: 0), 0, "a list that fits stays")
        XCTAssertEqual(PageScroll.key(.pageDown).target(from: 0, viewport: 20, end: 3_000), 40)
    }

    @MainActor
    func testOnlyTheScriptOfAFrameAsksItsParent() {
        XCTAssertTrue(EmbeddedPageScript.scrolling.contains("window.parent.postMessage({ yardletScroll: text }, '*')"))
        XCTAssertFalse(MailPageScript.page.contains("window.parent"))
    }
}
