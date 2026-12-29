import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsRemoteEditTests: XCTestCase {
    private let picture = CodexUserInput.localImage(URL(filePath: "C:\\Work\\plan.png"))

    private func mention(_ path: String) -> WorkspaceFileMatch {
        WorkspaceFileMatch(root: URL(filePath: "C:\\Work"), relativePath: path, isDirectory: false)
    }

    private func draft() -> TaskComposerDraft {
        let draft = TaskComposerDraft()
        draft.text = "Not sent yet"
        draft.attachments = [picture]
        draft.hostMentions = [mention("notes.md")]
        return draft
    }

    func testAnEarlierMessageIsEditedWithoutTheFilesOfTheDraft() {
        let draft = draft()
        let first = RemoteMessageEdit.begin(turnID: "1", text: "Build it", after: nil, in: draft)
        XCTAssertEqual(draft.text, "Build it")
        XCTAssertTrue(draft.attachments.isEmpty)
        XCTAssertTrue(draft.hostMentions.isEmpty)
        draft.hostMentions = [mention("other.md")]
        let second = RemoteMessageEdit.begin(turnID: "2", text: "Test it", after: first, in: draft)
        XCTAssertTrue(draft.hostMentions.isEmpty)
        second.cancel(in: draft)
        XCTAssertEqual(draft.text, "Not sent yet")
        XCTAssertEqual(draft.attachments, [picture])
        XCTAssertEqual(draft.hostMentions, [mention("notes.md")])
    }

    func testTheDraftComesBackAfterTheEditIsSent() {
        let draft = draft()
        let edit = RemoteMessageEdit.begin(turnID: "1", text: "Build it", after: nil, in: draft)
        draft.text = "Build it well"
        draft.hostMentions = [mention("other.md")]
        edit.finish(sent: "Build it well", mentions: [mention("other.md")], in: draft)
        XCTAssertEqual(draft.text, "Not sent yet")
        XCTAssertEqual(draft.attachments, [picture])
        XCTAssertEqual(draft.hostMentions, [mention("notes.md")])
    }

    func testWordsTypedWhileTheEditIsSentStay() {
        let draft = draft()
        let edit = RemoteMessageEdit.begin(turnID: "1", text: "Build it", after: nil, in: draft)
        draft.hostMentions = [mention("other.md")]
        draft.text = "Build it and test it"
        edit.finish(sent: "Build it", mentions: [mention("other.md")], in: draft)
        XCTAssertEqual(draft.text, "Build it and test it")
        XCTAssertTrue(draft.hostMentions.isEmpty)
    }

    private func queuedItem(_ text: String) -> RemoteItem {
        var item = RemoteItem(id: "queued:1", turnId: "t1", kind: .user)
        item.text = text
        item.queued = true
        return item
    }

    private func conversation(_ items: [RemoteItem]) -> RemoteConversationModel {
        let conversation = RemoteConversationModel(taskID: "T", harness: .claudeCode, hostName: "Studio")
        conversation.load(items, cursor: nil, hasOlder: false)
        return conversation
    }

    func testAQueuedEditEndsOnlyWhenItsMessageHasGone() {
        let item = queuedItem("Build it")
        var edit = RemoteQueuedEdit.begin(item, in: draft())
        XCTAssertFalse(edit.hasLostItem(in: conversation([item]), isConnected: true))
        XCTAssertFalse(edit.hasLostItem(in: nil, isConnected: true))
        let unread = RemoteConversationModel(taskID: "T", harness: .claudeCode, hostName: "Studio")
        XCTAssertFalse(edit.hasLostItem(in: unread, isConnected: true))
        var sent = item
        sent.queued = nil
        XCTAssertTrue(edit.hasLostItem(in: conversation([sent]), isConnected: true))
        XCTAssertFalse(edit.hasLostItem(in: conversation([sent]), isConnected: false))
        edit.isSending = true
        XCTAssertFalse(edit.hasLostItem(in: conversation([sent]), isConnected: true))
    }

    func testWordsOfAnEditWhoseMessageHasGoneStayBehindTheDraft() {
        let draft = draft()
        let edit = RemoteQueuedEdit.begin(queuedItem("Build it"), in: draft)
        XCTAssertEqual(draft.text, "Build it")
        XCTAssertTrue(draft.attachments.isEmpty)
        XCTAssertTrue(draft.hostMentions.isEmpty)
        draft.text = "Build it again"
        edit.leaveLostItem(in: draft)
        XCTAssertEqual(draft.text, "Not sent yet\n\nBuild it again")
        XCTAssertEqual(draft.attachments, [picture])
        XCTAssertEqual(draft.hostMentions, [mention("notes.md")])
        XCTAssertNotNil(draft.notice)

        let empty = TaskComposerDraft()
        let alone = RemoteQueuedEdit.begin(queuedItem("Build it"), in: empty)
        empty.text = "Build it again"
        alone.leaveLostItem(in: empty)
        XCTAssertEqual(empty.text, "Build it again")
    }

    func testAnEditWithoutChangesLeavesOnlyTheDraft() {
        let draft = draft()
        RemoteQueuedEdit.begin(queuedItem("Build it"), in: draft).leaveLostItem(in: draft)
        XCTAssertEqual(draft.text, "Not sent yet")
        XCTAssertEqual(draft.attachments, [picture])
        XCTAssertNil(draft.notice)
    }

    func testASavedQueuedEditBringsTheDraftBackAndKeepsWhatWasTypedSince() {
        let draft = draft()
        let edit = RemoteQueuedEdit.begin(queuedItem("Build it"), in: draft)
        draft.text = "Build it again"
        edit.finish(sent: "Build it again", mentions: [], in: draft)
        XCTAssertEqual(draft.text, "Not sent yet")
        let second = RemoteQueuedEdit.begin(queuedItem("Build it"), in: draft)
        draft.text = "Build it again and test"
        second.finish(sent: "Build it again", mentions: [], in: draft)
        XCTAssertEqual(draft.text, "Not sent yet\n\nBuild it again and test")
    }

    func testAQueuedMessageWaitsForTheEditOfAnEarlierOne() throws {
        let draft = draft()
        let earlier = RemoteMessageEdit.begin(turnID: "1", text: "Build it", after: nil, in: draft)
        XCTAssertNil(RemoteQueuedEdit.begin(queuedItem("Test it"), unless: earlier, in: draft))
        XCTAssertEqual(draft.text, "Build it")
        XCTAssertEqual(draft.notice, L10n.string("Send or clear the current draft before editing a queued message."))
        earlier.cancel(in: draft)
        XCTAssertEqual(draft.text, "Not sent yet")
        let first = try XCTUnwrap(RemoteQueuedEdit.begin(queuedItem("Test it"), unless: nil, in: draft))
        draft.notice = nil
        XCTAssertNil(RemoteQueuedEdit.begin(queuedItem("Ship it"), unless: nil, or: first, in: draft))
        XCTAssertNotNil(draft.notice, "Another waiting message says why it isn't taken")
        XCTAssertEqual(draft.text, "Test it")
        first.cancel(in: draft)
        XCTAssertNil(draft.notice, "Nothing is being edited any more")
    }

    func testADraftUnderAnEditOfAnEarlierMessageIsSaved() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "earlier-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func saved() -> String {
            let read = RemoteComposerDrafts()
            read.restore(from: folder)
            return read.draft(for: "T").text
        }
        let drafts = RemoteComposerDrafts()
        drafts.restore(from: folder)
        drafts.draft(for: "T").text = "Not sent yet"
        drafts.edits["T"] = .begin(turnID: "1", text: "Build it", after: nil, in: drafts.draft(for: "T"))
        drafts.save()
        XCTAssertEqual(saved(), "Not sent yet")
        drafts.draft(for: "T").text = "Build it again"
        drafts.save()
        XCTAssertEqual(saved(), "Not sent yet\n\nBuild it again")
    }

    func testADraftUnderAQueuedEditIsSavedWithTheWordsOfTheEdit() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "queued-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let drafts = RemoteComposerDrafts()
        drafts.restore(from: folder)
        drafts.draft(for: "T").text = "Not sent yet"
        drafts.queuedEdits["T"] = .begin(queuedItem("Build it"), in: drafts.draft(for: "T"))
        drafts.save()
        let untouched = RemoteComposerDrafts()
        untouched.restore(from: folder)
        XCTAssertEqual(untouched.draft(for: "T").text, "Not sent yet")
        drafts.draft(for: "T").text = "Build it again"
        drafts.save()
        let again = RemoteComposerDrafts()
        again.restore(from: folder)
        XCTAssertEqual(again.draft(for: "T").text, "Not sent yet\n\nBuild it again")
    }
}
