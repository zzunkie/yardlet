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

    func testTheMarkCoversTheHalfTheTaskWillTake() {
        let pane = CGRect(x: 300, y: 80, width: 400, height: 600)
        XCTAssertEqual(TaskDrag.half(of: pane, at: .left), CGRect(x: 300, y: 80, width: 200, height: 600))
        XCTAssertEqual(TaskDrag.half(of: pane, at: .right), CGRect(x: 500, y: 80, width: 200, height: 600))
        XCTAssertEqual(TaskDrag.half(of: pane, at: .up), CGRect(x: 300, y: 80, width: 400, height: 300))
        XCTAssertEqual(TaskDrag.half(of: pane, at: .down), CGRect(x: 300, y: 380, width: 400, height: 300))
    }
}
