import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsMessageActionTests: XCTestCase {
    private func item(_ id: String, _ kind: ConversationItemKind) -> ConversationItem {
        ConversationItem(id: id, kind: kind, phase: .completed,
                         source: .transcript(TranscriptEntry(content: .plan(""))))
    }

    private func request(_ id: String) -> ConversationItem { item(id, .userMessage(text: "Fix it", images: [])) }
    private func answer(_ id: String) -> ConversationItem { item(id, .answer(text: "Done", isStreaming: false)) }

    func testTheLastAnswerEndsATurnAndTheFirstMessageAskedForIt() {
        var turn = ConversationTurn(id: "turn", status: .completed, timing: ConversationTurnTiming())
        turn.prompt = [request("asked"), request("added")]
        turn.answers = [answer("first"), answer("last")]
        XCTAssertEqual(turn.place(of: turn.prompt[0]), .init(isRequest: true, endsTurn: false, copiesFullResponse: false))
        XCTAssertEqual(turn.place(of: turn.prompt[1]), .init(isRequest: false, endsTurn: false, copiesFullResponse: false))
        XCTAssertEqual(turn.place(of: turn.answers[0]), .init(isRequest: false, endsTurn: false, copiesFullResponse: false))
        XCTAssertEqual(turn.place(of: turn.answers[1]), .init(isRequest: false, endsTurn: true, copiesFullResponse: true))
    }

    func testARequestWithoutAnAnswerEndsItsTurn() {
        var turn = ConversationTurn(id: "turn", status: .interrupted, timing: ConversationTurnTiming())
        turn.prompt = [request("asked")]
        XCTAssertEqual(turn.place(of: turn.prompt[0]), .init(isRequest: true, endsTurn: true, copiesFullResponse: false))
        turn.answers = [answer("only")]
        XCTAssertEqual(turn.place(of: turn.answers[0]), .init(isRequest: false, endsTurn: true, copiesFullResponse: false))
    }

    func testARestoreSaysWhatItDid() {
        let result = HarnessFileRewindResult(canRewind: true, error: nil, filesChanged: ["a.swift"], insertions: 3, deletions: 1,
                                             skippedLinks: 2, inFlight: nil)
        XCTAssertTrue(result.isRestored)
        XCTAssertEqual(result.changedLines, "+3 / −1")
        XCTAssertEqual(result.skippedLinksText, L10n.format("Skipped links: %d", 2))
        let running = HarnessFileRewindResult(canRewind: true, error: nil, filesChanged: nil, insertions: nil, deletions: nil,
                                              skippedLinks: 0, inFlight: true)
        XCTAssertFalse(running.isRestored)
        XCTAssertNil(running.changedLines)
        XCTAssertNil(running.skippedLinksText)
    }
}
