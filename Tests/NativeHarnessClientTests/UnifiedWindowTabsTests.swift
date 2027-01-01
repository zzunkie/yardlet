import XCTest
@testable import NativeHarnessClient

@MainActor
final class UnifiedWindowTabsTests: XCTestCase {
    private let account = UUID()
    private lazy var first = MailThreadKey(accountID: account, threadID: "first")
    private lazy var second = MailThreadKey(accountID: account, threadID: "second")

    override func tearDown() async throws {
        NewDesign.isOn = false
    }

    private func readyStore(_ repository: any SplitRepository = InMemorySplitRepository()) -> SplitStore {
        let store = SplitStore(repository: repository, crossesTabs: true)
        store.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        return store
    }

    func testEveryKindOpensInTheTabsAndTheSidebarSectionFollowsTheShownTab() {
        let store = readyStore()
        let task = UUID()
        store.activate(.session(task))
        store.openInNewTab(.mail(first))
        store.openInNewTab(.calendar)
        store.openInNewTab(.notes("Plan.md"))
        store.openInNewTab(.bot("haru"))
        XCTAssertEqual(store.tabs, [.session(task), .mail(first), .calendar, .notes("Plan.md"), .bot("haru")])
        XCTAssertEqual(store.selection.section, .tasks, "a bot belongs with the tasks")

        store.selectTab(offset: 1)
        XCTAssertEqual(store.selection, .session(task), "⌃Tab wraps across every kind")
        let sections = (0..<5).map { _ in
            store.selectTab(offset: 1)
            return store.selection.section
        }
        XCTAssertEqual(sections, [.mail, .calendar, .notes, .tasks, .tasks])
        for item in [WindowItem.bot("haru"), .mail(first), .calendar, .notes("Plan.md")] {
            store.selectTab(item)
            XCTAssertFalse(store.canSplit, "\(item) does not split")
        }

        store.selectTab(.mail(first))
        store.activate(.mail(second))
        XCTAssertEqual(store.tabs[1], .mail(second), "choosing mail changes the mail tab in place")
        XCTAssertEqual(store.tabs.count, 5)

        store.closeTab(.calendar)
        store.selectTab(.session(task))
        store.reopenClosedTab()
        XCTAssertEqual(store.selection, .calendar, "⇧⌘T brings back a calendar tab")
        XCTAssertEqual(store.tabs[2], .calendar)
    }

    func testBackAndForwardStepThroughMailNotesAndTasksAcrossTabs() {
        let store = readyStore()
        let task = UUID()
        store.activate(.session(task))
        store.activate(.mail(first))
        store.activate(.mail(second))
        store.openInNewTab(.notes("Plan.md"))

        store.goBack()
        XCTAssertEqual(store.selection, .mail(second), "switching tabs is a step")
        store.goBack()
        XCTAssertEqual(store.selection, .mail(first), "changing mail is a step")
        store.goBack()
        XCTAssertEqual(store.selection, .session(task))
        XCTAssertEqual(store.tabs, [.session(task), .notes("Plan.md")], "the first tab shows the task again")
        store.goForward()
        store.goForward()
        store.goForward()
        XCTAssertEqual(store.selection, .notes("Plan.md"))
        XCTAssertFalse(store.canGoForward)
    }

    func testTheMailTabFollowsTheChosenMailAndWaitsForItsAccount() {
        XCTAssertEqual(WindowMailPlace.item(for: second, shown: .mail(first), moved: nil), .mail(second))
        XCTAssertNil(WindowMailPlace.item(for: nil, shown: .mail(first), moved: nil))
        XCTAssertNil(WindowMailPlace.item(for: second, shown: .calendar, moved: nil))
        XCTAssertNil(WindowMailPlace.item(for: second, shown: .mail(first), moved: MailMove(from: first, to: second)))
        XCTAssertTrue(WindowMailPlace.opens(first, insteadOf: second) { _ in true })
        XCTAssertFalse(WindowMailPlace.opens(first, insteadOf: second) { _ in false })
        XCTAssertTrue(WindowMailPlace.opens(nil, insteadOf: second) { _ in false })
        XCTAssertFalse(WindowMailPlace.opens(first, insteadOf: first) { _ in true })
    }

    func testASectionGoesToItsLatestTabOrOpensItsLastPlaceInTheCurrentTab() {
        let store = readyStore()
        let task = UUID(), other = UUID()
        store.activate(.mail(first))
        store.openInNewTab(.session(task))
        store.openInNewTab(.mail(second))
        store.openInNewTab(.session(other))

        store.showSection(.mail, fallback: .mail(nil))
        XCTAssertEqual(store.selection, .mail(second), "the mail tab used last")
        store.showSection(.tasks, fallback: .home)
        XCTAssertEqual(store.selection, .session(other))
        store.showSection(.tasks, fallback: .home)
        XCTAssertEqual(store.selection, .session(other), "the shown section stays put")

        store.showSection(.notes, fallback: .notes(nil))
        XCTAssertEqual(store.selection, .notes(nil), "without a notes tab the current tab opens the notes")
        XCTAssertEqual(store.tabs, [.mail(first), .session(task), .mail(second), .notes(nil)])
        store.showSection(.tasks, fallback: .home)
        XCTAssertEqual(store.selection, .session(task), "the latest task tab still open")

        store.closeTab(.session(task))
        store.selectTab(.notes(nil))
        store.closeTab(.mail(first))
        store.selectTab(.mail(second))
        store.showSection(.notes, opening: .notes("Plan.md"), fallback: .notes(nil))
        XCTAssertEqual(store.selection, .notes("Plan.md"), "a note opens in the notes tab")
        XCTAssertEqual(store.tabs, [.mail(second), .notes("Plan.md")])
    }

    func testTabsAndTheirHistoryComeBackWithoutAnyMailText() throws {
        let repository = InMemorySplitRepository()
        let task = UUID()
        do {
            let store = readyStore(repository)
            store.activate(.session(task))
            store.activate(.mail(first))
            store.openInNewTab(.calendar)
            store.openInNewTab(.notes("Plan.md"))
            store.persistNow()
        }
        let data = try JSONEncoder().encode(try XCTUnwrap(repository.snapshot))
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertFalse(text.contains("Quarterly numbers"), "no subject reaches the disk")
        XCTAssertEqual(try JSONDecoder().decode(SplitSnapshot.self, from: data), repository.snapshot)

        let relaunched = SplitStore(repository: repository, crossesTabs: true)
        relaunched.restore(knownSessionIDs: [task], fallbackSessionID: nil)
        XCTAssertEqual(relaunched.tabs, [.mail(first), .calendar, .notes("Plan.md")])
        XCTAssertEqual(relaunched.selection, .notes("Plan.md"))
        relaunched.goBack()
        relaunched.goBack()
        XCTAssertEqual(relaunched.selection, .mail(first))
        relaunched.goBack()
        XCTAssertEqual(relaunched.selection, .session(task), "the history came back with the tabs")

        let unread = WindowTabProjection.tabs([.mail(first)], sessions: [], splits: [])
        XCTAssertEqual(unread.first?.title, L10n.string("Mail"), "before the mail is read the tab only says Mail")
        let read = WindowTabProjection.tabs([.mail(first), .calendar], sessions: [], splits: [], places: WindowTabPlaceTitles(
            mail: { $0 == self.first ? "Quarterly numbers" : nil }))
        XCTAssertEqual(read.map(\.title), ["Quarterly numbers", L10n.string("Calendar")], "the calendar tab keeps its name")
        XCTAssertEqual(read.map(\.kind), [.mail, .calendar])
    }

    func testHomeAndCalendarOpenOncePerWindowAndANewTabGoesToTheOneThere() {
        let store = readyStore()
        let task = UUID()
        store.activate(.session(task))
        store.openInNewTab(.calendar)
        store.selectTab(.session(task))
        store.openInNewTab(.calendar)
        XCTAssertEqual(store.tabs, [.session(task), .calendar])
        XCTAssertEqual(store.selection, .calendar)
        store.openInNewTab(.home)
        store.openInNewTab(.home)
        XCTAssertEqual(store.tabs, [.session(task), .calendar])
        XCTAssertEqual(store.selection, .home)
        store.selectTab(.session(task))
        store.activate(.calendar)
        XCTAssertEqual(store.tabs, [.session(task), .calendar])
        XCTAssertEqual(store.selection, .calendar)
        XCTAssertEqual([WindowItem.home, .calendar, .mail(nil), .notes(nil), .session(task)].map(\.isSingletonInWindow),
                       [true, true, false, false, false])
    }

    func testClosingAMailOrNoteTabKeepsItsUnsavedWork() {
        let note = WindowItem.notes("Plan.md"), task = WindowItem.session(UUID())
        let tabs: [WindowItem] = [task, .mail(first), .mail(second), note]
        XCTAssertEqual(WindowTabClosing(closing: [.mail(first)], tabs: tabs, pinned: [], shown: .mail(first)),
                       WindowTabClosing(putsMailAside: true), "closing the shown mail puts its draft aside")
        XCTAssertEqual(WindowTabClosing(closing: [.mail(first)], tabs: tabs, pinned: [], shown: task),
                       WindowTabClosing(), "another mail tab still holds the draft")
        XCTAssertEqual(WindowTabClosing(closing: [.mail(first), .mail(second), note], tabs: tabs, pinned: [], shown: task),
                       WindowTabClosing(putsMailAside: true, savesNotes: true))
        XCTAssertEqual(WindowTabClosing(closing: [note], tabs: tabs, pinned: [note], shown: note), WindowTabClosing(),
                       "a pinned tab does not close")
    }

    func testEachWindowKeepsItsOwnTabsAndHistory() {
        NewDesign.isOn = true
        let windows = SplitWindows(repository: InMemorySplitRepository())
        windows.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        let one = windows.claim(), two = windows.claim()
        XCTAssertFalse(one === two)
        XCTAssertTrue(one === windows.stores[0], "the first window keeps the saved tabs")

        one.activate(.mail(first))
        two.activate(.notes("Plan.md"))
        two.openInNewTab(.calendar)
        windows.use(two)
        XCTAssertEqual(one.tabs, [.mail(first)])
        XCTAssertEqual(one.selection.section, .mail)
        XCTAssertEqual(two.tabs, [.notes("Plan.md"), .calendar])
        XCTAssertTrue(windows.front === two)
        two.goBack()
        XCTAssertEqual(two.selection, .notes("Plan.md"))
        XCTAssertEqual(one.selection, .mail(first), "going back in one window leaves the other")

        windows.release(two)
        XCTAssertEqual(windows.stores.count, 1)
        XCTAssertTrue(windows.front === one)
        XCTAssertTrue(windows.claim() !== one, "a new window gets tabs of its own")
    }

    func testARenamedOrDeletedPlaceChangesEveryTabAndVisitShowingIt() {
        NewDesign.isOn = true
        let windows = SplitWindows(repository: InMemorySplitRepository())
        windows.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        let one = windows.claim(), two = windows.claim()
        let task = UUID()
        one.activate(.session(task))
        one.openInNewTab(.notes("Untitled.md"))
        one.openInNewTab(.bot("haru"))
        two.activate(.bot("haru"))
        two.openInNewTab(.notes("Untitled.md"))

        windows.replace(.notes("Untitled.md"), with: .notes("Login.md"))
        XCTAssertEqual(one.tabs, [.session(task), .notes("Login.md"), .bot("haru")])
        XCTAssertEqual(two.selection, .notes("Login.md"), "the shown tab follows the new name")
        windows.replace(.bot("haru"), with: nil)
        XCTAssertEqual(one.tabs, [.session(task), .notes("Login.md")], "a deleted bot leaves every window")
        XCTAssertEqual(two.tabs, [.notes("Login.md")])
        XCTAssertEqual(one.selection, .notes("Login.md"))
        one.goBack()
        XCTAssertEqual(one.selection, .session(task))
        one.goForward()
        XCTAssertEqual(one.selection, .notes("Login.md"), "history finds the note by its new name")
        windows.replace(.notes("Login.md"), with: .notes(nil))
        XCTAssertEqual(two.selection, .notes(nil), "a deleted note leaves its tab on the notes")
    }

    func testHistoryForgetsTasksThatAreGoneAndALateRelaunchCanGoBackToTheLastTab() {
        let repository = InMemorySplitRepository()
        let kept = UUID(), deleted = UUID()
        var clock = Date()
        do {
            let store = SplitStore(repository: repository, now: { clock }, crossesTabs: true)
            store.adopt(selection: nil, knownSessionIDs: [kept, deleted], isFinal: true)
            store.activate(.session(deleted))
            store.activate(.session(kept))
            store.persistNow()
        }
        let soon = SplitStore(repository: repository, now: { clock }, crossesTabs: true)
        soon.restore(knownSessionIDs: [kept], fallbackSessionID: nil)
        soon.goBack()
        XCTAssertEqual(soon.selection, .home, "a deleted task does not come back through Back")

        clock = clock.addingTimeInterval(SplitStore.relaunchWindow + 60)
        let later = SplitStore(repository: repository, now: { clock }, crossesTabs: true)
        later.restore(knownSessionIDs: [kept], fallbackSessionID: nil)
        XCTAssertEqual(later.selection, .home)
        later.goBack()
        XCTAssertEqual(later.selection, .session(kept), "Back returns to the tab shown before quitting")
    }

    func testASectionSwitchFromALoneTabNeitherShowsABarOfOneNorAddsTabs() {
        let store = readyStore()
        store.activate(.mail(first))
        store.showSection(.tasks, fallback: .home)
        XCTAssertEqual(store.selection, .home)
        XCTAssertEqual(store.tabs, [], "Home takes the place of the lone tab")
        store.showSection(.calendar, fallback: .calendar)
        store.showSection(.notes, fallback: .notes(nil))
        XCTAssertEqual(store.tabs, [.notes(nil)], "each section opens in the one tab")
        store.goBack()
        XCTAssertEqual(store.selection, .calendar)
    }

    func testTheOldDesignStartsOnHomeOverAPlaceItCannotShow() {
        let repository = InMemorySplitRepository()
        do {
            let store = readyStore(repository)
            store.activate(.session(UUID()))
            store.openInNewTab(.mail(first))
            store.persistNow()
        }
        let old = SplitStore(repository: repository, crossesTabs: false)
        old.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        XCTAssertEqual(old.selection, .home)
        XCTAssertFalse(old.tabs.contains(.mail(first)))
    }

    func testEveryWindowReportsItsOwnHome() {
        let repository = InMemorySplitRepository()
        let windows = SplitWindows(repository: repository)
        windows.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        let one = windows.stores[0]
        windows.reportsHome(in: one.id) { true }
        XCTAssertTrue(windows.isShowingHome(one.id))
        XCTAssertFalse(windows.isShowingHome(UUID()))
        windows.release(one)
        XCTAssertFalse(windows.isShowingHome(one.id), "a closed window stops reporting Home")
    }
}
