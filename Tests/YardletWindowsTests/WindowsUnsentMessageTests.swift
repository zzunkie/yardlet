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

    func testOnlyWhatWaitsForAnEditMayWaitBesideIt() {
        let message = CodexComposerDraft(inputs: [.text("From a phone")])
        XCTAssertTrue(QueuedFollowUp(draft: message, unstartedEntryID: UUID()).canWaitForEdit)
        XCTAssertFalse(QueuedFollowUp(draft: message).canWaitForEdit)
        for state in [QueuedFollowUpState.failed, .sent] {
            XCTAssertFalse(QueuedFollowUp(draft: message, state: state, unstartedEntryID: UUID()).canWaitForEdit)
        }
    }

    func testACommandOfAnotherDeviceThatSpeaksToTheAgentIsKnown() {
        let commands = ["compact", "skill:review", "fork", "new", "plan-mode", "service-tier:fast", "clear", "my-command"]
        XCTAssertEqual(commands.filter(AppModelRemoteBridge.speaksToTheAgent), ["compact", "skill:review", "my-command"])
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

    func testAMessageThatCameBackLeavesTheOutcomeOfTheTurnBefore() throws {
        var failed = TranscriptBuilder()
        failed.appendUser("Build it")
        failed.apply(.error(message: "It broke", recoverable: true))
        let error = try XCTUnwrap(failed.entries.last)
        failed.appendUser("Then this")
        failed.removeUnstartedMessage(try XCTUnwrap(failed.entries.last?.id))
        XCTAssertEqual(failed.entries.last, error)
        XCTAssertTrue(TranscriptRecoveryProjection.offersRetry(error.content, harness: .claudeCode))
        XCTAssertEqual(TranscriptRecoveryProjection.editableRequest(for: error.id, entries: failed.entries, status: .failed),
                       "Build it")

        let card = TranscriptEntry(content: .usageLimit(HarnessRateLimit(status: .rejected)))
        var limited = TranscriptBuilder(entries: [TranscriptEntry(content: .user(text: "Build it")), card])
        limited.appendUser("Then this")
        XCTAssertNil(UsageLimitContinuation.card(in: limited.entries))
        limited.removeUnstartedMessage(try XCTUnwrap(limited.entries.last?.id))
        XCTAssertEqual(UsageLimitContinuation.card(in: limited.entries)?.id, card.id)
    }

    func testAnUnsentRequestIsTakenOutWithItsErrorAndNothingElse() throws {
        var builder = TranscriptBuilder()
        builder.appendUser("Build it")
        let first = try XCTUnwrap(builder.entries.last?.id)
        builder.appendUser("Fix the check")
        let second = try XCTUnwrap(builder.entries.last?.id)
        builder.markUnsent(second)
        builder.apply(.error(message: "The turn did not start", recoverable: true))
        XCTAssertTrue(TranscriptRecoveryProjection.offersRetry(try XCTUnwrap(builder.entries.last?.content), harness: .claudeCode))
        builder.removeUnsentRequest(first)
        XCTAssertEqual(builder.entries.count, 3)
        builder.removeUnsentRequest(second)
        XCTAssertEqual(builder.entries.map(\.id), [first])
    }

    func testAMessageNothingCameBackForIsTheOneToSendAgain() throws {
        var builder = TranscriptBuilder()
        builder.appendUser("Build it")
        builder.apply(.assistantMessageCompleted("Built."))
        builder.appendUser("Now test it")
        let asked = try XCTUnwrap(builder.entries.last?.id)
        XCTAssertNil(TranscriptRecoveryProjection.unansweredRequest(in: builder.entries, harness: .openCode))
        builder.apply(.error(message: "OpenCode ended (code 3).", recoverable: true))
        for harness in [HarnessKind.openCode, .pi, .kimiCode] {
            XCTAssertEqual(TranscriptRecoveryProjection.unansweredRequest(in: builder.entries, harness: harness), asked)
        }
        XCTAssertNil(TranscriptRecoveryProjection.unansweredRequest(in: builder.entries, harness: .openCode,
                                                                    now: Date().addingTimeInterval(60)),
                     "an idle program that ends later has had the message")
        for harness in [HarnessKind.claudeCode, .codex, .museCode] {
            XCTAssertNil(TranscriptRecoveryProjection.unansweredRequest(in: builder.entries, harness: harness))
        }
        let error = try XCTUnwrap(builder.entries.last)
        let request = try XCTUnwrap(builder.entries.first { $0.id == asked })
        let answer = TranscriptEntry(content: .assistant(text: "Testing", isStreaming: false))
        XCTAssertNil(TranscriptRecoveryProjection.unansweredRequest(in: [request, answer, error], harness: .openCode))
        var joined = request
        joined.joinsRunningTurn = true
        XCTAssertNil(TranscriptRecoveryProjection.unansweredRequest(in: [joined, error], harness: .openCode))
        XCTAssertNil(TranscriptRecoveryProjection.unansweredRequest(in: [error], harness: .openCode))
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
