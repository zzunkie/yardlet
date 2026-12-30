import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsMoreWindowsTests: XCTestCase {
    private func temporaryFile() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "more-windows-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder.appending(path: "splits.json")
    }

    private func ready(_ repository: any SplitRepository, knowing tasks: Set<UUID> = []) -> SplitWindows {
        let windows = SplitWindows(repository: repository)
        windows.openSaved()
        windows.restore(knownSessionIDs: tasks, fallbackSessionID: nil)
        return windows
    }

    func testATaskThatLeftAnotherComputerLeavesItsTabAndItsSplit() {
        let splits = SplitStore(), here = UUID()
        splits.adopt(selection: nil, knownSessionIDs: [here], isFinal: true)
        let gone = RemoteTaskRef(hostID: "studio", taskID: UUID()), kept = RemoteTaskRef(hostID: "studio", taskID: UUID())
        splits.activate(.session(here))
        splits.openInNewTab(.remoteTask(gone))
        splits.openInNewTab(.remoteTask(kept))
        splits.selectTab(.remoteTask(gone))
        splits.removeRemoteTask(gone)
        XCTAssertEqual(splits.tabs, [.session(here), .remoteTask(kept)])
        XCTAssertEqual(splits.selection, .remoteTask(kept), "the tab beside it is shown")

        splits.openInNewTab(.remoteTask(gone))
        XCTAssertEqual(splits.selection, .remoteTask(gone), "a task that came back opens again")
        splits.closeTab()
        splits.removeRemoteTask(gone)
        XCTAssertFalse(splits.canReopenClosedTab)

        splits.selectTab(.session(here))
        XCTAssertTrue(splits.openRemoteInSplitView(gone))
        splits.removeRemoteTask(gone)
        XCTAssertTrue(splits.splits.isEmpty)
        XCTAssertEqual(splits.selection, .session(here))
        splits.removeRemoteTask(kept)
        XCTAssertEqual(splits.tabs, [.session(here)])
        XCTAssertEqual(splits.selection, .session(here), "the shown task stays")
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
        XCTAssertEqual(windows.seenSessionIDs, [a, b])
        windows.isSeen = { $0 == second.id }
        XCTAssertEqual(windows.seenSessionIDs, [b], "A task in a window nobody sees isn't kept")
        XCTAssertEqual(windows.onScreenSessionIDs, [a, b])

        first.activate(.session(c))
        XCTAssertEqual(told.map(\.id), [a, nil, b, c])
        XCTAssertEqual(told.map(\.isInFront), [true, true, true, false])
        windows.use(first)
        XCTAssertEqual(told.last?.id, c)
        XCTAssertEqual(told.last?.isInFront, true)
    }

    func testHomeInAnyWindowAndABrowserInAWindowOfItsOwnAreInUse() {
        let windows = ready(InMemorySplitRepository()), first = windows.front.id
        let second = windows.open().id
        XCTAssertFalse(windows.showsHomeAnywhere)
        windows.showsHome = { $0 == first }
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(windows.showsHomeAnywhere, "Home in a window behind counts too")

        let workspaces = TaskWorkspaceStore(), task = UUID()
        workspaces.state(for: UUID()).isBrowserPoppedOut = false
        XCTAssertTrue(workspaces.poppedOutBrowserIDs.isEmpty)
        workspaces.state(for: task).isBrowserPoppedOut = true
        XCTAssertEqual(workspaces.poppedOutBrowserIDs, [task])
        workspaces.state(for: task).isBrowserPoppedOut = false
        XCTAssertTrue(workspaces.poppedOutBrowserIDs.isEmpty)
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

        XCTAssertEqual(windows.place(in: asked.windowID).windowID, asked.windowID)
        XCTAssertEqual(windows.place(in: UUID()), windows.askedPlace)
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

    func testOnePictureIsOpenInEachWindow() throws {
        var places = DialogPlaces()
        let first = try XCTUnwrap(places.take(.picture, in: 1))
        XCTAssertNil(places.take(.picture, in: 1))
        XCTAssertNotNil(places.take(.markup, in: 1))
        XCTAssertNotNil(places.take(.picture, in: 2), "Another window opens its own")
        places.leave(first)
        XCTAssertNotNil(places.take(.picture, in: 1))
    }

    func testAClosedWindowKeepsNoPictureFromOpening() throws {
        var places = DialogPlaces()
        let old = try XCTUnwrap(places.take(.picture, in: 1))
        XCTAssertNotNil(places.take(.picture, in: 2))
        places.forget(1)
        XCTAssertNotNil(places.take(.picture, in: 1), "A new window may get the closed one's number")
        places.leave(old)
        XCTAssertNil(places.take(.picture, in: 1), "The closed window's picture ends late and leaves the new one alone")
        XCTAssertNil(places.take(.picture, in: 2))
    }

    func testAQuestionWithOnlyATitleGivesWayToQuit() {
        XCTAssertTrue(WindowDialogs.isQuestion(nil))
        XCTAssertTrue(WindowDialogs.isQuestion("Unsaved words go."))
        XCTAssertFalse(WindowDialogs.isQuestion(1))
    }

    func testARequestIsAskedOnceInAllWindows() {
        var review = AskedOnce<UUID>(), archive = AskedOnce(after: 0)
        let request = UUID()
        XCTAssertTrue(review.takes(request))
        XCTAssertFalse(review.takes(request), "A window opened later doesn't ask again")
        XCTAssertTrue(review.takes(UUID()))
        XCTAssertFalse(archive.takes(0))
        XCTAssertTrue(archive.takes(1))
        XCTAssertFalse(archive.takes(1))
    }

    func testFoldsOfAllWindowsAreKeptTogether() throws {
        let name = "more-windows-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let folds = SidebarFolds(defaults: defaults)
        folds.projects.collapse("folder:/a")
        folds.setHost("host:one", isCollapsed: true)
        folds.projects.collapse("folder:/b")
        folds.setHost("host:two", isCollapsed: true)
        folds.setHost("host:one", isCollapsed: false)
        XCTAssertTrue(folds.projects(of: "one") === folds.projects(of: "one"))
        let next = SidebarFolds(defaults: defaults)
        XCTAssertEqual(next.projects.collapsedKeys, ["folder:/a", "folder:/b"])
        XCTAssertEqual(next.hosts, ["host:one": false, "host:two": true])
        next.keepHosts(["host:two"])
        XCTAssertEqual(SidebarFolds(defaults: defaults).hosts, ["host:two": true])
    }

    func testFoldedProjectsOfAPairedComputerAreKeptUntilItIsUnpaired() throws {
        let name = "host-folds-\(UUID().uuidString)", defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
        let folds = SidebarFolds(defaults: defaults)
        folds.projects(of: "one").collapse("folder:/a")
        folds.projects(of: "two").collapse("folder:/a")
        folds.projects(of: "two").collapse("folder:/b")
        folds.keepProjects(of: ["one"])
        XCTAssertEqual(folds.projects(of: "two").collapsedKeys, ["folder:/a", "folder:/b"])
        let next = SidebarFolds(defaults: defaults)
        XCTAssertEqual(next.projects.collapsedKeys, [])
        XCTAssertEqual(next.projects(of: "one").collapsedKeys, ["folder:/a"])
        next.projects(of: "two").expand("folder:/a")
        next.keepHosts([DesktopHostID.local.disclosureKey, DesktopHostID.remote("two").disclosureKey])
        let last = SidebarFolds(defaults: defaults)
        XCTAssertEqual(last.projects(of: "one").collapsedKeys, [])
        XCTAssertEqual(last.projects(of: "two").collapsedKeys, ["folder:/b"])
    }

    func testATaskInASidePanelTabIsShownBesideItsOwner() {
        let workspace = TaskWorkspaceState(), beside = UUID(), other = UUID()
        XCTAssertFalse(workspace.showsBeside(beside))
        workspace.setPanels(.init(trailingSurfaceID: TaskSurfaceNavigationProjection.taskTabID(beside)))
        XCTAssertTrue(workspace.showsBeside(beside))
        XCTAssertFalse(workspace.showsBeside(other))
        workspace.sideChatSessionID = other
        XCTAssertFalse(workspace.showsBeside(other))
        workspace.setPanels(.init(trailingSurfaceID: "sideChat"))
        XCTAssertTrue(workspace.showsBeside(other))
        XCTAssertFalse(workspace.showsBeside(beside))
        workspace.setPanels(.init(trailingTabs: ["sideChat"]))
        XCTAssertFalse(workspace.showsBeside(other))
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

    func testEachWindowKeepsItsOwnPlace() throws {
        let suite = "WindowsMoreWindowsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(DesktopWindowPlacement.mainWindowKey(number: 1), DesktopWindowPlacement.mainWindowKey)
        let key = DesktopWindowPlacement.mainWindowKey(number: 2)
        XCTAssertNotEqual(key, DesktopWindowPlacement.mainWindowKey)
        let first = DesktopWindowPlacement(frame: .init(x: 100, y: 80, width: 1200, height: 800), isMaximized: true)
        first.beside(32).save(key, in: defaults)
        XCTAssertEqual(DesktopWindowPlacement.saved(key, in: defaults),
                       DesktopWindowPlacement(frame: .init(x: 132, y: 112, width: 1200, height: 800), isMaximized: false))
        XCTAssertNil(DesktopWindowPlacement.saved(DesktopWindowPlacement.mainWindowKey, in: defaults))
        DesktopWindowPlacement.forget(key, in: defaults)
        XCTAssertNil(DesktopWindowPlacement.saved(key, in: defaults))
    }

    func testAPlaceKeptInPointsIsTurnedIntoPixelsOnce() throws {
        let suite = "WindowsMoreWindowsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Data(#"{"frame":{"x":100,"y":-20,"width":1200,"height":801},"isMaximized":true}"#.utf8), forKey: "Older")
        let older = try XCTUnwrap(DesktopWindowPlacement.saved("Older", in: defaults))
        let turned = older.inPixels(scale: 1.5)
        XCTAssertEqual(turned.frame, .init(x: 150, y: -30, width: 1800, height: 1202))
        XCTAssertTrue(turned.isMaximized)
        turned.save("Newer", in: defaults)
        XCTAssertEqual(DesktopWindowPlacement.saved("Newer", in: defaults)?.inPixels(scale: 1.5), turned)
        XCTAssertEqual(turned.beside(48).inPixels(scale: 1.5).frame, .init(x: 198, y: 18, width: 1800, height: 1202))
        XCTAssertEqual(older.inPixels(scale: 1).frame, older.frame)
    }

    func testAPairedComputersWindowKeepsItsSizeOnAScreenOfAnotherScale() {
        let left = DesktopWindowPlacement(frame: .init(x: 150, y: -30, width: 1500, height: 1020), isMaximized: true,
                                          countsPixels: true)
        let kept = left.inPoints(scale: 1.5)
        XCTAssertEqual(kept.inPixels(scale: 1).frame, .init(x: 100, y: -20, width: 1000, height: 680))
        XCTAssertEqual(kept.inPixels(scale: 1.5), left)
        XCTAssertEqual(kept.inPoints(scale: 2), kept)
    }

    func testAWindowWhoseScreenIsGoneKeepsItsSizeOnAScreenOfAnotherScale() {
        let kept = DesktopWindowPlacement(frame: .init(x: 4000, y: 20, width: 1500, height: 951), isMaximized: true,
                                          countsPixels: true, scale: 1)
        let larger = kept.resized(for: 1.5)
        XCTAssertEqual(larger.frame, .init(x: 4000, y: 20, width: 2250, height: 1427))
        XCTAssertTrue(larger.isMaximized)
        XCTAssertEqual(larger.resized(for: 1).frame, kept.frame)
        XCTAssertEqual(kept.resized(for: 1), kept)
        XCTAssertEqual(kept.beside(32).scale, 1)
        let older = DesktopWindowPlacement(frame: kept.frame, isMaximized: false, countsPixels: true)
        XCTAssertEqual(older.resized(for: 1.5), older)
    }

    func testNewWindowHasItsOwnKey() {
        XCTAssertTrue(WindowsShortcut.all.contains(.newWindow))
        XCTAssertEqual(WindowsShortcutTable.standard.displayText(for: .newWindow), "Ctrl+Shift+N")
        XCTAssertEqual(WindowsShortcutTable.standard.commands(for: .letter("N", shift: true), in: .window), [.newWindow])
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

    func testThePlaceOfARemovedTaskIsNewOnlyWhenItWasShown() {
        let windows = ready(InMemorySplitRepository()), front = windows.front, a = UUID(), b = UUID(), c = UUID()
        for id in [a, b, c] { front.openInNewTab(.session(id)) }
        front.activate(.session(b))
        windows.removeSession(a)
        XCTAssertNil(front.shownTaskRemovedAt)
        windows.removeSession(b)
        XCTAssertEqual(front.focusedSessionID, c)
        XCTAssertFalse(NewPlace(appeared: front.shownTaskRemovedAt).takes(within: .seconds(60)))
    }

    func testOnlyWindowsThatShowTasksCountAsSeen() {
        let windows = ready(InMemorySplitRepository()), first = windows.front, second = windows.open()
        XCTAssertTrue(windows.shown(in: []).isEmpty)
        XCTAssertEqual(windows.shown(in: [first.id]).map(\.id), [first.id])
        XCTAssertEqual(windows.shown(in: [first.id, second.id]).map(\.id), [first.id, second.id])
        XCTAssertEqual(windows.shown(in: [UUID()]).map(\.id), [second.id], "A window without tabs of its own shows the front one's")
    }

    func testAtTheStartTheFirstWindowComesAloneAndTheOthersKeepTheirOrder() {
        XCTAssertEqual(StartingWindows([1]).atOnce, [1])
        XCTAssertTrue(StartingWindows([1]).later.isEmpty, "one window opens as ever")
        for maximized in [[], [1], [2], [3], [2, 4]] as [Set<Int>] {
            var starting = StartingWindows([1, 2, 3, 4], opensMaximized: maximized.contains)
            XCTAssertEqual(starting.atOnce.last, 1, "the first window comes last of those at once and is in front")
            XCTAssertEqual(Set(starting.atOnce), maximized.union([1]))
            var open = starting.atOnce, stacked = Array(starting.atOnce.reversed())
            while let next = starting.later.first {
                XCTAssertTrue(starting.take(next))
                let above = StartingWindows<Int>.above(next, among: open)
                stacked.insert(next, at: (stacked.firstIndex { $0 == above } ?? -1) + 1)
                open.insert(next, at: StartingWindows<Int>.place(of: next, among: open))
            }
            XCTAssertEqual(open, [4, 3, 2, 1])
            XCTAssertEqual(stacked, [1, 2, 3, 4], "each window stands behind the one before it")
        }
    }

    func testAWindowAskedForOpensOnceAndNoneAfterQuitting() {
        var starting = StartingWindows([1, 2, 3])
        XCTAssertFalse(starting.take(1))
        XCTAssertTrue(starting.take(3), "a notification asks for a task of the third window")
        XCTAssertFalse(starting.take(3))
        XCTAssertEqual(starting.later, [2])
        starting.stop()
        XCTAssertFalse(starting.take(2))
    }
}
