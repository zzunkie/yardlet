import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsLaunchAtLoginTests: XCTestCase {
    private let key = "Software\\YardletTests-\(UUID().uuidString)"

    private var entry: WindowsStartupEntry {
        WindowsStartupEntry(run: key + "\\Run", approved: key + "\\Approved", command: "\"C:\\Users\\가게 a\\YardletApp\\Yardlet.exe\"")
    }

    override func tearDown() async throws {
        _ = key.withCString(encodedAs: UTF16.self) { RegDeleteTreeW(HKEY_CURRENT_USER, $0) }
    }

    private func approve(_ first: UInt8) {
        var bytes: [UInt8] = [first] + [UInt8](repeating: 0, count: 11)
        let size = DWORD(bytes.count)
        let status = entry.approved.withCString(encodedAs: UTF16.self) { key in
            "Yardlet".withCString(encodedAs: UTF16.self) { RegSetKeyValueW(HKEY_CURRENT_USER, key, $0, DWORD(REG_BINARY), &bytes, size) }
        }
        XCTAssertEqual(status, LSTATUS(ERROR_SUCCESS))
    }

    func testItIsAddedAndTakenAwayAgain() {
        let launch = LaunchAtLogin(entry: entry)
        XCTAssertEqual(launch.isOn, false)
        XCTAssertNil(launch.set(true))
        XCTAssertEqual(launch.isOn, true)
        XCTAssertNil(launch.set(false))
        XCTAssertEqual(launch.isOn, false)
        XCTAssertNil(launch.set(false))
    }

    func testTurningItOffInTaskManagerCounts() {
        let launch = LaunchAtLogin(entry: entry)
        XCTAssertNil(launch.set(true))
        approve(3)
        launch.refresh()
        XCTAssertEqual(launch.isOn, false)
        XCTAssertNil(launch.set(true))
        XCTAssertEqual(launch.isOn, true)
        approve(2)
        launch.refresh()
        XCTAssertEqual(launch.isOn, true)
    }

    func testUninstallingLeavesTheEntryOfAnotherCopyThatIsStillThere() {
        let other = URL(filePath: "D:\\Portable\\current\\NativeHarnessClient.exe")
        XCTAssertTrue(entry.add())
        XCTAssertEqual(entry.uninstall(other, exists: { _ in true }), "startup entry: left another copy's")
        XCTAssertTrue(entry.isOn)
        XCTAssertEqual(entry.uninstall(other, exists: { _ in false }), "startup entry: removed")
        XCTAssertFalse(entry.isOn)
        XCTAssertTrue(entry.add())
        let own = URL(filePath: "C:\\Users\\가게 a\\YardletApp\\current\\NativeHarnessClient.exe")
        XCTAssertEqual(entry.uninstall(own, exists: { _ in true }), "startup entry: removed")
        XCTAssertFalse(entry.isOn)
    }

    func testTheEntryFollowsACopyThatWasMoved() throws {
        let moved = WindowsStartupEntry(run: entry.run, approved: entry.approved, command: "\"C:\\Tools\\Yardlet\\Yardlet.exe\"")
        XCTAssertFalse(moved.followMove(exists: { _ in false }), "Nobody turned it on")
        XCTAssertTrue(entry.add())
        XCTAssertFalse(moved.followMove(exists: { _ in true }), "Another copy that is still there keeps it")
        XCTAssertEqual(WindowsRegistry.text(entry.run, name: "Yardlet"), entry.command)
        approve(3)
        XCTAssertTrue(moved.followMove(exists: { _ in false }))
        XCTAssertEqual(WindowsRegistry.text(entry.run, name: "Yardlet"), moved.command)
        XCTAssertFalse(moved.isOn, "Turned off in Task Manager stays off")
        let away = WindowsStartupEntry(run: entry.run, approved: entry.approved, command: "\"\\\\nas\\team\\Yardlet.exe\"")
        XCTAssertTrue(away.add())
        XCTAssertFalse(moved.followMove(exists: { _ in false }), "A place that may only be away for now keeps it")
    }

    func testOnlyAnInstalledCopyCanStartAtLogin() {
        let installed = URL(filePath: "C:\\Users\\a\\AppData\\Local\\YardletApp\\current\\NativeHarnessClient.exe")
        XCTAssertEqual(WindowsStartupEntry.command(for: installed, exists: { _ in true }),
                       "\"C:\\Users\\a\\AppData\\Local\\YardletApp\\Yardlet.exe\"")
        XCTAssertNil(WindowsStartupEntry.command(for: installed, exists: { _ in false }))
        XCTAssertNil(WindowsStartupEntry.command(for: URL(filePath: "C:\\src\\debug\\NativeHarnessClient.exe"), exists: { _ in true }))
        XCTAssertNil(WindowsStartupEntry.command(for: nil))
        XCTAssertNil(LaunchAtLogin(entry: nil).isOn)
    }
}
