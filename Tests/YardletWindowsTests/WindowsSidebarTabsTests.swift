import Foundation
import XCTest
@testable import NativeHarnessClient

private struct FolderMailbox: MailAccountTransport {
    let listed: [MailFolder]

    func folders() async throws -> [MailFolder] { listed }
    func inbox(pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func list(_ folder: MailFolder, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func search(_ query: String, pageToken: String?) async throws -> MailPage { MailPage(threads: [], nextPageToken: nil) }
    func thread(_ threadID: String) async throws -> MailThread { throw MailFailure(kind: .unavailable, message: threadID) }
    func change(_ threadID: String, _ change: MailThreadChange) async throws {}
    func saveDraft(_ composition: MailComposition) async throws -> String { "draft" }
    func sendDraft(_ draftID: String) async throws -> MailSentDraft { throw MailFailure(kind: .unavailable, message: draftID) }
    func discardDraft(_ draftID: String) async throws {}
    func draftID(forMessage messageID: String) async throws -> String { messageID }
    func changeCursor() async throws -> String { "1" }
    func changes(since cursor: String) async throws -> MailChanges {
        MailChanges(cursor: "1", changed: false, arrivedThreadIDs: [])
    }
}

@MainActor
final class WindowsSidebarTabsTests: XCTestCase {
    private let account = MailAccount(id: UUID(), address: "dana@example.com", provider: .imap)
    private let projects = MailFolder(id: "Projects", name: "Projects", role: .label, unreadCount: nil)

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func defaults() throws -> UserDefaults {
        let name = "yardlet-sidebar-tabs-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func showTabs() {
        NewDesign.parts = [.sidebarTabs]
        NewDesign.isOn = true
    }

    private func mailbox() async -> MailboxCenter {
        let center = MailboxCenter(defaults: nil)
        center.setEnabled(true)
        center.setAccounts([(account, FolderMailbox(listed: [projects]))])
        await center.refresh()
        return center
    }

    private func settle(_ isDone: @MainActor () -> Bool) async {
        for _ in 0..<1000 where !isDone() { await Task.yield() }
    }

    func testNotesAreNotOfferedWithoutTheirPart() throws {
        let defaults = try defaults()
        defaults.set(true, forKey: SidebarTabVisibility.notesKey)
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail, .calendar])
        showTabs()
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail, .calendar])
        XCTAssertEqual(SidebarTabVisibility.hideableTabs, [.mail, .calendar])
        XCTAssertFalse(SidebarTabVisibility.isShown(.notes, in: defaults))
        XCTAssertEqual(SidebarTabVisibility.shownTab(.notes, in: defaults), .tasks)
        XCTAssertFalse(WindowPlacesOffered.shown(in: defaults).notes)
    }

    func testNotesAreTheFourthTabAndHideLikeTheOthers() throws {
        NewDesign.parts = [.sidebarTabs, .notes]
        NewDesign.isOn = true
        let defaults = try defaults()
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail, .calendar, .notes])
        XCTAssertEqual(SidebarTabVisibility.hideableTabs, [.mail, .calendar, .notes])
        XCTAssertEqual(Set(SidebarTab.offered.map(SidebarTabSigns.glyph)).count, 4)
        XCTAssertTrue(WindowPlacesOffered.shown(in: defaults).notes)
        SidebarTabVisibility.set(.notes, isShown: false, in: defaults)
        XCTAssertEqual(defaults.object(forKey: SidebarTabVisibility.notesKey) as? Bool, false)
        XCTAssertFalse(WindowPlacesOffered.shown(in: defaults).notes)
        SidebarTabVisibility.set(.notes, isShown: true, in: defaults)
        XCTAssertNil(defaults.object(forKey: SidebarTabVisibility.notesKey))
        XCTAssertEqual(SidebarNewAction.shown(in: .notes, canWriteMail: false), .note)
    }

    func testFourTabsLeaveTheChosenWordItsRoom() {
        XCTAssertEqual(SidebarTabRoom.side(besideWords: 118, wanted: 14), 14)
        XCTAssertEqual(SidebarTabRoom.side(besideWords: 58, wanted: 14), 7)
        XCTAssertEqual(SidebarTabRoom.side(besideWords: 0, wanted: 14), 6)
    }

    func testMailAndCalendarShowUntilTheyAreHiddenAndNothingIsReadBeforeATabIsOpened() throws {
        showTabs()
        let defaults = try defaults()
        XCTAssertEqual(WindowPlacesOffered.shown(in: defaults), WindowPlacesOffered(mail: true, calendar: true))
        XCTAssertFalse(MailboxPreference.isOn(in: defaults) || CalendarPreference.isOn(in: defaults))
        SidebarTabReading.noteOpened(.mail, in: defaults)
        XCTAssertTrue(MailboxPreference.isOn(in: defaults))
        XCTAssertFalse(CalendarPreference.isOn(in: defaults))
        SidebarTabVisibility.set(.mail, isShown: false, in: defaults)
        XCTAssertFalse(MailboxPreference.isOn(in: defaults))
        XCTAssertEqual(WindowPlacesOffered.shown(in: defaults), WindowPlacesOffered(mail: false, calendar: true))
    }

    func testATabThatWasOpenedAndIsShownAgainStaysOnWithoutTheTabs() throws {
        showTabs()
        let defaults = try defaults()
        SidebarTabReading.noteOpened(.mail, in: defaults)
        for tab in [SidebarTab.mail, .calendar] {
            SidebarTabVisibility.set(tab, isShown: false, in: defaults)
            SidebarTabVisibility.set(tab, isShown: true, in: defaults)
        }
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail, .calendar])
        XCTAssertEqual(defaults.object(forKey: MailboxPreference.key) as? Bool, true)
        XCTAssertNil(defaults.object(forKey: CalendarPreference.key))
    }

    func testTheSettingsShowAndHideATabWithoutStartingToRead() async throws {
        let defaults = try defaults(), context = YardletSettingsContext(defaults: defaults)
        XCTAssertEqual(YardletSetting.calendar.value(in: context), YardletSetting.off)
        showTabs()
        XCTAssertEqual(YardletSetting.calendar.value(in: context), YardletSetting.on)
        _ = await YardletSetting.calendar.set(YardletSetting.off, in: context)
        XCTAssertEqual(YardletSetting.calendar.value(in: context), YardletSetting.off)
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail])
        _ = await YardletSetting.calendar.set(YardletSetting.on, in: context)
        XCTAssertEqual(SidebarTabVisibility.shown(in: defaults), [.tasks, .mail, .calendar])
        XCTAssertFalse(CalendarPreference.isOn(in: defaults))
    }

    func testWithoutThePartTheSettingsStoreWhatTheyAlwaysDid() async throws {
        let defaults = try defaults(), context = YardletSettingsContext(defaults: defaults)
        _ = await YardletSetting.mailbox.set(YardletSetting.on, in: context)
        XCTAssertEqual(defaults.object(forKey: MailboxPreference.key) as? Bool, true)
        XCTAssertNil(SidebarTabSettings.tab(storedAt: MailboxPreference.key))
    }

    func testTheStripKnowsItsTabsTheChosenOneAndItsNeighbours() {
        let choices = SidebarTabChoices(shown: [.tasks, .mail, .calendar], current: .mail, marked: [.mail, .tasks])
        XCTAssertTrue(choices.isShown)
        XCTAssertEqual(choices.items.map(\.isSelected), [false, true, false])
        XCTAssertEqual(choices.items.map(\.isMarked), [true, false, false])
        XCTAssertEqual(choices.tab(from: .mail, by: 1), .calendar)
        XCTAssertEqual(choices.tab(from: .mail, by: -1), .tasks)
        XCTAssertNil(choices.tab(from: .tasks, by: -1))
        XCTAssertNil(choices.tab(from: .calendar, by: 1))
        XCTAssertNil(choices.tab(from: .notes, by: 1))
    }

    func testAHiddenTabIsNeverTheChosenOneAndTasksAloneNeedNoStrip() {
        let hidden = SidebarTabChoices(shown: [.tasks, .calendar], current: .mail)
        XCTAssertEqual(hidden.items.first(where: \.isSelected)?.tab, .tasks)
        XCTAssertFalse(SidebarTabChoices(shown: [.tasks], current: .tasks).isShown)
    }

    func testATabIsMarkedForUnreadMailAndTasksOnlyWhileTheyAreNotShown() {
        func marked(_ unseen: Bool, _ current: SidebarTab, _ asks: Bool) -> Set<SidebarTab> {
            SidebarTabChoices.marked(hasUnseenMail: unseen, current: current, tasksNeedAnswer: asks)
        }
        XCTAssertEqual(marked(true, .tasks, true), [.mail])
        XCTAssertEqual(marked(false, .calendar, true), [.tasks])
        XCTAssertEqual(marked(true, .calendar, true), [.mail, .tasks])
        XCTAssertEqual(marked(false, .mail, false), [])
    }

    func testAWindowFollowsTabsHiddenElsewhere() async throws {
        let defaults = try defaults(), shown = SidebarTabsShown(in: defaults)
        defer { shown.end() }
        shown.set(.calendar, isShown: false)
        XCTAssertEqual(shown.tabs, [.tasks, .mail])
        SidebarTabVisibility.show(.calendar, in: defaults)
        NotificationCenter.default.post(name: UserDefaults.didChangeNotification, object: defaults)
        await settle { shown.tabs.count == 3 }
        XCTAssertEqual(shown.tabs, [.tasks, .mail, .calendar])
    }

    func testTheMailTabOpensItsLastFolderOnceAndKeepsTheNextOne() async throws {
        let defaults = try defaults(), center = await mailbox(), window = MailWindowState()
        var memory = SidebarTabMemory()
        memory.mailFolder = SidebarTabMemory.MailFolder(accountID: account.id, folderID: projects.id)
        defaults.set(memory.data, forKey: SidebarTabMemory.key)
        let keeper = SidebarTabKeeper(mailbox: center, defaults: defaults)
        keeper.use(window)
        XCTAssertEqual(window.mailbox, .folder(accountID: account.id, folderID: projects.id))
        await settle { false }
        window.show(.allInboxes, in: center)
        keeper.end()
        XCTAssertNil(SidebarTabMemory.stored(in: defaults).mailFolder)
    }

    func testAMailOpenedFromANoticeDoesNotGoToTheKeptFolder() async throws {
        let defaults = try defaults(), center = MailboxCenter(defaults: nil), window = MailWindowState()
        var memory = SidebarTabMemory()
        memory.mailFolder = SidebarTabMemory.MailFolder(accountID: account.id, folderID: projects.id)
        defaults.set(memory.data, forKey: SidebarTabMemory.key)
        let keeper = SidebarTabKeeper(mailbox: center, defaults: defaults)
        keeper.use(window)
        keeper.leaveFolder()
        center.setEnabled(true)
        center.setAccounts([(account, FolderMailbox(listed: [projects]))])
        await center.refresh()
        await settle { false }
        XCTAssertEqual(window.mailbox, .allInboxes)
        keeper.end()
    }

    func testTheCalendarTabKeepsItsSpan() throws {
        let defaults = try defaults(), center = MailboxCenter(defaults: nil)
        let first = CalendarWindowState(), keeper = SidebarTabKeeper(mailbox: center, defaults: defaults)
        keeper.use(first)
        first.span = .day
        keeper.end()
        let second = CalendarWindowState(), next = SidebarTabKeeper(mailbox: center, defaults: defaults)
        next.use(second)
        XCTAssertEqual(second.span, .day)
        next.end()
    }

    func testThePlateFloatsOnlyWithThePart() {
        XCTAssertEqual(SidebarPlateLook.shown, .plain)
        XCTAssertEqual(SidebarPlateLook.plain.toolsHeight(inRow: 48, isInside: true), 48)
        XCTAssertEqual(SidebarPlateLook.plain.width(atPointer: 260), 260)
        XCTAssertEqual(SidebarPlateLook.plain.taken(byWidth: 240), 240)
        showTabs()
        let look = SidebarPlateLook.shown
        XCTAssertEqual([look.inset, look.radius], [8, 20])
        XCTAssertEqual(look.toolsHeight(inRow: 48, isInside: true), 40)
        XCTAssertEqual(look.toolsHeight(inRow: 48, isInside: false), 48)
        XCTAssertEqual(look.width(atPointer: 268), 260)
        XCTAssertEqual(look.taken(byWidth: 240), 248)
    }

    func testTheBellLeavesTheTitleBarOnlyWhenBothPartsShow() {
        NewDesign.isOn = true
        NewDesign.parts = [.sidebarTabs]
        XCTAssertTrue(SidebarTitlePlace().hasBell)
        NewDesign.parts = [.titleBar]
        XCTAssertTrue(SidebarTitlePlace().hasBell)
        NewDesign.parts = [.titleBar, .sidebarTabs]
        XCTAssertFalse(SidebarTitlePlace().hasBell)
    }

    func testEveryTabAndServiceHasASignAndTheChosenWordGetsTheRestOfTheTrack() {
        XCTAssertEqual(Set(SidebarTab.offered.map(SidebarTabSigns.glyph)).count, SidebarTab.offered.count)
        XCTAssertEqual(ConnectableService.offered(for: .mail).map(SidebarTabSigns.glyph),
                       [SidebarTabSigns.mail, SidebarTabSigns.mail, SidebarTabSigns.address])
        XCTAssertEqual(Set(ConnectableService.offered(for: .calendar).map(SidebarTabSigns.glyph)), [SidebarTabSigns.calendar])
        XCTAssertEqual(SidebarTabRoom.words(in: 226, others: 2, least: 30, icon: 20, side: 14), 118)
        XCTAssertEqual(SidebarTabRoom.words(in: 60, others: 2, least: 30, icon: 20, side: 14), 0)
    }
}
