import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsWorkActivityTests: XCTestCase {
    private var defaults = UserDefaults()
    private let suite = "yardlet-windows-work-\(UUID().uuidString)"
    private var held: [WindowsPower.Need] = []
    private var battery = WindowsPower.Battery(isOnPower: false, percent: 80)
    private var notices: [String] = []

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    private func activity() -> WindowsWorkActivity {
        WindowsWorkActivity(defaults: defaults, battery: { self.battery }, hold: { need, _ in
            self.held.append(need)
            return { self.held.removeAll { $0 == need } }
        }, notify: { _, _, identifier in self.notices.append(identifier) })
    }

    func testTheComputerStaysAwakeWhileATaskWorks() {
        let activity = activity()
        activity.update(isWorking: true)
        activity.update(isWorking: true)
        XCTAssertEqual(held, [.system], "Repeated updates keep one request, and the screen may turn off")
        activity.update(isWorking: false)
        activity.update(isWorking: false)
        XCTAssertEqual(held, [])
    }

    func testTheScreenStaysOnOnlyWhileWorkingWithTheSettingOnAndPowerToSpare() {
        let activity = activity()
        defaults.set(true, forKey: KeepScreenAwakePreference.key)
        activity.refresh()
        XCTAssertEqual(held, [], "Nothing works yet")
        activity.update(isWorking: true)
        XCTAssertEqual(held, [.system, .display])
        battery.percent = 19
        activity.refresh()
        activity.refresh()
        XCTAssertEqual(held, [.system], "A battery under 20% lets the screen lock")
        XCTAssertTrue(activity.isPausedForBattery)
        XCTAssertEqual(notices, ["yardlet.screenAwakePausedForBattery"], "and it says so once")
        battery.isOnPower = true
        activity.refresh()
        XCTAssertEqual(held, [.system, .display], "On power a low charge does not matter")
        defaults.set(false, forKey: KeepScreenAwakePreference.key)
        activity.refresh()
        XCTAssertEqual(held, [.system])
        activity.update(isWorking: false)
        XCTAssertEqual(held, [])
    }

    func testAnUnknownChargeLeavesTheScreenOn() {
        XCTAssertTrue(WindowsPower.Battery(isOnPower: false, percent: 255).allowsScreenOn)
        XCTAssertTrue(WindowsPower.Battery(isOnPower: false, percent: 20).allowsScreenOn)
        XCTAssertFalse(WindowsPower.Battery(isOnPower: false, percent: 19).allowsScreenOn)
    }

    func testWindowsTakesBothRequests() throws {
        try XCTUnwrap(WindowsPower.hold(.system, reason: "Yardlet's power test"))()
        try XCTUnwrap(WindowsPower.hold(.display, reason: "Yardlet's power test"))()
    }
}
