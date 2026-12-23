import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsLaunchAtLoginTests: XCTestCase {
    private let key = "Software\\YardletTests-\(UUID().uuidString)"

    private var entry: WindowsStartupEntry {
        WindowsStartupEntry(run: key + "\\Run", approved: key + "\\Approved", command: "\"C:\\Users\\정기 a\\YardletApp\\Yardlet.exe\"")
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
