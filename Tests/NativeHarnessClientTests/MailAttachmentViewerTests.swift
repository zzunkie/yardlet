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
        let firstLimits = await files.limits
        XCTAssertEqual(firstLimits, [MailAttachmentFiles.asksAbove], "Showing a file reads no more than the size that asks first")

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
        let askedLimits = await files.limits
        XCTAssertEqual(askedLimits.last, MailAttachmentFiles.largest)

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
        let passing = MailAttachmentFiles.passingFolder()
        let earlier = temporary.appending(component: "yardlet-remote-mail-\(UUID().uuidString)")
        for folder in [old, recent, other, passing, earlier] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for folder in [old, passing, earlier] {
            try FileManager.default.setAttributes([.modificationDate: Date() - 2 * MailAttachmentFiles.leftAge], ofItemAtPath: folder.path)
        }

        XCTAssertEqual(Set(MailAttachmentFiles.removeLeft()), Set([old, passing, earlier].map(\.lastPathComponent)),
                       "A file read from another computer is swept like the others")
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "This run's files stay until it ends")
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "The agents' downloads are not the mailbox's")
        MailAttachmentFiles.removeAll()
        XCTAssertFalse(FileManager.default.fileExists(atPath: MailAttachmentFiles.root.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
    }

    func testAFileThatProvesLargerThanItSaidWaitsToBeAskedFor() async throws {
        let unsized = MailAttachment(id: "a", name: "photo.png", size: 0, mimeType: "image/png")
        let understated = MailAttachment(id: "b", name: "scan.png", size: 1024, mimeType: "image/png")
        XCTAssertFalse(MailAttachmentFiles.showsPicture(unsized), "A picture of unknown size is not read on its own")
        let (viewer, files, _) = try await open([unsized, understated], actual: ["b": MailAttachmentFiles.asksAbove + 1])
        let items = viewer.items
        viewer.showPicture(items[0])
        viewer.showPicture(items[1])
        try await waitUntil { await files.limits.count == 1 }
        try await waitUntil { viewer.fetch(of: items[1]) == nil }
        let pictureLimits = await files.limits
        XCTAssertEqual(pictureLimits, [MailAttachmentFiles.pictureLimit], "A preview reads at most 10 MB")
        viewer.showPicture(items[1])
        XCTAssertNil(viewer.fetch(of: items[1]), "A picture found too large is not read again for its preview")
        let refused = await files.limits
        XCTAssertEqual(refused.count, 1)

        viewer.show(items[1])
        try await waitUntil { viewer.fetch(of: items[1]) == .asking }
        XCTAssertTrue(viewer.isOversize(items[1]))
        let limit = ByteCountFormatter.string(fromByteCount: Int64(MailAttachmentFiles.asksAbove), countStyle: .file)
        XCTAssertEqual(MailAttachmentFiles.askingWords(understated, oversize: true),
                       L10n.format("This file is larger than %@. It is downloaded only when you ask.", limit))
        let cancelled = MailAttachment(id: "d", name: "notes.pdf", size: 2_000_000, mimeType: "application/pdf")
        XCTAssertEqual(MailAttachmentFiles.askingWords(cancelled, oversize: false),
                       L10n.format("This file is %@. It is downloaded only when you ask.", MailAttachmentFiles.sizeText(cancelled)),
                       "A small file stopped by Cancel says its own size")
        XCTAssertEqual(MailAttachmentFiles.askingWords(unsized, oversize: false), L10n.string("This file is downloaded only when you ask."))
        let shownLimits = await files.limits
        XCTAssertEqual(shownLimits.last, MailAttachmentFiles.asksAbove)
        viewer.show(items[0])
        viewer.show(items[1])
        XCTAssertEqual(viewer.fetch(of: items[1]), .asking, "What proved large keeps asking")
        viewer.read(items[1], confirmed: true)
        try await waitUntil { if case .ready? = viewer.fetch(of: items[1]) { true } else { false } }
        let confirmed = await files.limits
        XCTAssertEqual(confirmed.last, MailAttachmentFiles.largest)

        let (dragged, draggedFiles, _) = try await open([understated], actual: ["b": MailAttachmentFiles.asksAbove + 1])
        let saved = await dragged.file(for: dragged.items[0])
        XCTAssertNotNil(saved, "Saving or dragging a file reads it whole")
        let draggedLimits = await draggedFiles.limits
        XCTAssertEqual(draggedLimits, [MailAttachmentFiles.largest])
    }

    func testTheArrowsStayWithinOneMessage() async throws {
        let first = Self.message([MailAttachment(id: "a", name: "a.txt", size: 6, mimeType: "text/plain")])
        let second = MailMessage(id: "m2", from: MailAddress(address: "ana@example.com"), to: [], cc: [], date: Date(),
                                 subject: "Files", snippet: "", text: "", html: nil,
                                 attachments: ["b", "c"].map { MailAttachment(id: $0, name: "\($0).txt", size: 6, mimeType: "text/plain") },
                                 isDraft: false, isUnread: false)
        let (viewer, _, _) = try await open(messages: [first, second])
        let later = viewer.items.filter { $0.messageID == "m2" }
        viewer.show(later[0])
        XCTAssertEqual(viewer.position?.index, 0)
        XCTAssertEqual(viewer.position?.count, 2)
        viewer.showPrevious()
        XCTAssertEqual(viewer.shown, later[0], "The earlier message's file is not reached from this one")
        viewer.showNext()
        XCTAssertEqual(viewer.shown, later[1])
        viewer.showNext()
        XCTAssertEqual(viewer.shown, later[1])
    }

    func testLeavingTheMailboxDeletesWhatWasRead() async throws {
        let center = MailboxCenter(defaults: nil)
        let ways: [(MailWindowState) -> Void] = [{ $0.leave(center) }, { $0.rest(in: center) }]
        for leave in ways {
            let window = MailWindowState()
            _ = try await open(messages: [Self.message([MailAttachment(id: "a", name: "a.txt", size: 6, mimeType: "text/plain")])],
                               into: window.attachments, center: center)
            let url = try await XCTUnwrapAsync(await window.attachments.file(for: window.attachments.items[0]))
            leave(window)
            XCTAssertTrue(window.attachments.items.isEmpty)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Leaving the mailbox deletes its files at once")
        }
    }

    func testCleaningUpNeverFollowsALink() async throws {
        let manager = FileManager.default
        let outside = temporary.appending(component: "outside")
        try manager.createDirectory(at: outside, withIntermediateDirectories: true)
        let kept = outside.appending(component: "keep.txt")
        try Data("keep".utf8).write(to: kept)
        let old = temporary.appending(component: "yardlet-mail-view-\(UUID().uuidString)")
        try manager.createDirectory(at: old, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: old.appending(component: "link"), withDestinationURL: outside)
        let linked = temporary.appending(component: "yardlet-mail-view-\(UUID().uuidString)")
        try manager.createSymbolicLink(at: linked, withDestinationURL: outside)
        for path in [old.path, outside.path, kept.path] {
            try manager.setAttributes([.modificationDate: Date() - 2 * MailAttachmentFiles.leftAge], ofItemAtPath: path)
        }

        XCTAssertEqual(MailAttachmentFiles.removeLeft(), [old.lastPathComponent])
        XCTAssertEqual(try Data(contentsOf: kept), Data("keep".utf8), "What a link points to is left alone")
        XCTAssertNotNil(try? manager.destinationOfSymbolicLink(atPath: linked.path), "A linked folder is not taken as one of ours")

        MailAttachmentFiles.temporary = temporary.appending(component: "moved")
        try manager.createDirectory(at: MailAttachmentFiles.temporary, withIntermediateDirectories: true)
        try manager.createSymbolicLink(at: MailAttachmentFiles.root, withDestinationURL: outside)
        XCTAssertThrowsError(try MailAttachmentFiles.folder(named: "x"), "A link in the preview folder's place is refused")
        MailAttachmentFiles.removeAll()
        XCTAssertEqual(try Data(contentsOf: kept), Data("keep".utf8))
    }

    func testASavedPreviewKeepsItsMarkAndANameIsOnlyWords() throws {
        let inside = try MailAttachmentFiles.write(Data("png".utf8), named: "logo.png", in: MailAttachmentFiles.folder(named: "1"))
        let outside = temporary.appending(component: "other.png")
        let fromMail = temporary.appending(component: "saved-mail.png")
        let fromElsewhere = temporary.appending(component: "saved-other.png")
        for url in [outside, fromMail, fromElsewhere] { try Data("png".utf8).write(to: url) }
        MailAttachmentFiles.keepMark(from: inside, on: fromMail)
        MailAttachmentFiles.keepMark(from: outside, on: fromElsewhere)
        XCTAssertTrue(Self.isMarked(fromMail), "Save Image on a mail picture marks the copy as downloaded")
        XCTAssertFalse(Self.isMarked(fromElsewhere))

        let remote = MailAttachment(id: "a", name: #"\\attacker.example.com\share\logo.png"#, size: 10, mimeType: "image/png")
        XCTAssertTrue(MailAttachmentFiles.isImage(remote))
        let sources = ["WinUI/MailPane.swift", "WinUI/MailAttachmentPane.swift", "WinUI/MailParts.swift", "WinUI/MailMessageBlock.swift",
                       "WinUI/MailThreadPane.swift", "Views/Mail/MailAttachmentList.swift", "Views/Mail/MailAttachmentPreview.swift",
                       "Presentation/MailAttachmentViewer.swift", "Presentation/MailAttachmentFiles.swift"]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for source in sources {
            let text = try String(contentsOf: root.appending(path: "Sources/NativeHarnessClient/\(source)"), encoding: .utf8)
            XCTAssertFalse(text.contains("fileURLWithPath: item.file.name") || text.contains("fileURLWithPath: file.name")
                           || text.contains("URL(fileURLWithPath: item.file"),
                           "\(source) makes a file address of a sender's file name")
        }
    }

    private static func message(_ files: [MailAttachment]) -> MailMessage {
        MailMessage(id: "m1", from: MailAddress(address: "ana@example.com"), to: [], cc: [], date: Date(),
                    subject: "Files", snippet: "", text: "", html: nil, attachments: files, isDraft: false, isUnread: false)
    }

    private func open(_ files: [MailAttachment], actual: [String: Int] = [:]) async throws
        -> (MailAttachmentViewer, StoredFiles, MailMessage) {
        try await open(messages: [Self.message(files)], actual: actual)
    }

    private func open(messages: [MailMessage], actual: [String: Int] = [:], into viewer: MailAttachmentViewer? = nil,
                      center: MailboxCenter? = nil) async throws -> (MailAttachmentViewer, StoredFiles, MailMessage) {
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
        let transport = StoredFiles(actual: actual)
        let center = center ?? MailboxCenter(defaults: nil)
        center.setAccounts([(account, transport)])
        let key = MailThreadKey(accountID: account.id, threadID: "m1")
        let summary = MailThreadSummary(id: key, subject: "Files", senders: [], snippet: "", date: Date(), messageCount: messages.count,
                                        isUnread: false, isStarred: false, hasAttachments: true, hasDraft: false)
        let viewer = viewer ?? MailAttachmentViewer()
        viewer.follow(MailThread(summary: summary, messages: messages, webURL: nil), in: center)
        return (viewer, transport, messages[0])
    }

    private static func isMarked(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) > 0
    }

    private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T {
        try XCTUnwrap(value)
    }
}

actor StoredFiles: MailAccountTransport {
    private(set) var reads: [String] = []
    private(set) var limits: [Int] = []
    private let actual: [String: Int]
    private let contents: [String: Data]

    init(actual: [String: Int] = [:], contents: [String: Data] = [:]) {
        self.actual = actual
        self.contents = contents
    }

    private var holding = false
    private(set) var waiting = 0
    private(set) var cancelled = 0

    nonisolated var readsAttachments: Bool { true }

    private var ignoresCancelling = false

    func hold(ignoringCancel: Bool = false) {
        holding = true
        ignoresCancelling = ignoringCancel
    }

    func release() { holding = false }

    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        limits.append(limit)
        if holding, ignoresCancelling {
            waiting += 1
            while holding { try? await Task.detached { try await Task.sleep(for: .milliseconds(10)) }.value }
        } else if holding {
            waiting += 1
            do {
                while holding { try await Task.sleep(for: .milliseconds(10)) }
            } catch {
                cancelled += 1
                throw error
            }
        }
        if let size = actual[file.id], size > limit { throw ConnectorResponseLimit(maximumBytes: limit) }
        reads.append(file.id)
        progress(0.5)
        progress(1)
        return contents[file.id] ?? Data("file-\(file.id)".utf8)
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
