import WinSDK
import XCTest

@testable import NativeHarnessClient

final class WindowsKeyboardPromiseTests: XCTestCase {
    private var presses = PersonPresses()
    private let start = ContinuousClock.now
    private let pause = Duration.milliseconds(500)

    private func key(_ key: Int32, isHeld: Bool = false, isChord: Bool = false, after time: Int = 0) {
        presses.took(key, isHeld: isHeld, isChord: isChord, at: start + .milliseconds(time), within: pause)
    }

    private func click(_ x: Int32, _ y: Int32, after time: Int = 0) {
        presses.pressed(x: x, y: y, at: start + .milliseconds(time), within: pause)
    }

    private func promise(inPage: Bool = false) -> KeyboardPromise { KeyboardPromise(after: presses, inPage: inPage) }

    private func holds(_ promise: KeyboardPromise, inPage: Bool = false) -> Bool { promise.holds(after: presses, inPage: inPage) }

    func testItHoldsWhileThePersonOnlyWaits() {
        key(VK_RETURN)
        XCTAssertTrue(holds(promise()))
    }

    func testALaterKeyOrPressVoidsIt() {
        key(VK_RETURN)
        let first = promise()
        key(0x41, after: 10)
        XCTAssertFalse(holds(first))
        let second = promise()
        click(300, 300, after: 20)
        XCTAssertFalse(holds(second))
        XCTAssertTrue(holds(promise()))
    }

    func testItKnowsForAMomentThatAKeyWasThePersonsLastPress() {
        func justTook(_ after: Int) -> Bool { presses.justTook(VK_RETURN, at: start + .milliseconds(after), within: pause) }
        XCTAssertFalse(justTook(0))
        key(VK_RETURN)
        key(VK_RETURN, isHeld: true, after: 300)
        key(VK_SHIFT, after: 310)
        XCTAssertTrue(justTook(499))
        XCTAssertFalse(justTook(500))
        key(0x41, after: 320)
        XCTAssertFalse(justTook(330))
        key(VK_RETURN, after: 340)
        XCTAssertTrue(justTook(350))
        click(300, 300, after: 360)
        XCTAssertFalse(justTook(370))
    }

    func testADialogTakesItsBeginningBackAFewTimesAtMostAndOnlyAtFirst() {
        var beginning = DialogBeginning()
        XCTAssertFalse(beginning.takesBack(at: start))
        beginning.began(promise(), at: start)
        XCTAssertTrue(beginning.takesBack(at: start + .milliseconds(200)))
        XCTAssertFalse(beginning.takesBack(at: start + .seconds(2)))
        beginning.began(promise(), at: start + .seconds(3))
        XCTAssertEqual((0..<5).map { _ in beginning.takesBack(at: start + .seconds(3)) }, [true, true, false, false, false])
    }

    func testAKeyOfTheInputMethodVoidsIt() {
        let asked = promise()
        key(VK_PROCESSKEY)
        XCTAssertFalse(holds(asked))
    }

    func testAModifierAloneOrAHeldKeyKeepsIt() {
        key(VK_RETURN)
        let asked = promise()
        for modifier in [VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_CAPITAL, VK_HANGUL] { key(modifier, after: 600) }
        key(VK_RETURN, isHeld: true, after: 700)
        XCTAssertTrue(holds(asked))
    }

    func testTheSecondPressOfADoubleClickKeepsIt() {
        click(100, 100)
        let asked = promise()
        click(104, 98, after: 200)
        XCTAssertTrue(holds(asked))
        click(104, 98, after: 900)
        XCTAssertFalse(holds(asked))
    }

    func testTheSameKeysTwiceInARowAreOnePressButLettersAreNot() {
        key(0x41, isChord: true)
        let asked = promise()
        key(0x41, isChord: true, after: 200)
        XCTAssertTrue(holds(asked))
        key(0x41, after: 300)
        XCTAssertFalse(holds(asked))
        let typed = promise()
        key(0x41, after: 350)
        XCTAssertFalse(holds(typed))
    }

    func testAPageThatTookTheKeyboardSinceVoidsIt() {
        XCTAssertFalse(holds(promise(), inPage: true))
        XCTAssertTrue(holds(promise(inPage: true), inPage: true))
        XCTAssertTrue(holds(promise(inPage: true)))
    }

    @MainActor
    func testAWindowBehindKeepsWhereItsKeyboardFirstWasUntilSomethingNewComes() {
        var given: [String] = [], wish = KeyboardWish()
        wish.returns { given.append("the message box") }
        wish.returns { given.append("the button WinUI chose when Stop went") }
        wish.later?()
        XCTAssertEqual(given, ["the message box"])
        wish.comes { given.append("a new question") }
        wish.returns { given.append("a row drawn anew") }
        wish.later?()
        XCTAssertEqual(given, ["the message box", "a new question"])
        XCTAssertFalse(wish.givesPage)
        wish.comes(nil)
        XCTAssertTrue(wish.givesPage)
        XCTAssertNotNil(wish.later)
    }

    func testAsksTellWhetherAChangeWasWanted() {
        var asks = KeyboardAsks()
        XCTAssertEqual(asks.standing(after: presses, inPage: false), .none)
        let first = asks.begin(promise())
        XCTAssertEqual(asks.standing(after: presses, inPage: false), .holds)
        key(0x41)
        XCTAssertEqual(asks.standing(after: presses, inPage: false), .void)
        let second = asks.begin(promise())
        XCTAssertEqual(asks.standing(after: presses, inPage: false), .holds)
        asks.end(second)
        XCTAssertEqual(asks.standing(after: presses, inPage: false), .void)
        asks.end(first)
        XCTAssertEqual(asks.standing(after: presses, inPage: false), .none)
    }
}
