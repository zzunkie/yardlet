import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsWaitSignTests: XCTestCase {
    private func connection(_ id: String) -> ProviderConnection {
        ProviderConnection(id: id, name: id, harness: .claudeCode, providerID: nil, homePath: nil, credentialSelector: nil)
    }

    private func until(_ isTrue: () -> Bool) async {
        for _ in 0..<2_000 where !isTrue() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isTrue())
    }

    func testAnAnswerWithinTheDelayShowsNoSign() async {
        var drawn: [Bool] = []
        let sign = LateSign(after: .milliseconds(40)) { drawn.append($0) }
        sign.show(true)
        sign.show(false)
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(drawn, [])
        XCTAssertFalse(sign.isShown)
    }

    func testALongWaitShowsItsSignOnceUntilItEnds() async {
        var drawn: [Bool] = []
        let sign = LateSign(after: .milliseconds(5)) { drawn.append($0) }
        sign.show(true)
        sign.show(true)
        await until { sign.isShown }
        sign.show(true)
        sign.show(false)
        sign.show(false)
        XCTAssertEqual(drawn, [true, false])
    }

    func testAnAccountSwitchIsKnownUntilItEnds() {
        var switches = AccountSwitchesUnderway()
        let task = Foundation.UUID(), restart = Foundation.UUID()
        XCTAssertTrue(switches.begin(task, to: connection("next")))
        XCTAssertFalse(switches.begin(task, to: connection("other")))
        XCTAssertEqual(switches.target(of: task)?.id, "next")
        XCTAssertTrue(switches.begin(restart, to: nil))
        XCTAssertTrue(switches.contains(restart))
        XCTAssertNil(switches.target(of: restart), "A restart on the same account names no account")
        XCTAssertFalse(switches.begin(restart, to: connection("next")))
        switches.end(task)
        switches.end(restart)
        XCTAssertFalse(switches.contains(task))
        XCTAssertFalse(switches.contains(restart))
    }

    func testAMoveUnderwaySaysSoAndIsNotCancelled() {
        let waiting = TaskAccountMoveNotice(accountName: "work", cancel: {})
        XCTAssertFalse(waiting.isUnderway)
        XCTAssertEqual(waiting.text, L10n.format("Moving to %@ after this turn", "work"))
        let moving = TaskAccountMoveNotice(accountName: "work", waitsFor: nil, cancel: {})
        XCTAssertTrue(moving.isUnderway)
        XCTAssertEqual(moving.text, L10n.format("Moving to %@…", "work"))
    }

    func testASecondPressDeletesNoAccount() {
        var deletions = AccountDeletions()
        let first = connection("first"), second = connection("second")
        XCTAssertTrue(deletions.begin(first))
        XCTAssertFalse(deletions.begin(first))
        XCTAssertFalse(deletions.contains(second))
        XCTAssertTrue(deletions.begin(second))
        deletions.end(first)
        XCTAssertFalse(deletions.contains(first))
        XCTAssertTrue(deletions.contains(second))
    }

    func testAStartLookKeepsWhatTheTaskWas() {
        var looks = TaskStartLooks()
        let task = Foundation.UUID()
        let before = TaskStartLook(status: .ready, completionState: .completed, submittedAt: Date(timeIntervalSince1970: 5))
        XCTAssertFalse(looks.begin(task, from: TaskStartLook(status: .running, completionState: .none, submittedAt: nil)))
        XCTAssertTrue(looks.begin(task, from: before))
        XCTAssertFalse(looks.begin(task, from: TaskStartLook(status: .failed, completionState: .failed, submittedAt: nil)))
        XCTAssertFalse(looks.isStopped(task))
        looks.stop(task)
        XCTAssertTrue(looks.isStopped(task))
        XCTAssertEqual(looks.end(task), before)
        XCTAssertNil(looks.end(task))
        XCTAssertFalse(looks.contains(task))
        XCTAssertFalse(looks.isStopped(task), "The next start isn't stopped by an old press")
        looks.stop(task)
        XCTAssertFalse(looks.isStopped(task), "Nothing starts")
    }

    func testAStartLookKnowsWhetherTheProgramIsUp() {
        var looks = TaskStartLooks()
        let task = Foundation.UUID()
        let before = TaskStartLook(status: .ready, completionState: .none, submittedAt: nil)
        looks.programStarted(task)
        XCTAssertFalse(looks.isProgramStarting(task))
        XCTAssertTrue(looks.begin(task, from: before))
        XCTAssertTrue(looks.isProgramStarting(task))
        looks.programStarted(task)
        XCTAssertFalse(looks.isProgramStarting(task), "What the program says from here on is about the turn")
        XCTAssertTrue(looks.contains(task))
        XCTAssertEqual(looks.end(task), before)
        XCTAssertTrue(looks.begin(task, from: before))
        XCTAssertEqual(looks.end(task), before)
        XCTAssertFalse(looks.isProgramStarting(task), "The program never came up")
    }

    func testASignInHoldsARestartForTenMinutes() {
        let begun = ContinuousClock.now
        XCTAssertTrue(HarnessSignIn.holdsRestart(.browser(nil), begun: begun, at: begun + .seconds(599)))
        XCTAssertFalse(HarnessSignIn.holdsRestart(.browser(nil), begun: begun, at: begun + .seconds(600)), "Nobody finishes it")
        XCTAssertFalse(HarnessSignIn.holdsRestart(.signedIn, begun: begun, at: begun))
        XCTAssertFalse(HarnessSignIn.holdsRestart(.console, begun: nil, at: begun))
    }

    func testAnOldSignInIsAskedAboutOnceAMinute() {
        let begun = ContinuousClock.now
        XCTAssertEqual(HarnessSignIn.pause(.seconds(2), begun: begun, at: begun + .seconds(599)), .seconds(2))
        XCTAssertEqual(HarnessSignIn.pause(.seconds(2), begun: begun, at: begun + .seconds(600)), .seconds(60))
        XCTAssertEqual(HarnessSignIn.pause(.seconds(1), begun: nil, at: begun), .seconds(1))
    }

    func testAMessageIsReadForEditingOnceAtATime() {
        let draft = TaskComposerDraft()
        XCTAssertTrue(draft.beginReadingEdit())
        XCTAssertFalse(draft.beginReadingEdit())
        draft.endReadingEdit()
        XCTAssertTrue(draft.beginReadingEdit())
    }
}
