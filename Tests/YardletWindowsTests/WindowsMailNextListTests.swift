import Foundation
import XCTest
@testable import NativeHarnessClient

private struct StandInMailbox: MailAccountTransport {
    var listed: [MailFolder]
    var abilities = MailAbilities.basic

    func folders() async throws -> [MailFolder] { listed }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}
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
final class WindowsMailNextListTests: XCTestCase {
    private let first = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
    private let second = MailAccount(id: UUID(), address: "min@example.org", provider: .outlook)
    private let folders = [
        MailFolder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 2),
        MailFolder(id: "TRASH", name: "Trash", role: .trash, unreadCount: nil),
        MailFolder(id: "Work", name: "Work", role: .label, unreadCount: nil),
        MailFolder(id: "Work/Plans", name: "Plans", role: .label, unreadCount: 3, depth: 1),
    ]

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func center(_ accounts: [MailAccount], with more: [MailFolder] = []) async -> MailboxCenter {
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        var abilities = MailAbilities.basic
        abilities.movesThreads = true
        center.setAccounts(accounts.map { ($0, StandInMailbox(listed: folders + more, abilities: abilities)) })
        await center.refresh()
        return center
    }

    private func place(_ id: String, in account: MailAccount) -> MailboxSelection { .folder(accountID: account.id, folderID: id) }

    private func thread(_ id: String = "one", isStarred: Bool = false, hasDraft: Bool = false) -> MailThreadSummary {
        MailThreadSummary(id: MailThreadKey(accountID: first.id, threadID: id), subject: "Plans",
                          senders: [MailAddress(name: "Min", address: "min@example.org")], snippet: "",
                          date: Date(timeIntervalSince1970: 1_790_000_000), messageCount: 1, isUnread: true,
                          isStarred: isStarred, hasAttachments: false, hasDraft: hasDraft)
    }

    func testAPressWithControlAddsAndWithShiftExtends() {
        XCTAssertEqual(WindowsMailList.click(isControlDown: false, isShiftDown: false), .open)
        XCTAssertEqual(WindowsMailList.click(isControlDown: true, isShiftDown: false), .toggle)
        XCTAssertEqual(WindowsMailList.click(isControlDown: false, isShiftDown: true), .extend)
        XCTAssertEqual(WindowsMailList.click(isControlDown: true, isShiftDown: true), .extend)
    }

    func testSpaceChoosesOnlyWhilePickingOrWithControl() {
        func space(_ control: Bool, _ shift: Bool, _ picking: Bool) -> MailListClick? {
            WindowsMailList.space(isControlDown: control, isShiftDown: shift, isPicking: picking)
        }
        XCTAssertNil(space(false, false, false))
        XCTAssertNil(space(false, true, false))
        XCTAssertEqual(space(true, false, false), .toggle)
        XCTAssertEqual(space(false, false, true), .toggle)
        XCTAssertEqual(space(false, true, true), .extend)
    }

    private func picks(_ ids: String...) -> Set<MailThreadKey> {
        Set(ids.map { MailThreadKey(accountID: first.id, threadID: $0) })
    }

    func testAMailThatIsNotListedIsNotChosenWithTheOthers() async {
        let center = await center([first]), window = MailWindowState()
        let rows = ["one", "two", "three", "four"].map { thread($0) }
        window.setResults(rows)
        window.selection = MailThreadKey(accountID: first.id, threadID: "elsewhere")
        window.click(rows[1].id, as: .toggle, in: center)
        XCTAssertEqual(window.picks.keys, picks("two"))
        window.click(rows[3].id, as: .extend, in: center)
        XCTAssertEqual(window.picks.keys, picks("two", "three", "four"))
        window.picks.clear()
        window.click(rows[2].id, as: .extend, in: center)
        XCTAssertEqual(window.picks.keys, picks("three"))
        window.click(rows[0].id, as: .extend, in: center)
        XCTAssertEqual(window.picks.keys, picks("one", "two", "three"))
    }

    func testAChoiceThatEndedLeavesNoPlaceToExtendFrom() async {
        let center = await center([first]), window = MailWindowState()
        let rows = ["one", "two", "three", "four"].map { thread($0) }
        window.setResults(rows)
        window.click(rows[0].id, as: .toggle, in: center)
        window.click(rows[0].id, as: .toggle, in: center)
        XCTAssertFalse(window.picks.isActive)
        window.selection = rows[2].id
        window.click(rows[3].id, as: .extend, in: center)
        XCTAssertEqual(window.picks.keys, picks("three", "four"))
        window.clearSearch()
        XCTAssertFalse(window.picks.isActive)
    }

    func testTheFirstRowInSightIsFoundAmongMany() {
        for first in [0, 1, 7, 1_999, 2_000] {
            var looks = 0
            let found = WindowsMailList.first(of: 2_000) { place in
                looks += 1
                return place >= first
            }
            XCTAssertEqual(found, first)
            XCTAssertLessThan(looks, 13)
        }
        XCTAssertEqual(WindowsMailList.first(of: 0) { _ in true }, 0)
    }

    func testTheQuickActionsAreWhatTheFolderAllows() async {
        let center = await center([first])
        func actions(_ folderID: String, isStarred: Bool = false) -> [WindowsMailQuickAction] {
            let window = MailWindowState()
            window.mailbox = place(folderID, in: first)
            return WindowsMailQuickAction.offered(MailThreadMenu([thread(isStarred: isStarred)], in: window, center))
        }
        XCTAssertEqual(actions("INBOX"), [.archive, .delete, .star(true)])
        XCTAssertEqual(actions("Work", isStarred: true), [.delete, .star(false)])
        XCTAssertEqual(actions("TRASH"), [])
        XCTAssertEqual(actions("INBOX").map(\.change), [.archived, .trashed, .starred(true)])
    }

    func testTheTitleNamesTheMailboxItsParentAndTheAccountOnlyAmongSeveral() async {
        let one = await center([first]), window = MailWindowState()
        window.mailbox = place("Work/Plans", in: first)
        XCTAssertEqual(WindowsMailListTitle.shown(in: one, window: window),
                       WindowsMailListTitle(name: "Plans", parent: "Work", count: 3))
        let two = await center([first, second])
        window.mailbox = place("Work", in: second)
        XCTAssertEqual(WindowsMailListTitle.shown(in: two, window: window),
                       WindowsMailListTitle(name: "Work", account: second.address, tint: 1))
        window.mailbox = .allInboxes
        XCTAssertEqual(WindowsMailListTitle.shown(in: two, window: window),
                       WindowsMailListTitle(name: L10n.string("All inboxes"), count: 4))
        window.setResults([])
        XCTAssertEqual(WindowsMailListTitle.shown(in: two, window: window).name, L10n.string("Search results"))
        window.person = .person("min@example.org", named: "Min")
        XCTAssertEqual(WindowsMailListTitle.shown(in: two, window: window), WindowsMailListTitle(name: "Min"))
    }

    func testALineFoldsAndOpensOnlyWhatIsClosed() async {
        let center = await center([first, second]), window = MailWindowState()
        func lines() -> [MailFolderPanelLine] { MailFolderPanelLine.lines(in: center, window: window) }
        let closed = lines().compactMap(\.opener)
        XCTAssertEqual(closed, [.strip(first.id), .account(second.id)])
        for line in lines() where line.opener != nil { line.toggle(&window.folds) }
        XCTAssertFalse(lines().compactMap(\.opener).contains(.account(second.id)))
        XCTAssertFalse(lines().compactMap(\.opener).contains(.strip(first.id)))
        let work = place("Work", in: first), plans = place("Work/Plans", in: first)
        XCTAssertFalse(lines().contains { $0.place == plans })
        lines().first { $0.place == work }?.toggle(&window.folds)
        XCTAssertTrue(lines().contains { $0.place == plans })
        XCTAssertEqual(lines().first { $0.place == work }?.isOpen, true)
    }

    func testAMailboxInsideTheInboxFoldsThereAndIsNamedWithIt() async {
        let center = await center([first], with: [MailFolder(id: "Team", name: "Team", role: .label, unreadCount: nil,
                                                             depth: 1, within: "INBOX")])
        let window = MailWindowState(), inbox = place("INBOX", in: first), team = place("Team", in: first)
        func lines() -> [MailFolderPanelLine] { MailFolderPanelLine.lines(in: center, window: window) }
        XCTAssertEqual(lines().first { $0.place == inbox }?.isOpen, false)
        XCTAssertFalse(lines().contains { $0.place == team })
        lines().first { $0.place == inbox }?.toggle(&window.folds)
        let places = lines().compactMap(\.place)
        XCTAssertEqual(places.firstIndex(of: team), places.firstIndex(of: inbox).map { $0 + 1 })
        window.mailbox = team
        XCTAssertEqual(WindowsMailListTitle.shown(in: center, window: window), WindowsMailListTitle(name: "Team", parent: "Inbox"))
    }

    func testTheLogNamesNoMailAndNoMailbox() async {
        let center = await center([first]), window = MailWindowState()
        window.mailbox = place("Work", in: first)
        XCTAssertEqual(WindowsMailList.logWords(for: window, in: center), "label")
        window.mailbox = .promotions
        XCTAssertEqual(WindowsMailList.logWords(for: window, in: center), "promotions")
        window.person = .person("min@example.org")
        XCTAssertEqual(WindowsMailList.logWords(for: window, in: center), "person")
        XCTAssertEqual(WindowsMailList.logWords(MailListFilter()), "none")
        XCTAssertEqual(WindowsMailList.logWords(MailListFilter(unread: true, withFiles: true)), "unread, files")
        XCTAssertEqual(WindowsMailDrop.mailbox(window.mailbox, isAdmitted: false).logWords, "a mailbox that refuses")
    }

    func testEveryAccountHasAnInkAndTheSeventhBeginsAgain() {
        XCTAssertEqual(WindowsMailList.ink(at: 0, dark: false), 0x2C5FA8)
        XCTAssertEqual(WindowsMailList.ink(at: 0, dark: true), 0x8FB7EE)
        XCTAssertEqual(WindowsMailList.ink(at: WindowsMailList.inkCount, dark: true), WindowsMailList.ink(at: 0, dark: true))
    }

    func testARowSaysItsMarks() {
        let plain = MailNextThreadRow.State(thread: thread(), time: "9:41").words
        XCTAssertEqual(plain, ["Min", L10n.string("Unread"), "Plans", "9:41"].joined(separator: ", "))
        let marked = MailNextThreadRow.State(thread: thread(isStarred: true, hasDraft: true), time: "9:41").words
        XCTAssertTrue(marked.contains(L10n.string("Starred")) && marked.contains(L10n.string("Draft")))
    }
}
