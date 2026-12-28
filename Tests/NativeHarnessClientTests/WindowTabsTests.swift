import SwiftUI
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowTabsTests: XCTestCase {
    private func readyStore(_ repository: any SplitRepository = InMemorySplitRepository(),
                            crossesTabs: Bool = false) -> SplitStore {
        let store = SplitStore(repository: repository, crossesTabs: crossesTabs)
        store.adopt(selection: nil, knownSessionIDs: [], isFinal: true)
        return store
    }

    func testChoosingARowReplacesTheActiveTabOrMovesToTheTabThatShowsIt() {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(store.tabs, [])

        store.activate(.session(a))
        XCTAssertEqual(store.tabs, [.session(a)])

        store.openInNewTab(.session(b))
        XCTAssertEqual(store.tabs, [.session(a), .session(b)])
        XCTAssertEqual(store.selection, .session(b))

        store.activate(.session(c))
        XCTAssertEqual(store.tabs, [.session(a), .session(c)])
        store.activate(.session(a))
        XCTAssertEqual(store.tabs, [.session(a), .session(c)])
        XCTAssertEqual(store.selection, .session(a))

        store.openInNewTab(.session(c))
        XCTAssertEqual(store.tabs, [.session(a), .session(c)])
        XCTAssertEqual(store.selection, .session(c))
    }

    func testNewTabShowsTheNewTaskScreenAndATaskStartedThereTakesThatTab() {
        let store = readyStore()
        var published: [UUID?] = []
        store.onFocusedSessionChange = { published.append($0) }
        let a = UUID(), started = UUID()
        store.activate(.session(a))

        store.newTab()
        XCTAssertEqual(store.tabs, [.session(a)])
        XCTAssertEqual(store.selection, .home)
        XCTAssertNil(store.focusedSessionID)
        XCTAssertEqual(published.last, .some(nil))

        store.focusSession(started)
        XCTAssertEqual(store.tabs, [.session(a), .session(started)])
        XCTAssertEqual(published.last, started)
    }

    func testHomeStandsOutsideTheTabsAndKeepsEveryOneOpen() throws {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.selectTab(.session(a))

        store.showNewTask()
        XCTAssertEqual(store.tabs, [.session(a), .session(b)])
        XCTAssertEqual(store.selection, .home)
        XCTAssertTrue(store.showsTabStrip)
        XCTAssertFalse(store.canCloseTab, "⌘W closes the window, not a tab behind Home")
        store.closeTab()
        XCTAssertEqual(store.tabs, [.session(a), .session(b)])
        XCTAssertFalse(store.canGoBack)
        store.goBack()
        XCTAssertEqual(store.selection, .home)

        store.focusSession(c)
        XCTAssertEqual(store.tabs, [.session(a), .session(b), .session(c)], "a task opened from Home takes a new tab")
        store.newTab()
        XCTAssertEqual(store.tabs, [.session(a), .session(b), .session(c)])
        store.activate(.session(a))
        XCTAssertEqual(store.tabs, [.session(a), .session(b), .session(c)], "a task a tab shows moves to that tab")
        XCTAssertEqual(store.selection, .session(a))

        store.activate(.home)
        store.openInNewTab(.session(b))
        XCTAssertEqual(store.selection, .session(b))
        store.activate(.home)
        store.selectTab(offset: 1)
        XCTAssertEqual(store.selection, .session(a), "the next tab from Home is the first")
        store.activate(.home)
        store.selectTab(offset: -1)
        XCTAssertEqual(store.selection, .session(c), "the previous tab from Home is the last")

        XCTAssertTrue(store.showsTabStrip(isShowingTab: false), "Mail or scheduled tasks over a tab keep the strip")
        XCTAssertFalse(store.canCloseTab(isShowingTab: false), "⌘W there closes the window, not the hidden tab")
        XCTAssertTrue(store.canCloseTab(isShowingTab: true))
        store.selectTab(offset: 1, isShowingTab: false)
        XCTAssertEqual(store.selection, .session(a), "the next tab over another screen is the first")
        store.selectTab(offset: -1, isShowingTab: false)
        XCTAssertEqual(store.selection, .session(c))

        store.closeTab()
        store.activate(.home)
        store.reopenClosedTab()
        XCTAssertEqual(store.tabs, [.session(a), .session(b), .session(c)])
        XCTAssertEqual(store.selection, .session(c))

        store.activate(.home)
        store.closeOtherTabs(than: .session(b))
        XCTAssertEqual(store.tabs, [.session(b)])
        XCTAssertEqual(store.selection, .home)
        XCTAssertTrue(store.showsTabStrip, "Home draws the strip for one tab, which a task alone does not")
        XCTAssertTrue(store.canClose(.session(b)))
        store.closeTab(.session(b))
        XCTAssertEqual(store.tabs, [])
        XCTAssertFalse(store.showsTabStrip)

        let legacy = try JSONEncoder().encode(SplitSnapshot(selection: .home, tabs: [.session(a), .home, .session(b)]))
        let legacyRepository = InMemorySplitRepository(snapshot: try JSONDecoder().decode(SplitSnapshot.self, from: legacy))
        let reopened = SplitStore(repository: legacyRepository)
        reopened.restore(knownSessionIDs: [a, b], fallbackSessionID: nil)
        XCTAssertEqual(reopened.tabs, [.session(a), .session(b)], "an earlier file's Home tab is dropped")
        XCTAssertEqual(reopened.selection, .home)
        reopened.persistNow()
        XCTAssertEqual(legacyRepository.load()?.tabs, [.session(a), .session(b)])
        XCTAssertEqual(legacyRepository.load()?.selection, .home)
    }

    func testClosingATabLeavesItsTaskAndShowsTheNeighbour() {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.openInNewTab(.session(c))
        store.selectTab(.session(b))

        store.closeTab()
        XCTAssertEqual(store.tabs, [.session(a), .session(c)])
        XCTAssertEqual(store.selection, .session(c))

        store.closeTab()
        XCTAssertEqual(store.tabs, [.session(a)])
        XCTAssertEqual(store.selection, .session(a))

        XCTAssertFalse(store.canCloseTab, "⌘W closes the window while one tab draws no strip")
        store.closeTab()
        XCTAssertEqual(store.tabs, [])
        XCTAssertEqual(store.selection, .home, "closing the last tab shows Home")

        store.reopenClosedTab()
        XCTAssertEqual(store.tabs, [.session(a)])
        store.reopenClosedTab()
        XCTAssertEqual(store.tabs, [.session(a), .session(c)])
        XCTAssertEqual(store.selection, .session(c))
        store.reopenClosedTab()
        XCTAssertEqual(store.tabs, [.session(a), .session(b), .session(c)], "a reopened tab returns to where it was")
        XCTAssertEqual(store.selection, .session(b))
        XCTAssertFalse(store.canReopenClosedTab)

        store.closeOtherTabs()
        XCTAssertEqual(store.tabs, [.session(b)])
    }

    func testControlTabWrapsAround() {
        let store = readyStore()
        let a = UUID(), b = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.selectTab(offset: 1)
        XCTAssertEqual(store.selection, .session(a))
        store.selectTab(offset: -1)
        XCTAssertEqual(store.selection, .session(b))
        store.selectTab(offset: -1)
        XCTAssertEqual(store.selection, .session(a))
    }

    func testBackAndForwardStepThroughWhatOneTabShowed() {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertFalse(store.canGoBack)
        store.activate(.session(a))
        store.activate(.session(b))
        store.activate(.session(c))

        store.goBack()
        XCTAssertEqual(store.selection, .session(b))
        store.goBack()
        XCTAssertEqual(store.selection, .session(a))
        XCTAssertEqual(store.tabs, [.session(a)])
        store.goForward()
        XCTAssertEqual(store.selection, .session(b))

        store.activate(.home)
        XCTAssertEqual(store.tabs, [.session(b)], "Home leaves the tab where it was")
        XCTAssertFalse(store.canGoBack)
        XCTAssertFalse(store.canGoForward)
        store.selectTab(.session(b))
        XCTAssertTrue(store.canGoBack, "the tab keeps its Back and Forward")
        store.removeSession(a)
        XCTAssertFalse(store.canGoBack, "an archived task is passed over")
        store.goForward()
        XCTAssertEqual(store.selection, .session(c))
        XCTAssertEqual(store.tabs, [.session(c)])
    }

    func testEachTabKeepsItsOwnBackAndForward() {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID()
        store.activate(.session(a))
        store.activate(.session(b))
        store.openInNewTab(.session(c))
        XCTAssertFalse(store.canGoBack, "a new tab starts without history")
        store.activate(.session(d))
        XCTAssertEqual(store.tabs, [.session(b), .session(d)])

        store.activate(.session(b))
        XCTAssertEqual(store.selection, .session(b), "a row open in another tab moves to that tab")
        XCTAssertEqual(store.tabs, [.session(b), .session(d)])
        store.goBack()
        XCTAssertEqual(store.selection, .session(a))
        XCTAssertEqual(store.tabs, [.session(a), .session(d)], "back stays inside the active tab")
        store.goForward()
        XCTAssertEqual(store.tabs, [.session(b), .session(d)])
        XCTAssertFalse(store.canGoForward)

        store.selectTab(.session(d))
        store.goBack()
        XCTAssertEqual(store.tabs, [.session(b), .session(c)])
        XCTAssertFalse(store.canGoBack, "the second tab's history holds only what it showed")
        store.goForward()
        XCTAssertEqual(store.selection, .session(d))

        store.selectTab(.session(b))
        store.activate(.session(e))
        store.selectTab(.session(d))
        store.activate(.session(b))
        XCTAssertEqual(store.tabs, [.session(e), .session(b)])
        store.selectTab(.session(e))
        store.goBack()
        XCTAssertEqual(store.selection, .session(a), "an item open in another tab is passed over")
        XCTAssertEqual(store.tabs, [.session(a), .session(b)])
    }

    func testInTheNextDesignBackAndForwardCrossTabsAndATabSwitchIsAStep() {
        let store = readyStore(crossesTabs: true)
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        XCTAssertFalse(store.canGoBack)
        store.activate(.session(a))
        store.activate(.session(b))
        store.openInNewTab(.session(c))
        XCTAssertTrue(store.canGoBack, "a new tab keeps the window's history")
        store.selectTab(.session(b))
        store.selectTab(.session(c))

        store.goBack()
        XCTAssertEqual(store.selection, .session(b), "a tab switch is one step")
        store.goBack()
        XCTAssertEqual(store.selection, .session(c))
        store.goBack()
        XCTAssertEqual(store.selection, .session(b))
        store.goBack()
        XCTAssertEqual(store.selection, .session(a), "back reaches what the first tab showed before")
        XCTAssertEqual(store.tabs, [.session(a), .session(c)])
        for _ in 0..<4 { store.goForward() }
        XCTAssertEqual(store.selection, .session(c))
        XCTAssertEqual(store.tabs, [.session(b), .session(c)])
        XCTAssertFalse(store.canGoForward)

        store.goBack()
        store.activate(.session(d))
        XCTAssertFalse(store.canGoForward, "a new visit drops what lay ahead")
        XCTAssertEqual(store.tabs, [.session(d), .session(c)])
        store.goBack()
        XCTAssertEqual(store.selection, .session(b))
        store.goForward()
        XCTAssertEqual(store.selection, .session(d))
    }

    func testInTheNextDesignClosedTabsAreSkippedAndReopenedOnesCountAgain() {
        let store = readyStore(crossesTabs: true)
        let a = UUID(), b = UUID(), c = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.selectTab(.session(a))
        store.closeTab(.session(b))
        store.reopenClosedTab()
        XCTAssertEqual(store.selection, .session(b))
        store.goBack()
        XCTAssertEqual(store.selection, .session(a))
        store.goBack()
        XCTAssertEqual(store.selection, .session(b), "the reopened tab's earlier visit counts again")

        store.selectTab(.session(a))
        store.closeTab(.session(b))
        store.goBack()
        XCTAssertEqual(store.selection, .home, "a closed tab is passed over")
        store.goForward()
        XCTAssertEqual(store.selection, .session(a))

        store.openInNewTab(.session(c))
        store.showNewTask()
        store.goBack()
        XCTAssertEqual(store.selection, .session(c))
        store.goForward()
        XCTAssertEqual(store.selection, .home, "the new task screen is a step too")
        store.removeSession(c)
        store.goBack()
        XCTAssertEqual(store.selection, .session(a), "an archived task is passed over")
        XCTAssertEqual(store.tabs, [.session(a)])
    }

    func testReopeningATabRestoresItsPlaceAndHistory() {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        store.activate(.session(a))
        store.activate(.session(b))
        store.openInNewTab(.session(c))
        store.openInNewTab(.session(d))
        XCTAssertEqual(store.tabs, [.session(b), .session(c), .session(d)])

        store.selectTab(.session(b))
        store.closeTab()
        XCTAssertEqual(store.tabs, [.session(c), .session(d)])
        XCTAssertEqual(store.selection, .session(c))
        XCTAssertFalse(store.canGoBack)

        store.reopenClosedTab()
        XCTAssertEqual(store.tabs, [.session(b), .session(c), .session(d)])
        XCTAssertEqual(store.selection, .session(b))
        store.goBack()
        XCTAssertEqual(store.selection, .session(a))
        XCTAssertEqual(store.tabs, [.session(a), .session(c), .session(d)])
        store.goForward()
        XCTAssertEqual(store.selection, .session(b))

        store.selectTab(.session(d))
        store.closeTabs(toTheRightOf: .session(b))
        XCTAssertEqual(store.tabs, [.session(b)])
        XCTAssertEqual(store.selection, .session(b), "closing the shown tab shows the tab the command came from")
        store.reopenClosedTab()
        store.reopenClosedTab()
        XCTAssertEqual(store.tabs, [.session(b), .session(c), .session(d)])
        XCTAssertFalse(store.canReopenClosedTab)

        for _ in 0..<25 {
            store.openInNewTab(.session(UUID()))
            store.closeTab()
        }
        var reopened = 0
        while store.canReopenClosedTab {
            store.reopenClosedTab()
            reopened += 1
        }
        XCTAssertEqual(reopened, ClosedWindowTab.limit)
    }

    func testAReopenedTabStaysRightOfTabsPinnedSinceItClosed() {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.openInNewTab(.session(c))
        store.closeTab(.session(a))
        store.togglePinTab(.session(c))
        XCTAssertEqual(store.tabs, [.session(c), .session(b)])

        store.reopenClosedTab()
        XCTAssertEqual(store.tabs, [.session(c), .session(a), .session(b)])
        XCTAssertFalse(store.isPinned(.session(a)))
    }

    func testAnUnpinnedTabBesidePinnedOnesKeepsItsWidthInANarrowStrip() {
        for available: CGFloat in [-40, 0, WindowTabMetrics.inset * 2, 60] {
            let widths = WindowTabMetrics.widths(count: 1, available: available)
            XCTAssertEqual(widths.other, WindowTabMetrics.tabMinWidth, "\(available)")
            XCTAssertEqual(widths.shown, WindowTabMetrics.tabMinWidth, "\(available)")
        }
        XCTAssertEqual(WindowTabMetrics.widths(count: 1, available: 1000).other, WindowTabMetrics.tabMaxWidth)
    }

    func testPinnedTabsStayLeftAndCloseCommandsPassThemBy() throws {
        let repository = InMemorySplitRepository()
        let store = readyStore(repository)
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.openInNewTab(.session(c))
        store.openInNewTab(.session(d))

        store.togglePinTab(.session(c))
        XCTAssertEqual(store.tabs, [.session(c), .session(a), .session(b), .session(d)])
        XCTAssertEqual(store.pinnedTabs, [.session(c)])
        XCTAssertFalse(store.canClose(.session(c)))
        XCTAssertFalse(store.canCloseTabs(toTheRightOf: .session(d)))

        store.closeTabs(toTheRightOf: .session(a))
        XCTAssertEqual(store.tabs, [.session(c), .session(a)])
        XCTAssertEqual(store.selection, .session(a))
        store.closeOtherTabs(than: .session(a))
        XCTAssertEqual(store.tabs, [.session(c), .session(a)])
        XCTAssertFalse(store.canCloseOtherTabs(than: .session(a)))

        store.selectTab(.session(c))
        XCTAssertTrue(store.canCloseTab, "⌘W stays the tab's key and does not close the window")
        store.closeTab()
        XCTAssertEqual(store.tabs, [.session(c), .session(a)])
        store.moveTab(.session(a), before: .session(c))
        XCTAssertEqual(store.tabs, [.session(c), .session(a)], "an unpinned tab does not move ahead of a pinned one")
        store.activate(.session(b))
        XCTAssertEqual(store.tabs, [.session(b), .session(a)])
        XCTAssertTrue(store.isPinned(.session(b)), "a pinned tab keeps its pin when it shows another task")

        store.persistNow()
        XCTAssertEqual(repository.load()?.pinnedTabs, [.session(b)])
        let relaunched = SplitStore(repository: repository)
        relaunched.restore(knownSessionIDs: [a, b], fallbackSessionID: nil)
        XCTAssertEqual(relaunched.tabs, [.session(b), .session(a)])
        XCTAssertEqual(relaunched.pinnedTabs, [.session(b)])

        relaunched.togglePinTab(.session(b))
        XCTAssertTrue(relaunched.pinnedTabs.isEmpty)
        relaunched.selectTab(.session(a))
        relaunched.closeOtherTabs()
        XCTAssertEqual(relaunched.tabs, [.session(a)])
        relaunched.persistNow()
        XCTAssertNil(repository.load()?.pinnedTabs)
    }

    func testTheRemoteWindowKeepsBackAndForwardPerTab() {
        let tabs = HostWindowTabs()
        let a = WindowItem.session(UUID()), c = WindowItem.session(UUID()), d = WindowItem.session(UUID())
        let any: (WindowItem) -> Bool = { _ in true }
        tabs.noteVisit(a, from: .home)
        XCTAssertTrue(tabs.canGoBack(from: a, isVisitable: any))

        tabs.items = [a, c]
        tabs.switching(to: c)
        tabs.noteVisit(c, from: a)
        XCTAssertFalse(tabs.canGoBack(from: c, isVisitable: any), "a new tab starts without history")
        tabs.follow(d, from: c)
        tabs.noteVisit(d, from: c)
        XCTAssertEqual(tabs.items, [a, d])
        tabs.noteVisit(a, from: d)
        XCTAssertEqual(tabs.histories[a]?.backItems, [.home], "moving to another tab leaves both histories")
        XCTAssertEqual(tabs.histories[d]?.backItems, [c])
        XCTAssertNil(tabs.goBack(from: d, isVisitable: { $0 != c }))

        tabs.remove([a])
        XCTAssertEqual(tabs.items, [d])
        XCTAssertNil(tabs.histories[a])
        XCTAssertEqual(tabs.reopenClosed(shown: d, isVisitable: any), a)
        XCTAssertEqual(tabs.items, [a, d])
        XCTAssertEqual(tabs.histories[a]?.backItems, [.home])
        XCTAssertFalse(tabs.canReopenClosed(from: a, isVisitable: any))
    }

    func testTheRemoteWindowReopensOnlyATaskTheHostStillHas() {
        let tabs = HostWindowTabs()
        let a = WindowItem.session(UUID()), b = WindowItem.session(UUID()), gone = WindowItem.session(UUID())
        let known: (WindowItem) -> Bool = { $0 != gone }
        tabs.items = [a, b, gone]
        tabs.remove([b])
        tabs.remove([gone])
        tabs.items = []
        XCTAssertTrue(tabs.canReopenClosed(from: a, isVisitable: known))
        XCTAssertEqual(tabs.reopenClosed(shown: a, isVisitable: known), b, "an archived task is passed over")
        XCTAssertEqual(tabs.items, [a, b])
        XCTAssertFalse(tabs.canReopenClosed(from: b, isVisitable: known))
        XCTAssertNil(tabs.reopenClosed(shown: b, isVisitable: known))
        XCTAssertEqual(tabs.items, [a, b])

        let single = HostWindowTabs()
        single.items = [a, b]
        single.remove([a])
        single.items = []
        XCTAssertFalse(single.canReopenClosed(from: a, isVisitable: known), "the shown task is no tab to reopen")
        XCTAssertNil(single.reopenClosed(shown: a, isVisitable: known))
        XCTAssertEqual(single.items, [], "one tab stays without a strip")
    }

    func testTheRemoteWindowDropsATabWhoseTaskIsGone() {
        let tabs = HostWindowTabs()
        let a = WindowItem.session(UUID()), b = WindowItem.session(UUID()), gone = WindowItem.session(UUID())
        tabs.items = [a, gone, b]
        tabs.removeGone(shown: a) { $0 != gone }
        XCTAssertEqual(tabs.items, [a, b])
        XCTAssertEqual(tabs.tab(by: 1, from: a), b)
        tabs.items = [a, gone]
        tabs.removeGone(shown: a) { $0 != gone }
        XCTAssertFalse(tabs.showsStrip)
        XCTAssertEqual(tabs.items, [], "one tab stays without a strip")
    }

    func testAMiddleClickClosesTheTabUnderThePointer() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: .borderless,
                              backing: .buffered, defer: false)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 100))
        window.contentView = content
        let strip = NSClipView(frame: NSRect(x: 0, y: 0, width: 250, height: 100))
        content.addSubview(strip)
        let tab = MiddleClickMonitorView(frame: NSRect(x: 100, y: 0, width: 100, height: 30))
        strip.addSubview(tab)
        let hidden = MiddleClickMonitorView(frame: NSRect(x: 200, y: 0, width: 100, height: 30))
        strip.addSubview(hidden)
        defer {
            tab.removeFromSuperview()
            hidden.removeFromSuperview()
        }
        var closed = 0
        hidden.action = { closed += 100 }
        tab.action = { closed += 1 }

        XCTAssertTrue(tab.handle(.otherMouseDown, button: 2, at: NSPoint(x: 150, y: 15)))
        XCTAssertTrue(tab.handle(.otherMouseUp, button: 2, at: NSPoint(x: 150, y: 15)))
        XCTAssertEqual(closed, 1)
        XCTAssertFalse(tab.handle(.otherMouseUp, button: 2, at: NSPoint(x: 150, y: 15)), "an up without a down")
        XCTAssertFalse(tab.handle(.otherMouseDown, button: 3, at: NSPoint(x: 150, y: 15)), "Back stays Back")
        XCTAssertFalse(tab.handle(.otherMouseDown, button: 2, at: NSPoint(x: 300, y: 15)))
        XCTAssertTrue(tab.handle(.otherMouseDown, button: 2, at: NSPoint(x: 150, y: 15)))
        XCTAssertFalse(tab.handle(.otherMouseUp, button: 2, at: NSPoint(x: 300, y: 15)), "released off the tab")
        XCTAssertEqual(closed, 1)

        XCTAssertTrue(hidden.handle(.otherMouseDown, button: 2, at: NSPoint(x: 225, y: 15)))
        XCTAssertTrue(hidden.handle(.otherMouseUp, button: 2, at: NSPoint(x: 225, y: 15)))
        XCTAssertEqual(closed, 101, "the part of a tab the strip shows")
        XCTAssertFalse(hidden.handle(.otherMouseDown, button: 2, at: NSPoint(x: 275, y: 15)),
                       "a tab scrolled out of the strip is not closed")
        hidden.isHidden = true
        XCTAssertFalse(hidden.handle(.otherMouseDown, button: 2, at: NSPoint(x: 225, y: 15)))
        closed = 1

        tab.action = nil
        XCTAssertTrue(tab.handle(.otherMouseDown, button: 2, at: NSPoint(x: 150, y: 15)))
        XCTAssertTrue(tab.handle(.otherMouseUp, button: 2, at: NSPoint(x: 150, y: 15)), "a pinned tab takes the click")
        XCTAssertEqual(closed, 1)
    }

    func testTheMouseBackButtonIsThePagesOverABrowserAndTheWindowsElsewhere() throws {
        func button(_ number: Int64) throws -> MouseNavigationButton? {
            let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: .otherMouseUp,
                                              mouseCursorPosition: .zero, mouseButton: .center))
            event.setIntegerValueField(.mouseEventButtonNumber, value: number)
            return MouseNavigationButton(try XCTUnwrap(NSEvent(cgEvent: event)))
        }
        XCTAssertEqual(try button(3), .back)
        XCTAssertEqual(try button(4), .forward)
        XCTAssertNil(try button(2), "the middle button stays a middle click")

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: .borderless,
                              backing: .buffered, defer: true)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        window.contentView = content
        let page = BrowserHostView(frame: NSRect(x: 200, y: 0, width: 200, height: 200))
        page.addSubview(NSView(frame: NSRect(x: 10, y: 10, width: 50, height: 50)))
        content.addSubview(page)
        content.addSubview(NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200)))
        XCTAssertTrue(MouseNavigationMonitorView.keepsOwnHistory(at: NSPoint(x: 300, y: 100), in: window))
        XCTAssertTrue(MouseNavigationMonitorView.keepsOwnHistory(at: NSPoint(x: 220, y: 20), in: window),
                      "a view inside the page is the page's")
        XCTAssertFalse(MouseNavigationMonitorView.keepsOwnHistory(at: NSPoint(x: 100, y: 100), in: window))
    }

    func testATabFollowsItsTaskIntoAndOutOfASplitView() throws {
        let store = readyStore()
        let a = UUID(), b = UUID(), c = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.openInNewTab(.session(c))

        store.combine(a, with: c)
        let split = try XCTUnwrap(store.activeSplit)
        XCTAssertEqual(store.tabs, [.session(b), .split(split.id)])

        store.selectTab(.session(b))
        store.activate(.session(a))
        XCTAssertEqual(store.selection, .split(split.id))
        XCTAssertEqual(store.tabs, [.session(b), .split(split.id)])
        XCTAssertEqual(store.focusedSessionID, a)

        store.selectTab(.session(b))
        store.split(.right)
        let second = try XCTUnwrap(store.activeSplit)
        XCTAssertEqual(store.tabs, [.split(second.id), .split(split.id)])

        store.dissolve(split.id)
        XCTAssertEqual(store.tabs, [.split(second.id), .session(a)])
        XCTAssertEqual(store.selection, .split(second.id))

        store.closePane()
        XCTAssertEqual(store.tabs, [.session(b), .session(a)])
        XCTAssertEqual(store.selection, .session(b))
    }

    func testATabDragsAlongTheBarAndAPaneDragsOutToATabOfItsOwn() throws {
        let repository = InMemorySplitRepository()
        let store = readyStore(repository)
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.openInNewTab(.session(c))
        store.selectTab(.session(b))

        store.moveTab(.session(c), before: .session(a))
        XCTAssertEqual(store.tabs, [.session(c), .session(a), .session(b)])
        XCTAssertEqual(store.selection, .session(b))
        store.moveTab(.session(c), before: nil)
        XCTAssertEqual(store.tabs, [.session(a), .session(b), .session(c)])
        store.persistNow()
        XCTAssertEqual(repository.load()?.tabs, [.session(a), .session(b), .session(c)])

        store.combine(d, with: b)
        let split = try XCTUnwrap(store.activeSplit)
        XCTAssertEqual(store.tabs, [.session(a), .split(split.id), .session(c)])
        store.openInOwnTab(d, before: .session(a))
        XCTAssertEqual(store.tabs, [.session(d), .session(a), .session(b), .session(c)])
        XCTAssertEqual(store.selection, .session(d))
        XCTAssertTrue(store.splits.isEmpty)

        store.openInOwnTab(c, before: .session(c))
        XCTAssertEqual(store.tabs, [.session(d), .session(a), .session(b), .session(c)])
        XCTAssertEqual(store.selection, .session(c))
    }

    func testArchivingATaskClosesItsTabsAndTheWindowMovesToTheNextTab() {
        let store = readyStore()
        var published: [UUID?] = []
        store.onFocusedSessionChange = { published.append($0) }
        let a = UUID(), b = UUID(), c = UUID()
        store.activate(.session(a))
        store.openInNewTab(.session(b))
        store.openInNewTab(.session(c))
        store.selectTab(.session(b))

        store.removeSession(b)
        XCTAssertEqual(store.tabs, [.session(a), .session(c)])
        XCTAssertEqual(store.selection, .session(c))
        XCTAssertEqual(published.last, c)

        store.removeSession(a)
        XCTAssertEqual(store.tabs, [.session(c)])

        store.removeSession(c)
        XCTAssertEqual(store.tabs, [])
        XCTAssertEqual(store.selection, .home)
        store.focusSession(b)
        XCTAssertEqual(store.tabs, [.session(b)], "an unarchived task chosen again has a tab again")
    }

    func testTabsSurviveARelaunchAndAnOlderFileOpensWithItsOneItem() throws {
        let repository = InMemorySplitRepository()
        let a = UUID(), b = UUID(), gone = UUID()
        do {
            let store = readyStore(repository)
            store.activate(.session(a))
            store.openInNewTab(.session(gone))
            store.openInNewTab(.session(b))
            store.selectTab(.session(a))
            store.persistNow()
        }
        let data = try JSONEncoder().encode(try XCTUnwrap(repository.snapshot))
        XCTAssertEqual(try JSONDecoder().decode(SplitSnapshot.self, from: data), repository.snapshot)

        let relaunched = SplitStore(repository: repository)
        relaunched.restore(knownSessionIDs: [a, b], fallbackSessionID: nil)
        XCTAssertEqual(relaunched.tabs, [.session(a), .session(b)])
        XCTAssertEqual(relaunched.selection, .session(a))

        let saved = try XCTUnwrap(repository.snapshot?.savedAt)
        let later = SplitStore(repository: repository, now: { saved.addingTimeInterval(SplitStore.relaunchWindow + 1) })
        later.restore(knownSessionIDs: [a, b], fallbackSessionID: a)
        XCTAssertEqual(later.selection, .home)
        XCTAssertEqual(later.tabs, [.session(a), .session(b)], "Home after a later launch keeps every tab")
        XCTAssertNil(later.focusedSessionID)

        let older = Data(#"{"version":1,"splits":[],"selection":{"kind":"session","id":"\#(a.uuidString)"}}"#.utf8)
        let snapshot = try JSONDecoder().decode(SplitSnapshot.self, from: older)
        XCTAssertNil(snapshot.tabs)
        XCTAssertNil(snapshot.pinnedTabs)
        let fromOlder = SplitStore(repository: InMemorySplitRepository(snapshot: snapshot))
        fromOlder.restore(knownSessionIDs: [a], fallbackSessionID: nil)
        XCTAssertEqual(fromOlder.tabs, [.session(a)])
    }

    func testTabKeysAreMacOSsAndDoNotTakeYardletsOwn() {
        let tabs = [MacShortcut.newTab.defaultBinding(), MacShortcut.closeTab.defaultBinding(), MacShortcut.closeWindow.defaultBinding(),
                    MacShortcut.reopenClosedTab.defaultBinding(), MacShortcut.nextTab.defaultBinding(), MacShortcut.previousTab.defaultBinding()]
        let splitKeys = [KeyboardShortcut("d", modifiers: [.command, .shift]),
                         KeyboardShortcut("d", modifiers: [.command, .shift, .option]),
                         KeyboardShortcut("w", modifiers: [.command, .control])]
        for shortcut in [MacShortcut.newTask.defaultBinding()] + splitKeys {
            XCTAssertFalse(tabs.contains(shortcut), "\(shortcut)")
        }
        XCTAssertEqual(Set(tabs.map { "\($0.key.character)\($0.modifiers.rawValue)" }).count, tabs.count)
        XCTAssertEqual(MacShortcut.previousTab.defaultBinding().key.character, "\u{19}")
        XCTAssertEqual(MacShortcut.nextTab.defaultBinding().key, .tab)
        XCTAssertEqual(ShortcutHelp.text("Hide sidebar", MacShortcut.toggleSidebar.defaultBinding()), "Hide sidebar (⇧⌘S)")
        XCTAssertEqual(MacShortcut.toggleSidePanel.defaultBinding().displayText, "⌥⌘B")
        XCTAssertEqual(MacShortcut.previousTab.defaultBinding().displayText, "⌃⇧⇥")
        XCTAssertEqual(ShortcutHelp.text("Close tab", nil), "Close tab")
    }
}
