import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailChangeOrderTests: XCTestCase {
    private let work = MailFixture.work
    private let able = MailAbilities(movesThreads: true, managesFolders: true, supportsPromotionsSplit: true,
                                     searchesByConditions: true, folderDeletion: .keepsMessages)

    override func setUp() async throws { NewDesign.isOn = true }

    override func tearDown() async throws { NewDesign.isOn = false }

    func testAFailureStartedBeforeTheNextSearchArrivedStaysOutOfIt() async throws {
        let transport = fixture(4)
        let center = try await center(transport)
        let window = MailWindowState()
        window.searchText = "0"
        window.runSearch(in: center)
        try await waitUntil { window.searchResults?.map(\.id) == [self.key(0)] }
        window.searchText = "1"
        window.runSearch(in: center)
        XCTAssertEqual(window.searchResults?.map(\.id), [key(0)], "The first results stay until the next ones are read")
        window.picks.toggle(key(0))
        await transport.fail(["t0"])
        await transport.holdChanges()
        window.apply(.trashed, to: [key(0)], in: center)
        try await waitUntil { window.searchResults?.map(\.id) == [self.key(1)] }
        window.picks.toggle(key(1))
        await transport.releaseChanges()
        try await waitUntil { window.changeFailures == 1 }
        XCTAssertEqual(window.searchResults?.map(\.id), [key(1)])
        XCTAssertEqual(window.picks.keys, [key(1)])
    }

    func testAChangeDoneInTheOldListLeavesTheNewListsChoiceAlone() async throws {
        let transport = fixture(4)
        let center = try await center(transport)
        let window = MailWindowState()
        window.searchText = "0"
        window.runSearch(in: center)
        try await waitUntil { window.searchResults?.count == 1 }
        await transport.holdChanges()
        window.apply(.trashed, to: [key(0)], in: center)
        window.searchText = "Plan"
        window.runSearch(in: center)
        try await waitUntil { window.searchResults?.count == 4 }
        window.pickAll(in: center)
        await transport.releaseChanges()
        try await waitUntil { center.undo.canUndo }
        XCTAssertEqual(window.picks.keys.count, 4)
    }

    func testAChangeDoneBetweenThePromotionsAndTheInboxIsNotUndoneByThem() async throws {
        let transport = fixture(6)
        await transport.promote(["t3", "t4", "t5"])
        let center = try await center(transport)
        XCTAssertEqual(ids(center.threads(for: .promotions)), ["t3", "t4", "t5"])
        await center.setGroupsPromotions(false)
        await transport.holdInbox()
        let regrouping = Task { await center.setGroupsPromotions(true) }
        try await waitUntilInboxWaits(transport)
        await center.change([key(3), key(0)], .trashed)
        await center.change([key(4), key(1)], .starred(true))
        await center.change([key(5)], .read(false))
        await transport.releaseInbox()
        await regrouping.value
        XCTAssertEqual(ids(center.threads(for: .promotions)), ["t4", "t5"], "What was deleted meanwhile does not come back")
        XCTAssertEqual(ids(center.threads), ["t1", "t2"])
        XCTAssertEqual(center.threads(for: .promotions).map(\.isStarred), [true, false])
        XCTAssertEqual(center.threads(for: .promotions).map(\.isUnread), [false, true])
        XCTAssertEqual(center.threads.map(\.isStarred), [true, false])
        XCTAssertTrue(center.changeLog.runs.isEmpty, "Nothing is kept once every list is read")
    }

    func testAChangeThatFailsAfterRegroupingComesBackWithoutReadingAgain() async throws {
        for groups in [true, false] {
            let transport = fixture(6)
            await transport.promote(["t4", "t5"])
            await transport.fail(["t1", "t4"])
            let center = try await center(transport)
            if groups { await center.setGroupsPromotions(false) }
            await transport.holdChanges()
            let change = Task { await center.change([self.key(1), self.key(2), self.key(4)], .trashed) }
            try await waitUntil { !self.ids(center.threads).contains("t1") }
            await center.setGroupsPromotions(groups)
            XCTAssertEqual(ids(center.threads), groups ? ["t0", "t3"] : ["t0", "t3", "t5"])
            await transport.failNextInboxRead()
            await transport.failPromotions(true)
            await transport.releaseChanges()
            let outcome = await change.value
            XCTAssertEqual(Set(outcome.failed.keys), [key(1), key(4)])
            XCTAssertEqual(ids(center.threads), groups ? ["t0", "t1", "t3"] : ["t0", "t1", "t3", "t4", "t5"])
            XCTAssertEqual(ids(center.threads(for: .promotions)), groups ? ["t4", "t5"] : [])
        }
    }

    func testAStarThatFailsLeavesTheReadingDoneMeanwhile() async throws {
        for (regroups, failsBoth) in [(true, false), (false, false), (false, true)] {
            let transport = fixture(4)
            await transport.promote(["t2", "t3"])
            let center = try await center(transport)
            _ = try await center.open(key(2))
            if regroups { await center.setGroupsPromotions(false) }
            await transport.fail(["t2"])
            await transport.holdChanges()
            let star = Task { await center.change([self.key(2)], .starred(true)) }
            try await waitUntil { center.changeLog.runs.count == 1 }
            func row() -> MailThreadSummary? { (center.threads + center.threads(for: .promotions)).first { $0.id == key(2) } }
            if failsBoth {
                let read = Task { await center.change([self.key(2)], .read(false)) }
                try await waitUntil { center.changeLog.runs.count == 2 }
                await transport.releaseChanges()
                _ = await (star.value, read.value)
                XCTAssertEqual([row()?.isStarred, row()?.isUnread], [false, false])
                XCTAssertEqual(center.openedThread(key(2))?.summary.isStarred, false)
                continue
            }
            await transport.fail([])
            await transport.holdNoMoreChanges()
            if regroups {
                await transport.holdInbox()
                let regrouping = Task { await center.setGroupsPromotions(true) }
                try await waitUntilInboxWaits(transport)
                await center.change([key(2)], .read(false))
                await transport.releaseInbox()
                await regrouping.value
                XCTAssertEqual(ids(center.threads(for: .promotions)), ["t2", "t3"])
            } else {
                await center.change([key(2)], .read(false))
            }
            XCTAssertEqual([row()?.isStarred, row()?.isUnread], [true, true])
            await transport.fail(["t2"])
            await transport.failNextInboxRead()
            await transport.failPromotions(true)
            await transport.releaseChanges()
            let outcome = await star.value
            XCTAssertNotNil(outcome.failed[key(2)])
            XCTAssertEqual([row()?.isStarred, row()?.isUnread], [false, true], "Only the star is taken back")
            XCTAssertEqual(center.openedThread(key(2))?.summary.isStarred, false)
            XCTAssertEqual(center.openedThread(key(2))?.summary.isUnread, true)
            XCTAssertTrue(center.changeLog.runs.isEmpty)
        }
    }

    func testARefusedChangeGivesTheUnreadNumberBackOnce() async throws {
        for isRecounted in [false, true] {
            let transport = fixture(2)
            let center = try await center(transport)
            await center.change([key(0)], .read(false))
            XCTAssertEqual(center.unreadInInboxes, 1)
            await transport.fail(["t0"])
            await transport.holdChanges()
            let change = Task { await center.change([self.key(0)], .trashed) }
            try await waitUntil { center.unreadInInboxes == 0 }
            if isRecounted { await center.recount(work.id) }
            await transport.failNextFoldersRead()
            await transport.releaseChanges()
            _ = await change.value
            XCTAssertEqual(center.unreadInInboxes, 1, "A number read from the service meanwhile already has it")
        }
    }

    func testARefusedStarOrMoveNeverBringsBackMailThatWentSince() async throws {
        for first in [MailThreadChange.starred(true), .trashed] {
            for isReadAgain in [true, false] {
                let transport = fixture(3)
                let center = try await center(transport)
                await transport.holdChanges()
                let refused = Task { await center.change([self.key(0)], first) }
                try await waitUntil { center.changeLog.runs.count == 1 }
                await transport.holdNoMoreChanges()
                await center.change([key(0)], .archived)
                if isReadAgain { await center.refresh() }
                XCTAssertEqual(ids(center.threads), ["t1", "t2"])
                await transport.fail(["t0"])
                await transport.failNextInboxRead()
                await transport.releaseChanges()
                let outcome = await refused.value
                XCTAssertNotNil(outcome.failed[key(0)])
                XCTAssertEqual(ids(center.threads), ["t1", "t2"], "It was archived after that")
            }
        }
    }

    func testUnreadNumbersReadWhileMailChangesCountEachChangeOnce() async throws {
        let transport = fixture(4)
        await transport.setPageSize(2)
        let center = try await center(transport)
        await center.change([key(0)], .read(false))
        await center.change([key(2)], .read(false))
        await center.recount(work.id)
        XCTAssertEqual(center.unreadInInboxes, 2)
        await transport.holdChanges()
        let read = Task { await center.change([self.key(0)], .read(true)) }
        let unloaded = Task { await center.change([self.key(2)], .read(true)) }
        try await waitUntil { center.changeLog.runs.count == 2 }
        XCTAssertEqual(center.unreadInInboxes, 1, "Mail not loaded yet takes nothing off")
        await center.recount(work.id)
        XCTAssertEqual(center.unreadInInboxes, 1, "The service does not know of the change yet")
        await center.loadMore(.allInboxes)
        XCTAssertEqual(ids(center.threads), ["t0", "t1", "t2", "t3"])
        await transport.fail(["t2"])
        await transport.failNextFoldersRead()
        await transport.releaseChanges()
        _ = await (read.value, unloaded.value)
        XCTAssertEqual(center.unreadInInboxes, 1, "Only what was taken off is given back")
        XCTAssertEqual(center.threads.map(\.isUnread), [false, false, true, false])
    }

    func testMailReadBeforeItWasLoadedIsCountedAgainWhenDone() async throws {
        let transport = fixture(4)
        await transport.setPageSize(2)
        let center = try await center(transport)
        await center.change([key(2)], .read(false))
        await center.recount(work.id)
        await transport.holdChanges()
        let read = Task { await center.change([self.key(2)], .read(true)) }
        try await waitUntil { center.changeLog.runs.count == 1 }
        await center.recount(work.id)
        XCTAssertEqual(center.unreadInInboxes, 1)
        await center.loadMore(.allInboxes)
        XCTAssertEqual(center.threads.map(\.isUnread), [false, false, false, false])
        await transport.releaseChanges()
        let outcome = await read.value
        XCTAssertEqual(outcome.failed, [:])
        try await waitUntil { center.unreadInInboxes == 0 }
    }

    func testARefusedReadingOfMailArchivedSinceAddsNothingToTheNumber() async throws {
        let transport = fixture(2)
        let center = try await center(transport)
        await center.change([key(0)], .read(false))
        await center.recount(work.id)
        XCTAssertEqual(center.unreadInInboxes, 1)
        await transport.holdChanges()
        let read = Task { await center.change([self.key(0)], .read(true)) }
        try await waitUntil { center.changeLog.runs.count == 1 }
        await transport.holdNoMoreChanges()
        await center.change([key(0)], .archived)
        await center.recount(work.id)
        XCTAssertEqual(center.unreadInInboxes, 0)
        await transport.fail(["t0"])
        await transport.failNextFoldersRead()
        await transport.releaseChanges()
        let outcome = await read.value
        XCTAssertNotNil(outcome.failed[key(0)])
        XCTAssertEqual(ids(center.threads), ["t1"])
        XCTAssertEqual(center.unreadInInboxes, 0)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(center.unreadInInboxes, 0)
    }

    func testOneOfTwoReadingsRefusedAfterARecountLeavesOneWhicheverItIs() async throws {
        for refused in 0...1 {
            let transport = fixture(3)
            let center = try await center(transport)
            await center.change([key(0), key(1)], .read(false))
            await center.recount(work.id)
            XCTAssertEqual(center.unreadInInboxes, 2)
            await transport.holdChanges()
            let read = Task { await center.change([self.key(0), self.key(1)], .read(true)) }
            try await waitUntil { center.changeLog.runs.count == 1 }
            try await take(1, from: transport, in: center)
            XCTAssertEqual(center.unreadInInboxes, 0)
            await transport.fail(["t\(refused)"])
            await transport.failNextFoldersRead()
            await transport.releaseChanges()
            let outcome = await read.value
            XCTAssertEqual(Set(outcome.failed.keys), [key(refused)])
            XCTAssertEqual(center.unreadInInboxes, 1, "t\(refused) is still unread")
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(center.unreadInInboxes, 1)
            XCTAssertEqual(center.threads.map(\.isUnread), [refused == 0, refused == 1, false])
        }
    }

    func testMailMovedBetweenLabelsKeepsItsReadingInTheInbox() async throws {
        for isRefused in [false, true] {
            let transport = fixture(2, labels: [("A", "Clients"), ("B", "Plans")])
            let center = try await center(transport)
            await center.change([key(0)], .read(false))
            await center.recount(work.id)
            await transport.holdChanges()
            let read = Task { await center.change([self.key(0)], .read(true)) }
            try await waitUntil { center.changeLog.runs.count == 1 }
            await transport.holdNoMoreChanges()
            let moved = await center.change([key(0)], .moved(from: "A", to: "B"))
            XCTAssertEqual(moved.failed, [:])
            XCTAssertEqual(center.unreadInInboxes, 0)
            try await take(1, from: transport, in: center)
            XCTAssertEqual(center.unreadInInboxes, 0, "It is still in the inbox, and being read there")
            if isRefused { await transport.fail(["t0"]) }
            await transport.failNextFoldersRead()
            await transport.releaseChanges()
            _ = await read.value
            XCTAssertEqual(center.unreadInInboxes, isRefused ? 1 : 0)
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(center.unreadInInboxes, isRefused ? 1 : 0)
        }
    }

    func testAStarRefusedAfterARefusedReadingLeavesArchivedMailOutOfTheNumber() async throws {
        let transport = fixture(2)
        let center = try await center(transport)
        await center.change([key(0)], .read(false))
        await center.recount(work.id)
        XCTAssertEqual(center.unreadInInboxes, 1)
        let read = center.prepare([key(0)], .read(true)), starred = center.prepare([key(0)], .starred(true))
        let archived = await center.change([key(0)], .archived)
        XCTAssertEqual(archived.failed, [:])
        XCTAssertEqual(center.unreadInInboxes, 0)
        await transport.fail(["t0"])
        await transport.failNextFoldersRead(5)
        for run in [read, starred] {
            let outcome = await center.finish(run, undoable: false)
            XCTAssertNotNil(outcome.failed[key(0)])
            XCTAssertEqual(center.unreadInInboxes, 0)
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(center.unreadInInboxes, 0)
        XCTAssertEqual(ids(center.threads), ["t1"])
    }

    func testOneAccountsRecountLeavesWhatWasReadInAnother() async throws {
        let home = MailFixture.personal
        let transport = fixture(2), homeTransport = fixture(2, of: home)
        let center = try await center(transport, and: [(home, homeTransport)])
        let there = MailThreadKey(accountID: home.id, threadID: "t0")
        await center.change([key(0), there], .read(false))
        await center.recount(work.id)
        await center.recount(home.id)
        XCTAssertEqual(center.unreadInInboxes, 2)
        func unread(_ account: MailAccount) -> Int? { center.folders[account.id]?.first { $0.role == .inbox }?.unreadCount }
        let read = center.prepare([key(0), there], .read(true))
        let asked = center.changeLog.beginReading()
        let archived = await center.change([there], .archived)
        XCTAssertEqual(archived.failed, [:])
        await homeTransport.failNextFoldersRead(5)
        try await take(1, from: transport, in: center)
        center.takeFolders(try await inbox(1, from: transport), of: home.id, asked: asked)
        center.changeLog.endReading(asked)
        XCTAssertEqual(unread(work), 0)
        XCTAssertEqual(unread(home), 0, "The number was asked for before the mail was archived")
        let outcome = await center.finish(read, undoable: false)
        XCTAssertEqual(outcome.failed, [:])
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(unread(home), 0)
    }

    func testStarringAndUnstarringInASearchThatBothFailLeaveItAsItWas() async throws {
        for failsBoth in [true, false] {
            let transport = fixture(2)
            let center = try await center(transport)
            let window = MailWindowState()
            window.searchText = "0"
            window.runSearch(in: center)
            try await waitUntil { window.searchResults?.count == 1 }
            await transport.holdChanges()
            window.apply(.starred(true), to: [key(0)], in: center)
            try await waitUntil { center.changeLog.runs.count == 1 }
            XCTAssertEqual(window.searchResults?.first?.isStarred, true)
            if !failsBoth { await transport.holdNoMoreChanges() }
            window.apply(failsBoth ? .starred(false) : .read(false), to: [key(0)], in: center)
            try await waitUntil { failsBoth ? center.changeLog.runs.count == 2 : center.undo.canUndo }
            await transport.fail(["t0"])
            await transport.releaseChanges()
            try await waitUntil { center.changeLog.runs.isEmpty && window.changeFailures == 1 }
            XCTAssertEqual(window.searchResults?.map(\.isStarred), [false])
            XCTAssertEqual(window.searchResults?.map(\.isUnread), [!failsBoth])
            XCTAssertEqual(center.threads.first?.isStarred, false)
        }
    }

    func testAListReplacedAgainAndAgainIsAskedForThreeTimes() async throws {
        for replacements in [2, 3] {
            let transport = fixture(6)
            await transport.setPageSize(2)
            let center = try await center(transport)
            await transport.holdInbox()
            let more = Task { await center.loadMore(.allInboxes) }
            for round in 1...replacements {
                try await waitUntilInboxWaits(transport)
                await center.refresh()
                if round < replacements { await transport.holdInbox() }
                await transport.releaseInbox()
            }
            await more.value
            let isStalled = replacements == 3
            XCTAssertEqual(center.stalledMore, isStalled ? [.allInboxes] : [])
            XCTAssertEqual(center.threads.count, isStalled ? 2 : 4)
            XCTAssertTrue(center.loadingMore.isEmpty)
            await center.loadMore(.allInboxes)
            XCTAssertTrue(center.stalledMore.isEmpty)
            XCTAssertEqual(center.threads.count, isStalled ? 4 : 6)
        }
    }

    func testAMoveDoneInTheOldListLeavesMailOpenedAgainInTheNewOne() async throws {
        for reopens in [true, false] {
            let transport = fixture(4)
            let center = try await center(transport)
            let window = MailWindowState()
            window.searchText = "0"
            window.runSearch(in: center)
            try await waitUntil { window.searchResults?.count == 1 }
            window.select(key(0), in: center)
            try await waitUntil { window.thread != nil }
            await transport.holdChanges()
            window.apply(.archived, in: center)
            window.searchText = reopens ? "Plan" : "1"
            window.runSearch(in: center)
            try await waitUntil { window.searchResults?.count == (reopens ? 4 : 1) && !window.isSearching }
            if reopens { window.select(key(0), in: center) }
            await transport.releaseChanges()
            if reopens {
                try await waitUntil { center.undo.canUndo }
                try await Task.sleep(for: .milliseconds(100))
                XCTAssertEqual(window.selection, key(0))
                let listing = window.listing
                window.runSearch(in: center)
                XCTAssertGreaterThan(window.listing, listing, "The same words read again are another list")
            } else {
                try await waitUntil { window.selection == nil }
            }
        }
    }

    func testAnOlderReadingTellsOfNoNewMailAndItsNextPageIsDropped() async throws {
        let transport = fixture(6)
        await transport.setPageSize(2)
        let center = try await center(transport)
        var told: [MailThreadKey] = []
        center.announce = { told += $0.map(\.id) }
        await center.change([key(0)], .read(false))
        await transport.holdInbox()
        let old = Task { await center.reread(self.work.id, arrived: ["t0"]) }
        try await waitUntilInboxWaits(transport)
        let newer = await center.reread(work.id, arrived: [])
        XCTAssertTrue(newer)
        await transport.releaseInbox()
        let isTaken = await old.value
        XCTAssertFalse(isTaken, "The watch asks again rather than move on")
        XCTAssertEqual(told, [])
        XCTAssertFalse(center.hasUnseenMail)

        await transport.holdInbox()
        let more = Task { await center.loadMore(.allInboxes) }
        try await waitUntilInboxWaits(transport)
        await center.change([key(0)], .trashed)
        await center.refresh()
        await transport.releaseInbox()
        await more.value
        XCTAssertEqual(ids(center.inboxes[work.id] ?? []), ["t1", "t2", "t3", "t4"], "No page is skipped or kept from the old list")
    }

    func testAnOlderReadingNeverReplacesANewerOne() async throws {
        let transport = fixture(3)
        let center = try await center(transport)
        await transport.holdInbox()
        let old = Task { await center.reread(self.work.id, arrived: []) }
        try await waitUntilInboxWaits(transport)
        await center.change([key(0)], .trashed)
        await center.undoLast()
        await transport.releaseInbox()
        _ = await old.value
        XCTAssertEqual(ids(center.threads), ["t0", "t1", "t2"])
    }

    func testAMoveFromManyMailboxesIsOnePassOverTheLists() async throws {
        let count = 10_000, folders = 125
        let labels = (0...folders).map { (id: "L\($0)", path: "Folder \($0)") }
        let transport = fixture(count, labels: labels)
        await transport.setPageSize(count)
        let center = try await center(transport)
        var sources: [String: [MailThreadKey]] = [:]
        for index in 0..<count { sources["L\(1 + index % folders)", default: []].append(key(index)) }
        let byID = Dictionary(uniqueKeysWithValues: center.threads.map { ($0.id, $0) })
        for (folder, keys) in sources {
            center.folderLists[place(folder)] = keys.compactMap { byID[$0] }
        }
        let updates = MailListUpdates()
        updates.watch(center)
        let clock = ContinuousClock()
        let parts = sources.map { MailChangeRun.Part(accountID: work.id, change: .moved(from: $0.key, to: "L0"), keys: $0.value) }
        let started = clock.now
        let run = center.prepare(parts)
        let blocked = clock.now - started
        XCTAssertEqual(updates.count, 1, "125 mailboxes change the lists once, not once for each")
        XCTAssertTrue(center.folderLists.values.allSatisfy(\.isEmpty))
        XCTAssertLessThan(blocked, .seconds(1))
        let outcome = await center.finish(run, undoable: true)
        let moved = clock.now - started
        XCTAssertEqual(outcome.done.count, count)
        XCTAssertEqual(center.undo.steps.map(\.count), [count])
        let undoing = clock.now
        let undone = await center.undoLast()
        XCTAssertEqual(undone?.done.count, count)
        print("[mail move] \(count) from \(folders) mailboxes: the main thread took \(blocked), moved in \(moved), undone in \(clock.now - undoing)")
        XCTAssertLessThan(clock.now - started, .seconds(20))
    }

    private func ids(_ threads: [MailThreadSummary]) -> [String] { threads.map(\.id.threadID) }

    private func key(_ index: Int) -> MailThreadKey { MailThreadKey(accountID: work.id, threadID: "t\(index)") }

    private func place(_ id: String) -> MailboxSelection { .folder(accountID: work.id, folderID: id) }

    private func take(_ unread: Int, from transport: FixtureMailTransport, in center: MailboxCenter) async throws {
        let list = try await inbox(unread, from: transport)
        let asked = center.changeLog.beginReading()
        center.takeFolders(list, of: work.id, asked: asked)
        center.changeLog.endReading(asked)
    }

    private func inbox(_ unread: Int, from transport: FixtureMailTransport) async throws -> [MailFolder] {
        var list = try await transport.folders()
        let inbox = try XCTUnwrap(list.firstIndex { $0.role == .inbox })
        list[inbox].unreadCount = unread
        return list
    }

    private func waitUntilInboxWaits(_ transport: FixtureMailTransport) async throws {
        for _ in 0..<1_000 {
            if await transport.isInboxWaiting { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The inbox was never asked for")
    }

    private func fixture(_ count: Int, of account: MailAccount = MailFixture.work, labels: [(id: String, path: String)] = [("L1", "Clients")]) -> FixtureMailTransport {
        let threads = (0..<count).map { index in
            MailFixture().single(account.id, "t\(index)", from: MailAddress(address: "s\(index)@acme.example"),
                                 date: .now.addingTimeInterval(-Double(index + 1) * 120), subject: "Plan \(index)", text: "Notes")
        }
        return FixtureMailTransport(account: account, threads: threads, labels: labels, abilities: able)
    }

    private func center(_ transport: FixtureMailTransport, and others: [(MailAccount, any MailAccountTransport)] = []) async throws -> MailboxCenter {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailChangeOrder-\(UUID().uuidString)")))
        let center = MailboxCenter(defaults: defaults, toastTimer: { _, _ in {} })
        center.setEnabled(true)
        center.setAccounts([(work, transport)] + others)
        await center.refresh()
        return center
    }
}

@MainActor
private final class MailListUpdates {
    private(set) var count = 0

    func watch(_ center: MailboxCenter) {
        withObservationTracking { _ = center.folderLists } onChange: {
            MainActor.assumeIsolated {
                self.count += 1
                self.watch(center)
            }
        }
    }
}
