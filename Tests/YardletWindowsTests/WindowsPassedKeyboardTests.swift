import Testing
@testable import NativeHarnessClient

struct WindowsPassedKeyboardTests {
    private func moved(_ moves: [(String?, String?, Bool)]) -> PassedKeyboard<String> {
        var passed = PassedKeyboard<String>()
        for (old, new, toNext) in moves { passed.moved(from: old, to: new, toNext: toNext) }
        return passed
    }

    @Test func aFailedPageGivesTheKeyboardBackToWhereItWas() {
        var passed = moved([("box", "button", true)])
        let isOwed = passed.owe(unlessFrom: nil)
        passed.turnEnded()
        #expect(isOwed)
        #expect(passed.taker == "button")
        let first = passed.giveBack(), second = passed.giveBack()
        #expect(first == "box")
        #expect(second == nil)
    }

    @Test func aTabPressIsLeftAlone() {
        var passed = moved([("box", "button", true)])
        passed.turnEnded()
        let isOwed = passed.owe(unlessFrom: nil), back = passed.giveBack()
        #expect(!isOwed)
        #expect(back == nil)
    }

    @Test func aPageThatIsGoneDoesNotGetItBack() {
        var gone = moved([("page", "button", true)])
        let isGoneOwed = gone.owe(unlessFrom: "page")
        #expect(!isGoneOwed)
        var hanging = moved([("page", "button", true)])
        let isOwed = hanging.owe(unlessFrom: nil)
        #expect(isOwed)
        let back = hanging.giveBack()
        #expect(back == "page")
    }

    @Test func aSecondFailureKeepsTheFirstPlace() {
        var passed = moved([("box", "button", true)])
        _ = passed.owe(unlessFrom: nil)
        passed.moved(from: "button", to: "link", toNext: true)
        let isOwed = passed.owe(unlessFrom: nil)
        passed.turnEnded()
        let back = passed.giveBack()
        #expect(isOwed)
        #expect(back == "box")
    }

    @Test func aPlaceThePersonChoseSinceIsKept() {
        var passed = moved([("box", "button", true)])
        _ = passed.owe(unlessFrom: nil)
        passed.moved(from: "button", to: "search", toNext: false)
        let back = passed.giveBack()
        #expect(back == nil)
    }
}
