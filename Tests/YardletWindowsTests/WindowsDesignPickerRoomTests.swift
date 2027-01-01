import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsDesignPickerRoomTests: XCTestCase {
    private typealias Map = WindowsDesignPickerMap

    private func room(_ width: Double = 1400, _ height: Double = 900, chip: ClosedRange<Double> = 820...848,
                      scale: Double = 1, text: Double = 1, hasHarnesses: Bool = true) -> WindowsDesignPickerRoom {
        WindowsDesignPickerRoom(window: CGSize(width: width, height: height), chip: chip, scale: scale, text: text,
                                hasHarnesses: hasHarnesses)
    }

    func testThePickerIsAsWideAsOnTheMacWhereThereIsRoom() {
        let roomy = room()
        XCTAssertEqual(roomy.width, 640)
        XCTAssertEqual(roomy.harnessWidth, 222)
        XCTAssertFalse(roomy.isFolded)
        XCTAssertEqual(roomy.middle(hasRecents: true, hasFoot: true), 320)
    }

    func testANarrowWindowOrLargeTextFoldsTheColumns() {
        XCTAssertFalse(room(760).isFolded)
        XCTAssertTrue(room(759).isFolded)
        XCTAssertTrue(room(1000, scale: 1.5).isFolded)
        XCTAssertTrue(room(text: 1.85).isFolded)
        XCTAssertFalse(room(500, text: 1.85, hasHarnesses: false).isFolded, "a task has one column as it is")
    }

    func testThePickerNeverPassesTheEdgeOfItsWindow() {
        for width in [320.0, 500, 700, 760, 1000, 3000] {
            for scale in [0.8, 1, 1.25, 1.5, 2] {
                for text in [1, 1.2, 1.42, 1.85] {
                    for hasHarnesses in [true, false] {
                        let shown = room(width, 600, chip: 540...568, scale: scale, text: text, hasHarnesses: hasHarnesses)
                        XCTAssertLessThanOrEqual(shown.width * scale, width - 2 * WindowsDesignPickerRoom.margin)
                        XCTAssertLessThanOrEqual(shown.width * scale, WindowsDesignPickerRoom.widestPresenter)
                        XCTAssertLessThanOrEqual(shown.height * scale, 600 - 2 * WindowsDesignPickerRoom.margin)
                    }
                }
            }
        }
    }

    func testThePickerStaysBesideItsChipWhereThatSideIsHighEnough() {
        XCTAssertEqual(room(1400, 700, chip: 500...528).height, 476)
        XCTAssertEqual(room(1400, 700, chip: 100...128).height, 548)
        XCTAssertEqual(room(1400, 500, chip: 250...278).height, 476, "over the chip rather than cut")
        XCTAssertEqual(room(1400, 2000, chip: 1900...1928).height, WindowsDesignPickerRoom.tallestPresenter)
    }

    func testAWideFlyoutGrowsWithTheInterfaceOnlyWhereItSaysSo() {
        XCTAssertEqual(ScaledLength.flyoutScale(1.5, width: 640), 1)
        XCTAssertEqual(ScaledLength.flyoutScale(1.5, width: 640, widest: 1376), 1.5)
        XCTAssertEqual(ScaledLength.flyoutScale(1.5, width: 640, widest: 800), 1.25)
    }

    func testTheArrowsGoThroughAListAndBetweenTheColumns() {
        let map = Map(recents: 3, harnesses: 4, models: 5, chosenHarness: 2, chosenModel: 3)
        XCTAssertEqual(map.start, .model(3))
        XCTAssertEqual(map.step(.down, from: .model(3)), .to(.model(4)))
        XCTAssertNil(map.step(.down, from: .model(4)))
        XCTAssertEqual(map.step(.home, from: .model(4)), .to(.model(0)))
        XCTAssertEqual(map.step(.end, from: .harness(0)), .to(.harness(3)))
        XCTAssertEqual(map.step(.left, from: .model(1)), .to(.harness(2)))
        XCTAssertNil(map.step(.right, from: .model(1)))
        XCTAssertEqual(map.step(.right, from: .harness(0)), .to(.model(3)))
        XCTAssertEqual(map.step(.up, from: .model(0)), .to(.recent(0)))
        XCTAssertEqual(map.step(.right, from: .recent(0)), .to(.recent(1)))
        XCTAssertNil(map.step(.right, from: .recent(2)))
        XCTAssertEqual(map.step(.down, from: .recent(2)), .to(.model(3)))
    }

    func testFoldedColumnsAreOneWayDown() {
        let map = Map(recents: 2, harnesses: 3, models: 2, showsSearch: true, isFolded: true)
        XCTAssertEqual(map.step(.down, from: .recent(1)), .to(.harness(0)))
        XCTAssertEqual(map.step(.down, from: .harness(2)), .to(.search))
        XCTAssertEqual(map.step(.down, from: .search), .to(.model(0)))
        XCTAssertEqual(map.step(.up, from: .model(0)), .to(.search))
        XCTAssertEqual(map.step(.up, from: .search), .to(.harness(2)))
    }

    func testLeftAndRightChangeTheEffortWhereThereIsOneColumn() {
        let task = Map(models: 3, chosenModel: 1)
        XCTAssertEqual(task.step(.left, from: .model(1)), .effort(-1))
        XCTAssertEqual(task.step(.right, from: .model(1)), .effort(1))
        let search = Map(models: 3, showsSearch: true)
        for key in [Map.Key.left, .right, .home, .end] { XCTAssertNil(search.step(key, from: .search), "the caret's keys") }
    }

    func testWithoutModelsTheKeyboardStartsAtTheChosenHarness() {
        XCTAssertEqual(Map(harnesses: 3, chosenHarness: 1).start, .harness(1))
        XCTAssertEqual(Map(harnesses: 3, models: 4, chosenHarness: 1, chosenModel: 2).start, .model(2), "once they are there")
        XCTAssertNil(Map(harnesses: 3).step(.right, from: .harness(0)))
        XCTAssertNil(Map().start)
    }

    func testNumbersChooseARecentModelUnlessSomebodySearches() {
        XCTAssertEqual(Map.recent(number: 2, of: 3, isTyping: false, search: ""), 1)
        XCTAssertNil(Map.recent(number: 3, of: 2, isTyping: false, search: ""))
        XCTAssertNil(Map.recent(number: 4, of: 9, isTyping: false, search: ""))
        XCTAssertNil(Map.recent(number: 1, of: 3, isTyping: true, search: ""))
        XCTAssertNil(Map.recent(number: 1, of: 3, isTyping: false, search: "5"))
    }
}
