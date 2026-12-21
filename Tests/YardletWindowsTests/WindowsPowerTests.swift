import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsPowerTests: XCTestCase {
    func testMainsPowerIsACOnlineOrADesktopWithNoBattery() {
        XCTAssertTrue(WindowsPower.isOnPower(lineStatus: 1, batteryFlag: 8), "a laptop charging")
        XCTAssertTrue(WindowsPower.isOnPower(lineStatus: 1, batteryFlag: 128), "a desktop that reports AC")
        XCTAssertTrue(WindowsPower.isOnPower(lineStatus: 255, batteryFlag: 128), "a desktop whose line status is unknown")
        XCTAssertFalse(WindowsPower.isOnPower(lineStatus: 0, batteryFlag: 1), "a laptop on battery")
        XCTAssertFalse(WindowsPower.isOnPower(lineStatus: 255, batteryFlag: 2), "unknown line status with a battery")
    }

    func testAHoldCanBeTakenAndReleased() throws {
        let release = try XCTUnwrap(WindowsPower.holdAwake("Yardlet's power test"))
        release()
    }
}
