import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailAttachmentViewerTests: XCTestCase {
    private var temporary: URL!
    private var kept: URL!

    override func setUp() async throws {
        kept = MailAttachmentFiles.temporary
        temporary = FileManager.default.temporaryDirectory.appending(component: "mail-view-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        MailAttachmentFiles.temporary = temporary
    }

    override func tearDown() async throws {
        MailAttachmentFiles.temporary = kept
        try? FileManager.default.removeItem(at: temporary)
    }

    func testAFileIsReadOnceMarkedAndGoneWhenTheMessageCloses() async throws {
        let small = MailAttachment(id: "a", name: "../report.pdf", size: 9, mimeType: "application/pdf")
        let large = MailAttachment(id: "b", name: "film.mov", size: MailAttachmentFiles.asksAbove + 1, mimeType: "video/quicktime")
        let huge = MailAttachment(id: "c", name: "disk.img", size: MailAttachmentFiles.largest + 1, mimeType: "application/octet-stream")
        let (viewer, files, _) = try await open([small, large, huge])
        let items = viewer.items
        XCTAssertEqual(items.map(\.file.id), ["a", "b", "c"])

        viewer.show(items[0])
        let url = try await XCTUnwrapAsync(await viewer.file(for: items[0]))
        XCTAssertEqual(url.lastPathComponent, "report.pdf")
        XCTAssertEqual(try Data(contentsOf: url), Data("file-a".utf8))
        XCTAssertTrue(url.path.hasPrefix(MailAttachmentFiles.root.path))
        XCTAssertTrue(Self.isMarked(url), "A file read from mail carries the downloaded mark")
        _ = await viewer.file(for: items[0])
        let afterFirst = await files.reads
        XCTAssertEqual(afterFirst, ["a"], "A file is read once while its message is open")

        viewer.showNext()
        XCTAssertEqual(viewer.shown, items[1])
        XCTAssertEqual(viewer.fetch(of: items[1]), .asking, "A file over 25 MB waits to be asked for")
        viewer.showNext()
        XCTAssertEqual(viewer.fetch(of: items[2]), .tooLarge)
        let beforeAsking = await files.reads
        XCTAssertEqual(beforeAsking, ["a"])
        viewer.read(items[1], confirmed: true)
        try await waitUntil { if case .ready? = viewer.fetch(of: items[1]) { true } else { false } }
        let afterAsking = await files.reads
        XCTAssertEqual(afterAsking, ["a", "b"])

        viewer.follow(nil, in: MailboxCenter(defaults: nil))
        XCTAssertNil(viewer.shown)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Closing the message deletes what was read of it")
    }

    func testSavingAllKeepsEveryFileBesideTheOthersAndMarksIt() async throws {
        let first = MailAttachment(id: "a", name: "quote.pdf", size: 6, mimeType: "application/pdf")
        let second = MailAttachment(id: "b", name: "quote.pdf", size: 6, mimeType: "application/pdf")
        let third = MailAttachment(id: "c", name: "CON", size: 6, mimeType: "text/plain")
        let (viewer, _, message) = try await open([first, second, third])
        let folder = temporary.appending(component: "Saved")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("old".utf8).write(to: folder.appending(component: "quote.pdf"))

        let saved = await viewer.saveAll(viewer.items(of: message), to: folder)
        XCTAssertEqual(saved, 3)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(names, ["attachment-CON", "quote 2.pdf", "quote 3.pdf", "quote.pdf"])
        XCTAssertEqual(try Data(contentsOf: folder.appending(component: "quote.pdf")), Data("old".utf8), "Nothing is written over")
        XCTAssertEqual(try Data(contentsOf: folder.appending(component: "quote 3.pdf")), Data("file-b".utf8))
        XCTAssertTrue(Self.isMarked(folder.appending(component: "quote 2.pdf")))
    }

    func testQuittingDeletesThisRunsFilesAndStartingDeletesOldRunsOnly() async throws {
        let (viewer, _, _) = try await open([MailAttachment(id: "a", name: "a.txt", size: 6, mimeType: "text/plain")])
        let url = try await XCTUnwrapAsync(await viewer.file(for: viewer.items[0]))
        let old = temporary.appending(component: "yardlet-mail-view-\(UUID().uuidString)")
        let recent = temporary.appending(component: "yardlet-mail-view-\(UUID().uuidString)")
        let other = temporary.appending(component: "yardlet-mail-\(UUID().uuidString)")
        for folder in [old, recent, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FileManager.default.setAttributes([.modificationDate: Date() - 2 * MailAttachmentFiles.leftAge], ofItemAtPath: old.path)

        XCTAssertEqual(MailAttachmentFiles.removeLeft(), [old.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "This run's files stay until it ends")
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "The agents' downloads are not the mailbox's")
        MailAttachmentFiles.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: MailAttachmentFiles.root.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
    }

    private func open(_ files: [MailAttachment]) async throws -> (MailAttachmentViewer, StoredFiles, MailMessage) {
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
        let transport = StoredFiles()
        let center = MailboxCenter(defaults: nil)
        center.setAccounts([(account, transport)])
        let message = MailMessage(id: "m1", from: MailAddress(address: "ana@example.com"), to: [], cc: [], date: Date(),
                                  subject: "Files", snippet: "", text: "", html: nil, attachments: files, isDraft: false,
                                  isUnread: false)
        let key = MailThreadKey(accountID: account.id, threadID: "m1")
        let summary = MailThreadSummary(id: key, subject: "Files", senders: [], snippet: "", date: Date(), messageCount: 1,
                                        isUnread: false, isStarred: false, hasAttachments: true, hasDraft: false)
        let viewer = MailAttachmentViewer()
        viewer.follow(MailThread(summary: summary, messages: [message], webURL: nil), in: center)
        return (viewer, transport, message)
    }

    private static func isMarked(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) > 0
    }

    private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T {
        try XCTUnwrap(value)
    }
}

private actor StoredFiles: MailAccountTransport {
    private(set) var reads: [String] = []

    nonisolated var readsAttachments: Bool { true }

    func attachment(_ file: MailAttachment, of messageID: String,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        reads.append(file.id)
        progress(0.5)
        progress(1)
        return Data("file-\(file.id)".utf8)
    }

    func folders() async throws -> [MailFolder] { [] }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: "") }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}
    func saveDraft(_ composition: MailComposition) async throws -> String { "" }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { MailSentDraft(draftKept: false) }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { messageID }
    func changeCursor() async throws -> String { "" }
    func changes(since cursor: String) async throws -> MailChanges { MailChanges(cursor: "", changed: false, arrivedThreadIDs: []) }
}
