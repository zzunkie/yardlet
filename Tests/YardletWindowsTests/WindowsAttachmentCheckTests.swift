import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsAttachmentCheckTests: XCTestCase {
    private static let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
    private static let claude = HarnessComposerInputPolicy(harness: .claudeCode)

    override func setUp() {
        super.setUp()
        AttachmentCheck.redrawsPictures(with: WindowsAttachmentPictures.redraw)
    }

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "yardlet-attachments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func file(_ name: String, _ data: Data, in folder: URL) throws -> URL {
        let url = folder.appending(path: name)
        try data.write(to: url)
        return url
    }

    private func refusal(_ work: () async throws -> Void) async -> AttachmentRefusal? {
        do {
            try await work()
            return nil
        } catch {
            return error as? AttachmentRefusal
        }
    }

    func testAPictureNoAgentReadsIsSentAsOneItDoes() async throws {
        let folder = try folder()
        let bitmap = try file("그림 1.bmp", WindowsPersonalAgentTests.bitmap(width: 30, height: 20), in: folder)
        let ready = try await AttachmentCheck.ready([.text("Look"), .localImage(bitmap)], for: Self.claude)
        guard ready.count == 2, case let .localImage(sent, _) = ready[1] else { return XCTFail("\(ready)") }
        defer { try? FileManager.default.removeItem(at: sent.deletingLastPathComponent()) }
        XCTAssertEqual(sent.lastPathComponent, "그림 1.png")
        XCTAssertEqual(ImageFileKind(head: try Data(contentsOf: sent)), .png)
    }

    func testAPictureNobodyCanReadIsSentAsAFile() async throws {
        let folder = try folder()
        let heic = Data([0, 0, 0, 24]) + Data("ftypheic".utf8) + Data(count: 40)
        for url in [try file("photo.heic", heic, in: folder), try file("notes.png", Data("Notes".utf8), in: folder)] {
            let ready = try await AttachmentCheck.ready([.localImage(url)], for: Self.claude)
            XCTAssertEqual(ready, [try XCTUnwrap(CodexUserInput.localMention(for: url))])
        }
    }

    func testWhatCannotArriveWholeIsNamed() async throws {
        let folder = try folder()
        let empty = try file("empty.png", Data(), in: folder)
        let gone = folder.appending(path: "gone.png")
        let large = try file("large.png", Data(Self.png), in: folder)
        let handle = try FileHandle(forWritingTo: large)
        try handle.truncate(atOffset: UInt64(AttachmentCheck.largestImage + 1))
        try handle.close()
        for (url, expected) in [(empty, AttachmentRefusal.empty("empty.png")), (gone, .unreadable("gone.png")),
                                (large, .tooLarge("large.png", megabytes: 20))] {
            let refused = await refusal { _ = try await AttachmentCheck.ready([.localImage(url)], for: Self.claude) }
            XCTAssertEqual(refused, expected)
        }
        let missing = await refusal {
            _ = try await AttachmentCheck.ready([.mention(name: "gone.png", path: gone)], for: Self.claude)
        }
        XCTAssertEqual(missing, .unreadable("gone.png"))
        let kept = try await AttachmentCheck.ready([.mention(name: "empty.png", path: empty), .mention(name: "f", path: folder)],
                                                   for: Self.claude)
        XCTAssertEqual(kept.count, 2)
    }

    func testAPicturesTypeIsReadFromItsBytes() throws {
        let folder = try folder()
        let url = try file("photo.jpg", Data(Self.png), in: folder)
        let input = HarnessUserInput(text: "", images: [try XCTUnwrap(.init(url: url))])
        XCTAssertEqual(try input.encodedImages().map(\.mimeType), ["image/png"])
    }

    @MainActor
    func testARefusedFilesNoticeGoesWithTheNextFileThatIsAdded() async throws {
        let folder = try folder()
        let note = try file("note.txt", Data("a".utf8), in: folder)
        for draft in [TaskComposerDraft(), NewTaskDraft()] as [any ComposerDraftEditing] {
            draft.refuseAttachment("large.png is too large")
            draft.attachFiles([], policy: Self.claude)
            XCTAssertEqual(draft.notice, "large.png is too large")
            draft.attachFiles([note], policy: Self.claude)
            XCTAssertNil(draft.notice)
            draft.add(chosen: [])
            XCTAssertNotNil(draft.notice)
            draft.add(chosen: ComposerAttachmentIntake.chosenInputs([note], policy: Self.claude))
            XCTAssertNil(draft.notice)
            XCTAssertEqual(draft.attachments.count, 1, "a file chosen twice is attached once")
            draft.refuseAttachment("large.png is too large")
            draft.notice = "Something else"
            draft.attachFiles([note], policy: Self.claude)
            XCTAssertEqual(draft.notice, "Something else", "only the notice about an attachment goes")
        }
        let draft = TaskComposerDraft()
        draft.attachments = [.localImage(folder.appending(path: "gone.png"))]
        _ = await draft.takeWhenReady(for: Self.claude) { nil }?.value
        XCTAssertNotNil(draft.notice)
        draft.attachFiles([note], policy: Self.claude)
        XCTAssertNil(draft.notice)
    }

    @MainActor
    func testAFolderIsRefusedAtOnceWhereOnlyFilesCanGo() throws {
        let folder = try folder(), note = try file("note.txt", Data("a".utf8), in: folder)
        let draft = TaskComposerDraft()
        draft.attachFiles([folder, note], policy: Self.claude, takesFolders: false)
        XCTAssertEqual(draft.attachments, [.mention(name: "note.txt", path: note)])
        XCTAssertEqual(draft.notice, L10n.string("Unsupported attachment type"))
        draft.attachFiles([folder], policy: Self.claude)
        XCTAssertEqual(draft.attachments.count, 2)
        XCTAssertNil(draft.notice)
    }

    @MainActor
    func testAFailedRequestIsEditedOnlyInAnEmptyMessageBox() throws {
        let request = CodexComposerDraft(inputs: [.text("Build it")])
        let draft = TaskComposerDraft()
        XCTAssertTrue(draft.hasRoom(forRequest: request))
        XCTAssertNil(draft.notice)
        draft.text = "Build it"
        XCTAssertFalse(draft.hasRoom(forRequest: request))
        XCTAssertNil(draft.notice, "the request is there already")
        let picture = CodexUserInput.localImage(URL(filePath: "C:/work/screen.png"), detail: .auto)
        XCTAssertFalse(draft.hasRoom(forRequest: CodexComposerDraft(inputs: request.inputs + [picture])))
        XCTAssertNotNil(draft.notice, "its picture is missing")
        draft.notice = nil
        draft.text = "Not sent yet"
        XCTAssertFalse(draft.hasRoom(forRequest: request))
        XCTAssertEqual(draft.text, "Not sent yet")
        XCTAssertEqual(draft.notice, L10n.string("Send or clear the current draft before editing this message."))
    }

    @MainActor
    func testAnOpenEditOfACommentGoesWithTheMessage() async throws {
        let draft = TaskComposerDraft(), line = DiffComment.Anchor(side: .right, line: 3)
        let kept = DiffComment(path: "a.swift", workspaceRoot: nil, start: line, end: line, diffHunk: nil, body: "Keep this")
        let edited = DiffComment(path: "b.swift", workspaceRoot: nil, start: line, end: line, diffHunk: nil, body: "Old words")
        draft.diffComments = [kept, edited]
        draft.keepCommentEdit("New words", of: edited.id)
        XCTAssertEqual(draft.commentEdit(of: edited.id), "New words")

        draft.text = "/compact"
        draft.saveCommentEdits()
        XCTAssertEqual(draft.diffComments, [kept, edited], "A command goes alone, and the edit stays open")

        draft.text = "Please look"
        let message = await draft.takeWhenReady(for: Self.claude) {
            let sent = draft.submission
            draft.clear()
            return .codexDraft(sent, .automatic)
        }?.value
        guard case let .codexDraft(sent, _)? = message else { return XCTFail("nothing was sent") }
        XCTAssertTrue(sent.text.contains("New words"))
        XCTAssertTrue(sent.text.contains("Keep this"))
        XCTAssertFalse(sent.text.contains("Old words"))
        XCTAssertTrue(draft.diffComments.isEmpty)
        XCTAssertNil(draft.commentEdit(of: edited.id))
    }

    @MainActor
    func testADroppedEditOfACommentIsNotSent() {
        let draft = TaskComposerDraft(), line = DiffComment.Anchor(side: .right, line: 3)
        let comment = DiffComment(path: "a.swift", workspaceRoot: nil, start: line, end: line, diffHunk: nil, body: "Old words")
        draft.diffComments = [comment]
        draft.keepCommentEdit("New words", of: comment.id)
        draft.keepCommentEdit(nil, of: comment.id)
        draft.saveCommentEdits()
        XCTAssertEqual(draft.diffComments, [comment])
    }

    @MainActor
    func testADraftKeepsEverythingWhenAFileCannotBeSent() async throws {
        let folder = try folder()
        let draft = TaskComposerDraft()
        draft.text = "이것 좀 봐"
        draft.attachments = [.localImage(try file("a.png", Data(Self.png), in: folder)),
                             .localImage(folder.appending(path: "gone.png"))]
        let before = draft.snapshot
        let message = await draft.takeWhenReady(for: Self.claude) {
            XCTFail("nothing is taken")
            return nil
        }?.value
        XCTAssertNil(message)
        XCTAssertEqual(draft.snapshot, before)
        XCTAssertEqual(draft.notice, L10n.format("Attachment could not be read: %@", "gone.png"))
        XCTAssertFalse(draft.isCheckingFiles)
    }

    @MainActor
    func testWhatIsTypedWhileFilesAreCheckedStays() async throws {
        let folder = try folder()
        let draft = TaskComposerDraft()
        draft.text = "first"
        draft.attachments = [.localImage(try file("a.png", Data(Self.png), in: folder))]
        let checking = Task { @MainActor in
            await draft.takeWhenReady(for: Self.claude) {
                let sent = draft.submission
                draft.clear()
                return .codexDraft(sent, .automatic)
            }?.value
        }
        while !draft.isCheckingFiles { await Task.yield() }
        draft.text = "first and more"
        let message = await checking.value
        guard case let .codexDraft(sent, _)? = message else { return XCTFail("nothing was sent") }
        XCTAssertEqual(sent.text, "first")
        XCTAssertEqual(sent.imageURLs.count, 1)
        XCTAssertEqual(draft.text, "and more", "only what was typed afterwards is left")
        XCTAssertTrue(draft.attachments.isEmpty)
    }

    @MainActor
    func testAMessageHasTheWordsAndFilesOfItsPress() async throws {
        let folder = try folder()
        let draft = TaskComposerDraft()
        draft.text = "first"
        draft.attachments = [.localImage(try file("a.png", Data(Self.png), in: folder)),
                             .localImage(try file("b.png", Data(Self.png), in: folder))]
        let taking = draft.takeWhenReady(for: Self.claude) {
            let sent = draft.submission
            draft.clear()
            return .codexDraft(sent, .automatic)
        }
        XCTAssertTrue(draft.isCheckingFiles)
        XCTAssertNil(draft.takeWhenReady(for: Self.claude) { nil }, "a second press waits for the first")
        draft.text = "first next"
        draft.attachments.removeLast()
        guard case let .codexDraft(sent, _)? = await taking?.value else { return XCTFail("nothing was sent") }
        XCTAssertEqual(sent.text, "first")
        XCTAssertEqual(sent.imageURLs.count, 2)
        XCTAssertEqual(draft.text, "next")
        XCTAssertTrue(draft.attachments.isEmpty)
        XCTAssertFalse(draft.isCheckingFiles)
    }

    @MainActor
    func testAMessageThatWasNotSentLeavesTheNextPressFree() async {
        let draft = TaskComposerDraft()
        draft.text = "first"
        let refused = await draft.takeWhenReady(for: Self.claude) { nil }?.value
        XCTAssertNil(refused)
        XCTAssertFalse(draft.isCheckingFiles)
        let work = draft.attaching.begin()
        let taking = draft.takeWhenReady(for: Self.claude) {
            XCTFail("nothing is taken")
            return nil
        }
        XCTAssertNotNil(taking)
        Task { draft.attaching.end(work, succeeded: false) }
        let failed = await taking?.value
        XCTAssertNil(failed)
        XCTAssertFalse(draft.isCheckingFiles)
        XCTAssertEqual(draft.text, "first")
    }

    @MainActor
    func testAFileTakenAwayWhileFilesAreCheckedIsStillSentWithTheMessage() async throws {
        let folder = try folder()
        let draft = TaskComposerDraft()
        draft.text = "both"
        draft.attachments = [.localImage(try file("a.png", Data(Self.png), in: folder)),
                             .localImage(try file("b.png", Data(Self.png), in: folder))]
        let checking = Task { @MainActor in
            await draft.takeWhenReady(for: Self.claude) {
                let sent = draft.submission
                draft.clear()
                return .codexDraft(sent, .automatic)
            }?.value
        }
        while !draft.isCheckingFiles { await Task.yield() }
        draft.attachments.removeLast()
        guard case let .codexDraft(sent, _)? = await checking.value else { return XCTFail("nothing was sent") }
        XCTAssertEqual(sent.imageURLs.count, 2)
        XCTAssertTrue(draft.attachments.isEmpty)
    }

    @MainActor
    func testCommentsACommandDoesNotCarryStayInTheDraft() async throws {
        let folder = try folder()
        let draft = TaskComposerDraft()
        let comment = DiffComment(path: "a.txt", workspaceRoot: nil, start: .init(side: .right, line: 1),
                                  end: .init(side: .right, line: 1), diffHunk: nil, body: "여기")
        draft.text = "/review"
        draft.diffComments = [comment]
        draft.attachments = [.localImage(try file("a.png", Data(Self.png), in: folder))]
        let checking = Task { @MainActor in
            await draft.takeWhenReady(for: Self.claude) {
                let sent = draft.submission
                draft.clear()
                return .codexDraft(sent, .automatic)
            }?.value
        }
        while !draft.isCheckingFiles { await Task.yield() }
        draft.text = "/review and more"
        guard case .codexDraft? = await checking.value else { return XCTFail("nothing was sent") }
        XCTAssertEqual(draft.diffComments, [comment])
        XCTAssertEqual(draft.text, "and more")
    }

    @MainActor
    func testAMessageWaitsForWhatIsStillBeingAttached() async throws {
        let folder = try folder(), picture = try file("a.png", Data(Self.png), in: folder)
        for (ending, isAtOnce) in ["attached", "refused", "given up"].flatMap({ [($0, true), ($0, false)] }) {
            let draft = TaskComposerDraft()
            draft.text = "look"
            let work = draft.attaching.begin()
            let sending = try XCTUnwrap(draft.takeWhenReady(for: Self.claude) {
                let sent = draft.submission
                draft.clear()
                return .codexDraft(sent, .automatic)
            })
            XCTAssertTrue(draft.isCheckingFiles)
            if !isAtOnce { for _ in 0..<20 { await Task.yield() } }
            draft.text = "look next"
            switch ending {
            case "attached":
                draft.attachments.append(.localImage(picture))
                draft.attaching.end(work)
            case "refused":
                draft.refuseAttachment("too large")
                draft.attaching.end(work, succeeded: false)
            default:
                draft.attaching.giveUp()
            }
            let message = await sending.value
            XCTAssertFalse(draft.isCheckingFiles, ending)
            guard ending != "refused" else {
                XCTAssertNil(message, ending)
                XCTAssertEqual(draft.text, "look next", ending)
                XCTAssertEqual(draft.notice, "too large", ending)
                continue
            }
            guard case let .codexDraft(sent, _)? = message else { return XCTFail("nothing was sent, \(ending)") }
            XCTAssertEqual(sent.text, "look", ending)
            XCTAssertEqual(sent.imageURLs.count, ending == "attached" ? 1 : 0, ending)
            XCTAssertEqual(draft.text, "next", ending)
            XCTAssertTrue(draft.attachments.isEmpty, ending)
        }
    }

    @MainActor
    func testWhatIsWaitedForAnswersTheSameBeforeAndAfterItHasEnded() async {
        let works = WorkUnderWay()
        XCTAssertNil(works.current)
        let first = works.begin(), second = works.begin(), held = works.current
        works.end(first, succeeded: false)
        XCTAssertTrue(works.isUnderWay)
        let early = Task { await held?.settled() }
        works.end(second)
        XCTAssertFalse(works.isUnderWay)
        let late = await held?.settled(), waited = await early.value, none = await works.settled()
        XCTAssertEqual([late, waited, none], [false, false, true])
        let third = works.begin()
        XCTAssertFalse(works.current === held)
        works.end(third)
        let again = await held?.settled()
        XCTAssertEqual(again, false)
    }

    @MainActor
    func testAPastedPictureIsUnderWayAtOnceAndCanBeGivenUp() async throws {
        let png = Data(Self.png)
        for draft in [TaskComposerDraft(), NewTaskDraft()] as [any ComposerDraftEditing] {
            let pasted = draft.attachPastedImage(policy: Self.claude) { png }
            XCTAssertTrue(draft.attaching.isUnderWay)
            XCTAssertTrue(draft.attachments.isEmpty)
            await pasted?.value
            XCTAssertFalse(draft.attaching.isUnderWay)
            guard case let .localImage(url, _)? = draft.attachments.first else { return XCTFail("not attached") }
            addTeardownBlock { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

            let dropped = draft.attachPastedImage(policy: Self.claude) { nil }
            draft.attaching.giveUp()
            await dropped?.value
            XCTAssertEqual(draft.attachments.count, 1)
            XCTAssertNil(draft.notice, "what was given up tells nothing")

            let broken = draft.attachPastedImage(policy: Self.claude) { nil }
            let settled = await draft.attaching.settled()
            await broken?.value
            XCTAssertFalse(settled)
            XCTAssertEqual(draft.notice, L10n.string("The pasted image could not be attached."))
        }
    }

    @MainActor
    func testOnlyTheSentWordsLeaveTheBox() {
        for (typed, left) in [(["go"], ""), (["go "], ""), (["go", "go on"], "on"), (["go", "gone"], "ne"),
                              (["  go\n next"], "next"), (["g", "gone"], "gone"), (["", "go on"], "go on"), (["now go"], "now go")] {
            let draft = TaskComposerDraft()
            draft.text = "go"
            draft.startSending("go")
            for words in typed { draft.text = words }
            XCTAssertEqual(draft.unsentText(), left, "\(typed)")
        }
        let draft = TaskComposerDraft()
        draft.text = " as it is"
        XCTAssertEqual(draft.unsentText(), " as it is")
    }
}
