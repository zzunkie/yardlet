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

    func testASubagentKeepsThePCAwakeLikeATask() {
        func awake(_ states: [AgentRun.State], phone: Bool) -> Bool {
            AppModel.keepsMacAwake(hasRunningWork: false, phoneCanAnswer: phone, sessions: [], subagents: states)
        }
        XCTAssertFalse(awake([.waitingForApproval], phone: false), "nobody can answer while the PC is left alone")
        XCTAssertTrue(awake([.completed, .waitingForApproval], phone: true))
        XCTAssertFalse(awake([.completed, .stopped, .queued], phone: true))
    }
}
