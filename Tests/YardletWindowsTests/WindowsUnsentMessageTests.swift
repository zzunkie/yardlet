import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsUnsentMessageTests: XCTestCase {
    private let picture = CodexUserInput.localImage(URL(filePath: "C:\\Work\\plan.png"), detail: .auto)
    private let file = CodexUserInput.mention(name: "notes.md", path: URL(filePath: "C:\\Work\\notes.md"))

    func testAMessageThatDidNotLeaveStandsInTheEmptyBoxWithItsFiles() {
        let draft = TaskComposerDraft()
        let message = CodexComposerDraft(inputs: [.text("Look at this"), picture, file])
        XCTAssertTrue(draft.takeBack(message))
        XCTAssertEqual(draft.text, "Look at this")
        XCTAssertEqual(draft.attachments, [picture, file])
        XCTAssertEqual(draft.submission, message)
        XCTAssertTrue(draft.takeBack(message))
        XCTAssertEqual(draft.submission, message)
    }

    func testCommentsComeBackAsCommentsAndNotAsWords() {
        let draft = TaskComposerDraft()
        let comment = DiffComment(path: "a.swift", workspaceRoot: nil, start: .init(side: .right, line: 1),
                                  end: .init(side: .right, line: 1), diffHunk: nil, body: "Why?")
        draft.text = "Please answer"
        draft.diffComments = [comment]
        let message = draft.submission
        draft.clear()
        XCTAssertTrue(draft.diffComments.isEmpty)
        XCTAssertTrue(draft.takeBack(message))
        XCTAssertEqual(draft.text, "Please answer")
        XCTAssertEqual(draft.diffComments.map(\.body), ["Why?"])
    }

    func testABoxThatIsInUseKeepsWhatItHolds() {
        let message = CodexComposerDraft(inputs: [.text("First")])
        let typed = TaskComposerDraft()
        typed.text = "Second"
        XCTAssertFalse(typed.takeBack(message))
        XCTAssertEqual(typed.text, "Second")

        let holding = TaskComposerDraft()
        holding.attachments = [picture]
        XCTAssertFalse(holding.takeBack(message))
        XCTAssertEqual(holding.attachments, [picture])

        let shell = TaskComposerDraft()
        shell.isBashMode = true
        XCTAssertFalse(shell.takeBack(message))
        XCTAssertTrue(shell.isBashMode)
        XCTAssertEqual(shell.text, "")
    }

    func testTheReasonOfAMessageThatCameBackOffersNoRetryAndLeavesWithTheNextOne() throws {
        var builder = TranscriptBuilder()
        builder.appendUser("Build it")
        builder.appendUser("Then this")
        let second = try XCTUnwrap(builder.entries.last?.id)
        builder.removeUnstartedMessage(second)
        builder.apply(.error(message: "The turn did not start", recoverable: true))
        XCTAssertTrue(TranscriptRecoveryProjection.offersRetry(try XCTUnwrap(builder.entries.last), harness: .claudeCode))
        builder.markUnsent(nil)
        let reason = try XCTUnwrap(builder.entries.last)
        XCTAssertFalse(TranscriptRecoveryProjection.offersRetry(reason, harness: .claudeCode))
        XCTAssertNil(TranscriptRecoveryProjection.editableRequest(for: reason.id, entries: builder.entries, status: .failed))
        builder.removeReasonsForUnsentMessages()
        XCTAssertEqual(builder.entries.count, 1)
        builder.apply(.error(message: "It broke later", recoverable: true))
        builder.removeReasonsForUnsentMessages()
        XCTAssertEqual(builder.entries.count, 2)
    }

    func testAnUnsentRequestIsTakenOutWithItsErrorAndNothingElse() throws {
        var builder = TranscriptBuilder()
        builder.appendUser("Build it")
        let first = try XCTUnwrap(builder.entries.last?.id)
        builder.appendUser("Fix the check")
        let second = try XCTUnwrap(builder.entries.last?.id)
        builder.markUnsent(second)
        builder.apply(.error(message: "The turn did not start", recoverable: true))
        XCTAssertTrue(TranscriptRecoveryProjection.offersRetry(try XCTUnwrap(builder.entries.last), harness: .claudeCode))
        builder.removeUnsentRequest(first)
        XCTAssertEqual(builder.entries.count, 3)
        builder.removeUnsentRequest(second)
        XCTAssertEqual(builder.entries.map(\.id), [first])
    }

    func testAConversationKeptByAnEarlierVersionStillReads() throws {
        let entry = TranscriptEntry(content: .user(text: "Build it"))
        let data = try JSONEncoder().encode(entry)
        XCTAssertFalse(String(bytes: data, encoding: .utf8)?.contains("isUnsent") ?? true)
        XCTAssertNil(try JSONDecoder().decode(TranscriptEntry.self, from: data).isUnsent)
        var unsent = entry
        unsent.isUnsent = true
        XCTAssertEqual(try JSONDecoder().decode(TranscriptEntry.self, from: JSONEncoder().encode(unsent)).isUnsent, true)
        XCTAssertEqual(unsent.made(at: Date(timeIntervalSince1970: 5)).isUnsent, true)
    }
}
