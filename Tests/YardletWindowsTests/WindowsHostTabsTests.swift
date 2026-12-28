import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsHostTabsTests: XCTestCase {
    private let a = WindowItem.session(UUID())
    private let b = WindowItem.session(UUID())
    private let c = WindowItem.session(UUID())

    func testATabDraggedAndTakenBackStandsWhereItStood() {
        let d = WindowItem.home
        for order in [[a, b, c, d], [d, c, b, a]] {
            for item in order {
                for place in order where place != item {
                    let tabs = HostWindowTabs()
                    tabs.noteShown(order[0], from: .home)
                    for (last, next) in zip(order, order.dropFirst()) { tabs.open(next, shown: last) }
                    XCTAssertEqual(tabs.items, order)
                    tabs.move(item, before: place)
                    tabs.move(item, before: WindowTabRow.next(after: item, in: order, among: tabs.items))
                    XCTAssertEqual(tabs.items, order)
                }
            }
        }
        XCTAssertEqual(WindowTabRow.next(after: a, in: [a, b, c], among: [c, a]), c, "The tab beside it was closed meanwhile")
        XCTAssertNil(WindowTabRow.next(after: c, in: [a, b, c], among: [c, a, b]))
    }

    func testATaskOpensBesideTheShownOneAndKeepsItsHistory() {
        let tabs = HostWindowTabs()
        tabs.noteShown(a, from: .home)
        tabs.open(b, shown: a)
        XCTAssertEqual(tabs.items, [a, b])
        XCTAssertTrue(tabs.showsStrip)
        tabs.switching(to: b)
        tabs.noteShown(b, from: a)
        XCTAssertFalse(tabs.canGoBack(from: b) { _ in true }, "a new tab starts without history")
        XCTAssertTrue(tabs.canGoBack(from: a) { _ in true })

        tabs.noteShown(c, from: b)
        XCTAssertEqual(tabs.items, [a, c], "a task chosen in the sidebar takes the shown tab")
        XCTAssertEqual(tabs.goBack(from: c) { _ in true }, b)
        tabs.noteShown(b, from: c)
        XCTAssertEqual(tabs.items, [a, b])
        XCTAssertEqual(tabs.goForward(from: b) { _ in true }, c)

        tabs.open(c, before: a, shown: b)
        XCTAssertEqual(tabs.items, [c, a, b])
        tabs.open(b, shown: b)
        XCTAssertEqual(tabs.items, [c, a, b], "the shown task isn't opened twice")
    }

    func testClosingTheShownTabShowsItsNeighbour() {
        let tabs = HostWindowTabs()
        tabs.items = [a, b, c]
        XCTAssertNil(tabs.close(a, shown: b))
        XCTAssertEqual(tabs.close(c, shown: c), b)
        XCTAssertEqual(tabs.items, [], "one tab stays without a strip")
        XCTAssertNil(tabs.close(b, shown: b), "the last task has no tab to close")
        XCTAssertEqual(tabs.reopenClosed(shown: b) { _ in true }, c)
        XCTAssertEqual(tabs.items, [b, c])
    }

    func testClosingSeveralTabsKeepsTheChosenOne() {
        let tabs = HostWindowTabs()
        tabs.items = [a, b, c]
        XCTAssertEqual(tabs.close(toTheRightOf: a, shown: c), a)
        XCTAssertEqual(tabs.items, [])

        tabs.items = [a, b, c]
        XCTAssertNil(tabs.close(toTheRightOf: b, shown: a))
        XCTAssertEqual(tabs.items, [a, b])
        XCTAssertNil(tabs.close(toTheRightOf: b, shown: a))

        tabs.closeOthers(than: b)
        XCTAssertFalse(tabs.showsStrip)
        XCTAssertTrue(tabs.canReopenClosed(from: b) { $0 == a })
        XCTAssertFalse(tabs.canReopenClosed(from: b) { _ in false }, "an archived task isn't offered")
    }

    func testATabWhoseTaskIsGoneLeavesTheRow() {
        let tabs = HostWindowTabs()
        tabs.items = [a, .home, b, c]
        tabs.removeGone(shown: a) { $0 != self.b }
        XCTAssertEqual(tabs.items, [a, .home, c])
        XCTAssertEqual(tabs.tab(by: 1, from: .home), c)
        tabs.removeGone(shown: a) { _ in false }
        XCTAssertEqual(tabs.items, [a, .home], "the shown task and a new task stay")

        tabs.items = [a, b]
        tabs.removeGone(shown: a) { $0 == self.a }
        XCTAssertEqual(tabs.items, [], "one tab stays without a strip")
        XCTAssertNil(tabs.tab(by: 1, from: a))
        XCTAssertFalse(tabs.canReopenClosed(from: a) { $0 == self.a })
        XCTAssertEqual(tabs.reopenClosed(shown: a) { _ in true }, b, "a task that is back can be opened again")
    }

    func testTheNewTaskPageStaysOnTheChosenComputerWhileItIsPaired() {
        var choice = NewTaskHostChoice()
        XCTAssertNil(choice.otherComputer { _ in true }, "a new window starts on this computer")
        choice.choose(.remote("studio"))
        XCTAssertEqual(choice.otherComputer { $0 == "studio" }, "studio")
        XCTAssertNil(choice.otherComputer { _ in false }, "a computer that is no longer paired has no page")
        choice.forget("laptop")
        XCTAssertEqual(choice.host, .remote("studio"))
        choice.forget("studio")
        XCTAssertEqual(choice.host, .local)
        choice.choose(.remote("laptop"))
        choice.choose(.local)
        XCTAssertNil(choice.otherComputer { _ in true })
    }

    func testTheKeysGoAroundTheTabs() {
        let tabs = HostWindowTabs()
        XCTAssertNil(tabs.tab(by: 1, from: a))
        tabs.items = [a, b, c]
        XCTAssertEqual(tabs.tab(by: 1, from: c), a)
        XCTAssertEqual(tabs.tab(by: -1, from: a), c)
        tabs.move(c, before: a)
        XCTAssertEqual(tabs.items, [c, a, b])
        tabs.move(c, before: nil)
        XCTAssertEqual(tabs.items, [a, b, c])
    }
}
