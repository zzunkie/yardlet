import XCTest
@testable import NativeHarnessClient

final class HomeTabTurnTests: XCTestCase {
    func testTabGoesFromTheBoxToTheListsAndBackAndThenOnToItsButtons() {
        var turn = HomeTabTurn()
        turn.boxTookKeyboard(byTab: false)
        XCTAssertTrue(turn.goesToLists)
        turn.enteredLists()
        XCTAssertTrue(turn.isInLists)
        turn.returnsToBox()
        XCTAssertFalse(turn.isInLists)
        turn.boxTookKeyboard(byTab: false)
        XCTAssertFalse(turn.goesToLists, "nobody is caught between the box and the lists")
    }

    func testABoxThatTookNoKeyboardLeavesNothingBehind() {
        var turn = HomeTabTurn()
        turn.enteredLists()
        turn.returnsToBox()
        turn.boxRefused()
        turn.boxTookKeyboard(byTab: false)
        XCTAssertTrue(turn.goesToLists)
    }

    func testWhoeverWalksWithTabKeepsTheOrderUntilTheyType() {
        var turn = HomeTabTurn()
        turn.boxTookKeyboard(byTab: true)
        XCTAssertFalse(turn.goesToLists)
        turn.typed()
        XCTAssertTrue(turn.goesToLists)
    }

    func testListsThatWereNotEnteredFromTheBoxKeepTheirTabOrder() {
        var turn = HomeTabTurn()
        XCTAssertFalse(turn.isInLists)
        turn.enteredLists()
        turn.leftLists()
        XCTAssertFalse(turn.isInLists)
        turn.boxTookKeyboard(byTab: false)
        XCTAssertTrue(turn.goesToLists)
    }
}
