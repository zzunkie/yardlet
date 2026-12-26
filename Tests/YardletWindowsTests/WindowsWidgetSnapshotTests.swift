import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsWidgetSnapshotTests: XCTestCase {
    func testAHeightIsReadWholeOrNot() {
        var readings = WidgetReadings()
        XCTAssertFalse(readings.receive("{\"type\":\"height\",\"height\":\"tall\"}"))
        XCTAssertNil(readings.height)
        XCTAssertTrue(readings.receive("{\"type\":\"height\",\"height\":320}"))
        XCTAssertEqual(readings.height, 320)
        XCTAssertTrue(readings.receive("{\"type\":\"height\",\"height\":320.5}"))
        XCTAssertEqual(readings.height, 320.5)
        XCTAssertFalse(readings.receive("{\"type\":\"height\",\"height\":-1}"))
        XCTAssertTrue(readings.receive("{\"type\":\"height\",\"height\":9e12}"))
        XCTAssertEqual(readings.height, WidgetReadings.maximumHeight)
    }

    func testErrorsAreCountedAndTheFirstOnesKept() {
        var readings = WidgetReadings()
        for index in 0..<8 {
            XCTAssertFalse(readings.receive("{\"type\":\"yardlet-widget-error\",\"message\":\"error \(index)\"}"))
        }
        XCTAssertEqual(readings.errorCount, 8)
        XCTAssertEqual(readings.errors.first, "error 0")
        XCTAssertLessThan(readings.errors.count, 8)
        XCTAssertFalse(readings.receive("not a message"))
        XCTAssertNil(readings.height)
    }
}
