import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsComposerFooterTests: XCTestCase {
    func testTheLastChipGoesDownToTheModelAndTheSendButton() {
        let rows = ComposerFooter.rows(of: [90, 140, 80], actions: 120, in: 260)
        XCTAssertEqual(rows, ComposerFooter.Rows(chips: [0..<2, 2..<3], actionsShareLast: true))
    }

    func testChipsStayTogetherAboveActionsThatDontFitBesideThem() {
        let rows = ComposerFooter.rows(of: [100, 100], actions: 150, in: 240)
        XCTAssertEqual(rows, ComposerFooter.Rows(chips: [0..<2], actionsShareLast: false))
    }

    func testOneRowIsEnoughWhereEverythingFits() {
        XCTAssertEqual(ComposerFooter.rows(of: [100], actions: 150, in: 300),
                       ComposerFooter.Rows(chips: [0..<1], actionsShareLast: true))
        XCTAssertEqual(ComposerFooter.rows(of: [], actions: 150, in: 300),
                       ComposerFooter.Rows(chips: [], actionsShareLast: true))
    }

    func testAChipWiderThanTheBoxGetsARowOfItsOwn() {
        let rows = ComposerFooter.rows(of: [60, 400, 60], actions: 120, in: 260)
        XCTAssertEqual(rows, ComposerFooter.Rows(chips: [0..<1, 1..<2, 2..<3], actionsShareLast: true))
    }

    func testTheModelsNameIsShortenedOnlyWhileHalfTheActionsFit() {
        XCTAssertTrue(ComposerFooter.shortensModel(actions: 200, room: 100))
        XCTAssertFalse(ComposerFooter.shortensModel(actions: 200, room: 99))
    }
}
