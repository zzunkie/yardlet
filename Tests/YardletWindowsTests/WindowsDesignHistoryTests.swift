import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignHistoryTests: XCTestCase {
    private let a = WindowItem.session(UUID()), b = WindowItem.session(UUID()), c = WindowItem.session(UUID())

    private func window(crossesTabs: Bool = true) -> SplitStore {
        let store = SplitStore(crossesTabs: crossesTabs)
        store.adopt(selection: nil, knownSessionIDs: Set([a, b, c].compactMap { item in
            if case let .session(id) = item { id } else { nil }
        }), isFinal: true)
        return store
    }

    func testBackAndForwardGoThroughTheTabsInTheOrderTheyWereSeen() {
        let store = window()
        XCTAssertFalse(store.canGoBack)
        store.activate(a)
        store.openInNewTab(b)
        store.selectTab(a)
        store.goBack()
        XCTAssertEqual(store.selection, b)
        store.goBack()
        XCTAssertEqual(store.selection, a)
        XCTAssertEqual(store.tabs, [a, b])
        store.goForward()
        store.goForward()
        XCTAssertEqual(store.selection, a)
        XCTAssertFalse(store.canGoForward)
    }

    func testAClosedTabIsSkippedInBothDirections() {
        let store = window()
        store.activate(a)
        store.openInNewTab(b)
        store.openInNewTab(c)
        store.closeTab(b)
        store.goBack()
        XCTAssertEqual(store.selection, a)
        store.goForward()
        XCTAssertEqual(store.selection, c)
        XCTAssertEqual(store.tabs, [a, c])
    }

    func testATaskWhoseTabWasClosedIsFoundInTheTabThatShowsItNow() {
        let store = window()
        store.activate(a)
        store.openInNewTab(b)
        store.activate(c)
        store.closeTab(a)
        store.openInNewTab(a)
        store.goBack()
        XCTAssertEqual(store.selection, c)
        store.goBack()
        XCTAssertEqual(store.selection, b)
        store.goBack()
        XCTAssertEqual(store.selection, a)
        XCTAssertEqual(store.tabs, [b, a])
    }

    func testANewVisitDropsWhatLayAhead() {
        let store = window()
        store.activate(a)
        store.activate(b)
        store.goBack()
        XCTAssertTrue(store.canGoForward)
        store.activate(c)
        XCTAssertFalse(store.canGoForward)
    }

    func testBackReturnsFromTheNewTaskPageToTheTaskBefore() {
        let store = window()
        store.activate(a)
        store.showNewTask()
        store.goBack()
        XCTAssertEqual(store.selection, a)
        store.goForward()
        XCTAssertEqual(store.selection, .home)
    }

    func testWithoutTheNewDesignATabKeepsItsOwnHistory() {
        let store = window(crossesTabs: false)
        store.activate(a)
        store.openInNewTab(b)
        XCTAssertFalse(store.canGoBack)
        store.activate(c)
        store.goBack()
        XCTAssertEqual(store.selection, b)
        XCTAssertFalse(store.canGoBack)
    }

    func testALongHistoryForgetsItsOldestPlacesFirst() {
        var history = WindowVisitHistory(limit: 2)
        let places = [a, b, c, .home].map { WindowVisit(tab: nil, item: $0) }
        for (old, new) in zip(places, places.dropFirst()) { history.noteVisit(from: old, to: new) }
        XCTAssertEqual(history.step(forward: false, from: places[3]) { _ in true }, places[2])
        XCTAssertEqual(history.step(forward: false, from: places[2]) { _ in true }, places[1])
        XCTAssertFalse(history.canStep(forward: false, from: places[1]) { _ in true })
    }
}
