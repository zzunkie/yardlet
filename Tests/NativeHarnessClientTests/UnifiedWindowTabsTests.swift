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
            mail: { $0 == self.first ? "Quarterly numbers" : nil }, calendar: "December 2026"))
        XCTAssertEqual(read.map(\.title), ["Quarterly numbers", "December 2026"])
        XCTAssertEqual(read.map(\.kind), [.mail, .calendar])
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
}
