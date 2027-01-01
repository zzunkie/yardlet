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

    private func waitUntilInboxWaits(_ transport: FixtureMailTransport) async throws {
        for _ in 0..<1_000 {
            if await transport.isInboxWaiting { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("The inbox was never asked for")
    }

    private func fixture(_ count: Int, labels: [(id: String, path: String)] = [("L1", "Clients")]) -> FixtureMailTransport {
        let threads = (0..<count).map { index in
            MailFixture().single(work.id, "t\(index)", from: MailAddress(address: "s\(index)@acme.example"),
                                 date: .now.addingTimeInterval(-Double(index + 1) * 120), subject: "Plan \(index)", text: "Notes")
        }
        return FixtureMailTransport(account: work, threads: threads, labels: labels, abilities: able)
    }

    private func center(_ transport: FixtureMailTransport) async throws -> MailboxCenter {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("MailChangeOrder-\(UUID().uuidString)")))
        let center = MailboxCenter(defaults: defaults, toastTimer: { _, _ in {} })
        center.setEnabled(true)
        center.setAccounts([(work, transport)])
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
