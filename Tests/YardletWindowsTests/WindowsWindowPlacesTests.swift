import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsWindowPlacesTests: XCTestCase {
    private let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
    private let task = UUID(), other = UUID()
    private lazy var first = MailThreadKey(accountID: account.id, threadID: "first")
    private lazy var second = MailThreadKey(accountID: account.id, threadID: "second")

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func store(_ repository: any SplitRepository = InMemorySplitRepository(), crossesTabs: Bool = true) -> SplitStore {
        let store = SplitStore(repository: repository, crossesTabs: crossesTabs)
        store.adopt(selection: nil, knownSessionIDs: [task, other], isFinal: true)
        return store
    }

    private func window() -> (windows: SplitWindows, store: SplitStore) {
        NewDesign.parts = [.windowPlaces]
        NewDesign.isOn = true
        let windows = SplitWindows(repository: InMemorySplitRepository())
        windows.restore(knownSessionIDs: [task, other], fallbackSessionID: nil)
        return (windows, windows.front)
    }

    private func mailbox(_ accounts: [MailAccount]) -> MailboxCenter {
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        center.setAccounts(accounts.map { ($0, SignedOutMailTransport()) })
        return center
    }

    private func settle(_ isDone: @MainActor () -> Bool) async {
        for _ in 0..<1000 where !isDone() { await Task.yield() }
    }

    func testThePartAloneLetsAWindowHoldMailAndCalendar() {
        let (_, splits) = window()
        splits.activate(.session(task))
        splits.activate(.calendar)
        splits.openInNewTab(.mail(first))
        XCTAssertEqual(splits.tabs, [.calendar, .mail(first)])
        XCTAssertFalse(splits.canSplit)
        splits.goBack()
        splits.goBack()
        XCTAssertEqual(splits.selection, .session(task))
    }

    func testATaskOpenedFromMailTakesTheTaskTabUsedLastInOneStep() {
        let store = store()
        store.activate(.session(task))
        store.openInNewTab(.mail(first))
        store.openInSection(.session(other))
        XCTAssertEqual(store.tabs, [.session(other), .mail(first)])
        store.goBack()
        XCTAssertEqual(store.selection, .mail(first), "the task that tab showed before isn't a step of its own")
        store.goForward()
        XCTAssertEqual(store.selection, .session(other))
    }

    func testAMailOpenedFromHomeTakesTheMailTabAndATaskATabOfItsOwn() {
        let store = store()
        store.activate(.session(task))
        store.openInNewTab(.mail(first))
        store.activate(.home)
        store.openInSection(.mail(second))
        XCTAssertEqual(store.selection, .mail(second))
        XCTAssertEqual(store.tabs.filter { $0.section == .mail }, [.mail(second)])
        store.activate(.home)
        store.openInSection(.session(other))
        XCTAssertEqual(store.selection, .session(other))
        XCTAssertTrue(store.tabs.contains(.session(task)))
    }

    func testAnOpenTaskIsShownInItsOwnTabAndASplitThatEndedChangesNothing() {
        let store = store()
        store.activate(.session(task))
        store.openInNewTab(.session(other))
        store.openInNewTab(.calendar)
        store.openInSection(.session(task))
        XCTAssertEqual(store.selection, .session(task))
        XCTAssertEqual(store.tabs, [.session(task), .session(other), .calendar])
        store.openInSection(.split(UUID()))
        XCTAssertEqual(store.selection, .session(task))
    }

    func testAPlaceThatIsTurnedOffLeavesTheTabsTheHistoryAndTheClosedTabs() {
        let store = store()
        store.activate(.session(task))
        store.openInNewTab(.calendar)
        store.openInNewTab(.mail(second))
        store.closeTab()
        store.openInNewTab(.mail(first))
        store.keepPlaces(where: WindowPlacesOffered(mail: false, calendar: true).keeps)
        XCTAssertEqual(store.selection, .session(task), "the task tab used last is shown")
        XCTAssertEqual(store.tabs, [.session(task), .calendar])
        XCTAssertFalse(store.canReopenClosedTab)
        store.goBack()
        XCTAssertEqual(store.selection, .calendar)
        store.goBack()
        XCTAssertEqual(store.selection, .session(task))
        store.goBack()
        XCTAssertEqual(store.selection, .home)
        XCTAssertFalse(store.canGoBack)
    }

    func testTheTaskAWindowOpensWithIsTheOneTheTasksTabGoesBackTo() {
        let repository = InMemorySplitRepository()
        let before = store(repository)
        before.activate(.session(task))
        before.persistNow()
        for isTurnedOff in [false, true] {
            let store = store(repository)
            XCTAssertEqual(store.selection, .session(task))
            store.openInSection(.mail(nil))
            XCTAssertEqual(store.tabs, [.mail(nil)], "mail takes the one tab")
            if isTurnedOff {
                store.keepPlaces(where: WindowPlacesOffered(mail: false, calendar: false).keeps)
            } else {
                store.showSection(.tasks, fallback: .home)
            }
            XCTAssertEqual(store.selection, .session(task))
            XCTAssertEqual(store.tabs, [.session(task)])
        }
        let chosen = SplitStore(repository: InMemorySplitRepository(), crossesTabs: true)
        chosen.adopt(selection: other, knownSessionIDs: [task, other], isFinal: true)
        chosen.openInSection(.calendar)
        chosen.showSection(.tasks, fallback: .home)
        XCTAssertEqual(chosen.selection, .session(other))
    }

    func testATaskWhoseTabAPlaceTookOverIsBackInItOnceThePlaceIsTurnedOff() {
        let store = store()
        store.activate(.session(task))
        store.openInSection(.calendar)
        store.openInSection(.mail(nil))
        store.openInSection(.mail(first))
        XCTAssertFalse(store.tabs.contains(.session(task)), "mail took the tab of the task")
        store.keepPlaces(where: WindowPlacesOffered(mail: false, calendar: false).keeps)
        XCTAssertEqual(store.selection, .session(task))
        XCTAssertEqual(store.tabs, [.session(task)])
        store.goBack()
        XCTAssertEqual(store.selection, .home, "the task isn't a step back from itself")
        store.goForward()
        XCTAssertEqual(store.selection, .session(task))
    }

    func testWithoutATaskTabHomeIsShownOnceAPlaceIsTurnedOff() {
        let store = store()
        store.activate(.mail(nil))
        store.keepPlaces(where: WindowPlacesOffered(mail: false, calendar: false).keeps)
        XCTAssertEqual(store.selection, .home)
        XCTAssertTrue(store.tabs.isEmpty)
    }

    func testNotesAreKeptOnlyWhereTheyAreOfferedAndBotsNever() {
        let offered = WindowPlacesOffered(mail: true, calendar: true)
        XCTAssertFalse(offered.keeps(.notes("Plan.md")))
        XCTAssertTrue(WindowPlacesOffered(mail: false, calendar: false, notes: true).keeps(.notes("Plan.md")))
        XCTAssertFalse(offered.keeps(.bot("haru")))
        for item in [WindowItem.home, .session(task), .mail(first), .calendar] { XCTAssertTrue(offered.keeps(item)) }
    }

    func testALayoutWithMailLosesNoTaskWhereWindowsHoldOnlyTasks() {
        let repository = InMemorySplitRepository(), new = store(repository)
        new.activate(.session(task))
        new.togglePinTab(.session(task))
        new.openInNewTab(.calendar)
        new.openInNewTab(.session(other))
        new.openInNewTab(.mail(first))
        new.persistNow()

        let old = store(repository, crossesTabs: false)
        XCTAssertEqual(old.selection, .home)
        XCTAssertEqual(old.tabs, [.session(task), .session(other)])
        XCTAssertTrue(old.isPinned(.session(task)))

        let again = store(repository)
        XCTAssertEqual(again.selection, .mail(first))
        XCTAssertEqual(again.tabs, [.session(task), .calendar, .session(other), .mail(first)])
        XCTAssertTrue(again.canGoBack)
    }

    func testTheTabFollowsTheMailChosenInTheListAndBackChoosesTheOneBefore() async {
        let (windows, splits) = window(), center = mailbox([account]), mail = MailWindowState()
        var follows = 0
        let sync = WindowMailSync(splits, in: windows, mailbox: center) { follows += 1 }
        sync.start()
        sync.use(mail)
        splits.activate(.mail(first))
        sync.show()
        XCTAssertEqual(mail.selection, first)

        mail.select(second, in: center)
        await settle { splits.selection == .mail(second) }
        XCTAssertEqual(splits.tabs, [.mail(second)])
        XCTAssertEqual(follows, 1)

        splits.goBack()
        sync.show()
        XCTAssertEqual(mail.selection, first)
        await settle { splits.selection != .mail(first) }
        XCTAssertEqual(splits.selection, .mail(first), "what Back chose isn't a new step")
        XCTAssertTrue(splits.canGoForward)
        withExtendedLifetime(sync) {}
    }

    func testAMailChosenWhileATaskIsShownOpensNothing() async {
        let (windows, splits) = window(), center = mailbox([account]), mail = MailWindowState()
        let sync = WindowMailSync(splits, in: windows, mailbox: center) {}
        sync.use(mail)
        splits.activate(.session(task))
        mail.select(first, in: center)
        await settle { splits.selection != .session(self.task) }
        XCTAssertEqual(splits.selection, .session(task))
        withExtendedLifetime(sync) {}
    }

    func testAMailWaitsForItsAccountAndLeavesTheTabWithIt() async {
        let (windows, splits) = window(), center = mailbox([]), mail = MailWindowState()
        let sync = WindowMailSync(splits, in: windows, mailbox: center) {}
        sync.use(mail)
        splits.activate(.mail(first))
        sync.show()
        XCTAssertNil(mail.selection)

        center.setAccounts([(account, SignedOutMailTransport())])
        await settle { mail.selection == self.first }
        XCTAssertEqual(mail.selection, first)

        splits.activate(.session(task))
        center.setAccounts([])
        mail.forgetAccounts(keeping: [])
        splits.goBack()
        await settle { splits.selection == .mail(nil) }
        XCTAssertEqual(splits.selection, .mail(nil), "the mail is gone, its page stays")
        withExtendedLifetime(sync) {}
    }

    func testAMailKnownInTheListGivesItsTabTheSubject() {
        let subject = "Budget"
        let places = WindowTabPlaceTitles(mail: { [first] in $0 == first ? subject : nil })
        let tabs = WindowTabProjection.tabs([.mail(first), .mail(second), .calendar], sessions: [], splits: [], places: places)
        XCTAssertEqual(tabs.map(\.title), [subject, L10n.string("Mail"), L10n.string("Calendar")])
        XCTAssertEqual(tabs.map(\.kind), [.mail, .mail, .calendar])
    }

    func testOnlyAChangeBetweenMailsStaysOnThePage() {
        XCTAssertTrue(WindowMailPlace.staysOpen(from: .mail(nil), to: .mail(first)))
        XCTAssertFalse(WindowMailPlace.staysOpen(from: .calendar, to: .mail(first)))
        XCTAssertFalse(WindowMailPlace.staysOpen(from: nil, to: .mail(first)))
        let move = MailMove(from: first, to: second)
        XCTAssertNil(WindowMailPlace.item(for: second, shown: .mail(first), moved: move), "the tab was renamed already")
        XCTAssertEqual(WindowMailPlace.item(for: second, shown: .mail(first), moved: nil), .mail(second))
    }
}
