import XCTest
@testable import NativeHarnessClient

final class WindowsServedBrowserTests: XCTestCase {
    func testAPagesFieldIsReadOnlyFromTheKindsYardletKnows() throws {
        let password = try XCTUnwrap(WebPageWatch.field(#"{"kind":2,"moved":true}"#))
        XCTAssertEqual(BrowserEditableField(rawValue: password.kind), .password)
        XCTAssertTrue(password.moved)
        let none = try XCTUnwrap(WebPageWatch.field(#"{"kind":0}"#))
        XCTAssertEqual(none.kind, 0)
        XCTAssertFalse(none.moved)
        for payload in ["", "2", #"{"moved":true}"#, #"{"kind":99,"moved":true}"#, #"{"kind":-1}"#, #"{"kind":"2"}"#] {
            XCTAssertNil(WebPageWatch.field(payload), payload)
        }
    }

    func testAFrameThatLostTheKeyboardDoesNotHideTheFieldOfAnother() {
        let page: Int64 = 3, embedded: Int64 = 7
        XCTAssertTrue(WebPageWatch.counts((2, true), from: page, after: embedded))
        XCTAssertFalse(WebPageWatch.counts((0, false), from: embedded, after: page))
        XCTAssertTrue(WebPageWatch.counts((0, false), from: page, after: page))
        XCTAssertTrue(WebPageWatch.counts((0, true), from: page, after: embedded))
        XCTAssertTrue(WebPageWatch.counts((0, false), from: page, after: nil))
    }

    func testEveryFrameOfAPageIsWatched() throws {
        let tree = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
            {"frame": {"id": "top"}, "childFrames": [{"frame": {"id": "a"}, "childFrames": [{"frame": {"id": "b"}}]}, {"frame": {"id": "c"}}]}
            """#.utf8))
        XCTAssertEqual(WebPageWatch.frames(tree), ["top", "a", "b", "c"])
    }
}
