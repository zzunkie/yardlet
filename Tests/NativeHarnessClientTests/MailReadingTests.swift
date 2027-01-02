import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailReadingTests: XCTestCase {
    private let fixture = MailFixture()
    private let news = MailAddress(name: "Northwind News", address: "News@Northwind.example")
    private let pixel = "https://img.northwind.example/a.png?x=1&amp;y=2"

    override func setUp() async throws { NewDesign.isOn = true }
    override func tearDown() async throws { NewDesign.isOn = false }

    func testASenderIsRememberedPerAccountOnThisDeviceAndForgottenWithTheAccount() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailPictures-\(UUID().uuidString)")))
        let work = MailFixture.work.id, personal = MailFixture.personal.id
        let center = MailboxCenter(defaults: defaults)
        XCTAssertFalse(center.loadsPictures(from: news, in: work))
        center.setLoadsPictures(true, from: news, in: work)
        center.setLoadsPictures(true, from: MailAddress(name: "Other", address: " news@northwind.example "), in: work)
        center.setLoadsPictures(true, from: MailAddress(address: "not an address"), in: work)
        XCTAssertTrue(center.loadsPictures(from: MailAddress(address: "NEWS@northwind.example"), in: work))
        XCTAssertFalse(center.loadsPictures(from: news, in: personal), "Another account decides for itself")
        XCTAssertEqual(defaults.dictionary(forKey: MailPictureSendersStore.baseKey) as? [String: [String]],
                       [work.uuidString: ["news@northwind.example"]], "Only the address is kept")

        center.setLoadsPictures(true, from: news, in: personal)
        let again = MailboxCenter(defaults: defaults)
        XCTAssertTrue(again.loadsPictures(from: news, in: work))
        again.setEnabled(true)
        again.setEnabled(false)
        XCTAssertTrue(again.loadsPictures(from: news, in: work), "Turning the mailbox off forgets nobody")
        again.forgetAccount(work)
        XCTAssertEqual(MailPictureSendersStore(defaults: defaults).load(), [personal: ["news@northwind.example"]])
        again.forgetPictureSenders(except: [])
        XCTAssertNil(defaults.object(forKey: MailPictureSendersStore.baseKey))

        let remote = MailboxCenter(defaults: nil)
        XCTAssertFalse(remote.keepsPictureSenders)
        remote.keepPictureSenders(in: MailPictureSendersStore(defaults: defaults, host: "host-1"))
        remote.setLoadsPictures(true, from: news, in: work)
        XCTAssertTrue(MailboxCenter(defaults: defaults).pictureSenders.isEmpty, "A paired computer's accounts are kept apart")
        remote.forgetEverything()
        XCTAssertTrue(MailPictureSendersStore(defaults: defaults, host: "host-1").load().isEmpty)
    }

    func testBlockingAgainWorksAtOnceAndSpamNeverLoadsByItself() throws {
        let (center, window, thread) = try open([message("a", html: "<img src=\"\(pixel)\">")])
        let message = thread.messages[0], account = MailFixture.work.id
        func loads(_ role: MailFolderRole = .inbox) -> Bool { window.reading.loadsPictures(in: message, of: account, role: role, center) }
        func items() -> [MailThreadMenu.Item] { MailThreadMenu.items(for: [thread.summary], in: window, center, opensTabs: false, offersReading: true) }
        XCTAssertFalse(loads())
        XCTAssertTrue(items().contains(.print) && items().contains(.savePDF))
        XCTAssertFalse(items().contains(.blockPictures(news)))
        XCTAssertFalse(MailThreadMenu.items(for: [thread.summary], in: window, center, opensTabs: false).contains(.print),
                       "A reading side without these offers none")
        window.reading.picturesOnce.insert("a")
        XCTAssertTrue(loads())
        XCTAssertFalse(center.loadsPictures(from: news, in: account), "Once is not always")
        center.setLoadsPictures(true, from: news, in: account)
        XCTAssertTrue(items().contains(.blockPictures(news)))
        window.blockPictures(from: news, in: center)
        XCTAssertFalse(loads())
        XCTAssertFalse(items().contains(.blockPictures(news)))
        center.setLoadsPictures(true, from: news, in: account)
        XCTAssertTrue(loads())
        XCTAssertFalse(loads(.spam))
        window.thread = nil
        XCTAssertFalse(items().contains(.print), "Only the conversation being read is printed")
    }

    func testPrintHoldsOnlyOpenMessagesAndOnlyPicturesThatWereAllowed() throws {
        let second = "https://img.other.example/b.png"
        let (center, window, thread) = try open([
            message("folded", html: "<p>FOLDED</p><img src='https://img.northwind.example/folded.png'>"),
            message("allowed", html: "<p>ALLOWED</p><img src=\"\(pixel)\" srcset=\"https://img.northwind.example/2x.png 2x\">"
                        + "<div style=\"background:url(&quot;https://img.northwind.example/bg.png&quot;)\"></div>"),
            message("last", html: "<script>alert(1)</script><p>LAST</p><img src=\(second)>", from: MailFixture.haneul),
        ])
        window.reading.expanded = ["allowed"]
        window.reading.picturesOnce = ["allowed"]
        let document = try XCTUnwrap(MailPrintDocument(window, center))
        XCTAssertEqual(document.sections.count, 2)
        XCTAssertFalse(document.sections.contains { $0.html.contains("FOLDED") })
        XCTAssertEqual(window.reading.expanded, ["allowed"], "Printing opens nothing")
        XCTAssertEqual(document.wanted, [pixel, "https://img.northwind.example/bg.png"])
        XCTAssertFalse(document.sections[0].html.contains("srcset"))
        XCTAssertTrue(document.page.contains("img-src data: cid:;"))
        let png = "data:image/png;base64,AAAA"
        let bodies = document.bodies(with: [pixel: png, second: png])
        XCTAssertTrue(bodies[0].contains("src=\"\(png)\""))
        XCTAssertFalse(bodies[1].contains(png), "A message whose images are blocked gets none")
        XCTAssertEqual(MailPrintDocument.address(pixel)?.absoluteString, "https://img.northwind.example/a.png?x=1&y=2")
        XCTAssertNil(MailPrintDocument.dataURI(Data("<svg/>".utf8)))
        XCTAssertEqual(thread.messages.count, 3)

        let plain = MailPrintDocument(thread, account: MailFixture.work, messages: [message("t", text: "1 < 2 & 3")]) { _ in true }
        XCTAssertTrue(plain.sections[0].html.contains("1 &lt; 2 &amp; 3"))
        window.composition = MailComposition(accountID: MailFixture.work.id)
        XCTAssertNil(MailPrintDocument(window, center))
    }

    func testSpamOpenedFromASearchStaysSpamAndAnUnknownPlaceTrustsNobody() throws {
        let outlook = MailAccount(id: UUID(), address: "dana@contoso.example", provider: .outlook)
        func opened(_ account: MailAccount, known: Bool = true, found: [String]?, held: [String]?) throws -> (MailboxCenter, MailWindowState) {
            let (center, window, _) = try open([message("a", html: "<img src=\"\(pixel)\">")], account: account)
            if known {
                center.folders = [account.id: [MailFolder(id: "in", name: "Inbox", role: .inbox), MailFolder(id: "junk", name: "Junk", role: .spam),
                                               MailFolder(id: "out", name: "Sent", role: .sent), MailFolder(id: "bin", name: "Deleted", role: .trash),
                                               MailFolder(id: "own", name: "Work", role: .label)]]
            }
            center.setLoadsPictures(true, from: news, in: account.id)
            window.thread?.summary.folderIDs = held
            var listed = try XCTUnwrap(window.thread?.summary)
            listed.folderIDs = found
            window.selection = listed.id
            window.setResults([listed])
            return (center, window)
        }
        func check(_ window: MailWindowState, _ center: MailboxCenter, _ role: MailFolderRole?, loads: Bool, _ note: String) throws {
            XCTAssertEqual(window.readingRole(in: center), role, note)
            let thread = try XCTUnwrap(window.thread)
            XCTAssertEqual(window.reading.loadsPictures(in: thread.messages[0], of: thread.summary.id.accountID,
                                                        role: window.readingRole(in: center), center), loads, note)
            XCTAssertEqual(try XCTUnwrap(MailPrintDocument(window, center)).wanted, loads ? [pixel] : [], note)
            XCTAssertEqual(MailUnsubscribeBar.isShown(for: thread.messages[0], me: "me@x.example", role: window.readingRole(in: center)), loads, note)
        }
        let cases: [(found: [String]?, held: [String]?, role: MailFolderRole?, loads: Bool)] = [
            (["junk"], ["junk"], .spam, false), (["junk"], nil, .spam, false), (["junk", "out"], ["junk", "out"], .spam, false),
            (["in"], ["in", "junk"], nil, false), (["own", "junk"], ["own", "junk"], nil, false),
            (["elsewhere"], ["elsewhere"], nil, false), (nil, nil, nil, false),
            (["in"], ["in"], .inbox, true), (["bin"], ["bin"], .trash, true), (["in", "out"], nil, .inbox, true), (["own"], ["own"], .label, true),
            (["bin", "junk"], ["bin", "junk"], nil, false), (["in"], ["in", "elsewhere"], nil, false), (["in", "bin"], ["in", "bin"], .inbox, true),
            (["own", "bin"], ["own", "bin"], .label, true), (["bin", "out"], nil, .trash, true), ([], [], nil, false),
        ]
        for (found, held, role, loads) in cases {
            let (center, window) = try opened(outlook, found: found, held: held)
            try check(window, center, role, loads: loads, "\(found ?? []) \(held ?? [])")
        }
        let (center, window) = try opened(MailFixture.work, known: false, found: ["SPAM"], held: ["SPAM"])
        try check(window, center, .spam, loads: false, "Gmail's Spam is known before its mailboxes are read")
        window.clearSearch()
        try check(window, center, .spam, loads: false, "The open message is still in Spam once the search is cleared")

        func place(_ id: String) -> MailboxSelection { .folder(accountID: outlook.id, folderID: id) }
        let leaving: [(from: MailboxSelection, to: MailboxSelection, held: [String]?, role: MailFolderRole?, loads: Bool)] = [
            (place("bin"), place("bin"), ["junk"], .spam, false), (place("bin"), place("bin"), nil, nil, false),
            (place("in"), place("bin"), ["junk"], .spam, false), (place("bin"), place("bin"), ["elsewhere"], nil, false),
            (.allInboxes, .allInboxes, ["bin"], .trash, true), (.allInboxes, place("junk"), ["in"], .inbox, true),
        ]
        for (from, to, held, role, loads) in leaving {
            let (center, window) = try opened(outlook, found: held, held: held)
            window.mailbox = from
            window.clearSearch()
            window.mailbox = to
            try check(window, center, role, loads: loads, "\(held ?? []) left open over \(to)")
        }
        let listing: [(list: String, held: [String]?, role: MailFolderRole?, loads: Bool)] = [
            ("bin", ["bin", "junk"], nil, false), ("bin", ["bin"], .trash, true), ("bin", ["in", "bin"], .trash, true), ("bin", nil, .trash, true),
            ("junk", ["in"], .spam, false), ("junk", nil, .spam, false), ("own", nil, .label, true),
        ]
        for (list, held, role, loads) in listing {
            let (center, window) = try opened(outlook, found: held, held: held)
            window.clearSearch()
            window.mailbox = place(list)
            center.folderLists[place(list)] = [try XCTUnwrap(window.thread?.summary)]
            try check(window, center, role, loads: loads, "\(held ?? []) opened from \(list)")
        }
        for person in [nil, MailFavorite.person(news.address)] {
            let (center, window) = try opened(MailFixture.work, known: false, found: [], held: [])
            window.person = person
            try check(window, center, .archive, loads: true, "An archived Gmail thread has no label of a mailbox")
            window.person = nil
            window.clearSearch()
            try check(window, center, .archive, loads: true, "Nor once the search is cleared")
        }
    }

    func testAPictureAddressInsideAnotherIsReplacedAsOne() throws {
        let outer = "https://img.example.com/bg?src=https://cdn.example.com/very/long/nested/path/that/goes/on/pixel.gif"
        let tail = "https://img.example.com/last.png"
        let html = "<p>A</p><div style=\"background:url('\(outer)')\"></div><img src=\"\(tail)\"><div style=\"background:url('\(outer)')\">"
        XCTAssertEqual(MailPrintDocument.pictures(in: html), [outer, tail])
        let nested = "https://cdn.example.com/very/long/nested/path/that/goes/on/pixel.gif"
        let placed = MailPrintDocument.placing([outer: "data:o", nested: "data:n", tail: "data:t"], in: html)
        XCTAssertEqual(placed, "<p>A</p><div style=\"background:url('data:o')\"></div><img src=\"data:t\"><div style=\"background:url('data:o')\">")
    }

    func testAMessageFileIsNeverLeftToQuickLook() {
        for (name, type) in [("letter", "message/global"), ("letter", "message/rfc822; charset=utf-8"), ("letter.eml", ""), ("a.mht", "")] {
            XCTAssertTrue(MailHTMLDocument.forbidsQuickLook(URL(filePath: "/\(name)"), mimeType: type), "\(name) \(type)")
        }
        XCTAssertFalse(MailHTMLDocument.forbidsQuickLook(URL(filePath: "/letter.docx")))
    }

    func testAnEnclosedMessageIsReadWithItsFilesAndOnlyFiveDeep() async throws {
        XCTAssertNil(MailEnclosedMessage(Data("just words".utf8)))
        XCTAssertNil(MailEnclosedMessage(Data(count: MailEnclosedMessage.sizeLimit + 1)))
        let raw = Self.mail("Level 1", enclosing: Self.mail("Level 2", enclosing: nil))
        let message = try XCTUnwrap(MailEnclosedMessage(Data(raw.utf8)))
        XCTAssertEqual(message.message.subject, "Level 1")
        XCTAssertEqual(message.message.from, MailAddress(name: "Ana", address: "ana@vendor.example"))
        XCTAssertEqual(message.message.date, MIMEDate.parse("2 Nov 2026 00:00 GMT"))
        XCTAssertEqual(message.message.text, "Body of Level 1")
        XCTAssertEqual(message.message.attachments.map(\.name), ["notes.txt", "Level 2.eml"], "An enclosed message stays a file")
        XCTAssertNil(message.message.unsubscribe)
        XCTAssertFalse(message.transport.abilities.movesThreads)
        do {
            try await message.transport.change("x", .trashed)
            XCTFail("An enclosed message cannot be changed")
        } catch { XCTAssertEqual(MailboxCenter.failure(error), .unsupported) }

        var nested = Self.mail("Level 7", enclosing: nil)
        for level in (1...6).reversed() { nested = Self.mail("Level \(level)", enclosing: nested) }
        let file = MailAttachment(id: "f", name: "forwarded.eml", size: nested.utf8.count, mimeType: "message/rfc822")
        let account = MailFixture.work, center = MailboxCenter(defaults: nil)
        center.setAccounts([(account, StoredMessage(data: Data(nested.utf8)))])
        let outer = MailAttachmentViewer()
        defer { outer.leave() }
        outer.follow(fixture.single(account.id, "t", from: news, date: .now, subject: "Fwd", text: "", attachments: [file]), in: center)
        var viewer = outer
        for level in 1...MailEnclosedMessage.depthLimit {
            XCTAssertTrue(viewer.opensEnclosed)
            let item = try XCTUnwrap(viewer.items.first { $0.file.mimeType == "message/rfc822" })
            viewer.show(item)
            try await waitUntil { viewer.url(of: item) != nil }
            let url = try XCTUnwrap(viewer.url(of: item))
            XCTAssertEqual(MailAttachmentStage(.ready(url), mimeType: item.file.mimeType, drawsPreview: false,
                                               readsMessages: viewer.opensEnclosed), .message(url))
            await viewer.readEnclosed(url)
            guard case let .message(read)? = viewer.enclosed?.phase else { return XCTFail("Level \(level) was not read") }
            XCTAssertEqual(read.message.subject, "Level \(level)")
            viewer = try XCTUnwrap(viewer.enclosed?.viewer)
        }
        XCTAssertFalse(viewer.opensEnclosed, "A sixth message is left to another app")
        let url = URL(filePath: "/x.eml")
        XCTAssertEqual(MailAttachmentStage(.ready(url), mimeType: "", drawsPreview: false, readsMessages: viewer.opensEnclosed), .unsupported)
        outer.close()
        XCTAssertNil(outer.enclosed)
        XCTAssertTrue(viewer.items.isEmpty, "Closing lets go of everything inside")
        NewDesign.isOn = false
        XCTAssertFalse(outer.opensEnclosed, "The released design keeps opening it in another app")
    }

    func testDatesInHeadersAreRead() {
        let expected = Date(timeIntervalSince1970: 1_793_577_600)
        for text in ["Mon, 2 Nov 2026 00:00:00 +0000", "2 Nov 2026 09:00 +0900", "Mon, 02 Nov 26 00:00:00 GMT (UTC)", "Sun, 1 Nov 2026 19:00:00 EST"] {
            XCTAssertEqual(MIMEDate.parse(text), expected, text)
        }
        XCTAssertNil(MIMEDate.parse("yesterday"))
    }

    func testTextFilesOfAMessageAreReadByTheSharedPreviewAndOfficeFilesAreNot() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "mail-text-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func read(_ name: String, _ data: Data) throws -> WorkspaceFileDocument? {
            try data.write(to: folder.appending(component: name))
            return try? WorkspaceFileService.read(WorkspaceFileLocation(relativePath: name), in: folder)
        }
        for name in ["a.txt", "a.csv", "a.md", "a.json", "a.log"] {
            XCTAssertEqual(try read(name, Data("# one,two\n".utf8))?.text, "# one,two\n", name)
        }
        XCTAssertEqual(WorkspaceFilePreviewKind(path: "a.csv"), .csv)
        XCTAssertEqual(WorkspaceFilePreviewKind(path: "a.MD"), .markdown)
        for name in ["a.txt", "a.json", "a.log"] { XCTAssertNil(WorkspaceFilePreviewKind(path: name), name) }
        for name in ["a.docx", "a.xlsx"] {
            XCTAssertNil(WorkspaceFileMedia(folder.appending(component: name)), name)
            XCTAssertNil(try read(name, Data([0x50, 0x4B, 3, 4, 0, 0, 0xFF, 0xFE, 0, 1])), name)
        }
    }

    private func message(_ id: String, html: String? = nil, text: String = "", from: MailAddress? = nil) -> MailMessage {
        var message = fixture.message(id, from: from ?? news, to: [MailFixture.me], date: .now, subject: "Autumn", text: text)
        message.html = html
        return message
    }

    private func open(_ messages: [MailMessage], account: MailAccount = MailFixture.work) throws -> (MailboxCenter, MailWindowState, MailThread) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailReading-\(UUID().uuidString)")))
        let thread = fixture.thread(account.id, "t", messages)
        let center = MailboxCenter(defaults: defaults)
        center.setAccounts([(account, FixtureMailTransport(account: account, threads: [thread]))])
        let window = MailWindowState()
        window.thread = thread
        return (center, window, thread)
    }

    static func mail(_ subject: String, enclosing inner: String?) -> String {
        let edge = "edge-" + subject.replacingOccurrences(of: " ", with: "-")
        var lines = ["From: Ana <ana@vendor.example>", "To: dana@acme.example", "Subject: \(subject)", "Date: Mon, 2 Nov 2026 09:00:00 +0900",
                     "List-Unsubscribe: <https://news.example.com/u>", "Content-Type: multipart/mixed; boundary=\"\(edge)\"", "",
                     "--\(edge)", "Content-Type: text/plain; charset=utf-8", "", "Body of \(subject)",
                     "--\(edge)", "Content-Type: text/plain; name=\"notes.txt\"", "Content-Disposition: attachment; filename=\"notes.txt\"", "",
                     "Notes of \(subject)"]
        if let inner { lines += ["--\(edge)", "Content-Type: message/rfc822", "", inner] }
        return (lines + ["--\(edge)--", ""]).joined(separator: "\r\n")
    }
}

private struct StoredMessage: MailAccountTransport {
    let data: Data

    var abilities: MailAbilities { .basic }
    var readsAttachments: Bool { true }

    func attachment(_ file: MailAttachment, of messageID: String, limit: Int,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> Data { data }
    func folders() async throws -> [MailFolder] { [] }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure.gone }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}
    func saveDraft(_ composition: MailComposition) async throws -> String { throw MailFailure.unsupported }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { throw MailFailure.unsupported }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { throw MailFailure.unsupported }
    func changeCursor() async throws -> String { "0" }
    func changes(since cursor: String) async throws -> MailChanges { MailChanges(cursor: cursor, changed: false, arrivedThreadIDs: []) }
}
