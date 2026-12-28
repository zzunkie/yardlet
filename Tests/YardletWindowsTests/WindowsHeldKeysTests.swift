import WinSDK
import XCTest

@testable import NativeHarnessClient

final class WindowsHeldKeysTests: XCTestCase {
    private var press = HeldKeyPress()

    private func goes(_ key: Int32, held: Bool = true, in place: HeldKeyPress.Place = .control, window: UInt = 1,
                      control: Bool = false, at time: UInt32 = 1_000, seen: UInt32? = nil) -> Bool {
        !press.ignores(.init(key: key, window: window, isHeld: held, isControlDown: control, sent: time, seen: seen ?? time),
                       in: place)
    }

    func testALongPressReachesAButtonOrADialogOnce() {
        for key in [VK_RETURN, VK_ESCAPE] {
            XCTAssertTrue(goes(key, held: false))
            XCTAssertFalse(goes(key))
            XCTAssertFalse(goes(key))
            XCTAssertTrue(goes(key, held: false))
        }
    }

    func testOtherKeysRepeatEverywhere() {
        XCTAssertTrue(goes(VK_DOWN, held: false))
        XCTAssertTrue(goes(VK_DOWN))
        XCTAssertTrue(goes(VK_SPACE, held: false))
        XCTAssertTrue(goes(VK_SPACE))
    }

    func testLinesRepeatInTextButSendingAndClosingDoNot() {
        XCTAssertTrue(goes(VK_RETURN, held: false, in: .lines))
        XCTAssertTrue(goes(VK_RETURN, in: .lines))
        XCTAssertFalse(goes(VK_RETURN, in: .lines, control: true))
        XCTAssertTrue(goes(VK_ESCAPE, held: false, in: .lines))
        XCTAssertFalse(goes(VK_ESCAPE, in: .lines))
    }

    func testATerminalAndAPageGetEveryRepeat() {
        for place in [HeldKeyPress.Place.terminal, .page] {
            for key in [VK_RETURN, VK_ESCAPE] {
                XCTAssertTrue(goes(key, held: false, in: place))
                XCTAssertTrue(goes(key, in: place))
                XCTAssertTrue(goes(key, in: place, control: true))
            }
        }
    }

    func testAPressBegunElsewhereWritesNothingWhereTheKeyboardGoes() {
        XCTAssertTrue(goes(VK_RETURN, held: false))
        press.placeTookKeyboard(whileDown: true)
        XCTAssertFalse(goes(VK_RETURN, in: .lines))
        XCTAssertFalse(goes(VK_RETURN, in: .terminal))
        XCTAssertTrue(goes(VK_RETURN, held: false, in: .terminal))
        XCTAssertTrue(goes(VK_RETURN, in: .terminal))
    }

    func testAPressBegunInAnotherWindowDoesNothingHere() {
        XCTAssertFalse(goes(VK_RETURN, in: .page))
        XCTAssertTrue(goes(VK_RETURN, held: false, in: .page, window: 2))
        XCTAssertTrue(goes(VK_RETURN, in: .page, window: 2))
        for key in [VK_RETURN, VK_ESCAPE, VK_SPACE] { XCTAssertFalse(goes(key, window: 1)) }
    }

    func testEnterAnInputMethodSendsAgainCountsAndItsRepeatsDoNot() {
        for place in [HeldKeyPress.Place.control, .lines] {
            XCTAssertTrue(goes(VK_PROCESSKEY, held: false, in: place, at: 1_000, seen: 1_400))
            XCTAssertTrue(goes(VK_RETURN, in: place, at: 1_402))
            XCTAssertFalse(goes(VK_RETURN, in: place, at: 1_900))
        }
        XCTAssertTrue(goes(VK_PROCESSKEY, held: false, at: .max - 1))
        XCTAssertTrue(goes(VK_RETURN, at: 3))
        XCTAssertFalse(goes(VK_RETURN, at: 600))
        XCTAssertTrue(goes(VK_RETURN, held: false, at: 700))
    }

    func testAKeyHeldAfterItsShortcutWasRecordedDoesNothing() {
        var recorded = RecordedPress()
        XCTAssertFalse(recorded.ignores(0x4B, isHeld: true))
        recorded.took(0x4B)
        XCTAssertTrue(recorded.ignores(0x4B, isHeld: true))
        XCTAssertTrue(recorded.ignores(0x4B, isHeld: true))
        XCTAssertFalse(recorded.ignores(0x4B, isHeld: false), "The next press is a new one")
        XCTAssertFalse(recorded.ignores(0x4B, isHeld: true))
    }

    func testWhatJustAppearedTakesNoPressMeantForWhatWasThere() {
        var place = NewPlace()
        let start = ContinuousClock.now, pause = Duration.milliseconds(500)
        XCTAssertTrue(place.takes(at: start, within: pause), "What was always there takes the first press")
        place.appear(at: start)
        XCTAssertFalse(place.takes(at: start, within: pause))
        XCTAssertFalse(place.takes(at: start + .milliseconds(499), within: pause))
        XCTAssertTrue(place.takes(at: start + .milliseconds(500), within: pause), "A press not taken doesn't lengthen the pause")
        XCTAssertTrue(place.takes(at: start + .seconds(60), within: pause))
        XCTAssertTrue(place.takes(at: start + .seconds(60), within: pause), "What has long been there takes every press")
        place.appear(at: start)
        place.wasUsed()
        XCTAssertTrue(place.takes(at: start + .milliseconds(200), within: pause), "Words typed there are meant for it, and so is the Enter after them")
    }

    func testTypingInWhatJustAppearedEndsThePause() {
        var place = NewPlace()
        let start = ContinuousClock.now, pause = Duration.milliseconds(500)
        place.appear(at: start)
        place.wasUsed()
        XCTAssertTrue(place.takes(at: start, within: pause))
    }

    func testQuestionsAnsweredAtACalmPaceAreAllTaken() {
        var place = NewPlace()
        let start = ContinuousClock.now, pause = Duration.milliseconds(500)
        for step in 1...4 {
            let press = start + .milliseconds(600 * step)
            XCTAssertTrue(place.takes(at: press, within: pause))
            place.appear(at: press + .milliseconds(20))
            XCTAssertFalse(place.takes(at: press + .milliseconds(150), within: pause))
        }
    }

    func testTheSecondPressOfADoubleClickIsNotTaken() {
        var second = SecondPress()
        let start = ContinuousClock.now, pause = Duration.milliseconds(500)
        XCTAssertTrue(second.takes(x: 100, y: 100, at: start, within: pause))
        XCTAssertFalse(second.takes(x: 102, y: 99, at: start + .milliseconds(150), within: pause))
        XCTAssertFalse(second.takes(x: 100, y: 100, at: start + .milliseconds(300), within: pause))
        XCTAssertTrue(second.takes(x: 100, y: 130, at: start + .milliseconds(320), within: pause))
        XCTAssertTrue(second.takes(x: 100, y: 130, at: start + .milliseconds(820), within: pause))
        XCTAssertTrue(second.repeats(x: 100, y: 130, at: start + .milliseconds(900), within: pause))
        XCTAssertFalse(second.repeats(x: 100, y: 160, at: start + .milliseconds(900), within: pause))
        XCTAssertFalse(second.repeats(x: 100, y: 130, at: start + .milliseconds(1_320), within: pause))
    }
}
