import Foundation
import Observation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailListDesignTests: XCTestCase {
    private let work = MailFixture.work
    private let personal = MailFixture.personal
    private let able = MailAbilities(movesThreads: true, managesFolders: true, supportsPromotionsSplit: true,
                                     searchesByConditions: true, folderDeletion: .keepsMessages)

    override func setUp() async throws { NewDesign.isOn = true }

    override func tearDown() async throws { NewDesign.isOn = false }

    func testPromotionsTakeOneRowOnlyWhileSomethingInThemIsNewOrMatches() async throws {
        let transport = FixtureMailTransport(account: work, threads: threads(5) { $0 == 1 }, abilities: able)
        await transport.promote(["t1", "t2", "t3", "t4"])
        let (center, window) = try await open([transport])
        XCTAssertTrue(center.groupsPromotions, "The next design groups them until the person turns it off")
        XCTAssertEqual(window.rows(in: center).map(\.id.threadID), ["t0"])
        XCTAssertEqual(MailPromotionsLine.line(in: center, window: window), MailPromotionsLine(count: 1, names: "Sender 1"))
        window.filter.starred = true
        XCTAssertNil(MailPromotionsLine.line(in: center, window: window), "Nothing bundled matches the filter")
        window.filter = MailListFilter()

        await center.change([key("t1")], .read(true))
        XCTAssertNil(MailPromotionsLine.line(in: center, window: window), "Read ones take no row")
        XCTAssertTrue(MailFolderPanelLine.lines(in: center, window: window).contains(.promotions(unread: 0)),
                      "They stay reachable from the mailboxes")
        window.show(.promotions, in: center)
        XCTAssertEqual(window.rows(in: center).count, 4)
        XCTAssertNil(MailPromotionsLine.line(in: center, window: window))

        window.show(.allInboxes, in: center)
        await center.setGroupsPromotions(false)
        XCTAssertEqual(window.rows(in: center).count, 5)
        XCTAssertFalse(MailFolderPanelLine.lines(in: center, window: window).contains { $0.id == "promotions" })
    }

    func testFoldersUnfoldInPlaceAndOfferOnlyWhatTheAccountCanDo() async throws {
        let labels = [("L1", "Clients"), ("L2", "Clients/Quotes"), ("L3", "Hiring")]
        let first = FixtureMailTransport(account: work, threads: threads(1), labels: labels, abilities: able)
        let older = FixtureMailTransport(account: personal, threads: [], labels: [("P1", "Trips")])
        let (center, window) = try await open([first, older])
        func names() -> [String] {
            MailFolderPanelLine.lines(in: center, window: window).compactMap {
                if case let .folder(folder, _, _, _, _) = $0 { folder.id } else { nil }
            }
        }
        XCTAssertEqual(names(), ["INBOX", "SENT", "DRAFT", "L1", "L3"], "Only the first account is open, its nested mailboxes folded")
        XCTAssertEqual(MailFolderPanelLine.lines(in: center, window: window).filter { $0.id.hasSuffix("//strip") }.count, 1)
        window.folds.openFolders.insert(place("L1"))
        XCTAssertEqual(names().suffix(3), ["L1", "L2", "L3"])
        window.folds.openFolders = []
        window.mailbox = place("L2")
        XCTAssertEqual(names().suffix(3), ["L1", "L2", "L3"], "The mailbox shown is never hidden in a folded one")
        window.folds.openStrips.insert(work.id)
        XCTAssertTrue(Set(names()).isSuperset(of: ["STARRED", "SPAM", "TRASH"]))

        XCTAssertEqual(MailFolderAction.offered(for: place("L1"), in: center),
                       [.favorite(isOn: false), .create, .rename, .delete(.keepsMessages)])
        XCTAssertEqual(MailFolderAction.offered(for: place("TRASH"), in: center), [.favorite(isOn: false), .openInGmail])
        XCTAssertEqual(MailFolderAction.offered(for: place("P1", personal), in: center), [.favorite(isOn: false)],
                       "A computer that can't change mailboxes offers none of it")
        XCTAssertEqual(MailFolderAction.offered(for: place("TRASH", personal), in: center), [.favorite(isOn: false)])
        let outlook = MailAccount(id: UUID(), address: "dana@contoso.example", provider: .outlook)
        var emptying = able
        emptying.canEmptyFolder = true
        emptying.folderDeletion = .deletesMessages
        let (other, _) = try await open([FixtureMailTransport(account: outlook, threads: [], labels: labels, abilities: emptying)])
        XCTAssertEqual(MailFolderAction.offered(for: place("SPAM", outlook), in: other), [.favorite(isOn: false), .empty])
        XCTAssertTrue(MailFolderAction.offered(for: place("L1", outlook), in: other).contains(.delete(.deletesMessages)))
        XCTAssertNotEqual(MailFolderAction.words(for: .keepsMessages, count: 3), MailFolderAction.words(for: .deletesMessages, count: 3))
        XCTAssertTrue(MailFolderAction.wordsForEmptying(count: 48).contains("48"))
    }

    func testManyFoldersAreSearchedByName() async throws {
        let labels = (0..<30).map { (id: "L\($0)", path: $0 % 2 == 0 ? "Group \($0)" : "Group \($0 - 1)/Item \($0)") }
        let few = try await open([FixtureMailTransport(account: work, threads: [], labels: [], abilities: able)])
        XCTAssertFalse(MailFolderPanelLine.offersSearch(in: few.0))
        let (center, window) = try await open([FixtureMailTransport(account: work, threads: [], labels: labels, abilities: able)])
        XCTAssertTrue(MailFolderPanelLine.offersSearch(in: center))
        window.folds.query = "item 7"
        let found = MailFolderPanelLine.lines(in: center, window: window)
        XCTAssertEqual(found.count, 1)
        guard case let .folder(folder, _, _, parent, _)? = found.first else { return XCTFail("No folder found") }
        XCTAssertEqual(folder.name, "Item 7")
        XCTAssertEqual(parent, "Group 6")
        window.folds.query = "nowhere"
        XCTAssertEqual(MailFolderPanelLine.lines(in: center, window: window), [.nothingFound])
    }

    func testMailIsDroppedOnlyWhereItsOwnAccountTakesIt() async throws {
        let first = FixtureMailTransport(account: work, threads: threads(3), labels: [("L1", "Clients")], abilities: able)
        let second = FixtureMailTransport(account: personal, threads: threads(1, of: personal), labels: [("P1", "Trips")], abilities: able)
        let (center, window) = try await open([first, second])
        let mine = [key("t0"), key("t1")]
        func admits(_ keys: [MailThreadKey], _ target: MailboxSelection, from source: MailboxSelection = .allInboxes) -> Bool {
            MailDrop.admits(MailOrigins(keys, in: source), into: target, in: center)
        }
        XCTAssertTrue(admits(mine, place("L1")))
        XCTAssertFalse(admits(mine, place("P1", personal)), "Another account's mailbox refuses it")
        XCTAssertFalse(admits(mine + [key("t0", personal)], place("L1")), "So does a selection across accounts")
        XCTAssertFalse(admits(mine, place("SENT")))
        XCTAssertFalse(admits(mine, place("DRAFT")))
        XCTAssertFalse(admits(mine, place("L1"), from: place("L1")))
        XCTAssertFalse(admits([], place("L1")))
        func carry(_ ids: String...) -> MailCarriedThreads {
            window.carry(window.rows(in: center).filter { $0.id.accountID == work.id && ids.contains($0.id.threadID) }, in: center)
        }
        XCTAssertFalse(window.drop(carry("t0", "t1"), on: place("P1", personal), in: center))
        XCTAssertEqual(MailThreadMenu.destinations(of: window.origins(of: mine, in: center), in: center).map(\.folder.id), ["ALL", "L1"])

        XCTAssertTrue(window.drop(carry("t0", "t1"), on: place("L1"), in: center))
        try await waitUntil { await first.place(of: "t1") == "L1" }
        XCTAssertTrue(window.drop(carry("t2"), on: place("TRASH"), in: center))
        try await waitUntil { center.undo.steps.count == 2 }
        XCTAssertEqual(center.undo.steps.last?.change, .trashed, "Dropping on the Trash deletes")
        let untouched = await second.changes
        XCTAssertTrue(untouched.isEmpty)

        let older = try await open([FixtureMailTransport(account: work, threads: threads(1), labels: [("L1", "Clients")])])
        XCTAssertFalse(MailDrop.admits(MailOrigins([key("t0")], in: .allInboxes), into: place("L1"), in: older.0))
        let menu = MailThreadMenu(older.0.threads, in: older.1, older.0)
        XCTAssertFalse(menu.deletes || menu.moves || menu.reportsSpam)
        XCTAssertTrue(menu.archives)
    }

    func testFavoritesKeepTheirOrderAndAPersonGathersMailFromEveryAccount() async throws {
        let ana = MailAddress(name: "Ana", address: "ana@vendor.example")
        let fixture = MailFixture()
        let sent = fixture.thread(personal.id, "sent", [
            fixture.message("s1", from: MailFixture.me, to: [ana], date: .now.addingTimeInterval(-60), subject: "Hello", text: "Hi"),
        ])
        let first = FixtureMailTransport(account: work, threads: threads(2) + [
            fixture.single(work.id, "got", from: ana, date: .now.addingTimeInterval(-3_600), subject: "Quote", text: "Numbers"),
        ], labels: [("L1", "Clients")], abilities: able)
        let second = FixtureMailTransport(account: personal, threads: threads(1, of: personal) + [sent], abilities: able)
        let (center, window) = try await open([first, second])
        let folder = MailFavorite.folder("L1", of: work.id, named: "Clients")
        let person = MailFavorite.person(ana.address, named: "Ana")
        let lee = MailFavorite.person("lee@acme.example", named: "Lee")
        for favorite in [folder, person, lee] { try await center.toggleFavorite(favorite) }
        XCTAssertEqual(MailFavoriteStrip.shown(in: center).map(\.name), ["Clients", "Ana", "Lee"])
        try await center.placeFavorite(lee.id, at: folder.id)
        XCTAssertEqual(center.favorites.map(\.name), ["Lee", "Clients", "Ana"])
        try await center.placeFavorite(lee.id, at: person.id)
        XCTAssertEqual(center.favorites.map(\.name), ["Clients", "Ana", "Lee"])
        try await center.toggleFavorite(lee)
        XCTAssertFalse(center.isFavorite(lee))

        MailFavoriteStrip.open(person, in: window, center: center)
        XCTAssertTrue(MailFavoriteStrip.isChosen(person, in: window))
        XCTAssertFalse(MailFavoriteStrip.isChosen(folder, in: window))
        try await waitUntil { !window.isSearching }
        XCTAssertEqual(window.rows(in: center).map(\.id.threadID), ["sent", "got"], "Mail sent and received, from both accounts")
        XCTAssertTrue(center.recentSearches.isEmpty, "Choosing a person is not a search to keep")
        window.apply(.starred(true), to: [key("got")], in: center)
        XCTAssertEqual(window.rows(in: center).last?.isStarred, true)
        try await waitUntil { center.undo.canUndo }
        window.undo(in: center)
        try await waitUntil { window.rows(in: center).last?.isStarred == false && !window.isSearching }
        MailFavoriteStrip.open(folder, in: window, center: center)
        XCTAssertNil(window.person)
        XCTAssertEqual(window.mailbox, place("L1"))
    }

    func testClicksPickOneARangeOrAllAndActingOpensTheNextThread() async throws {
        let transport = FixtureMailTransport(account: work, threads: threads(8), labels: [("L1", "Clients")], abilities: able)
        let (center, window) = try await open([transport])
        window.click(key("t2"), as: .open, in: center)
        XCTAssertFalse(window.picks.isActive)
        window.click(key("t4"), as: .toggle, in: center)
        XCTAssertEqual(picked(window, center), ["t2", "t4"], "The open thread joins the first one picked")
        window.click(key("t6"), as: .extend, in: center)
        XCTAssertEqual(picked(window, center), ["t2", "t4", "t5", "t6"])
        window.click(key("t5"), as: .toggle, in: center)
        XCTAssertEqual(picked(window, center), ["t2", "t4", "t6"])
        window.pickAll(in: center)
        XCTAssertEqual(picked(window, center).count, 8)
        window.click(key("t1"), as: .open, in: center)
        XCTAssertFalse(window.picks.isActive, "A plain click ends the selection")
        XCTAssertEqual(window.selection, key("t1"))

        window.apply(.archived, in: center)
        try await waitUntil { window.selection == self.key("t2") }
        window.click(key("t7"), as: .open, in: center)
        window.apply(.trashed, in: center)
        try await waitUntil { window.selection == self.key("t6") }
        window.click(key("t5"), as: .toggle, in: center)
        await transport.fail(["t5"])
        window.apply(.trashed, to: window.picked(in: center).map(\.id), in: center)
        try await waitUntil { window.changeFailures == 1 }
        XCTAssertEqual(picked(window, center), ["t5"], "What was refused stays picked")
        XCTAssertEqual(window.changeFailureReason, "The server refused this one")
        XCTAssertEqual(window.rows(in: center).map(\.id.threadID), ["t0", "t2", "t3", "t4", "t5"])
    }

    func testUndoTakesBackTheNewestChangeFirst() async throws {
        let transport = FixtureMailTransport(account: work, threads: threads(4), labels: [("L1", "Clients")], abilities: able)
        let (center, window) = try await open([transport])
        let order = window.rows(in: center).map(\.id)
        let steps: [(MailThreadChange?, MailThreadKey)] = [
            (.archived, order[0]), (.trashed, order[1]), (.starred(true), order[2]), (.read(false), order[2]), (nil, order[3]),
        ]
        for (index, step) in steps.enumerated() {
            if let change = step.0 {
                window.apply(change, to: [step.1], in: center)
            } else {
                window.move([step.1], to: place("L1"), in: center)
            }
            try await waitUntil { center.undo.steps.count == index + 1 }
            XCTAssertEqual(center.undo.toast != nil, step.0?.movesThread ?? true)
        }
        for left in (0..<steps.count).reversed() {
            window.undo(in: center)
            try await waitUntil { center.undo.steps.count == left }
        }
        try await waitUntil { window.rows(in: center).map(\.id) == order }
        XCTAssertNil(center.undo.toast)
        let places = await [transport.place(of: "t0"), transport.place(of: "t1"), transport.place(of: "t3")]
        XCTAssertEqual(places, ["INBOX", "INBOX", "INBOX"])
        XCTAssertEqual(window.rows(in: center).filter { $0.isStarred || $0.isUnread }, [])
    }

    func testTenThousandThreadsFilterAndMoveWithoutRebuildingTheList() async throws {
        let transport = FixtureMailTransport(account: work, threads: threads(10_000) { $0 % 100 == 0 }, labels: [("L1", "Clients")],
                                             abilities: able)
        await transport.setPageSize(10_000)
        let (center, window) = try await open([transport])
        XCTAssertEqual(window.rows(in: center).count, 10_000)
        let redraws = MailRedraws()
        watchRows(center, window, redraws)
        window.click(key("t10"), as: .open, in: center)
        window.click(key("t109"), as: .extend, in: center)
        XCTAssertEqual(redraws.count, 0, "Picking a hundred does not touch the list")
        let clock = ContinuousClock()
        let started = clock.now
        window.move(window.picked(in: center).map(\.id), to: place("L1"), in: center)
        try await waitUntil { center.undo.steps.count == 1 }
        let took = clock.now - started
        XCTAssertEqual(window.rows(in: center).count, 9_900)
        print("[mail list] 100 of 10,000 moved: \(redraws.count) list updates in \(took)")
        XCTAssertGreaterThan(redraws.count, 0)
        XCTAssertLessThanOrEqual(redraws.count, 4, "A hundred moved redraw the list a few times, not once for each")
        window.select(nil, in: center)
        window.filter.unread = true
        XCTAssertEqual(window.rows(in: center).count, 99)
        window.filter = MailListFilter()

        let all = clock.now
        window.pickAll(in: center)
        let picked = window.picked(in: center)
        let menu = MailThreadMenu(picked, in: window, center)
        let change = center.prepare(picked.map(\.id), .starred(true))
        let blocked = clock.now - all
        XCTAssertTrue(menu.archives && menu.moves)
        XCTAssertTrue(window.rows(in: center).allSatisfy(\.isStarred), "All of them show the change at once")
        XCTAssertLessThan(blocked, .seconds(1), "9,900 picked at once are one pass over the list, not one for each")
        let outcome = await center.finish(change, undoable: true)
        XCTAssertEqual(outcome.done.count, 9_900)
        XCTAssertEqual(center.undo.steps.last?.count, 9_900)
        let moving = clock.now
        window.move(picked.map(\.id), to: place("L1"), in: center)
        try await waitUntil { center.undo.steps.count == 3 }
        let moved = clock.now - moving
        XCTAssertTrue(window.rows(in: center).isEmpty)
        XCTAssertLessThan(moved, .seconds(5))
        print("[mail list] 9,900 starred: the main thread took \(blocked), and all moved in \(moved)")
    }

    func testFilesAreListedAndSteppedThroughInTheOrderShown() {
        let files = [("a", "notes.docx", 90), ("b", "photo.png", 120), ("c", "sheet.xlsx", 40), ("d", "quote.pdf", 80)]
            .map { MailAttachment(id: $0.0, name: $0.1, size: $0.2, mimeType: "application/octet-stream") }
        let items = files.map { MailAttachmentViewer.Item(messageID: "m", file: $0) }
        XCTAssertEqual(MailAttachmentFiles.inShownOrder(items).map(\.file.id), ["b", "d", "a", "c"])
        NewDesign.isOn = false
        XCTAssertEqual(MailAttachmentFiles.inShownOrder(items), items)

        func header(_ fetch: MailAttachmentViewer.Fetch?, _ type: String = "application/octet-stream", draws: Bool? = nil,
                    new: Bool = true) -> [Bool] {
            let stage = MailAttachmentStage(fetch, mimeType: type, drawsPreview: draws)
            let header = MailAttachmentHeader(stage, isNewDesign: new)
            return [header.opensElsewhere, header.savesProminently]
        }
        func ready(_ name: String) -> MailAttachmentViewer.Fetch { .ready(URL(filePath: "/\(name)")) }
        for (name, type) in [("a.png", "image/png"), ("a.pdf", "application/pdf"), ("a.html", "text/html"), ("a.svg", "image/svg+xml")] {
            XCTAssertEqual(header(ready(name), type, draws: false), [true, true], "\(name) is shown, so nothing in the middle opens it")
            XCTAssertEqual(header(ready(name), type), [true, true], name)
        }
        XCTAssertEqual(header(ready("a.docx"), draws: true), [true, true])
        XCTAssertEqual(header(ready("a.docx")), [true, true], "While looking, nothing is in the middle yet")
        XCTAssertEqual(header(ready("a.bin"), draws: false), [false, false], "The button in the middle is the only prominent one")
        XCTAssertEqual(header(.asking), [false, false])
        XCTAssertEqual(header(.failed("No")), [false, false])
        XCTAssertEqual(header(.reading(0.5)), [false, true])
        XCTAssertEqual(header(ready("a.bin"), draws: false, new: false), [true, true])
    }

    private func picked(_ window: MailWindowState, _ center: MailboxCenter) -> [String] {
        window.picked(in: center).map(\.id.threadID)
    }

    private func key(_ id: String, _ account: MailAccount? = nil) -> MailThreadKey {
        MailThreadKey(accountID: (account ?? work).id, threadID: id)
    }

    private func place(_ id: String, _ account: MailAccount? = nil) -> MailboxSelection {
        .folder(accountID: (account ?? work).id, folderID: id)
    }

    private func threads(_ count: Int, of account: MailAccount? = nil, unread: (Int) -> Bool = { _ in false }) -> [MailThread] {
        let fixture = MailFixture()
        return (0..<count).map { index in
            fixture.single((account ?? work).id, "t\(index)", from: MailAddress(name: "Sender \(index)", address: "s\(index)@acme.example"),
                           date: .now.addingTimeInterval(-Double(index + 1) * 120), subject: "Plan \(index)", text: "Notes",
                           isUnread: unread(index))
        }
    }

    private func open(_ transports: [FixtureMailTransport]) async throws -> (MailboxCenter, MailWindowState) {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailList-\(UUID().uuidString)")))
        let center = MailboxCenter(defaults: defaults, toastTimer: { _, _ in {} })
        center.setEnabled(true)
        center.setAccounts(transports.map { ($0.account, $0) })
        await center.refresh()
        return (center, MailWindowState())
    }
}

@MainActor
private final class MailRedraws {
    var count = 0
}

@MainActor
private func watchRows(_ center: MailboxCenter, _ window: MailWindowState, _ redraws: MailRedraws) {
    withObservationTracking { _ = window.rows(in: center) } onChange: {
        MainActor.assumeIsolated {
            redraws.count += 1
            watchRows(center, window, redraws)
        }
    }
}
