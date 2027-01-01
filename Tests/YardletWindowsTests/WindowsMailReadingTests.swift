import Foundation
import Observation
import XCTest
@testable import NativeHarnessClient

private struct StubbornMailbox: MailAccountTransport {
    var rows: [MailThreadSummary]
    var abilities = MailAbilities.basic
    var refused: Set<String> = []
    var readsAttachments = false
    var gate: Gate?

    func folders() async throws -> [MailFolder] {
        let own = await gate?.folders ?? []
        return [("INBOX", MailFolderRole.inbox), ("TRASH", .trash), ("SPAM", .spam)].map {
            MailFolder(id: $0.0, name: $0.0, role: $0.1, unreadCount: nil)
        } + own.map { MailFolder(id: $0, name: $0, role: .label, unreadCount: nil) }
    }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: rows, nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: rows, nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {
        if refused.contains(threadID) { throw MailFailure(kind: .unavailable, message: "The service said no.") }
        await gate?.pass(threadID)
    }
    func change(_ threadIDs: [String], _ change: MailThreadChange) async -> MailChangeResult {
        guard abilities.allows(change) else { return .failing(threadIDs, .unsupported) }
        return await MailBatch.each(threadIDs) { id in
            try await self.change(id, change)
            let undo: MailThreadChange? = change == .archived ? .moved(from: "ALL", to: "INBOX") : change.plainUndo
            return MailChangeResult.Done(threadID: id, undo: undo)
        }
    }
    func renameFolder(_ folderID: String, to name: String) async throws { await gate?.rename(folderID, to: name) }
    func deleteFolder(_ folderID: String) async throws { await gate?.rename(folderID, to: nil) }
    func saveDraft(_ composition: MailComposition) async throws -> String { "draft" }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { MailSentDraft(draftKept: false) }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { messageID }
    func changeCursor() async throws -> String { "1" }
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: cursor, changed: false, arrivedThreadIDs: [])
    }
}

private final class Told: @unchecked Sendable {
    var count = 0
}

@MainActor
private final class Gate {
    var folders: [String] = []
    var held: Set<String> = []
    var asked: [String] = []
    private var waiting: [String: CheckedContinuation<Void, Never>] = [:]

    func pass(_ id: String) async {
        asked.append(id)
        if held.contains(id) { await withCheckedContinuation { waiting[id] = $0 } }
    }

    func open(_ id: String) {
        held.remove(id)
        waiting.removeValue(forKey: id)?.resume()
    }

    func rename(_ id: String, to name: String?) {
        folders.removeAll { $0 == id }
        if let name { folders.append(name) }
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

    private func center(_ rows: [MailThreadSummary], moves: Bool = true, refused: Set<String> = [],
                        gate: Gate? = nil) async -> MailboxCenter {
        var abilities = MailAbilities.basic
        abilities.movesThreads = moves
        abilities.managesFolders = gate != nil
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        center.setAccounts([(account, StubbornMailbox(rows: rows, abilities: abilities, refused: refused, gate: gate))])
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
        func menu(_ rows: [MailThreadSummary], _ folderID: String? = nil, in center: MailboxCenter) -> MailThreadMenu {
            let window = MailWindowState()
            if let folderID { window.mailbox = .folder(accountID: account.id, folderID: folderID) }
            return MailThreadMenu(rows, in: window, center)
        }
        let inbox = menu(rows, in: able)
        XCTAssertEqual(WindowsMailChoice.offered(by: inbox), [.archive, .delete, .move, .read, .spam])
        XCTAssertEqual(WindowsMailChoice.read.change(in: inbox), .read(true))
        XCTAssertNil(WindowsMailChoice.move.change(in: inbox))
        XCTAssertEqual(WindowsMailChoice.offered(by: menu(rows, in: plain)), [.archive, .read])
        XCTAssertEqual(WindowsMailChoice.offered(by: menu(rows, "TRASH", in: able)), [.untrash, .move, .read])
        XCTAssertEqual(WindowsMailChoice.offered(by: menu(rows, "SPAM", in: able)), [.notSpam, .delete, .move, .read])
        let seen = menu([thread("two")], in: able)
        XCTAssertEqual(WindowsMailChoice.read.change(in: seen), .read(false))
        XCTAssertNotEqual(WindowsMailChoice.read.title(in: seen), WindowsMailChoice.read.title(in: inbox))
    }

    func testAnOpenMessageFollowsWhatAnotherComputerCanDoNow() async {
        let center = await center([thread("one")], moves: false)
        let message = MailMessage(id: "m", from: MailAddress(name: nil, address: "min@example.org"), to: [], cc: [],
                                  date: Date(timeIntervalSince1970: 1_790_000_000), subject: "", snippet: "", text: "",
                                  html: nil, attachments: [file("a", "note.txt")], isDraft: false, isUnread: false)
        let open = MailThread(summary: thread("one"), messages: [message], webURL: nil)
        let viewer = MailAttachmentViewer()
        viewer.follow(open, in: center)
        XCTAssertFalse(viewer.readsFiles)
        let told = Told()
        withObservationTracking {
            _ = center.transport(for: account.id)
        } onChange: { told.count += 1 }
        center.setAccounts([(account, StubbornMailbox(rows: []))])
        XCTAssertEqual(told.count, 0)
        var able = StubbornMailbox(rows: [])
        able.abilities.movesThreads = true
        able.readsAttachments = true
        center.setAccounts([(account, able)])
        XCTAssertEqual(told.count, 1)
        XCTAssertTrue(center.abilities(of: account.id).movesThreads)
        viewer.follow(open, in: center)
        XCTAssertTrue(viewer.readsFiles)
        viewer.leave()
        XCTAssertFalse(viewer.readsFiles)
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

    func testUndoWaitsForTheChangeUnderWayAndTakesThatOneBack() async throws {
        let rows = [thread("one"), thread("two")], gate = Gate(), window = MailWindowState()
        let center = await center(rows, gate: gate)
        window.apply(.archived, to: [rows[0].id], in: center)
        try await settle { center.undo.steps.count == 1 }
        gate.held = ["two"]
        window.apply(.archived, to: [rows[1].id], in: center)
        try await settle { gate.asked.last == "two" }
        XCTAssertNil(center.undo.toast)
        XCTAssertTrue(center.undo.hasSomethingToUndo)
        window.undo(in: center)
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(gate.asked, ["one", "two"])
        gate.open("two")
        try await settle { gate.asked.count == 3 }
        XCTAssertEqual(gate.asked, ["one", "two", "two"])
        try await settle { center.undo.steps.count == 1 }
        XCTAssertEqual(center.undo.steps.first?.actions.flatMap(\.threadIDs), ["one"])
    }

    func testMailIsNotOpenedUnseenWhileAMessageIsWritten() async throws {
        let rows = [thread("one"), thread("two", isUnread: true), thread("three")]
        let center = await center(rows), window = MailWindowState()
        window.select(rows[0].id, in: center)
        window.isAway = true
        window.apply(.archived, in: center)
        try await settle { window.selection != rows[0].id }
        XCTAssertNil(window.selection)
        window.isAway = false
        window.select(rows[2].id, in: center)
        window.apply(.archived, in: center)
        try await settle { window.selection != rows[2].id }
        XCTAssertEqual(window.selection, rows[1].id)
    }

    func testEveryWindowLeavesAMailboxThatIsGone() async throws {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        let gate = Gate()
        gate.folders = ["Work", "Home"]
        let center = await center([thread("one")], gate: gate)
        func place(_ id: String) -> MailboxSelection { .folder(accountID: account.id, folderID: id) }
        let first = MailWindowState(), second = MailWindowState(), third = MailWindowState()
        for window in [first, second] { window.show(place("Work"), in: center) }
        third.show(place("Home"), in: center)
        _ = try await center.renameFolderKeepingFavorite(place("Work"), to: "Plans")
        XCTAssertEqual([first, second, third].map(\.mailbox), [place("Plans"), place("Plans"), place("Home")])
        try await center.deleteFolderAndFavorite(place("Plans"))
        XCTAssertEqual([first, second, third].map(\.mailbox), [.allInboxes, .allInboxes, place("Home")])
        gate.folders = []
        await center.refresh()
        XCTAssertEqual(third.mailbox, .allInboxes)
        third.show(.promotions, in: center)
        await center.setGroupsPromotions(false)
        XCTAssertEqual(third.mailbox, .allInboxes)
    }
}
