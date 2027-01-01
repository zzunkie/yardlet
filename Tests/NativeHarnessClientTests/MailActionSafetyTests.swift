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
        XCTAssertNotNil(other.dragging.held, "A drop of something else leaves the drag under way as it is")
        XCTAssertTrue(take(other, second))
        XCTAssertTrue(take(window, first))
        try await waitUntil { Set(dropped) == [["t0"], ["t1"]] }
        XCTAssertFalse(take(other, second), "A drag is dropped once")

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

        let pair = window.carry(Array(window.rows(in: center).prefix(2)), in: center)
        await center.change([key("t0")], .trashed)
        XCTAssertTrue(window.drop(pair, on: place("L1"), in: center))
        try await waitUntil { center.undo.steps.count == 2 }
        XCTAssertEqual(center.undo.steps.last?.actions.flatMap(\.threadIDs), ["t1"], "Only what is still listed is moved")
        XCTAssertFalse(window.drop(pair, on: place("L2"), in: center), "Nothing of it is listed any more")
        let places = await [transport.place(of: "t0"), transport.place(of: "t1")]
        XCTAssertEqual(places, ["TRASH", "L1"])
        let sent = await transport.changes.count

        try await center.addFavorite(ana)
        try await center.addFavorite(lee)
        let chip = MailDrag.begin(window.draggingFavorite, MailCarriedFavorite(ana, in: center), as: .yardletMailFavorite) { isPressed }
        _ = MailDrag.begin(other.draggingFavorite, MailCarriedFavorite(lee, in: center), as: .yardletMailFavorite) { isPressed }
        var placed: [String] = []
        XCTAssertTrue(MailDrag.take(other.draggingFavorite, from: chip, as: .yardletMailFavorite) { placed.append($0.id) })
        XCTAssertTrue(MailDrag.take(window.draggingFavorite, from: chip, as: .yardletMailFavorite) { placed.append($0.id) })
        try await waitUntil { !placed.isEmpty }
        XCTAssertEqual(placed, [ana.id])
        let moving = MailCarriedFavorite(ana, in: center)
        XCTAssertTrue(moving.fits(lee, in: center))
        XCTAssertFalse(moving.fits(ana, in: center))
        try await center.addFavorite(MailFavorite.person("s2@acme.example", named: "Kim"))
        XCTAssertFalse(moving.fits(lee, in: center), "The favorites changed since the drag began")
        try await center.removeFavorite(lee)
        XCTAssertFalse(MailCarriedFavorite(ana, in: center).fits(lee, in: center), "The place it was dropped on is gone")
        let after = await transport.changes.count
        XCTAssertEqual(after, sent)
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
            case "/v1.0/me/mailFolders/drafts": return (200, folder("F-drafts", "Drafts", children: 1))
            case "/v1.0/me/mailFolders/F-drafts/childFolders": return page([folder("F-waiting", "Waiting")])
            case "/v1.0/me/mailFolders/deleteditems": return (200, folder("F-trash", "Deleted", children: 1))
            case "/v1.0/me/mailFolders/F-trash/childFolders": return page([folder("F-kept", "Kept")])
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
        XCTAssertEqual(folders.map(\.name), ["Inbox", "Team", "Drafts", "Waiting", "Deleted", "Kept", "Clients", "Quotes", "Receipts", "Older", "Trips"])
        XCTAssertEqual(folders.map(\.depth), [0, 1, 0, 1, 0, 1, 0, 1, 1, 2, 0])
        func path(_ id: String) -> [String] {
            folders.first { $0.id == id }.map { MailFolderPath.parents(of: $0, in: folders) } ?? []
        }
        XCTAssertEqual(["F-team", "F-waiting", "F-kept", "F-old", "F-trips"].map(path),
                       [["Inbox"], ["Drafts"], ["Deleted"], ["Clients", "Receipts"], []])

        let center = try await center([(account, transport)])
        let window = MailWindowState()
        func lines() -> [String] {
            MailFolderPanelLine.lines(in: center, window: window).compactMap { line in
                guard case let .folder(folder, _, level, _, isOpen) = line else { return nil }
                return "\(level) \(folder.name)" + (isOpen.map { $0 ? " -" : " +" } ?? "")
            }
        }
        XCTAssertEqual(lines(), ["1 Inbox +", "1 Drafts +", "1 Clients +", "1 Trips"])
        window.mailbox = .folder(accountID: account.id, folderID: "F-kept")
        window.folds.openFolders = [.folder(accountID: account.id, folderID: "F-inbox")]
        XCTAssertEqual(lines(), ["1 Inbox -", "2 Team", "1 Drafts +", "2 Deleted -", "3 Kept", "1 Clients +", "1 Trips"])
        window.toggledAccounts = []
        XCTAssertEqual(MailFolderLine.lines(in: center, window: window).compactMap { line -> String? in
            guard case let .folder(folder, _, depth) = line else { return nil }
            return "\(depth) \(folder.name)"
        }, ["1 Inbox", "2 Team", "1 Drafts", "2 Waiting", "1 Deleted", "2 Kept", "2 Clients", "3 Quotes", "3 Receipts", "4 Older", "2 Trips"])
    }

    func testOutlookStopsReadingFoldersAtALimit() async throws {
        let http = RoutedMailHTTP { _, call in
            let parts = call.path.split(separator: "/").map(String.init)
            func folder(_ depth: Int) -> ToolJSON {
                .object(["id": .string("D\(depth)"), "displayName": .string("Level \(depth)"), "childFolderCount": .integer(1)])
            }
            if parts.last == "mailFolders" { return (200, .object(["value": .array([folder(0)])])) }
            guard parts.last == "childFolders", let depth = Int(parts[3].dropFirst()) else { return (404, .object([:])) }
            return (200, .object(["value": .array([folder(depth + 1)])]))
        }
        let account = MailAccount(id: UUID(), address: "dana@contoso.example", provider: .outlook)
        let folders = try await OutlookMailTransport(api: GraphAPI(base: URL(string: "https://graph.microsoft.com/v1.0/")!,
                                                                   session: await http.session(account.id)), account: account).folders()
        XCTAssertEqual(folders.map(\.depth), Array(0...OutlookMailTransport.deepest))
    }

    func testTheWindowOpensMailInATabFromTheListAndFromTheMessage() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources/NativeHarnessClient/Views/MainWindow.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let wiring = ".environment(\\.openWindowItemInNewTab, WindowItemNewTabAction(open: openInNewTab))"
        for (start, end) in [("if NewDesign.isOn, sidebarSection != .tasks {\n", "} else {"),
                             ("MailWorkspace(center: model.mailbox", "} else if sidebarSection == .calendar")] {
            let from = try XCTUnwrap(source.range(of: start), start)
            let to = try XCTUnwrap(source.range(of: end, range: from.upperBound..<source.endIndex), end)
            XCTAssertTrue(source[from.upperBound..<to.lowerBound].contains(wiring), start)
        }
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
