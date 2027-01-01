import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsNotePlacesTests: XCTestCase {
    private var folder = URL(filePath: "")
    private var defaults = UserDefaults()
    private var suite = ""

    override func setUp() async throws {
        suite = "WindowsNotePlacesTests-" + UUID().uuidString
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        folder = FileManager.default.temporaryDirectory.appending(path: suite, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NoteFolder.remember(folder, in: defaults)
        NewDesign.parts = [.windowPlaces, .sidebarTabs, .notes]
        NewDesign.isOn = true
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: folder)
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func write(_ names: String...) throws {
        for name in names { try write(name, to: name) }
    }

    private func write(_ text: String, to name: String) throws {
        try text.write(to: folder.appending(path: name + ".md"), atomically: true, encoding: .utf8)
    }

    private struct Window {
        let splits: SplitStore
        let book: NoteBook
        let sync: WindowNoteSync
    }

    private func windows(_ repository: any SplitRepository = InMemorySplitRepository()) -> SplitWindows {
        let windows = SplitWindows(repository: repository)
        windows.restore(knownSessionIDs: [], fallbackSessionID: nil)
        return windows
    }

    private func window(_ splits: SplitStore, in windows: SplitWindows, others: [NoteBook] = []) -> Window {
        let book = NoteBook(defaults: defaults)
        book.saveDelay = .seconds(60)
        book.trash = { try FileManager.default.removeItem(at: $0) }
        let sync = WindowNoteSync(splits, in: windows, others: { others }, onFollow: {})
        sync.use(book)
        return Window(splits: splits, book: book, sync: sync)
    }

    private func settle(_ isDone: @MainActor () -> Bool) async {
        for _ in 0..<1000 where !isDone() { await Task.yield() }
    }

    func testAPlaceFollowsTheNoteThatIsOpened() {
        let place = WindowItem.notes("A.md")
        XCTAssertEqual(WindowNotePlace.item(for: "B.md", shown: place, moved: nil), .notes("B.md"))
        XCTAssertNil(WindowNotePlace.item(for: "B.md", shown: place, moved: NoteMove(from: "A.md", to: "B.md")))
        XCTAssertNil(WindowNotePlace.item(for: nil, shown: place, moved: nil))
        XCTAssertNil(WindowNotePlace.item(for: "B.md", shown: .calendar, moved: nil))
        XCTAssertTrue(WindowNotePlace.staysOpen(from: .notes(nil), to: place))
        XCTAssertFalse(WindowNotePlace.staysOpen(from: .calendar, to: place))
    }

    func testOnlyTheLastNotesTabLeavesAll() {
        let first = WindowItem.notes("A.md"), second = WindowItem.notes("B.md"), tabs = [first, .calendar, second]
        func leaves(_ items: [WindowItem], pinned: Set<WindowItem> = []) -> Bool {
            WindowNotePlace.leavesAll(closing: items, tabs: tabs, pinned: pinned)
        }
        XCTAssertFalse(leaves([first]))
        XCTAssertTrue(leaves([first, second]))
        XCTAssertFalse(leaves([first, second], pinned: [second]))
        XCTAssertFalse(leaves([.calendar]))
        XCTAssertFalse(leaves([.notes("C.md")]))
    }

    func testARenamedNoteKeepsItsTabInEveryWindowAndCanBeClosedUnderItsNewName() throws {
        try write("Plan")
        let windows = windows(), first = window(windows.front, in: windows), other = windows.open()
        first.splits.activate(.notes("Plan.md"))
        other.activate(.notes("Plan.md"))
        first.sync.show()
        XCTAssertEqual(first.book.selection, "Plan.md")
        first.book.edit("Budget\n")
        XCTAssertEqual(first.sync.saved(.notes("Plan.md")), .notes("Budget.md"))
        XCTAssertEqual(first.splits.tabs, [.notes("Budget.md")])
        XCTAssertEqual(other.tabs, [.notes("Budget.md")])
        XCTAssertEqual(first.sync.saved(.calendar), .calendar)
    }

    func testARemovedNoteLeavesAnEmptyPlace() async throws {
        try write("Plan", "Other")
        let windows = windows(), window = window(windows.front, in: windows)
        window.splits.activate(.notes("Plan.md"))
        window.sync.show()
        window.book.moveToTrash("Plan.md")
        await settle { window.splits.selection == .notes(nil) }
        XCTAssertEqual(window.splits.tabs, [.notes(nil)])
        window.sync.show()
        XCTAssertNil(window.book.selection)
    }

    func testAfterARestartANoteComesBackAndOneThatIsGoneGivesUpItsPlace() throws {
        try write("Plan")
        let repository = InMemorySplitRepository(), before = windows(repository)
        before.front.activate(.notes("Plan.md"))
        before.front.openInNewTab(.notes("Gone.md"))
        before.persistNow()
        let after = windows(repository), window = window(after.front, in: after)
        XCTAssertEqual(window.splits.selection, .notes("Gone.md"))
        window.sync.show()
        XCTAssertEqual(window.splits.selection, .notes(nil))
        XCTAssertNil(window.book.failure)
        window.splits.selectTab(.notes("Plan.md"))
        window.sync.show()
        XCTAssertEqual(window.book.selection, "Plan.md")
    }

    func testNewMakesANoteAndShowsItInTheSameTab() throws {
        try write("Plan")
        let windows = windows(), window = window(windows.front, in: windows)
        window.splits.activate(.notes("Plan.md"))
        window.sync.show()
        window.sync.take { window.book.create() }
        let made = try XCTUnwrap(window.book.selection)
        XCTAssertNotEqual(made, "Plan.md")
        XCTAssertEqual(window.splits.tabs, [.notes(made)])
        window.splits.goBack()
        window.sync.show()
        XCTAssertEqual(window.book.selection, "Plan.md")
    }

    func testEditsInConflictOutliveAnEmptyPlace() throws {
        try write("Plan", "Other")
        let windows = windows(), window = window(windows.front, in: windows)
        window.splits.activate(.notes(nil))
        window.splits.activate(.notes("Plan.md"))
        window.sync.show()
        window.book.edit("Plan\nmine")
        try write("Plan\ntheirs", to: "Plan")
        window.splits.goBack()
        XCTAssertEqual(window.splits.selection, .notes(nil))
        window.sync.show()
        XCTAssertNil(window.book.selection)
        XCTAssertEqual(window.book.unsavedTitles, ["Plan"])
        window.splits.goForward()
        window.sync.show()
        XCTAssertEqual(window.book.text, "Plan\nmine")
        XCTAssertEqual(window.book.conflict, .changed)
    }

    func testAnotherFolderEmptiesTheShownPlace() async throws {
        try write("Plan")
        let windows = windows(), window = window(windows.front, in: windows)
        window.splits.activate(.notes("Plan.md"))
        window.sync.show()
        window.book.close()
        await settle { window.splits.selection == .notes(nil) }
        XCTAssertEqual(window.splits.selection, .notes(nil))
    }

    func testAnotherWindowFollowsARenameAlsoWhenItLookedFirst() throws {
        try write("Plan")
        let windows = windows(), front = windows.front, second = window(windows.open(), in: windows)
        let first = window(front, in: windows, others: [second.book])
        for each in [first, second] {
            each.splits.activate(.notes("Plan.md"))
            each.sync.show()
        }
        first.book.edit("Budget")
        first.book.flush()
        second.book.check()
        XCTAssertEqual(second.book.conflict, .missing)
        first.sync.save()
        XCTAssertNil(second.book.conflict)
        XCTAssertEqual(second.book.selection, "Budget.md")
        XCTAssertEqual(second.book.text, "Budget")
        XCTAssertEqual(second.splits.selection, .notes("Budget.md"))
        XCTAssertEqual(second.book.notes.count, 1)
    }

    func testAnotherWindowsEditsStayWithTheRenamedNote() throws {
        try write("Plan")
        let windows = windows(), front = windows.front, second = window(windows.open(), in: windows)
        let first = window(front, in: windows, others: [second.book])
        first.splits.activate(.notes("Plan.md"))
        first.sync.show()
        second.book.open("Plan.md")
        second.book.edit("Plan\nmine")
        first.book.edit("Budget")
        first.sync.save()
        XCTAssertEqual(second.book.selection, "Budget.md")
        XCTAssertEqual(second.book.text, "Plan\nmine")
        XCTAssertEqual(second.book.conflict, .changed)
        XCTAssertEqual(second.book.unsavedTitles, ["Plan"])
    }

    func testWordsKeptAtTheEndOfTheSessionTakeTheShownPlace() throws {
        try write("Plan")
        let windows = windows(), window = window(windows.front, in: windows)
        window.splits.activate(.notes("Plan.md"))
        window.sync.show()
        window.book.edit("Plan\nmine")
        try write("Plan\ntheirs", to: "Plan")
        window.sync.save()
        var written: Set<String> = []
        XCTAssertEqual(window.sync.rescue(skipping: &written), 1)
        let kept = try XCTUnwrap(window.book.selection)
        XCTAssertNotEqual(kept, "Plan.md")
        XCTAssertEqual(window.splits.tabs, [.notes(kept)])
    }

    func testTheSettingsSearchFindsTheNotesFolderOnlyWhereItsRowIs() {
        func finds(_ places: Set<String>) -> Bool {
            WindowsSettingsSearch.items(sections: [.general], places: places, context: YardletSettingsContext(defaults: defaults))
                .contains { $0.destination.anchor == WindowsSettingsSearch.notesFolder }
        }
        XCTAssertTrue(finds([WindowsSettingsSearch.notesFolder]))
        XCTAssertFalse(finds([]))
    }
}
