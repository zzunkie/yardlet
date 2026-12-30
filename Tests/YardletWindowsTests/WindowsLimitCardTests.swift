import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsLimitCardTests: XCTestCase {
    private let limit = HarnessRateLimit(status: .rejected, window: .session)

    func testOnlyALimitThatStillEndsTheConversationOffersToGoOn() {
        let stop = TranscriptEntry(content: .usageLimit(limit))
        let presentation = ConversationPresentation(harness: .claudeCode, turns: [])
        XCTAssertEqual(presentation.latestLimitCard(in: [TranscriptEntry(content: .user(text: "Go")), stop]), stop.id)
        XCTAssertNil(presentation.latestLimitCard(in: [stop, TranscriptEntry(content: .user(text: "Go on"))]))
        XCTAssertNil(presentation.latestLimitCard(in: []))
    }

    func testAnAgentsNoteAfterTheLimitLeavesItTheLatest() {
        let stop = TranscriptEntry(content: .usageLimit(limit))
        let note = TranscriptEntry(content: .user(
            text: "<task-notification><status>completed</status><summary>Done</summary></task-notification>"))
        let presentation = ConversationPresentation(harness: .claudeCode, turns: [])
        XCTAssertEqual(presentation.latestLimitCard(in: [stop, note]), stop.id)
    }

    @MainActor
    func testAnOpenAccountMenuKeepsItsRowsUntilItCloses() {
        func account(_ id: String) -> UsageLimitHostAccount { UsageLimitHostAccount(id: id, name: id, detail: nil) }
        let list = HostAccountMenuList()
        XCTAssertNil(list.next(), "nothing was heard yet")
        list.isOpen = true
        list.latest = []
        XCTAssertEqual(list.next(), [])
        list.latest = [account("a"), account("b")]
        XCTAssertEqual(list.next(), [account("a"), account("b")], "rows without an account may go while the menu is open")
        list.latest = [account("b"), account("a")]
        XCTAssertNil(list.next(), "an account must not move under the pointer")
        list.isOpen = false
        XCTAssertEqual(list.next(), [account("b"), account("a")])
        XCTAssertNil(list.next())
    }

    func testAResetThatPassedWhileThePCSleptIsNoticedWithinAMinute() async {
        var clock = Date(timeIntervalSince1970: 0), waits: [Duration] = []
        await UsageLimitAutoContinue.wait(until: clock.addingTimeInterval(7_200), now: { clock }, sleep: {
            waits.append($0)
            clock.addTimeInterval(waits.count == 2 ? 7_110 : 60)
        })
        XCTAssertEqual(waits, [.seconds(60), .seconds(60), .seconds(30)])
    }

    func testAShownCardReadsTheLimitOnceAndAgainWhenItsActionsComeBack() {
        let first = UUID(), second = UUID()
        var check = LimitCardCheck()
        XCTAssertFalse(check.isDue(card: nil, offersActions: true))
        XCTAssertFalse(check.isDue(card: first, offersActions: false))
        XCTAssertTrue(check.isDue(card: first, offersActions: true))
        XCTAssertFalse(check.isDue(card: first, offersActions: true))
        XCTAssertFalse(check.isDue(card: first, offersActions: false))
        XCTAssertTrue(check.isDue(card: first, offersActions: true))
        XCTAssertTrue(check.isDue(card: second, offersActions: true))
        XCTAssertFalse(check.isDue(card: nil, offersActions: true))
    }

    func testAConversationWithoutEntriesGoesByItsOwnCard() {
        let card = UUID()
        var presentation = ConversationPresentation(harness: .codex, turns: [])
        XCTAssertNil(presentation.latestLimitCard(in: nil))
        presentation.limitCardEntryID = card
        XCTAssertEqual(presentation.latestLimitCard(in: nil), card)
    }
}
