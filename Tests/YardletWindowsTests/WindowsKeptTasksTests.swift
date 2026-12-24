import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsKeptTasksTests: XCTestCase {
    private let first = UUID(), second = UUID(), third = UUID(), fourth = UUID()

    func testATaskShownBeforeComesBackToItsOwnSurface() {
        XCTAssertEqual(SplitTaskPanes.place(of: second, among: [first, second, third], limit: 3), 1)
        XCTAssertEqual(SplitTaskPanes.place(of: first, among: [nil, first], limit: 3), 1)
    }

    func testANewTaskTakesAnEmptySurfaceThenANewOneThenTheOneLeftLongestAgo() {
        XCTAssertEqual(SplitTaskPanes.place(of: first, among: [nil], limit: 3), 0)
        XCTAssertNil(SplitTaskPanes.place(of: second, among: [first], limit: 3))
        XCTAssertNil(SplitTaskPanes.place(of: third, among: [first, second], limit: 3))
        XCTAssertEqual(SplitTaskPanes.place(of: fourth, among: [first, second, third], limit: 3), 0)
        XCTAssertEqual(SplitTaskPanes.place(of: fourth, among: [first, second, third, UUID()], limit: 3), 0)
    }
}
