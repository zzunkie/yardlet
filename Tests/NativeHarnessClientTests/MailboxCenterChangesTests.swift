import Foundation
import Observation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class MailboxCenterChangesTests: XCTestCase {
    private let moving = MailAbilities(movesThreads: true, managesFolders: true, supportsPromotionsSplit: true,
                                       searchesByConditions: true, folderDeletion: .keepsMessages)

    func testAHundredMovedAtOnceRedrawTogetherAndOnlyFailuresComeBack() async throws {
        let fixture = MailFixture()
        let account = MailFixture.work
        let threads = (0..<100).map { index in
            fixture.single(account.id, "bulk-\(index)", from: MailAddress(address: "n\(index)@acme.example"),
                           date: .now.addingTimeInterval(-Double(index) * 60), subject: "Report \(index)", text: "Numbers")
        }
        let transport = FixtureMailTransport(account: account, threads: threads, labels: [("L1", "Clients")], abilities: moving)
        await transport.setPageSize(200)
        await transport.fail(["bulk-10", "bulk-50"])
        let center = try await makeCenter([transport], "MailBulk")
        let order = center.threads.map(\.id)
        XCTAssertEqual(order.count, 100)

        let redraws = Counter()
        observeLists(center, redraws)
        let outcome = try await center.move(order, from: .allInboxes, to: .folder(accountID: account.id, folderID: "L1"))

        XCTAssertGreaterThan(redraws.count, 0)
        XCTAssertLessThanOrEqual(redraws.count, 4, "A hundred moves redraw the list a few times, not once for each")
        XCTAssertEqual(outcome.done.count, 98)
        XCTAssertEqual(Set(outcome.failed.keys.map(\.threadID)), ["bulk-10", "bulk-50"])
        XCTAssertEqual(outcome.failed.values.first?.kind, .unavailable)
        XCTAssertEqual(center.threads.map(\.id.threadID), ["bulk-10", "bulk-50"], "Only what failed is back, in its place")

        let step = try XCTUnwrap(center.undo.toast)
        XCTAssertEqual(step.count, 98)
        XCTAssertEqual(step.actions.flatMap(\.threadIDs).count, 98, "Undo reverses only what moved")
        let undoneOutcome = await center.undoLast()
        let undone = try XCTUnwrap(undoneOutcome)
        XCTAssertEqual(undone.done.count, 98)
        XCTAssertNil(center.undo.toast)
        XCTAssertFalse(center.undo.canUndo)
        let sentBack = await transport.changes.filter { $0.1 == .moved(from: "L1", to: "INBOX") }.map(\.0)
        XCTAssertEqual(Set(sentBack).count, 98)
        XCTAssertFalse(sentBack.contains("bulk-10"))
        let places = await Set(order.asyncPlaces(transport))
        XCTAssertEqual(places, ["INBOX"], "Each thread is back in the mailbox it came from")
        XCTAssertEqual(Set(center.threads.map(\.id)), Set(order))
    }

    func testUndoGoesBackOneStepAtATimeAndTheToastLeavesWhenItsTimeIsUp() async throws {
        let clock = ManualToastClock()
        let transport = FixtureMailTransport(account: MailFixture.work, threads: try workThreads(), abilities: moving)
        let center = try await makeCenter([transport], "MailUndo", timer: clock.timer)
        let first = try XCTUnwrap(center.threads.first?.id)
        let second = try XCTUnwrap(center.threads.dropFirst().first?.id)

        await center.change([first], .trashed)
        var step = try XCTUnwrap(center.undo.toast)
        XCTAssertEqual(step.words, L10n.format("“%@” moved to the Trash", try XCTUnwrap(step.subject)))
        step.subject = String(repeating: "가", count: 80)
        XCTAssertEqual(step.words, L10n.format("“%@” moved to the Trash", String(repeating: "가", count: 40) + "…"))
        XCTAssertEqual(clock.durations, [MailUndoStack.toastTime])
        clock.fireLast()
        XCTAssertNil(center.undo.toast, "The toast leaves after its time, and the step stays for ⌘Z")
        await center.change([second], .starred(true))
        XCTAssertEqual(center.undo.steps.map(\.change), [.trashed, .starred(true)])
        XCTAssertNil(center.undo.toast, "One star shows where it was pressed, so nothing is told")
        XCTAssertTrue(MailUndoStep(change: .starred(true), count: 2, actions: []).isTold)
        XCTAssertTrue(center.undo.canUndo)

        let read = try XCTUnwrap(center.threads.first { !$0.isUnread }?.id)
        await center.change([read], .read(true))
        XCTAssertEqual(center.undo.steps.count, 2, "Marking read what was read changes nothing to undo")

        await center.undoLast()
        let starred = await transport.changes.last
        XCTAssertEqual(starred?.1, .starred(false))
        await center.undoLast()
        let firstPlace = await transport.place(of: first.threadID)
        XCTAssertEqual(firstPlace, "INBOX")
        XCTAssertTrue(center.threads.contains { $0.id == first })
        XCTAssertFalse(center.undo.canUndo)
        let nothingLeft = await center.undoLast()
        XCTAssertNil(nothingLeft)
    }

    func testAFailedUndoStaysAndTheListsTheThreadLeftShowItAgain() async throws {
        let clock = ManualToastClock()
        let transport = FixtureMailTransport(account: MailFixture.work, threads: try workThreads(), abilities: moving)
        let center = try await makeCenter([transport], "MailUndoFails", timer: clock.timer)
        let starred = MailboxSelection.folder(accountID: MailFixture.work.id, folderID: "STARRED")
        let key = try XCTUnwrap(center.threads.first { !$0.isUnread }?.id)
        _ = try await center.open(key)
        await center.change([key], .starred(true))
        await center.load(starred)
        XCTAssertEqual(center.threads(for: starred).map(\.id), [key])

        await center.change([key], .trashed)
        XCTAssertNil(center.opened[key], "A moved thread is read anew when it is opened again")
        XCTAssertTrue(center.threads(for: starred).isEmpty)
        await transport.fail([key.threadID])
        let failed = await center.undoLast()
        XCTAssertEqual(failed?.failed.count, 1)
        XCTAssertEqual(center.undo.steps.map(\.change), [.starred(true), .trashed], "A failed undo stays to be tried again")
        XCTAssertEqual(center.undo.steps.last?.actions.flatMap(\.threadIDs), [key.threadID])
        XCTAssertNil(center.undo.toast)
        await transport.fail([])
        await center.undoLast()
        XCTAssertEqual(center.threads(for: starred).map(\.id), [key], "A list the thread left shows it once it is back")

        let unread = try XCTUnwrap(center.threads.first { $0.isUnread }?.id)
        let counted = center.unreadInInboxes
        await transport.fail([unread.threadID])
        await center.change([unread], .read(true))
        XCTAssertEqual(center.unreadInInboxes, counted, "The count goes back with the refused change")

        let stack = MailUndoStack(timer: clock.timer)
        let kept = UUID()
        stack.push(MailUndoStep(change: .trashed, count: 3, actions: [
            MailUndoAction(accountID: kept, change: .untrash, threadIDs: ["1", "2"]),
            MailUndoAction(accountID: UUID(), change: .untrash, threadIDs: ["3"]),
        ]))
        stack.forgetAccounts(keeping: [kept])
        XCTAssertEqual(stack.steps.map(\.count), [2])
        XCTAssertEqual(stack.toast?.count, 2)
    }

    func testMailMovesOnlyWithinItsOwnAccountAndByWhatTheServiceCanDo() async throws {
        let transports = MailFixture().transports()
        let center = try await makeCenter(transports, "MailAccounts")
        let work = try XCTUnwrap(center.threads.first { $0.id.accountID == MailFixture.work.id }?.id)

        do {
            _ = try await center.move([work], from: .allInboxes, to: .folder(accountID: MailFixture.personal.id, folderID: "P1"))
            XCTFail("Mail moved to another account")
        } catch let failure as MailFailure {
            XCTAssertEqual(failure, .otherAccount)
        }
        do {
            _ = try await center.move([work], from: .allInboxes, to: .folder(accountID: MailFixture.work.id, folderID: "gone"))
            XCTFail("Mail moved to a mailbox that is not there")
        } catch let failure as MailFailure {
            XCTAssertEqual(failure, .noSuchFolder)
        }
        do {
            _ = try await center.move([work], from: .allInboxes, to: .folder(accountID: MailFixture.work.id, folderID: "SENT"))
            XCTFail("Mail moved into Sent")
        } catch let failure as MailFailure {
            XCTAssertEqual(failure, .unsupported)
        }
        let refused = await center.change([work], .trashed)
        XCTAssertEqual(refused.failed[work], .unsupported)
        XCTAssertTrue(center.threads.contains { $0.id == work })
        let sent = await transports[0].changes
        XCTAssertTrue(sent.isEmpty, "Nothing was sent")
        XCTAssertFalse(center.undo.canUndo)
    }

    func testPromotionsListApartAndTheLastFiveSearchesAreKept() async throws {
        NewDesign.isOn = true
        defer { NewDesign.isOn = false }
        let suite = testDefaultsSuite("MailPromotions")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(false, forKey: MailboxPreference.promotionsKey)
        let transport = FixtureMailTransport(account: MailFixture.work, threads: try workThreads(), abilities: moving)
        let center = try await makeCenter([transport], suite: suite)
        let all = center.threads.map(\.id)
        let promoted = try XCTUnwrap(all.first)
        await transport.promote([promoted.threadID])
        XCTAssertFalse(center.groupsPromotions)

        await center.setGroupsPromotions(true)
        XCTAssertEqual(center.threads(for: .promotions).map(\.id), [promoted])
        XCTAssertEqual(Set(center.threads.map(\.id)), Set(all).subtracting([promoted]))
        XCTAssertTrue(MailboxPreference.prefersGroupedPromotions(in: defaults))
        await center.setGroupsPromotions(false)
        XCTAssertEqual(Set(center.threads.map(\.id)), Set(all))
        XCTAssertTrue(center.threads(for: .promotions).isEmpty)

        let nothing = await center.find(MailSearchQuery())
        XCTAssertTrue(nothing.threads.isEmpty)
        XCTAssertTrue(center.recentSearches.isEmpty, "An empty search is not kept")
        for word in ["a", "b", "c", "d", "e", "f"] { _ = await center.find(MailSearchQuery(text: word)) }
        _ = await center.find(MailSearchQuery(text: "c"))
        XCTAssertEqual(center.recentSearches.map(\.text), ["c", "f", "e", "d", "b"])
        XCTAssertEqual(MailboxCenter(defaults: defaults).recentSearches, center.recentSearches, "Kept on this Mac")
        _ = await center.find(MailSearchQuery(text: "g", accountID: MailFixture.work.id))
        center.forgetAccount(MailFixture.work.id)
        XCTAssertEqual(center.recentSearches.map(\.text), ["c", "f", "e", "d"])
    }

    private func makeCenter(_ transports: [FixtureMailTransport], _ label: String = "",
                            suite: String? = nil, timer: MailUndoStack.Timer? = nil) async throws -> MailboxCenter {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite ?? testDefaultsSuite(label)))
        let center = timer.map { MailboxCenter(defaults: defaults, toastTimer: $0) } ?? MailboxCenter(defaults: defaults)
        center.setEnabled(true)
        center.setAccounts(transports.map { ($0.account, $0) })
        await center.refresh()
        return center
    }

    private func workThreads() throws -> [MailThread] {
        let fixture = MailFixture()
        return (0..<3).map { index in
            fixture.single(MailFixture.work.id, "work-\(index)", from: MailAddress(address: "w\(index)@acme.example"),
                           date: .now.addingTimeInterval(-Double(index) * 3600), subject: "Plan \(index)", text: "Notes",
                           isUnread: index == 0)
        }
    }
}

@MainActor
private func observeLists(_ center: MailboxCenter, _ counter: Counter) {
    withObservationTracking {
        _ = center.threads
        _ = center.inboxes
    } onChange: {
        MainActor.assumeIsolated {
            counter.count += 1
            observeLists(center, counter)
        }
    }
}

@MainActor
private final class Counter {
    var count = 0
}

@MainActor
private final class ManualToastClock {
    private(set) var durations: [Duration] = []
    private var fires: [@MainActor () -> Void] = []

    var timer: MailUndoStack.Timer {
        { [unowned self] duration, fire in
            self.durations.append(duration)
            self.fires.append(fire)
            return {}
        }
    }

    func fireLast() { fires.last?() }
}

private extension Array where Element == MailThreadKey {
    func asyncPlaces(_ transport: FixtureMailTransport) async -> [String] {
        var places: [String] = []
        for key in self { places.append(await transport.place(of: key.threadID)) }
        return places
    }
}
