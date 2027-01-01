import Foundation
import XCTest
@testable import NativeHarnessClient

private struct ListedMailbox: MailAccountTransport {
    var listed: [MailFolder]
    var threads: [MailThreadSummary] = []
    var abilities = MailAbilities.basic

    func folders() async throws -> [MailFolder] { listed }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: threads, nextPageToken: nil) }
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
final class WindowsMailMenuTests: XCTestCase {
    private let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
    private let folders = [
        MailFolder(id: "INBOX", name: "Inbox", role: .inbox, unreadCount: 2),
        MailFolder(id: "TRASH", name: "Trash", role: .trash, unreadCount: nil),
        MailFolder(id: "Projects", name: "Projects", role: .label, unreadCount: nil),
    ]
    private var able: MailAbilities {
        var abilities = MailAbilities.basic
        abilities.movesThreads = true
        abilities.managesFolders = true
        return abilities
    }

    private func thread(_ id: String, from address: String = "min@example.org", isUnread: Bool = false,
                        isStarred: Bool = false) -> MailThreadSummary {
        MailThreadSummary(id: MailThreadKey(accountID: account.id, threadID: id), subject: id,
                          senders: [MailAddress(name: "Min", address: address)], snippet: "",
                          date: Date(timeIntervalSince1970: 1_790_000_000), messageCount: 1, isUnread: isUnread,
                          isStarred: isStarred, hasAttachments: false, hasDraft: false)
    }

    private func center(_ abilities: MailAbilities) async -> MailboxCenter {
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        center.keepsFavorites = { list, _ in MailFavoritesAnswer(kept: list, applied: true) }
        center.setAccounts([(account, ListedMailbox(listed: folders, abilities: abilities))])
        await center.refresh()
        return center
    }

    private func window(_ folderID: String?) -> MailWindowState {
        let window = MailWindowState()
        if let folderID { window.mailbox = .folder(accountID: account.id, folderID: folderID) }
        return window
    }

    private func items(_ threads: [MailThreadSummary], at folderID: String? = nil, in center: MailboxCenter,
                       opensTabs: Bool = false) -> [MailThreadMenu.Item] {
        MailThreadMenu.items(for: threads, in: window(folderID), center, opensTabs: opensTabs)
    }

    private func changes(_ items: [MailThreadMenu.Item]) -> [MailThreadChange] { items.compactMap(\.change) }

    func testAThreadsMenuHoldsWhatItsAccountCanDoInGroups() async {
        let center = await center(able)
        let items = items([thread("one", isUnread: true)], in: center, opensTabs: true)
        XCTAssertEqual(changes(items), [.archived, .trashed, .read(true), .starred(true), .spam])
        XCTAssertEqual(items.filter { $0 == .rule }.count, 4)
        XCTAssertEqual(items.firstIndex(of: .move), 2)
        XCTAssertEqual(items.firstIndex(of: .forward), 4)
        XCTAssertTrue(items.contains(.openInNewTab))
        XCTAssertTrue(items.contains(.openOriginal(.gmail)))
        XCTAssertNotEqual(items.first, .rule)
        XCTAssertNotEqual(items.last, .rule)
    }

    func testAnAccountThatCannotMoveMailOffersNoDeleteMoveOrSpam() async {
        let center = await center(.basic)
        let items = items([thread("one")], in: center)
        XCTAssertEqual(changes(items), [.archived, .read(false), .starred(true)])
        XCTAssertFalse(items.contains(.move))
    }

    func testSeveralThreadsOfferNothingThatIsMeantForOne() async {
        let center = await center(able)
        let items = items([thread("one", isStarred: true), thread("two", isStarred: true)], at: "Projects", in: center, opensTabs: true)
        XCTAssertEqual(changes(items), [.trashed, .read(false), .starred(false), .spam])
        XCTAssertFalse(items.contains(.forward))
        XCTAssertFalse(items.contains(.openInNewTab))
        XCTAssertFalse(items.contains(.openOriginal(.gmail)))
        XCTAssertFalse(items.contains { if case .favorite = $0 { true } else { false } })
    }

    func testMailInTheTrashComesBackInsteadOfBeingStarred() async {
        let center = await center(able)
        XCTAssertEqual(changes(items([thread("one")], at: "TRASH", in: center)), [.untrash, .read(false)])
    }

    func testASearchTreatsEachThreadByTheMailboxItIsIn() async {
        let center = await center(able), window = window(nil)
        var kept = thread("kept"), gone = thread("gone")
        kept.folderIDs = ["INBOX"]
        gone.folderIDs = ["TRASH"]
        window.setResults([kept, gone])
        func changes(_ thread: MailThreadSummary) -> [MailThreadChange] {
            MailThreadMenu.items(for: [thread], in: window, center, opensTabs: false).compactMap(\.change)
        }
        XCTAssertEqual(changes(kept), [.archived, .trashed, .read(false), .starred(true), .spam])
        XCTAssertEqual(changes(gone), [.untrash, .read(false)])
    }

    func testTheSenderIsOfferedAsAFavoriteAndTheOwnerIsNot() async {
        let center = await center(able)
        func person(_ thread: MailThreadSummary) -> MailFavorite? {
            items([thread], in: center).compactMap { if case let .favorite(person, _) = $0 { person } else { nil } }.first
        }
        XCTAssertEqual(person(thread("one"))?.address, "min@example.org")
        XCTAssertNil(person(thread("mine", from: "Dana@example.com")))
    }

    func testEveryEntryButTheRuleHasAName() async {
        let center = await center(able)
        let items = items([thread("one")], in: center, opensTabs: true)
        for item in items { XCTAssertEqual(item.title.isEmpty, item == .rule) }
        XCTAssertNotEqual(MailThreadMenu.Item.read(true).title, MailThreadMenu.Item.read(false).title)
        XCTAssertNotEqual(MailThreadMenu.Item.star(true).title, MailThreadMenu.Item.star(false).title)
        XCTAssertNotEqual(MailThreadMenu.Item.openOriginal(.gmail).title, MailThreadMenu.Item.openOriginal(.outlook).title)
    }

    func testAMailboxesMenuStartsItsGroupsAndNamesEveryEntry() async {
        let center = await center(able)
        let projects = MailFolderAction.offered(for: .folder(accountID: account.id, folderID: "Projects"), in: center)
        XCTAssertEqual(projects.filter(\.startsGroup), [.create])
        XCTAssertEqual(Set(projects.map(\.title)).count, projects.count)
        let trash = MailFolderAction.offered(for: .folder(accountID: account.id, folderID: "TRASH"), in: center)
        XCTAssertTrue(trash.contains(.openInGmail))
        XCTAssertFalse(trash.contains(.empty))
    }

    func testAMailboxIsNamedOnlyByWordsThatChangeItsName() {
        XCTAssertEqual(WindowsMailboxName.chosen("  Shop ", insteadOf: ""), "Shop")
        XCTAssertNil(WindowsMailboxName.chosen("   ", insteadOf: ""))
        XCTAssertNil(WindowsMailboxName.chosen("Shop ", insteadOf: "Shop"))
        XCTAssertEqual(WindowsMailboxName.chosen("shop", insteadOf: "Shop"), "shop")
    }
}
