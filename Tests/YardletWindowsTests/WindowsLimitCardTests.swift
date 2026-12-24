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

    func testAConversationWithoutEntriesGoesByItsOwnCard() {
        let card = UUID()
        var presentation = ConversationPresentation(harness: .codex, turns: [])
        XCTAssertNil(presentation.latestLimitCard(in: nil))
        presentation.limitCardEntryID = card
        XCTAssertEqual(presentation.latestLimitCard(in: nil), card)
    }
}
