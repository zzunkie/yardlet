import XCTest
@testable import NativeHarnessClient

final class WindowsChildReadingTests: XCTestCase {
    private let start = ContinuousClock.now

    func testChangesWhileASubagentIsReadAreReadOnceAfterwards() {
        var turns = ChildReadingTurns()
        XCTAssertEqual(turns.ask(at: start), .start)
        XCTAssertEqual(turns.ask(at: start + .milliseconds(200)), .wait)
        XCTAssertEqual(turns.ask(at: start + .milliseconds(400)), .wait)
        XCTAssertTrue(turns.finish())
        XCTAssertEqual(turns.ask(at: start + .milliseconds(600)), .start)
        XCTAssertFalse(turns.finish())
    }

    func testAReadingThatDoesNotAnswerGivesWay() {
        var turns = ChildReadingTurns()
        XCTAssertEqual(turns.ask(at: start), .start)
        XCTAssertEqual(turns.ask(at: start + .seconds(1)), .wait)
        XCTAssertEqual(turns.ask(at: start + ChildReadingTurns.patience), .startOver)
        XCTAssertEqual(turns.ask(at: start + ChildReadingTurns.patience + .seconds(1)), .wait)
        XCTAssertEqual(turns.ask(at: start + ChildReadingTurns.patience + .seconds(2), byHand: true), .startOver)
        XCTAssertFalse(turns.finish())
    }
}
