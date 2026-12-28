import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class SplitWindowsTests: XCTestCase {
    private func temporaryFile() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "split-windows-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appending(path: "splits.json")
    }

    private func ready(_ repository: any SplitRepository, knowing tasks: Set<UUID> = []) -> SplitWindows {
        let windows = SplitWindows(repository: repository)
        windows.openSaved()
        windows.restore(knownSessionIDs: tasks, fallbackSessionID: nil)
        return windows
    }

    func testEachWindowShowsItsOwnTaskAndTheUsedOneIsInFront() {
        let windows = ready(InMemorySplitRepository()), first = windows.front
        var told: [(id: UUID?, isInFront: Bool)] = []
        windows.onFocusedSessionChange = { told.append(($0, $1)) }
        let a = UUID(), b = UUID(), c = UUID()
        first.activate(.session(a))
        let second = windows.open()
        XCTAssertTrue(windows.front === second)
        XCTAssertEqual(second.selection, .home)
        second.activate(.session(b))
        XCTAssertEqual(first.selection, .session(a))
        XCTAssertEqual(windows.onScreenSessionIDs, [a, b])

        first.activate(.session(c))
        XCTAssertEqual(told.map(\.id), [a, nil, b, c])
        XCTAssertEqual(told.map(\.isInFront), [true, true, true, false])
        windows.use(first)
        XCTAssertEqual(told.last?.id, c)
        XCTAssertEqual(told.last?.isInFront, true)
    }

    func testClosingAWindowLeavesTheOthersAndBringsTheOneUsedBefore() {
        let windows = ready(InMemorySplitRepository()), first = windows.front
        let second = windows.open(), third = windows.open()
        windows.use(first)
        windows.use(third)
        XCTAssertEqual([first, second, third].map { windows.number(of: $0) }, [1, 2, 3])
        windows.close(third)
        XCTAssertTrue(windows.front === first)
        XCTAssertFalse(windows.isOpen(third))
        windows.close(second)
        windows.close(first)
        XCTAssertTrue(windows.isOpen(first), "The last window stays")
        XCTAssertEqual(windows.stores.count, 1)
    }

    func testATaskOpensInTheWindowThatShowsIt() {
        let windows = ready(InMemorySplitRepository()), first = windows.front, a = UUID(), b = UUID()
        first.activate(.session(a))
        let second = windows.open()
        windows.useWindow(showing: b)
        XCTAssertTrue(windows.front === second, "A task that no window shows opens in the front one")
        windows.useWindow(showing: a)
        XCTAssertTrue(windows.front === first)
    }

    func testATaskStartedInAWindowThatIsNoLongerInFrontOpensThere() {
        let windows = ready(InMemorySplitRepository()), first = windows.front, new = UUID()
        XCTAssertFalse(windows.takes(new, startedIn: nil))
        XCTAssertFalse(windows.takes(new, startedIn: first.id), "The front window follows the selection")
        let second = windows.open()
        XCTAssertTrue(windows.takes(new, startedIn: first.id))
        XCTAssertEqual(first.focusedSessionID, new)
        XCTAssertNil(second.focusedSessionID)
        windows.close(second)
        XCTAssertTrue(windows.takes(UUID(), startedIn: second.id), "A closed window's task opens nowhere")
        XCTAssertEqual(first.focusedSessionID, new)
    }

    func testWhatWasAskedForOpensInItsWindowAndPullsNothingAway() {
        let windows = ready(InMemorySplitRepository()), first = windows.front, task = UUID(), fork = UUID()
        first.activate(.session(task))
        XCTAssertFalse(windows.takes(fork, askedIn: windows.askedPlace), "The front window follows the selection")
        let asked = windows.askedPlace, second = windows.open()
        second.activate(.session(task))
        XCTAssertTrue(windows.takes(fork, askedIn: asked))
        XCTAssertEqual(first.focusedSessionID, fork)
        XCTAssertEqual(second.focusedSessionID, task, "The same task in another window stays")

        let other = UUID()
        XCTAssertFalse(windows.stillShows(asked))
        XCTAssertTrue(windows.takes(other, askedIn: asked), "The window shows something else by now")
        XCTAssertEqual(first.focusedSessionID, fork)

        let late = windows.askedPlace
        windows.close(second)
        XCTAssertTrue(windows.takes(other, askedIn: late), "A closed window's request opens nowhere")
        XCTAssertEqual(first.focusedSessionID, fork)
    }

    func testAPageWithoutATaskIsNotTakenForAnother() {
        let windows = ready(InMemorySplitRepository()), first = windows.front
        let home = windows.askedPlace
        XCTAssertTrue(windows.stillShows(home))
        first.activate(.remoteTask(RemoteTaskRef(hostID: "studio", taskID: UUID())))
        XCTAssertFalse(windows.stillShows(home))
        XCTAssertTrue(windows.takes(UUID(), askedIn: home))
        XCTAssertNil(first.focusedSessionID)
    }

    func testOpenWindowsComeBackWithTheirTabs() {
        let file = temporaryFile(), a = UUID(), b = UUID(), c = UUID()
        let windows = ready(FileSplitRepository(fileURL: file)), first = windows.front
        first.activate(.session(a))
        let second = windows.open()
        second.activate(.session(b))
        let third = windows.open()
        third.activate(.session(c))
        windows.persistNow()

        let restored = ready(FileSplitRepository(fileURL: file), knowing: [a, b, c])
        XCTAssertEqual(restored.stores.map(\.selection), [.session(a), .session(b), .session(c)])
        XCTAssertTrue(restored.front === restored.stores[0])

        restored.close(restored.stores[1])
        restored.persistNow()
        let after = ready(FileSplitRepository(fileURL: file), knowing: [a, b, c])
        XCTAssertEqual(after.stores.map(\.selection), [.session(a), .session(c)])
        after.close(after.stores[0])
        XCTAssertEqual(ready(FileSplitRepository(fileURL: file), knowing: [a, b, c]).stores.map(\.selection), [.session(c)])
    }

    func testANewWindowDoesNotTakeWhatAnEarlierOneLeft() {
        let file = temporaryFile(), a = UUID()
        let saved = SplitStore(repository: FileSplitRepository(fileURL: file).window(2))
        saved.activate(.session(a))
        saved.persistNow()
        let windows = SplitWindows(repository: FileSplitRepository(fileURL: file))
        windows.restore(knownSessionIDs: [a], fallbackSessionID: nil)
        XCTAssertEqual(windows.open().tabs, [])
    }

    func testRemovedTasksLeaveEveryWindow() {
        let windows = ready(InMemorySplitRepository()), first = windows.front, a = UUID()
        first.activate(.session(a))
        let second = windows.open()
        second.activate(.session(a))
        windows.removeSession(a)
        XCTAssertEqual(windows.stores.flatMap(\.tabs), [])
        XCTAssertFalse(first.shows(a) || second.shows(a))
    }

    func testOnlyWindowsThatShowTasksCountAsSeen() {
        let windows = ready(InMemorySplitRepository()), first = windows.front, second = windows.open()
        XCTAssertTrue(windows.shown(in: []).isEmpty)
        XCTAssertEqual(windows.shown(in: [first.id]).map(\.id), [first.id])
        XCTAssertEqual(windows.shown(in: [first.id, second.id]).map(\.id), [first.id, second.id])
        XCTAssertEqual(windows.shown(in: [UUID()]).map(\.id), [second.id], "A window without tabs of its own shows the front one's")
    }
}
