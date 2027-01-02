import Foundation
import XCTest
@testable import NativeHarnessClient

private actor Fetches {
    private(set) var most = 0
    private(set) var asked: [String] = []
    private var running = 0

    func fetch(_ url: URL) async -> Data? {
        asked.append(url.absoluteString)
        running += 1
        most = max(most, running)
        try? await Task.sleep(for: .milliseconds(20))
        running -= 1
        return url.path.hasSuffix(".png") ? Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3]) : Data("<html>".utf8)
    }
}

@MainActor
final class WindowsMailMessageTests: XCTestCase {
    private let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
    private let sender = MailAddress(name: "Northwind News", address: "news@northwind.example")
    private let suite = "YardletTests-mail-message-\(UUID().uuidString)"
    private let print = WindowsKeyChord.letter("P")
    private let escape = WindowsKeyChord(WindowsKeyChord.escape)

    override func tearDown() {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func message(_ id: String, from: MailAddress? = nil, isDraft: Bool = false, leaves: Bool = true) -> MailMessage {
        var message = MailMessage(id: id, from: from ?? sender, to: [], cc: [], date: Date(timeIntervalSince1970: 1_790_000_000),
                                  subject: "News", snippet: "", text: "News", html: "<p>News</p>", attachments: [],
                                  isDraft: isDraft, isUnread: false)
        if leaves {
            message.unsubscribe = MailUnsubscribe(list: "<https://northwind.example/u>", post: MailUnsubscribe.oneClickValue)
        }
        return message
    }

    private func thread(_ messages: [MailMessage]) -> MailThread {
        let summary = MailThreadSummary(
            id: MailThreadKey(accountID: account.id, threadID: "t"), subject: "News", senders: [sender], snippet: "",
            date: Date(timeIntervalSince1970: 1_790_000_000), messageCount: messages.count, isUnread: false, isStarred: false,
            hasAttachments: false, hasDraft: false)
        return MailThread(summary: summary, messages: messages, webURL: nil)
    }

    private func center() throws -> MailboxCenter {
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        center.setAccounts([(account, MailEnclosedFiles(files: [:]))])
        center.keepPictureSenders(in: .init(defaults: try XCTUnwrap(UserDefaults(suiteName: suite))))
        return center
    }

    func testPrintingHasItsKeyAndOnlyEscapeWhileItIsShown() {
        XCTAssertEqual(WindowsMailKey.of(print, at: .init(canPrint: true)), .print)
        XCTAssertEqual(WindowsMailKey.of(print, at: .init(canPrint: true, isInField: true)), .print)
        XCTAssertNil(WindowsMailKey.of(print, at: .init()))
        XCTAssertNil(WindowsMailKey.of(.letter("P", shift: true), at: .init(canPrint: true)))
        let shown = WindowsMailKey.Place(showsFolders: true, isPicking: true, canUndo: true, canPrint: true, isPrinting: true)
        XCTAssertEqual(WindowsMailKey.of(escape, at: shown), .closePrint)
        for letter in ["P", "Z", "A"] as [Unicode.Scalar] { XCTAssertNil(WindowsMailKey.of(.letter(letter), at: shown)) }
        XCTAssertEqual(WindowsMailKey.of(.letter("A"), at: .init()), .pickAll)
        XCTAssertNil(WindowsMailKey.of(.letter("A"), at: .init(showsFolders: true)), "The list is covered by the mailboxes")
    }

    func testAnOpenSpamMessageStaysSpamWhenAnotherMailboxIsChosen() throws {
        let center = try center(), window = MailWindowState()
        center.setLoadsPictures(true, from: sender, in: account.id)
        var spam = thread([message("m")])
        spam.summary.folderIDs = ["INBOX"]
        window.thread = spam
        XCTAssertEqual(window.readingRole(in: center), .inbox)
        spam.summary.folderIDs = ["SPAM"]
        window.thread = spam
        for mailbox in [MailboxSelection.allInboxes, .folder(accountID: account.id, folderID: "INBOX")] {
            window.mailbox = mailbox
            XCTAssertEqual(window.readingRole(in: center), .spam)
        }
        let reading = WindowsMailReading.of(spam, account: account, role: window.readingRole(in: center), in: window, center)
        XCTAssertEqual(reading["m"], .init())
    }

    func testAFailedUnsubscribeIsKeptAndToldOnceItsMessageIsLeft() async throws {
        let center = try center(), window = MailWindowState(), gate = DispatchSemaphore(value: 0)
        let first = thread([message("m")]), message = first.messages[0]
        let way = try XCTUnwrap(message.unsubscribe?.way)
        let request = MailUnsubscribeRequest(fetcher: PublicWebPageFetcher { _ in
            gate.wait()
            return false
        })
        func ask(leaving: Bool) async {
            window.thread = first
            let asked = Task { await window.reading.unsubscribe(message, by: way, in: account.id, center, request: request) }
            while center.unsubscribing(from: message, in: account.id) != .sending { await Task.yield() }
            await window.reading.unsubscribe(message, by: way, in: account.id, center, request: request)
            window.thread = nil
            if !leaving { window.thread = first }
            gate.signal()
            await asked.value
        }
        await ask(leaving: false)
        XCTAssertEqual(WindowsMailNoticeWords.of(window, in: center).failure, nil)
        await ask(leaving: true)
        let refusal = MailUnsubscribeRequest.refused.message
        XCTAssertEqual(WindowsMailNoticeWords.of(window, in: center).failure,
                       L10n.format("Unsubscribing from %@ failed", "Northwind News") + ". " + refusal)
        window.closeFailureNotice()
        XCTAssertNil(WindowsMailNoticeWords.of(window, in: center).failure)
        XCTAssertEqual(center.unsubscribing(from: message, in: account.id), .failed(refusal))
        center.setAccounts([])
        XCTAssertNil(center.unsubscribing(from: message, in: account.id))
    }

    func testAMessageSaysHowItIsLeftAndThatItsImagesAreBlocked() throws {
        let center = try center(), window = MailWindowState()
        let own = message("own", from: MailAddress(name: nil, address: "Dana@Example.com"))
        let thread = thread([message("old"), own, message("draft", isDraft: true), message("new")])
        func reading(_ role: MailFolderRole = .inbox) -> [String: WindowsMailReading] {
            WindowsMailReading.of(thread, account: account, role: role, in: window, center)
        }
        XCTAssertEqual(Set(reading().keys), ["draft", "new"])
        window.reading.expanded = ["old", "own"]
        XCTAssertEqual(Set(reading().keys), ["old", "own", "draft", "new"])
        let way = try XCTUnwrap(message("new").unsubscribe?.way)
        XCTAssertEqual(reading()["new"], .init(keepsSender: true, way: way))
        XCTAssertEqual(reading()["own"], .init(keepsSender: true))
        XCTAssertEqual(reading()["draft"], .init(keepsSender: true))
        XCTAssertEqual(reading(.spam)["new"], .init())
        center.unsubscribes[account.id] = ["new": .sending]
        window.reading.picturesOnce = ["old"]
        XCTAssertEqual(reading()["new"]?.unsubscribing, .sending)
        XCTAssertEqual(reading().filter(\.value.loadsPictures).map(\.key), ["old"])
        center.setLoadsPictures(true, from: sender, in: account.id)
        XCTAssertEqual(Set(reading().filter(\.value.loadsPictures).map(\.key)), ["old", "draft", "new"])
        XCTAssertEqual(reading(.spam).filter(\.value.loadsPictures).map(\.key), ["old"])
    }

    func testTheBarsFollowTheMessage() throws {
        let way = try XCTUnwrap(message("m").unsubscribe?.way)
        func bars(_ reading: WindowsMailReading, hasPictures: Bool = true) -> [WindowsMailBar] {
            WindowsMailBar.of(reading, sender: sender, hasPictures: hasPictures)
        }
        XCTAssertEqual(bars(.init(keepsSender: true, way: way)), [.offer(way), .pictures(sender, keepsSender: true)])
        XCTAssertEqual(bars(.init(way: way, unsubscribing: .sending), hasPictures: false), [.sending])
        XCTAssertEqual(bars(.init(way: way, unsubscribing: .done)), [.done, .pictures(sender, keepsSender: false)])
        XCTAssertEqual(bars(.init(loadsPictures: true, way: way, unsubscribing: .failed("No"))), [.failed("No", way)])
        XCTAssertEqual(bars(.init(loadsPictures: true)), [])
        XCTAssertEqual(bars(.init(isEnclosed: true)), [.blocked])
        XCTAssertEqual(WindowsMailBar.blocked.words, WindowsMailBar.pictures(sender, keepsSender: true).words)
        XCTAssertEqual(WindowsMailBar.failed("No", way).words, "No")
    }

    func testOnlyAnAnswerIsSaidAndOnce() throws {
        let way = try XCTUnwrap(message("m").unsubscribe?.way), pictures = WindowsMailBar.pictures(sender, keepsSender: true)
        XCTAssertNil(WindowsMailBar.news([.offer(way), pictures], after: []))
        XCTAssertEqual(WindowsMailBar.news([.sending, pictures], after: [.offer(way), pictures]), WindowsMailBar.sending.words)
        XCTAssertNil(WindowsMailBar.news([.sending], after: [.sending, pictures]))
        XCTAssertEqual(WindowsMailBar.news([.failed("No", way)], after: [.sending]), "No")
        XCTAssertEqual(WindowsMailBar.news([.done], after: [.sending]), WindowsMailBar.done.words)
    }

    func testABarsButtonsStandBesideTheWordsWhileTheyFit() {
        XCTAssertTrue(MailLook.barFits(label: 100, actions: [], gap: 12, spacing: 8, in: 112))
        XCTAssertTrue(MailLook.barFits(label: 100, actions: [50, 60], gap: 12, spacing: 8, in: 230))
        XCTAssertFalse(MailLook.barFits(label: 100, actions: [50, 60], gap: 12, spacing: 8, in: 229))
    }

    func testThePrintedPageIsFilledWithItsMessages() async throws {
        let document = MailPrintDocument(thread([message("a"), message("b")]), account: account,
                                         messages: [message("a"), message("b")]) { _ in false }
        let words = try await WindowsMailPrint.filling(document, with: [:])
        let call = try JSONDecoder().decode(JSONValue.self, from: Data(words.utf8))
        XCTAssertEqual(call["awaitPromise"], .bool(true))
        XCTAssertEqual(call["returnByValue"], .bool(true))
        let script = try XCTUnwrap(call["expression"]?.stringValue)
        XCTAssertTrue(script.hasPrefix("(async bodies => {"))
        XCTAssertTrue(script.contains(MailPrintDocument.fillScript))
        let bodies = try XCTUnwrap(script.range(of: "})(", options: .backwards))
        let handed = try JSONDecoder().decode([String].self, from: Data(script[bodies.upperBound...].dropLast().utf8))
        XCTAssertEqual(handed, document.bodies(with: [:]))
        XCTAssertEqual(WindowsMailPrint.filled(#"{"result":{"type":"number","value":2,"description":"2"}}"#), 2)
        XCTAssertNil(WindowsMailPrint.filled(#"{"result":{"type":"object"},"exceptionDetails":{"text":"Uncaught"}}"#))
        XCTAssertNil(WindowsMailPrint.filled(""))
    }

    func testThePaperIsTheOneOfTheCountry() {
        for setting in ["1", "5"] { XCTAssertEqual(WindowsMailPrint.Paper.of(setting), .letter) }
        for setting in ["8", "9", ""] { XCTAssertEqual(WindowsMailPrint.Paper.of(setting), .a4) }
        XCTAssertEqual(WindowsMailPrint.Paper.a4.width, 8.27, accuracy: 0.01)
        XCTAssertEqual(WindowsMailPrint.Paper.a4.height, 11.69, accuracy: 0.01)
        XCTAssertEqual(WindowsMailPrint.margin, 7.0 / 12, accuracy: 0.001)
    }

    func testPicturesForPrintAreFetchedAFewAtATime() async {
        let fetches = Fetches()
        let wanted = (0 ..< 20).map { "https://northwind.example/\($0).png?a=1&amp;b=2" } + ["https://northwind.example/page"]
        let loaded = await MailPrintPictures.load(wanted) { await fetches.fetch($0) }
        XCTAssertEqual(Set(loaded.keys), Set(wanted.dropLast()))
        XCTAssertTrue(loaded.values.allSatisfy { $0.hasPrefix("data:image/png;base64,") })
        let asked = await fetches.asked, most = await fetches.most
        XCTAssertEqual(asked.count, 21)
        XCTAssertTrue(asked.contains("https://northwind.example/3.png?a=1&b=2"))
        XCTAssertLessThanOrEqual(most, MailPrintPictures.parallel)
        let none = await MailPrintPictures.load([]) { await fetches.fetch($0) }
        XCTAssertTrue(none.isEmpty)
    }

    func testAPageIsAsHighAsItsWordsAtEveryTextSize() {
        XCTAssertEqual(WindowsTextScale().pageHeight(600, atLeast: 40, atMost: 1_000), 600)
        XCTAssertEqual(WindowsTextScale().pageHeight(10, atLeast: 40, atMost: 1_000), 40)
        XCTAssertEqual(WindowsTextScale().pageHeight(2_000, atLeast: 40, atMost: 1_000), 1_000)
        XCTAssertEqual(WindowsTextScale(factor: 1.5).pageHeight(601, atLeast: 40, atMost: 1_000), 902)
        XCTAssertEqual(WindowsTextScale(factor: 1.5).pageHeight(2_000, atLeast: 40, atMost: 1_000), 1_500)
    }
}
