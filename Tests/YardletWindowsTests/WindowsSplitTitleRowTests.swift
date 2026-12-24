import XCTest
@testable import NativeHarnessClient

final class WindowsSplitTitleRowTests: XCTestCase {
    private let left = SplitPane(), top = SplitPane(), bottom = SplitPane()
    private let row = SplitTitleRow(width: 1000, leading: 66, trailing: 146)

    private var split: SplitGroup {
        SplitGroup(root: .branch(axis: .horizontal, children: [
            .pane(left), .branch(axis: .vertical, children: [.pane(top), .pane(bottom)], fractions: [0.5, 0.5]),
        ], fractions: [0.5, 0.5]))
    }

    func testTheTopPanesLeaveRoomForTheWindowsOwnButtons() {
        XCTAssertEqual(row.edges(of: split, maximized: nil),
                       [left.id: .init(leading: 66), top.id: .init(trailing: 146)])
    }

    func testAMaximizedPaneTakesTheWholeRow() {
        XCTAssertEqual(row.edges(of: split, maximized: bottom.id), [bottom.id: .init(leading: 66, trailing: 146)])
    }

    func testNarrowPanesKeepTheirHeadersBelowTheTitleRow() {
        let least = 2 * (146 + SplitTitleRow.minimumHeader)
        XCTAssertNil(SplitTitleRow(width: least - 1, leading: 66, trailing: 146).edges(of: split, maximized: nil))
        XCTAssertNotNil(SplitTitleRow(width: least, leading: 66, trailing: 146).edges(of: split, maximized: nil))
        XCTAssertNil(SplitTitleRow(width: 0, leading: 66, trailing: 146).edges(of: split, maximized: nil))
    }
}
