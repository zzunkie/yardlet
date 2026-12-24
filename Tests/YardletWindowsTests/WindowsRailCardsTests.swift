import XCTest
@testable import NativeHarnessClient

final class WindowsRailCardsTests: XCTestCase {
    func testASettingsDetailGivesWayBeforeItsTitle() {
        XCTAssertEqual(RailValueLimits(title: 90, detail: 60, in: 167), RailValueLimits(title: 90, detail: 60, in: 300))
        let short = RailValueLimits(title: 100, detail: 90, in: 167)
        XCTAssertEqual(short.title, 100)
        XCTAssertEqual(short.detail, 67)
        let long = RailValueLimits(title: 150, detail: 60, in: 167)
        XCTAssertEqual(long.title, 150)
        XCTAssertNil(long.detail)
        XCTAssertEqual(RailValueLimits(title: 180, detail: nil, in: 167).title, 138)
        XCTAssertEqual(RailValueLimits(title: 80, detail: nil, in: -5).title, 0)
    }
}
