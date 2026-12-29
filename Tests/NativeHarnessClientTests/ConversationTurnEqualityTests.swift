import Foundation
import XCTest
@testable import NativeHarnessClient

final class ConversationTurnEqualityTests: XCTestCase {
    func testEveryStoredPropertyIsCompared() {
        let turn = ConversationTurn(id: "turn", status: .running, timing: ConversationTurnTiming())
        XCTAssertEqual(Mirror(reflecting: turn).children.count, ConversationTurn.comparedPropertyCount,
                       "A property was added to ConversationTurn: compare it in its == and isUnchanged(from:)")
        let item = ConversationItem(id: "item", kind: .answer(text: "Hi", isStreaming: false), phase: .completed,
                                    source: .transcript(TranscriptEntry(content: .assistant(text: "Hi", isStreaming: false))))
        XCTAssertEqual(Mirror(reflecting: item).children.count, ConversationItem.comparedPropertyCount,
                       "A property was added to ConversationItem: compare it in its == and Storage.copy()")
    }

    func testAChangeInAnyPartTellsItemsApart() {
        let entry = TranscriptEntry(content: .assistant(text: "One", isStreaming: true))
        let otherEntry = TranscriptEntry(content: .assistant(text: "Two", isStreaming: true))
        let base = ConversationItem(id: "a", kind: .answer(text: "One", isStreaming: true), phase: .running,
                                    source: .transcript(entry))
        XCTAssertEqual(base, base)
        let changes: [(String, (inout ConversationItem) -> Void)] = [
            ("kind", { $0.kind = .answer(text: "Two", isStreaming: true) }),
            ("phase", { $0.phase = .completed }),
            ("isHistoryMatch", { $0.isHistoryMatch.toggle() }),
            ("source", { $0.source = .transcript(otherEntry) }),
            ("copyDetails", { $0.copyDetails = "details" }),
            ("promptAttachments", {
                var attachments = CodexPromptAttachments()
                attachments.uploads = ["a.png"]
                $0.promptAttachments = attachments
            }),
            ("taskMessage", { $0.taskMessage = TaskMessage(senderID: "task-1", senderName: "Task", body: "Hi") }),
            ("backgroundTaskNotice", { $0.backgroundTaskNotice = ClaudeTaskNotification(summary: "Done", status: "completed") }),
            ("isSystemNotice", { $0.isSystemNotice.toggle() }),
            ("isSentWhileWorking", { $0.isSentWhileWorking.toggle() }),
            ("isUnmarkedAnswer", { $0.isUnmarkedAnswer.toggle() }),
            ("wasRefusedForApproval", { $0.wasRefusedForApproval.toggle() }),
            ("isSummary", { $0.isSummary.toggle() }),
            ("recordedAt", { $0.recordedAt = Date(timeIntervalSince1970: 100) }),
            ("isReadByQuestionCard", { $0.isReadByQuestionCard.toggle() }),
        ]
        for (name, change) in changes {
            var changed = base
            change(&changed)
            XCTAssertNotEqual(base, changed, name)
        }
    }

    func testDetailsReadFromTheSourceAreTheSameWordsAsKeptOnes() {
        let activity = HarnessActivity(id: "a", kind: "Read", title: "Read", input: "a.txt", output: "words")
        var read = ConversationItem(id: "a", kind: .answer(text: "", isStreaming: false), phase: .completed,
                                    source: .transcript(TranscriptEntry(content: .activity(activity, state: .completed))))
        XCTAssertNil(read.copyDetails)
        var kept = read
        read.details = .ofSource
        XCTAssertNotEqual(read, kept)
        kept.copyDetails = "Read\na.txt\nwords"
        XCTAssertEqual(read, kept)
        kept.copyDetails = "Read"
        XCTAssertNotEqual(read, kept)
    }

    func testAChangeInAnyPartTellsTurnsApart() {
        let item = ConversationItem(id: "a", kind: .answer(text: "One", isStreaming: true), phase: .running,
                                    source: .transcript(TranscriptEntry(content: .assistant(text: "One", isStreaming: true))))
        var base = ConversationTurn(id: "turn", status: .running, timing: ConversationTurnTiming())
        base.work = [item, item]
        base.answers = [item]
        base.recordOrder = ["a"]
        XCTAssertEqual(base, base)
        XCTAssertTrue(base.isUnchanged(from: base))
        var copied = base
        copied.work = base.work.map { $0 }
        XCTAssertEqual(copied, base)
        XCTAssertFalse(copied.isUnchanged(from: base))
        var changes: [(String, (inout ConversationTurn) -> Void)] = [
            ("status", { $0.status = .completed }),
            ("prompt", { $0.prompt = [item] }),
            ("notices", { $0.notices = [item] }),
            ("first call", { $0.work[0].phase = .completed }),
            ("last call", { $0.work[1].phase = .completed }),
            ("answers", { $0.answers[0].kind = .answer(text: "One two", isStreaming: true) }),
            ("hasWorkDetails", { $0.hasWorkDetails.toggle() }),
            ("hasMoreItems", { $0.hasMoreItems.toggle() }),
            ("showsHeader", { $0.showsHeader.toggle() }),
            ("recordOrder", { $0.recordOrder = ["b"] }),
        ]
        changes.append(("progress", { $0.progress = .reconnecting("Retrying") }))
        for (name, change) in changes {
            var changed = base
            change(&changed)
            XCTAssertNotEqual(base, changed, name)
            XCTAssertFalse(changed.isUnchanged(from: base), name)
        }
    }
}
