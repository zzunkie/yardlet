import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class WindowsMailFileTests: XCTestCase {
    private var temporary = FileManager.default.temporaryDirectory
    private var kept = MailAttachmentFiles.temporary

    override func setUp() async throws {
        kept = MailAttachmentFiles.temporary
        temporary = FileManager.default.temporaryDirectory
            .appending(path: "yardlet-mail-test-\(Foundation.UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        MailAttachmentFiles.temporary = temporary
    }

    override func tearDown() async throws {
        MailAttachmentFiles.temporary = kept
        try? FileManager.default.removeItem(at: temporary)
    }

    func testAFileThatRunsIsOfferedInFileExplorer() {
        for name in ["setup.exe", "invoice.js", "a.bat", "a.lnk", "a.unknown", "a"] {
            XCTAssertEqual(MailAttachmentSaving.openTitle(temporary.appending(path: name)), L10n.string("Show in File Explorer"), name)
        }
        for name in ["보고서.pdf", "photo.png", "a.docx", "a.txt"] {
            XCTAssertEqual(MailAttachmentSaving.openTitle(temporary.appending(path: name)), L10n.string("Open in Another App"), name)
        }
    }

    func testAHostsRefusalOfAFileIsToldInThePersonsLanguage() async {
        let closed = L10n.string("This file can't be opened here.")
        let refusals: [(RemoteError, MailFailure.Kind, String)] = [
            (RemoteError(.notFound, "The file's account is no longer read here"), .gone, closed),
            (RemoteError(.badRequest, "The offset is past the file's end"), .unavailable, closed),
            (RemoteError(.notFound, "지운 메일입니다.", reason: .failed), .gone, "지운 메일입니다."),
            (RemoteError(.notAllowed, "Full access only", reason: .mailCalendar), .unavailable,
             RemoteHostModel.message(for: RemoteError(.notAllowed, "", reason: .mailCalendar), host: "Studio")),
        ]
        for (refusal, kind, words) in refusals {
            let transport = RemoteMailTransport(accountID: Foundation.UUID(),
                                                told: RemoteMailWire.Abilities(.basic, readsAttachments: true),
                                                hostName: "Studio", call: { _, _, _ in Data() },
                                                readPart: { _ in .failure("r", refusal) })
            do {
                _ = try await transport.attachment(file("a", "글.txt"), of: "m", limit: MailAttachmentFiles.asksAbove) { _ in }
                XCTFail("read in spite of: \(refusal.message)")
            } catch {
                XCTAssertEqual((error as? MailFailure)?.kind, kind, refusal.message)
                XCTAssertEqual((error as? MailFailure)?.message, words, refusal.message)
            }
        }
    }

    func testAnOldFileStaysWhenTheNewOneCannotBeWritten() async throws {
        let (viewer, _) = open([file("a", "새 글.txt")])
        let place = temporary.appending(path: "옛 글.txt")
        try Data("old".utf8).write(to: place)
        let held = place.nativePath.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        XCTAssertNotEqual(held, INVALID_HANDLE_VALUE)
        let refused = await viewer.save(viewer.items[0], to: place)
        XCTAssertFalse(refused)
        XCTAssertFalse((viewer.saveFailure ?? "").isEmpty)
        XCTAssertEqual(try Data(contentsOf: place), Data("old".utf8))
        CloseHandle(held)

        let saved = await viewer.save(viewer.items[0], to: place)
        XCTAssertTrue(saved)
        XCTAssertNil(viewer.saveFailure)
        XCTAssertEqual(try Data(contentsOf: place), Data("file-a".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: temporary.nativePath).filter { !$0.hasPrefix("yardlet-") },
                       ["옛 글.txt"], "Nothing else is left beside it")
    }

    func testASaveGoesOnWhenAnotherMailIsChosen() async throws {
        let (viewer, mail) = open([file("a", "one.txt"), file("b", "two.txt")])
        let items = viewer.items, folder = try saved()
        await mail.hold(true)
        let saving = Task { await viewer.saveAll(items, to: folder) }
        try await until { await mail.waiting == 1 }
        viewer.follow(nil, in: MailboxCenter(defaults: nil))
        XCTAssertTrue(viewer.items.isEmpty)
        await mail.hold(false)
        let count = await saving.value
        XCTAssertEqual(count, 2)
        XCTAssertNil(viewer.saveFailure)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath).sorted(), ["one.txt", "two.txt"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: MailAttachmentFiles.root.nativePath), [],
                       "What was read for it is gone with it")
    }

    func testASaveAskedForBeforeAnotherMailIsChosenIsKept() async throws {
        let (viewer, _) = open([file("a", "one.txt")])
        let place = try saved().appending(path: "one.txt")
        let isSaved = await viewer.save(viewer.items[0]) {
            viewer.follow(nil, in: MailboxCenter(defaults: nil))
            return place
        }
        XCTAssertTrue(isSaved)
        XCTAssertEqual(try Data(contentsOf: place), Data("file-a".utf8))
    }

    func testAFileOnlyLookedAtStopsBeingReadWithItsMail() async throws {
        let (viewer, mail) = open([file("a", "one.txt")])
        await mail.hold(true)
        viewer.show(viewer.items[0])
        try await until { await mail.waiting == 1 }
        viewer.follow(nil, in: MailboxCenter(defaults: nil))
        try await until { await mail.stopped == 1 }
    }

    func testACancelledSaveSaysNothingAndAFailedOneSaysWhy() async throws {
        let large = MailAttachment(id: "a", name: "film.mp4", size: MailAttachmentFiles.asksAbove + 1, mimeType: "video/mp4")
        let (viewer, mail) = open([large, file("b", "two.txt")])
        let items = viewer.items, folder = try saved()
        await mail.hold(true)
        let saving = Task { await viewer.save(items[0], to: folder.appending(path: "film.mp4")) }
        try await until { await mail.waiting == 1 }
        viewer.cancel(items[0])
        let isSaved = await saving.value
        XCTAssertFalse(isSaved)
        XCTAssertNil(viewer.saveFailure)
        XCTAssertEqual(viewer.fetch(of: items[0]), .asking)

        await mail.hold(false)
        await mail.refuse("The server did not answer.")
        let single = await viewer.save(items[1], to: folder.appending(path: "two.txt"))
        XCTAssertFalse(single)
        XCTAssertEqual(viewer.saveFailure, "The server did not answer.")
        let all = await viewer.saveAll(items, to: folder)
        XCTAssertEqual(all, 0)
        XCTAssertEqual(viewer.saveFailure, L10n.format("%lld of %lld files were saved.", Int64(0), Int64(2)))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), [])

        await mail.refuse(nil)
        let gone = folder.appending(path: "no such folder", directoryHint: .isDirectory)
        let none = await viewer.saveAll([items[1]], to: gone)
        XCTAssertEqual(none, 0)
        XCTAssertFalse((viewer.saveFailure ?? "").isEmpty)
    }

    func testASaveReadsOnWhereWhatIsShownStopsToAsk() async throws {
        let (viewer, mail) = open([file("a", "film.mp4")], actual: ["a": MailAttachmentFiles.asksAbove + 1])
        let item = viewer.items[0], place = try saved().appending(path: "film.mp4")
        await mail.hold(true)
        viewer.show(item)
        try await until { await mail.waiting == 1 }
        let saving = Task { await viewer.save(item, to: place) }
        await mail.hold(false)
        let isSaved = await saving.value
        XCTAssertTrue(isSaved)
        XCTAssertEqual(try Data(contentsOf: place), Data("file-a".utf8))
        let reads = await mail.reads
        XCTAssertEqual(reads, ["a", "a"])
        XCTAssertNotNil(viewer.url(of: item))
    }

    func testACancelledReadIsNotBegunAgainByTheSaveThatWaitsForIt() async throws {
        let (viewer, mail) = open([file("a", "one.txt")])
        let item = viewer.items[0], folder = try saved()
        await mail.hold(true)
        viewer.show(item)
        try await until { await mail.waiting == 1 }
        let saving = Task { await viewer.save(item) {
            Task { viewer.cancel(item) }
            return folder.appending(path: "one.txt")
        } }
        let isSaved = await saving.value
        XCTAssertFalse(isSaved)
        XCTAssertNil(viewer.saveFailure)
        let reads = await mail.reads
        XCTAssertEqual(reads, ["a"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), [])
    }

    func testSavingAllWritesOverNothing() async throws {
        let (viewer, _) = open([file("a", "one.txt"), file("b", "ONE.txt")])
        let folder = try saved()
        try Data("old".utf8).write(to: folder.appending(path: "one.txt"))
        let count = await viewer.saveAll(viewer.items, to: folder)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(try Data(contentsOf: folder.appending(path: "one.txt")), Data("old".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath).sorted(),
                       ["ONE 3.txt", "one 2.txt", "one.txt"])
    }

    func testAFileIsTheSameAfterARefreshThatGivesItAnotherID() async throws {
        let account = MailAccount(id: Foundation.UUID(), address: "dana@example.com", provider: .gmail), mail = WaitingMail()
        let center = MailboxCenter(defaults: nil), viewer = MailAttachmentViewer()
        center.setAccounts([(account, mail)])
        viewer.follow(thread([file("a", "one.txt"), file("b", "one.txt"), file("c", "two.txt")], in: account), in: center)
        XCTAssertEqual(Set(viewer.items).count, 3, "Two files of one name are two files")
        viewer.show(viewer.items[1])
        let url = await viewer.file(for: viewer.items[1])
        XCTAssertNotNil(url)

        viewer.follow(thread([file("x", "one.txt"), file("y", "one.txt"), file("z", "two.txt")], in: account), in: center)
        XCTAssertEqual(viewer.items.map(\.file.id), ["x", "y", "z"])
        XCTAssertEqual(viewer.shown?.file.id, "y")
        XCTAssertEqual(viewer.url(of: viewer.items[1]), url)
        let again = await viewer.file(for: viewer.items[1])
        XCTAssertEqual(again, url)
        _ = await viewer.file(for: viewer.items[2])
        let reads = await mail.reads
        XCTAssertEqual(reads, ["b", "z"])

        viewer.follow(thread([file("x", "one.txt")], in: account), in: center)
        XCTAssertNil(viewer.shown)
    }

    func testALongNameIsHeldShortAndMarkedAndSavedWhole() async throws {
        let long = String(repeating: "n", count: 190) + ".txt", (viewer, _) = open([file("a", long)])
        let read = await viewer.file(for: viewer.items[0])
        let url = try XCTUnwrap(read)
        XCTAssertLessThanOrEqual(url.lastPathComponent.utf16.count, MailAttachmentDownload.shortName)
        XCTAssertEqual(url.pathExtension, "txt")
        XCTAssertTrue(try isMarked(url))
        let folder = try saved()
        let count = await viewer.saveAll(viewer.items, to: folder)
        XCTAssertEqual(count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.nativePath), [long])
        XCTAssertTrue(try isMarked(folder.appending(path: long)))
    }

    private func isMarked(_ file: URL) throws -> Bool {
        let stream = KeptFile.extendedPath(of: file, from: 220) + ":Zone.Identifier"
        let handle = stream.withCString(encodedAs: UTF16.self) {
            CreateFileW($0, DWORD(GENERIC_READ), DWORD(FILE_SHARE_READ), nil, DWORD(OPEN_EXISTING), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        }
        guard handle != INVALID_HANDLE_VALUE else { return false }
        CloseHandle(handle)
        return true
    }

    func testArrowsTurnAndEscapeClosesUnlessAFilmHasTheKeyboard() {
        func step(_ command: WindowsShortcut?, escape: Bool = false, count: Int = 3, film: Bool = false) -> MailFileStep? {
            MailFileStep.of(command, isEscape: escape, count: count, isInFilm: film)
        }
        XCTAssertEqual(step(.imagePrevious), .previous)
        XCTAssertEqual(step(.imageNext), .next)
        XCTAssertEqual(step(nil, escape: true), .close)
        XCTAssertEqual(step(nil, escape: true, count: 1, film: true), .close)
        XCTAssertNil(step(.imageNext, count: 1), "With one file the key belongs to what is shown")
        XCTAssertNil(step(.imageNext, film: true))
        XCTAssertNil(step(.imageCopy))
        XCTAssertNil(step(nil))
    }

    func testTheKeyboardStaysInsideAnOpenFile() {
        let all: Set<MailFileKeyboard> = [.close, .previous, .next, .open, .save, .content]
        for place in all { XCTAssertEqual(MailFileKeyboard.place(after: place, usable: all), place) }
        XCTAssertEqual(MailFileKeyboard.place(after: .next, usable: all.subtracting([.next])), .previous)
        XCTAssertEqual(MailFileKeyboard.place(after: .previous, usable: all.subtracting([.previous])), .next)
        XCTAssertEqual(MailFileKeyboard.place(after: .next, usable: [.close, .save]), .close)
        XCTAssertEqual(MailFileKeyboard.place(after: .content, usable: all.subtracting([.content])), .close)
        XCTAssertEqual(MailFileKeyboard.place(after: .open, usable: [.close, .next]), .close)
    }

    func testTheButtonsGoBelowTheNameBeforeTheyPushItOut() {
        XCTAssertEqual(MailFileHeader.layout(in: 700, title: 130, buttons: [160, 60]), .beside)
        XCTAssertEqual(MailFileHeader.layout(in: 400, title: 130, buttons: [160, 60]), .below)
        XCTAssertEqual(MailFileHeader.layout(in: 340, title: 200, buttons: [300, 110]), .stacked)
        XCTAssertEqual(MailFileHeader.layout(in: 340, title: 130, buttons: [0, 80]), .beside, "A hidden button takes no room")
    }

    private func file(_ id: String, _ name: String) -> MailAttachment {
        MailAttachment(id: id, name: name, size: 6, mimeType: "text/plain")
    }

    private func saved() throws -> URL {
        let folder = temporary.appending(path: "저장", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func open(_ files: [MailAttachment], actual: [String: Int] = [:]) -> (MailAttachmentViewer, WaitingMail) {
        let account = MailAccount(id: Foundation.UUID(), address: "dana@example.com", provider: .imap), mail = WaitingMail(actual: actual)
        let center = MailboxCenter(defaults: nil), viewer = MailAttachmentViewer()
        center.setAccounts([(account, mail)])
        viewer.follow(thread(files, in: account), in: center)
        return (viewer, mail)
    }

    private func thread(_ files: [MailAttachment], in account: MailAccount) -> MailThread {
        let message = MailMessage(id: "m1", from: MailAddress(address: "ana@example.com"), to: [], cc: [], date: Date(),
                                  subject: "Files", snippet: "", text: "", html: nil, attachments: files, isDraft: false,
                                  isUnread: false)
        let summary = MailThreadSummary(id: MailThreadKey(accountID: account.id, threadID: "m1"), subject: "Files", senders: [],
                                        snippet: "", date: Date(), messageCount: 1, isUnread: false, isStarred: false,
                                        hasAttachments: true, hasDraft: false)
        return MailThread(summary: summary, messages: [message], webURL: nil)
    }

    private func until(_ isTrue: () async -> Bool) async throws {
        for _ in 0..<500 {
            if await isTrue() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("It did not come")
    }
}

private actor WaitingMail: MailAccountTransport {
    private(set) var reads: [String] = []
    private(set) var waiting = 0
    private(set) var stopped = 0
    private var isHeld = false
    private var refusal: String?
    private let actual: [String: Int]

    init(actual: [String: Int] = [:]) { self.actual = actual }

    nonisolated var readsAttachments: Bool { true }

    func hold(_ holds: Bool) { isHeld = holds }
    func refuse(_ words: String?) { refusal = words }

    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data {
        reads.append(file.id)
        waiting += 1
        defer { waiting -= 1 }
        while isHeld {
            do { try await Task.sleep(for: .milliseconds(5)) } catch {
                stopped += 1
                throw error
            }
        }
        if let refusal { throw MailFailure(kind: .unavailable, message: refusal) }
        if let size = actual[file.id], size > limit { throw ConnectorResponseLimit(maximumBytes: limit) }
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
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: "", changed: false, arrivedThreadIDs: [])
    }
}
