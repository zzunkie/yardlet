import Foundation
import XCTest
@testable import NativeHarnessClient

private struct StubbornMailbox: MailAccountTransport {
    var rows: [MailThreadSummary]
    var abilities = MailAbilities.basic
    var refused: Set<String> = []

    func folders() async throws -> [MailFolder] { [MailFolder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: nil)] }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: rows, nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: rows, nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {
        if refused.contains(threadID) { throw MailFailure(kind: .unavailable, message: "The service said no.") }
    }
    func saveDraft(_ composition: MailComposition) async throws -> String { "draft" }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { MailSentDraft(draftKept: false) }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { messageID }
    func changeCursor() async throws -> String { "1" }
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: cursor, changed: false, arrivedThreadIDs: [])
    }
}

@MainActor
final class WindowsMailReadingTests: XCTestCase {
    private let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
    private let undo = WindowsKeyChord.letter("Z")
    private let all = WindowsKeyChord.letter("A")
    private let escape = WindowsKeyChord(WindowsKeyChord.escape)

    private func thread(_ id: String, isUnread: Bool = false) -> MailThreadSummary {
        MailThreadSummary(id: MailThreadKey(accountID: account.id, threadID: id), subject: id,
                          senders: [MailAddress(name: "Min", address: "min@example.org")], snippet: "",
                          date: Date(timeIntervalSince1970: 1_790_000_000), messageCount: 1, isUnread: isUnread,
                          isStarred: false, hasAttachments: false, hasDraft: false)
    }

    private func center(_ rows: [MailThreadSummary], moves: Bool = true, refused: Set<String> = []) async -> MailboxCenter {
        var abilities = MailAbilities.basic
        abilities.movesThreads = moves
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        center.setAccounts([(account, StubbornMailbox(rows: rows, abilities: abilities, refused: refused))])
        await center.refresh()
        return center
    }

    private func settle(_ holds: @MainActor () -> Bool) async throws {
        for _ in 0 ..< 3_000 where !holds() { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(holds())
    }

    private func file(_ id: String, _ name: String, size: Int = 1_000) -> MailAttachment {
        MailAttachment(id: id, name: name, size: size, mimeType: "application/octet-stream")
    }

    func testKeysAreLeftToAFieldBeingEdited() {
        let place = WindowsMailKey.Place(showsFolders: true, isPicking: true, canUndo: true, isInField: true)
        for chord in [undo, all, escape] { XCTAssertNil(WindowsMailKey.of(chord, at: place)) }
    }

    func testUndoNeedsAStepAndNoMessageBeingWritten() {
        XCTAssertEqual(WindowsMailKey.of(undo, at: .init(canUndo: true)), .undo)
        XCTAssertEqual(WindowsMailKey.of(undo, at: .init(showsFile: true, canUndo: true)), .undo)
        XCTAssertNil(WindowsMailKey.of(undo, at: .init(canUndo: false)))
        XCTAssertNil(WindowsMailKey.of(undo, at: .init(isWriting: true, canUndo: true)))
        XCTAssertNil(WindowsMailKey.of(.letter("Z", shift: true), at: .init(canUndo: true)))
    }

    func testSelectAllIsLeftToAMessagesWords() {
        XCTAssertEqual(WindowsMailKey.of(all, at: .init()), .pickAll)
        XCTAssertNil(WindowsMailKey.of(all, at: .init(isInWords: true)))
        XCTAssertNil(WindowsMailKey.of(all, at: .init(showsFile: true)))
        XCTAssertNil(WindowsMailKey.of(all, at: .init(isWriting: true)))
    }

    func testEscapeClosesTheMailboxesBeforeItEndsTheSelection() {
        XCTAssertEqual(WindowsMailKey.of(escape, at: .init(showsFolders: true, isPicking: true)), .closeFolders)
        XCTAssertEqual(WindowsMailKey.of(escape, at: .init(isPicking: true)), .endPicking)
        XCTAssertNil(WindowsMailKey.of(escape, at: .init(showsFile: true, isPicking: true)))
        XCTAssertNil(WindowsMailKey.of(escape, at: .init()))
    }

    func testTheSelectionOffersWhatItsMailboxCanDo() async {
        let rows = [thread("one", isUnread: true), thread("two")]
        let able = await center(rows), plain = await center(rows, moves: false)
        let inbox = MailThreadMenu(rows, role: .inbox, in: able)
        XCTAssertEqual(WindowsMailChoice.offered(by: inbox), [.archive, .delete, .move, .read, .spam])
        XCTAssertEqual(WindowsMailChoice.read.change(in: inbox), .read(true))
        XCTAssertNil(WindowsMailChoice.move.change(in: inbox))
        XCTAssertEqual(WindowsMailChoice.offered(by: MailThreadMenu(rows, role: .inbox, in: plain)), [.archive, .read])
        XCTAssertEqual(WindowsMailChoice.offered(by: MailThreadMenu(rows, role: .trash, in: able)), [.untrash, .move, .read])
        XCTAssertEqual(WindowsMailChoice.offered(by: MailThreadMenu(rows, role: .spam, in: able)),
                       [.notSpam, .delete, .move, .read])
        let seen = MailThreadMenu([thread("two")], role: .inbox, in: able)
        XCTAssertEqual(WindowsMailChoice.read.change(in: seen), .read(false))
        XCTAssertNotEqual(WindowsMailChoice.read.title(in: seen), WindowsMailChoice.read.title(in: inbox))
    }

    func testPicturesTakeARowOfTheirOwnInTheNextDesign() {
        let files = [file("a", "note.txt"), file("b", "view.png"), file("c", "plan.pdf"), file("d", "big.png", size: 90_000_000)]
        XCTAssertEqual(WindowsMailFileRows.of(files, picturesFirst: true), [[1, 2], [0, 3]])
        XCTAssertEqual(WindowsMailFileRows.of(files, picturesFirst: false), [[0, 1, 2, 3]])
        XCTAssertEqual(WindowsMailFileRows.of([files[0]], picturesFirst: true), [[0]])
        XCTAssertEqual(WindowsMailFileRows.of([], picturesFirst: true), [])
    }

    func testTheFootTellsWhatWasDoneAndWhatWasRefused() async throws {
        let rows = [thread("one"), thread("two"), thread("three")]
        let center = await center(rows, refused: ["two", "three"])
        let window = MailWindowState()
        XCTAssertEqual(WindowsMailNoticeWords.of(window, in: center), WindowsMailNoticeWords())
        window.apply(.archived, to: rows.map(\.id), in: center)
        try await settle { window.changeFailures > 0 }
        let words = WindowsMailNoticeWords.of(window, in: center)
        XCTAssertEqual(words.failure, L10n.counted(2, "%lld conversation could not be changed",
                                                   "%lld conversations could not be changed") + ". The service said no.")
        XCTAssertEqual(words.undo?.words, L10n.counted(1, "%lld conversation archived", "%lld conversations archived"))
        XCTAssertFalse(words.isAboveReply)
        window.undo(in: center)
        try await settle { center.undo.toast == nil && window.changeFailures == 0 }
        XCTAssertEqual(WindowsMailNoticeWords.of(window, in: center), WindowsMailNoticeWords())
    }
}
