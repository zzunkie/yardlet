import Foundation
import XCTest
import YardletRemote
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

    @MainActor
    func testAHostSaysWhyItDidNotRestore() {
        func words(_ error: RemoteError) -> String { RemoteHostModel.message(for: error, host: "Desk") }
        let busy = L10n.string("Stop active work before rewinding this conversation.")
        XCTAssertEqual(words(AppModelRemoteBridge.rewindRefusal(HarnessAdapterError.capabilityUnavailable(busy))), busy)
        let unavailable = L10n.string("File restore is unavailable.")
        for error in [HarnessAdapterError.invalidProviderEvent(#"C:\Users\someone\notes.txt"#), .capabilityUnavailable("")] {
            XCTAssertEqual(words(AppModelRemoteBridge.rewindRefusal(error)), unavailable)
        }
        XCTAssertEqual(words(RemoteError(.unavailable)), L10n.format("Can't reach %@ right now.", "Desk"))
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
        XCTAssertEqual(running.spokenLines, [L10n.string("File restore is still running.")])
    }

    func testAPreviewIsSpokenWithItsFirstFiles() {
        func lines(_ files: [String]?, error: String? = nil) -> [String] {
            HarnessFileRewindResult(canRewind: true, error: error, filesChanged: files, insertions: 3, deletions: 1,
                                    skippedLinks: 0, inFlight: nil).spokenLines
        }
        XCTAssertEqual(lines(["a.swift"]), ["a.swift", "+3 / −1"])
        XCTAssertEqual(lines([]), [L10n.string("No file changes."), "+3 / −1"])
        XCTAssertEqual(lines(nil, error: "no"), ["no", "+3 / −1"])
        XCTAssertEqual(lines((1...40).map { "\($0).swift" }), (1...5).map { "\($0).swift" } + ["+3 / −1"])
    }
}
