import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTaskDragTests: XCTestCase {
    private let task = UUID()
    private let shown = UUID()
    private let left = UUID()
    private let right = UUID()

    private var geometry: WindowDropGeometry {
        WindowDropGeometry(
            windowTabs: .init(frame: CGRect(x: 300, y: 0, width: 700, height: 36),
                              tabs: [CGRect(x: 300, y: 4, width: 100, height: 28), CGRect(x: 400, y: 4, width: 100, height: 28)],
                              ids: [AnyHashable(WindowItem.home), AnyHashable(WindowItem.session(shown))]),
            panes: [.init(paneID: left, sessionID: shown, frame: CGRect(x: 300, y: 80, width: 400, height: 600)),
                    .init(paneID: right, sessionID: task, frame: CGRect(x: 700, y: 80, width: 400, height: 600))])
    }

    func testAListedTaskGoesBetweenTheTabs() {
        let subject = WindowDragSubject.listedTask(task)
        XCTAssertEqual(geometry.target(for: subject, at: CGPoint(x: 320, y: 10)), .windowTabs(index: 0))
        XCTAssertEqual(geometry.target(for: subject, at: CGPoint(x: 380, y: 10)), .windowTabs(index: 1))
        XCTAssertEqual(geometry.target(for: subject, at: CGPoint(x: 900, y: 10)), .windowTabs(index: 2))
        XCTAssertEqual(geometry.windowTabs?.id(before: 1) as? WindowItem, .session(shown))
        XCTAssertNil(geometry.windowTabs?.id(before: 2))
    }

    func testAListedTaskTakesAHalfOfAPaneAndNeverSwaps() {
        let subject = WindowDragSubject.listedTask(task)
        XCTAssertEqual(geometry.target(for: subject, at: CGPoint(x: 330, y: 380)), .pane(left, .left))
        XCTAssertEqual(geometry.target(for: subject, at: CGPoint(x: 500, y: 660)), .pane(left, .down))
        guard case .pane(left, _) = geometry.target(for: subject, at: CGPoint(x: 500, y: 380)) else {
            return XCTFail("the middle of a pane is a half too")
        }
        XCTAssertEqual(geometry.target(for: .pane(sessionID: task), at: CGPoint(x: 500, y: 380)), .swapPane(left))
        XCTAssertNil(geometry.target(for: subject, at: CGPoint(x: 900, y: 380)))
        XCTAssertNil(geometry.target(for: subject, at: CGPoint(x: 100, y: 380)))
    }

    func testAPanelTabStaysInItsPanelUnlessItIsATask() {
        let owner = UUID(), other = UUID()
        var geometry = geometry
        geometry.panelStrips = [
            owner: .init(frame: CGRect(x: 1200, y: 80, width: 400, height: 40),
                         tabs: [CGRect(x: 1208, y: 87, width: 90, height: 26), CGRect(x: 1302, y: 87, width: 90, height: 26)],
                         ids: [AnyHashable("files"), AnyHashable("review")]),
            other: .init(frame: CGRect(x: 1200, y: 400, width: 400, height: 40), tabs: []),
        ]
        let files = WindowDragSubject.panelTab(owner: owner, tab: "files")
        XCTAssertEqual(geometry.target(for: files, at: CGPoint(x: 1390, y: 100)), .panelTabs(owner: owner, index: 2))
        XCTAssertNil(geometry.target(for: files, at: CGPoint(x: 1300, y: 420)))
        XCTAssertNil(geometry.target(for: files, at: CGPoint(x: 330, y: 380)))
        XCTAssertNil(geometry.target(for: files, at: CGPoint(x: 320, y: 10)))
        let task = WindowDragSubject.panelTab(owner: owner, tab: TaskSurfaceNavigationProjection.taskTabID(task))
        XCTAssertEqual(geometry.target(for: task, at: CGPoint(x: 330, y: 380)), .pane(left, .left))
        XCTAssertEqual(geometry.target(for: task, at: CGPoint(x: 320, y: 10)), .windowTabs(index: 0))
    }

    func testATitleBarWithoutTabsTakesATaskAndNoOtherTabOfThePanel() {
        var geometry = geometry
        geometry.windowTabs = .init(frame: CGRect(x: 300, y: 0, width: 700, height: 36), tabs: [])
        let owner = UUID(), top = CGPoint(x: 900, y: 10)
        let tab = WindowDragSubject.panelTab(owner: owner, tab: TaskSurfaceNavigationProjection.taskTabID(task))
        XCTAssertEqual(geometry.target(for: tab, at: top), .windowTabs(index: 0))
        XCTAssertEqual(geometry.target(for: .listedTask(task), at: top), .windowTabs(index: 0))
        XCTAssertNil(geometry.target(for: .panelTab(owner: owner, tab: "files"), at: top))
        XCTAssertNil(geometry.windowTabs?.id(before: 0))
    }

    func testATabLiftedOutOfTheStripTakesAHalfOfAnotherPane() {
        let tab = WindowDragSubject.windowTab(.session(task))
        XCTAssertEqual(geometry.target(for: tab, at: CGPoint(x: 330, y: 380)), .pane(left, .left))
        XCTAssertEqual(geometry.target(for: tab, at: CGPoint(x: 320, y: 10)), .windowTabs(index: 0))
        XCTAssertNil(geometry.target(for: tab, at: CGPoint(x: 900, y: 380)))
        XCTAssertNil(geometry.target(for: .windowTab(.split(UUID())), at: CGPoint(x: 330, y: 380)))
    }

    func testTheLineStandsAtTheStartOfAnEmptyStrip() {
        let strip = WindowDropGeometry.Strip(frame: CGRect(x: 1200, y: 80, width: 400, height: 40), tabs: [])
        XCTAssertEqual(WindowDropGeometry.index(at: 1390, in: strip), 0)
        XCTAssertEqual(TaskDrag.line(before: 0, in: strip), CGRect(x: 1198.75, y: 89, width: 2.5, height: 22))
    }

    func testTheLineStandsWhereTheTabWillGo() {
        guard let strip = geometry.windowTabs else { return XCTFail("no tabs") }
        XCTAssertEqual(TaskDrag.line(before: 1, in: strip), CGRect(x: 398.75, y: 7, width: 2.5, height: 22))
        XCTAssertEqual(TaskDrag.line(before: 2, in: strip), CGRect(x: 498.75, y: 7, width: 2.5, height: 22))
    }

    func testTheMarkCoversTheHalfTheTaskWillTake() {
        let pane = CGRect(x: 300, y: 80, width: 400, height: 600)
        XCTAssertEqual(TaskDrag.half(of: pane, at: .left), CGRect(x: 300, y: 80, width: 200, height: 600))
        XCTAssertEqual(TaskDrag.half(of: pane, at: .right), CGRect(x: 500, y: 80, width: 200, height: 600))
        XCTAssertEqual(TaskDrag.half(of: pane, at: .up), CGRect(x: 300, y: 80, width: 400, height: 300))
        XCTAssertEqual(TaskDrag.half(of: pane, at: .down), CGRect(x: 300, y: 380, width: 400, height: 300))
    }

    func testTheSidebarScrollsOnlyAtItsEdgesAndFasterTowardsThem() {
        XCTAssertEqual(SidebarDragScroll.speed(at: 300, in: 600), 0)
        XCTAssertEqual(SidebarDragScroll.speed(at: 31, in: 600), 0)
        XCTAssertEqual(SidebarDragScroll.speed(at: 569, in: 600), 0)
        XCTAssertEqual(SidebarDragScroll.speed(at: 0, in: 600), -700)
        XCTAssertEqual(SidebarDragScroll.speed(at: 600, in: 600), 700)
        XCTAssertEqual(SidebarDragScroll.speed(at: 15, in: 600), -390)
        XCTAssertEqual(SidebarDragScroll.speed(at: 585, in: 600), 390)
        XCTAssertEqual(SidebarDragScroll.speed(at: -1, in: 600), 0)
        XCTAssertEqual(SidebarDragScroll.speed(at: 601, in: 600), 0)
    }

    func testTheMarkOnAHalfHiddenRowStaysInsideTheList() {
        let list = CGRect(x: 0, y: 100, width: 240, height: 500), id = UUID()
        func cut(_ frame: CGRect, _ shape: TaskDrag.Spot.Shape = .row) -> CGRect {
            SidebarDrops.cut(.init(place: .combine(id), frame: frame, shape: shape), to: list).frame
        }
        XCTAssertEqual(cut(CGRect(x: 4, y: 90, width: 232, height: 30)), CGRect(x: 4, y: 100, width: 232, height: 20))
        XCTAssertEqual(cut(CGRect(x: 4, y: 585, width: 232, height: 30)), CGRect(x: 4, y: 585, width: 232, height: 15))
        XCTAssertEqual(cut(CGRect(x: 4, y: 200, width: 232, height: 30)), CGRect(x: 4, y: 200, width: 232, height: 30))
        XCTAssertEqual(cut(CGRect(x: 4, y: 95, width: 232, height: 2.5), .line), CGRect(x: 4, y: 100, width: 232, height: 2.5))
        XCTAssertEqual(cut(CGRect(x: 4, y: 604, width: 232, height: 2.5), .line), CGRect(x: 4, y: 597.5, width: 232, height: 2.5))
        XCTAssertEqual(cut(CGRect(x: 4, y: 200, width: 232, height: 2.5), .line), CGRect(x: 4, y: 200, width: 232, height: 2.5))
    }

    func testAShortSidebarKeepsAMiddleThatRests() {
        XCTAssertEqual(SidebarDragScroll.speed(at: 20, in: 40), 0)
        XCTAssertEqual(SidebarDragScroll.speed(at: 40, in: 40), 700)
        XCTAssertEqual(SidebarDragScroll.speed(at: 0, in: 0), 0)
    }
}
