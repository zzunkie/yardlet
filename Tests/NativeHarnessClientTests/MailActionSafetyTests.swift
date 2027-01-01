import Foundation
import UniformTypeIdentifiers
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

@MainActor
final class MailActionSafetyTests: XCTestCase {
    private let work = MailFixture.work
    private let able = MailAbilities(movesThreads: true, managesFolders: true, supportsPromotionsSplit: true,
                                     searchesByConditions: true, folderDeletion: .keepsMessages)
    private let ana = MailFavorite.person("s0@acme.example", named: "Ana")
    private let lee = MailFavorite.person("s1@acme.example", named: "Lee")

    override func setUp() async throws { NewDesign.isOn = true }

    override func tearDown() async throws { NewDesign.isOn = false }

    func testADropTakesOnlyTheDragThatIsStillHeldInItsOwnWindow() async throws {
        let transport = fixture(3)
        let (center, window) = try await open([transport])
        let other = MailWindowState()
        let type = UTType.yardletMailReference
        var isPressed = true
        func begin(_ index: Int, in window: MailWindowState) -> NSItemProvider {
            MailDrag.begin(window.dragging, window.carry([window.rows(in: center)[index]], in: center), as: type,
                           grace: .milliseconds(10)) { isPressed }
        }
        var dropped: [[String]] = []
        func take(_ window: MailWindowState, _ provider: NSItemProvider) -> Bool {
            MailDrag.take(window.dragging, from: provider, as: type) { dropped.append($0.origins.keys.map(\.threadID)) }
        }

        let first = begin(0, in: window)
        XCTAssertFalse(take(other, first), "Another window holds nothing of this drag")
        let second = begin(1, in: other)
        XCTAssertTrue(take(other, first))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(dropped.isEmpty, "The other window's own drag is not what was dropped")
        XCTAssertNil(other.dragging.held)
        XCTAssertFalse(take(other, second), "A drag is dropped once")
        XCTAssertTrue(take(window, first))
        try await waitUntil { dropped == [["t0"]] }

        let cancelled = begin(2, in: window)
        XCTAssertNotNil(window.dragging.held)
        isPressed = false
        try await waitUntil { window.dragging.held == nil }
        XCTAssertFalse(take(window, cancelled), "A cancelled drag leaves nothing behind")
        isPressed = true

        let carried = window.carry([window.rows(in: center)[0]], in: center)
        XCTAssertTrue(window.takes(carried, on: place("L1"), in: center))
        window.show(place("L2"), in: center)
        XCTAssertFalse(window.drop(carried, on: place("L1"), in: center), "The list it left is no longer shown")
        window.show(.allInboxes, in: center)
        XCTAssertFalse(window.drop(carried, on: place("L1"), in: center))

        let chip = MailDrag.begin(window.draggingFavorite, ana.id, as: .yardletMailFavorite) { isPressed }
        _ = MailDrag.begin(other.draggingFavorite, lee.id, as: .yardletMailFavorite) { isPressed }
        var placed: [String] = []
        XCTAssertTrue(MailDrag.take(other.draggingFavorite, from: chip, as: .yardletMailFavorite) { placed.append($0) })
        XCTAssertTrue(MailDrag.take(window.draggingFavorite, from: chip, as: .yardletMailFavorite) { placed.append($0) })
        try await waitUntil { !placed.isEmpty }
        XCTAssertEqual(placed, [ana.id])
        let changes = await transport.changes
        XCTAssertTrue(changes.isEmpty)
        isPressed = false
    }

    func testAPersonsArchivedMailIsNotArchivedAgainInGmail() async throws {
        let gmail = PersonMail.gmail(["new": ["INBOX", "UNREAD"], "old": ["Label_7"], "sent": ["SENT"]])
        let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .gmail)
        let api = GmailAPI(base: URL(string: "https://gmail.googleapis.com/gmail/v1/")!, session: await gmail.http.session(account.id))
        try await archiveAndUndo(GmailMailTransport(api: api, account: account), of: account, gmail, inbox: "INBOX", home: "Label_7")
        XCTAssertEqual(gmail.place("sent"), ["SENT"])
    }

    func testAPersonsArchivedMailIsNotArchivedAgainInOutlook() async throws {
        let outlook = PersonMail.outlook(["new": ["F-inbox"], "old": ["F-clients"], "sent": ["F-sentitems"]])
        let account = MailAccount(id: UUID(), address: "dana@contoso.example", provider: .outlook)
        let api = GraphAPI(base: URL(string: "https://graph.microsoft.com/v1.0/")!, session: await outlook.http.session(account.id))
        try await archiveAndUndo(OutlookMailTransport(api: api, account: account), of: account, outlook, inbox: "F-inbox", home: "F-clients")
        XCTAssertEqual(outlook.place("sent"), ["F-sentitems"])
    }

    private func archiveAndUndo(_ transport: any MailAccountTransport, of account: MailAccount, _ mail: PersonMail, inbox: String, home: String) async throws {
        let center = try await center([(account, transport)])
        let window = MailWindowState()
        window.show(ana, in: center)
        try await waitUntil { !window.isSearching }
        let rows = window.rows(in: center)
        XCTAssertEqual(Set(ids(rows)), ["new", "old", "sent"])
        func row(_ id: String) throws -> MailThreadSummary { try XCTUnwrap(rows.first { $0.id.threadID == id }) }
        func archives(_ id: String) throws -> Bool { MailThreadMenu([try row(id)], in: window, center).archives }
        XCTAssertTrue(try archives("new"))
        XCTAssertFalse(try archives("old"), "Archived mail has nothing to archive")
        XCTAssertFalse(try archives("sent"))

        window.apply(.archived, to: rows.map(\.id), in: center)
        try await waitUntil { center.undo.steps.count == 1 }
        XCTAssertEqual(mail.changed, ["new"], "Only what was in the inbox changes")
        XCTAssertEqual(center.undo.steps.last?.actions.flatMap(\.threadIDs), ["new"])
        XCTAssertEqual(Set(ids(window.rows(in: center))), ["old", "sent"], "What did not change stays listed")
        window.undo(in: center)
        try await waitUntil { mail.place("new").contains(inbox) && !center.undo.canUndo }
        XCTAssertEqual(mail.place("old"), [home])

        try await waitUntil { !window.isSearching && window.rows(in: center).count == 3 }
        window.apply(.trashed, to: [try row("old").id], in: center)
        try await waitUntil { center.undo.canUndo }
        XCTAssertNotEqual(mail.place("old"), [home])
        window.undo(in: center)
        try await waitUntil { mail.place("old") == [home] && !center.undo.canUndo }
    }

    func testAFailureForOnePersonNeverTouchesTheListOfTheNext() async throws {
        let transport = fixture(4)
        let (center, window) = try await open([transport])
        window.show(ana, in: center)
        try await waitUntil { !window.isSearching }
        let first = key("t0")
        XCTAssertEqual(window.rows(in: center).map(\.id), [first])
        window.select(first, in: center)
        try await waitUntil { window.thread != nil }
        await transport.fail(["t0"])
        await transport.holdChanges()
        window.apply(.trashed, in: center)
        XCTAssertTrue(window.rows(in: center).isEmpty)
        window.show(lee, in: center)
        try await waitUntil { !window.isSearching }
        window.select(key("t1"), in: center)
        await transport.releaseChanges()
        try await waitUntil { window.changeFailures == 1 }
        XCTAssertEqual(window.rows(in: center).map(\.id), [key("t1")], "The second person's list is theirs alone")
        XCTAssertEqual(window.selection, key("t1"))

        window.show(ana, in: center)
        try await waitUntil { !window.isSearching }
        window.select(first, in: center)
        window.apply(.trashed, in: center)
        try await waitUntil { window.failure != nil }
        XCTAssertEqual(window.rows(in: center).map(\.id), [first], "In the same list it comes back")
    }

    func testTheReleasedDesignKeepsOneInboxWhateverTheNextOneSaved() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailBothDesigns")))
        let transport = fixture(3)
        await transport.promote(["t1"])
        let next = try await center([(work, transport)], defaults)
        await next.setGroupsPromotions(false)
        XCTAssertEqual(next.threads.count, 3)
        await next.setGroupsPromotions(true)
        XCTAssertEqual(next.threads.count, 2)

        NewDesign.isOn = false
        let released = try await center([(work, transport)], defaults)
        XCTAssertFalse(released.groupsPromotions)
        XCTAssertEqual(released.threads.count, 3, "It has nowhere to show promotions, so they stay in the inbox")
        NewDesign.isOn = true
        let again = try await center([(work, transport)], defaults)
        XCTAssertTrue(again.groupsPromotions, "The choice itself is kept")
        XCTAssertEqual(again.threads.count, 2)
    }

    func testRegroupingPromotionsKeepsChangesUnderWayTheirFailuresAndUndo() async throws {
        let transport = fixture(6)
        await transport.promote(["t4", "t5"])
        await transport.fail(["t1"])
        let (center, window) = try await open([transport])
        XCTAssertEqual(ids(center.threads), ["t0", "t1", "t2", "t3"])
        await transport.holdChanges()
        window.apply(.trashed, to: [key("t0"), key("t1")], in: center)
        try await waitUntil { self.ids(center.threads) == ["t2", "t3"] }
        await center.setGroupsPromotions(false)
        XCTAssertTrue(Set(ids(center.threads)).isSuperset(of: ["t2", "t3", "t4", "t5"]))
        await transport.releaseChanges()
        try await waitUntil { window.changeFailures == 1 && center.undo.steps.count == 1 }
        try await waitUntil { self.ids(center.threads) == ["t1", "t2", "t3", "t4", "t5"] }
        XCTAssertEqual(center.undo.steps.last?.actions.flatMap(\.threadIDs), ["t0"])
        window.undo(in: center)
        try await waitUntil { self.ids(center.threads) == ["t0", "t1", "t2", "t3", "t4", "t5"] }
    }

    func testPromotionsThatCannotBeReadStayInTheInboxAndSaySo() async throws {
        let transport = fixture(4)
        await transport.promote(["t3"])
        await transport.failPromotions(true)
        let (center, window) = try await open([transport])
        XCTAssertEqual(ids(center.threads), ["t0", "t1", "t2", "t3"], "Nothing is left out")
        XCTAssertFalse(center.splitsPromotions)
        XCTAssertEqual(MailListText.failure(in: center, window: window)?.contains("Promotions are out"), true)
        await transport.failPromotions(false)
        await center.refresh()
        XCTAssertEqual(ids(center.threads), ["t0", "t1", "t2"])
        XCTAssertNil(MailListText.failure(in: center, window: window))
        await transport.failPromotions(true)
        await center.refresh()
        XCTAssertEqual(ids(center.threads(for: .promotions)), ["t3"], "A list already read stays")
        XCTAssertEqual(ids(center.threads), ["t0", "t1", "t2"])
        await transport.failNextInboxRead()
        await center.setGroupsPromotions(false)
        XCTAssertEqual(ids(center.threads), ["t0", "t1", "t2"], "The list changes only once the new one is read")
        XCTAssertTrue(center.splitsPromotions)
    }

    func testRenamingTheMailboxShownKeepsItsList() async throws {
        let transport = fixture(3)
        let (center, window) = try await open([transport])
        _ = try await center.move([key("t0")], from: .allInboxes, to: place("L1"))
        window.show(place("L1"), in: center)
        try await waitUntil { self.ids(window.rows(in: center)) == ["t0"] }
        let now = try await center.renameFolderKeepingFavorite(place("L1"), to: "Partners")
        XCTAssertEqual(now, place("L1"))
        XCTAssertEqual(center.folder(now)?.name, "Partners")
        XCTAssertEqual(ids(window.rows(in: center)), ["t0"])
    }

    func testOutlookListsNestedFoldersPastTheFirstPage() async throws {
        func folder(_ id: String, _ name: String, children: Int = 0) -> ToolJSON {
            .object(["id": .string(id), "displayName": .string(name), "childFolderCount": .integer(Int64(children))])
        }
        func page(_ folders: [ToolJSON], next: String? = nil) -> (Int, ToolJSON) {
            var json: [String: ToolJSON] = ["value": .array(folders)]
            if let next { json["@odata.nextLink"] = .string("https://graph.microsoft.com/v1.0/me/mailFolders\(next)?$skip=100") }
            return (200, .object(json))
        }
        let http = RoutedMailHTTP { _, call in
            let isNext = call.query["$skip"] != nil
            switch call.path {
            case "/v1.0/me/mailFolders/inbox": return (200, folder("F-inbox", "Inbox", children: 1))
            case "/v1.0/me/mailFolders/F-inbox/childFolders": return page([folder("F-team", "Team")])
            case "/v1.0/me/mailFolders":
                return isNext ? page([folder("F-clients", "Clients", children: 2)])
                    : page([folder("F-inbox", "Inbox", children: 1), folder("F-trips", "Trips")], next: "")
            case "/v1.0/me/mailFolders/F-clients/childFolders":
                return isNext ? page([folder("F-quotes", "Quotes")])
                    : page([folder("F-receipts", "Receipts", children: 1)], next: "/F-clients/childFolders")
            case "/v1.0/me/mailFolders/F-receipts/childFolders": return page([folder("F-old", "Older")])
            default: return (404, .object([:]))
            }
        }
        let account = MailAccount(id: UUID(), address: "dana@contoso.example", provider: .outlook)
        let transport = OutlookMailTransport(api: GraphAPI(base: URL(string: "https://graph.microsoft.com/v1.0/")!,
                                                           session: await http.session(account.id)), account: account)
        let folders = try await transport.folders()
        XCTAssertEqual(folders.map(\.name), ["Inbox", "Clients", "Quotes", "Receipts", "Older", "Team", "Trips"])
        XCTAssertEqual(folders.map(\.depth), [0, 0, 1, 1, 2, 0, 0])
        guard folders.count == 7 else { return }
        XCTAssertEqual(MailFolderPath.parents(of: folders[4], in: folders), ["Clients", "Receipts"])
    }

    func testRightClickAndMoreOfferTheSameForOneConversation() async throws {
        let (center, window) = try await open([fixture(2)])
        let thread = try XCTUnwrap(window.rows(in: center).first)
        func items(_ threads: [MailThreadSummary]) -> [MailThreadMenu.Item] {
            MailThreadMenu.items(for: threads, in: window, center, opensTabs: true)
        }
        let rightClick = items(window.targets(of: thread, in: center))
        for item in [MailThreadMenu.Item.archive, .delete, .move, .forward, .openInNewTab, .openOriginal(.gmail), .spam] {
            XCTAssertTrue(rightClick.contains(item), "\(item)")
        }
        XCTAssertNotEqual(rightClick.last, .rule)
        window.select(thread.id, in: center)
        try await waitUntil { window.thread != nil }
        let opened = try XCTUnwrap(window.thread)
        XCTAssertEqual(items([opened.summary]), items(window.targets(of: thread, in: center)))
        window.pickAll(in: center)
        let many = items(window.targets(of: thread, in: center))
        XCTAssertFalse(many.contains(.forward) || many.contains(.openInNewTab) || many.contains(.openOriginal(.gmail)))
    }

    private func ids(_ threads: [MailThreadSummary]) -> [String] { threads.map(\.id.threadID) }

    private func key(_ id: String) -> MailThreadKey { MailThreadKey(accountID: work.id, threadID: id) }

    private func place(_ id: String) -> MailboxSelection { .folder(accountID: work.id, folderID: id) }

    private func fixture(_ count: Int) -> FixtureMailTransport {
        let threads = (0..<count).map { index in
            MailFixture().single(work.id, "t\(index)", from: MailAddress(name: "Sender \(index)", address: "s\(index)@acme.example"),
                                 date: .now.addingTimeInterval(-Double(index + 1) * 120), subject: "Plan \(index)", text: "Notes")
        }
        return FixtureMailTransport(account: work, threads: threads, labels: [("L1", "Clients"), ("L2", "Hiring")], abilities: able)
    }

    private func open(_ transports: [FixtureMailTransport]) async throws -> (MailboxCenter, MailWindowState) {
        (try await center(transports.map { ($0.account, $0) }), MailWindowState())
    }

    private func center(_ accounts: [(MailAccount, any MailAccountTransport)], _ defaults: UserDefaults? = nil) async throws -> MailboxCenter {
        let defaults = try defaults ?? XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailSafety")))
        let center = MailboxCenter(defaults: defaults, toastTimer: { _, _ in {} })
        center.setEnabled(true)
        center.setAccounts(accounts)
        await center.refresh()
        return center
    }
}
