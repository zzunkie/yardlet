import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsReturnToScreenTests: XCTestCase {
    private final class Report: @unchecked Sendable {
        var hasWindow = false
        var isOnScreen: [Bool] = []
        var sizes: [[LONG]] = []
        var places: [[LONG]] = []

        func note(_ window: HWND) {
            var rect = RECT()
            GetWindowRect(window, &rect)
            isOnScreen.append(MonitorFromWindow(window, DWORD(MONITOR_DEFAULTTONULL)) != nil)
            sizes.append([rect.right - rect.left, rect.bottom - rect.top])
            places.append([rect.left, rect.top])
        }
    }

    private func report(style: Int32 = 0, _ steps: @escaping @Sendable (HWND, Report) -> Void) -> Report {
        let report = Report(), finished = DispatchSemaphore(value: 0)
        let thread = Thread {
            defer { finished.signal() }
            let desktop = "YardletTests\(GetCurrentProcessId())".withCString(encodedAs: UTF16.self) {
                CreateDesktopW($0, nil, nil, 0, DWORD(GENERIC_ALL), nil)
            }
            guard let desktop, SetThreadDesktop(desktop) else { return }
            let window = "STATIC".withCString(encodedAs: UTF16.self) {
                CreateWindowExW(DWORD(style), $0, $0, DWORD(WS_OVERLAPPEDWINDOW), 100, 100, 640, 480, nil, nil, GetModuleHandleW(nil), nil)
            }
            guard let window else { return }
            report.hasWindow = true
            steps(window, report)
            DestroyWindow(window)
        }
        thread.start()
        finished.wait()
        return report
    }

    func testAWindowWhoseMonitorIsGoneComesBackOntoAScreen() throws {
        let report = report { window, report in
            for _ in 0..<2 {
                SetWindowPos(window, nil, -30_000, 300, 0, 0, UINT(SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOZORDER))
                report.note(window)
                WindowsForeground.returnToScreen(window)
                report.note(window)
                ShowWindow(window, SW_HIDE)
            }
        }
        try XCTSkipUnless(report.hasWindow, "This session gives no desktop of its own")
        XCTAssertEqual(report.isOnScreen, [false, true, false, true])
        XCTAssertEqual(Set(report.sizes), [[640, 480]])
    }

    func testAShownWindowComesBackWhateverItsKind() throws {
        for style in [0, WS_EX_TOOLWINDOW, WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE] {
            for start in [(LONG(-30_000), LONG(300)), (300, 30_000), (30_000, -30_000)] {
                let report = report(style: Int32(style)) { window, report in
                    _ = ShowWindow(window, SW_SHOWNOACTIVATE)
                    SetWindowPos(window, nil, start.0, start.1, 0, 0, UINT(SWP_NOSIZE | SWP_NOACTIVATE | SWP_NOZORDER))
                    report.note(window)
                    WindowsForeground.returnToScreen(window)
                    report.note(window)
                }
                try XCTSkipUnless(report.hasWindow, "This session gives no desktop of its own")
                XCTAssertEqual(report.isOnScreen, [false, true], "\(style) \(start)")
                XCTAssertEqual(Set(report.sizes), [[640, 480]], "\(style) \(start)")
            }
        }
    }

    func testAWindowOnAScreenStaysWhereItIs() throws {
        let report = report { window, report in
            report.note(window)
            WindowsForeground.returnToScreen(window)
            report.note(window)
        }
        try XCTSkipUnless(report.hasWindow, "This session gives no desktop of its own")
        XCTAssertEqual(report.places, [[100, 100], [100, 100]])
    }
}
