import Foundation
import XCTest
import YardletRemote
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

    @MainActor
    func testASwitchThatAPairedComputerRefusedIsDrawnAgain() async throws {
        let host = RemoteHostModel(host: RemoteSavedHost(name: "Studio", hostKey: Data(repeating: 7, count: 32), direct: []),
                                   clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        var stop = RemoteItem(id: "t1:limit", turnId: "t1", kind: .error)
        stop.errorKind = "usageLimit"
        stop.message = "You've hit your limit"
        stop.options = ["autoContinue"]
        stop.resetsAt = Int64(Date().addingTimeInterval(3_600).timeIntervalSince1970 * 1_000)
        let conversation = RemoteConversationModel(taskID: "T", harness: .claudeCode, hostName: "Studio")
        conversation.load([stop], cursor: nil, hasOlder: false)
        func state() throws -> LimitState {
            LimitState(try XCTUnwrap(host.limitNotices(for: conversation)), card: UUID(uuidString: Self.card), refusal: nil)
        }
        let before = try state()
        try XCTUnwrap(host.limitNotices(for: conversation)?.setAutoContinue)(true, Date())
        for _ in 0..<2_000 where conversation.autoContinueRefusals == 0 { await Task.yield() }
        XCTAssertEqual(host.commandError, L10n.format("Can't reach %@ right now.", "Studio"))
        XCTAssertNil(try state().autoContinueResetsAt)
        XCTAssertNotEqual(try state(), before)
    }

    private static let card = "00000000-0000-0000-0000-000000000001"

    func testAConversationWithoutEntriesGoesByItsOwnCard() {
        let card = UUID()
        var presentation = ConversationPresentation(harness: .codex, turns: [])
        XCTAssertNil(presentation.latestLimitCard(in: nil))
        presentation.limitCardEntryID = card
        XCTAssertEqual(presentation.latestLimitCard(in: nil), card)
    }
}
