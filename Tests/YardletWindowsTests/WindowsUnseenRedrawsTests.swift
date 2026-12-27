import XCTest
@testable import NativeHarnessClient

final class WindowsUnseenRedrawsTests: XCTestCase {
    func testManyChangesWhileHiddenAreDrawnOnceWhenShown() {
        var unseen = UnseenRedraws()
        XCTAssertTrue(unseen.mayDraw())
        XCTAssertFalse(unseen.setPaused(true))
        for _ in 0..<3 { XCTAssertFalse(unseen.mayDraw()) }
        XCTAssertFalse(unseen.setPaused(true))
        XCTAssertTrue(unseen.setPaused(false))
        XCTAssertTrue(unseen.mayDraw())
        XCTAssertFalse(unseen.setPaused(false))
    }

    func testAWindowThatMissedNothingIsNotDrawnAgain() {
        var unseen = UnseenRedraws()
        XCTAssertFalse(unseen.setPaused(true))
        XCTAssertFalse(unseen.setPaused(false))
    }
}
