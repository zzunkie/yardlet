import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsHeldTitleBarTests: XCTestCase {
    private func makeWindow() throws -> HWND {
        try XCTUnwrap("STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, 0, 0, 0, 10, 10, nil, nil, nil, nil)
        })
    }

    func testAWindowIsHeldOnlyAsLongAsWindowsOwnLoopRuns() throws {
        let window = try makeWindow()
        defer { DestroyWindow(window) }
        let held = try XCTUnwrap(WindowsHeldTitleBar.follow(UInt64(UInt(bitPattern: window))))
        XCTAssertFalse(held.isHeld)
        _ = SendMessageW(window, UINT(WM_EXITSIZEMOVE), 0, 0)
        XCTAssertFalse(held.isHeld)
        _ = SendMessageW(window, UINT(WM_ENTERSIZEMOVE), 0, 0)
        XCTAssertTrue(held.isHeld)
        _ = SendMessageW(window, UINT(WM_ENTERMENULOOP), 0, 0)
        _ = SendMessageW(window, UINT(WM_EXITMENULOOP), 0, 0)
        XCTAssertTrue(held.isHeld)
        _ = SendMessageW(window, UINT(WM_EXITSIZEMOVE), 0, 0)
        XCTAssertFalse(held.isHeld)
    }

    func testAWindowBehindADialogOfThisThreadGoesOn() throws {
        let window = try makeWindow()
        defer { DestroyWindow(window) }
        let held = try XCTUnwrap(WindowsHeldTitleBar.follow(UInt64(UInt(bitPattern: window))))
        EnableWindow(window, true)
        XCTAssertFalse(held.isHeld)
        EnableWindow(window, false)
        XCTAssertTrue(held.isHeld)
        EnableWindow(window, false)
        _ = SendMessageW(window, UINT(WM_ENTERSIZEMOVE), 0, 0)
        EnableWindow(window, true)
        XCTAssertTrue(held.isHeld)
        _ = SendMessageW(window, UINT(WM_EXITSIZEMOVE), 0, 0)
        XCTAssertFalse(held.isHeld)
    }

    func testAWindowIsFollowedOnceAndForgottenWhenItGoes() throws {
        let window = try makeWindow()
        let handle = UInt64(UInt(bitPattern: window))
        let first = try XCTUnwrap(WindowsHeldTitleBar.follow(handle))
        XCTAssertTrue(WindowsHeldTitleBar.follow(handle) === first)
        _ = SendMessageW(window, UINT(WM_ENTERSIZEMOVE), 0, 0)
        DestroyWindow(window)
        XCTAssertFalse(first.isHeld)
        XCTAssertNil(WindowsHeldTitleBar.follow(handle))
    }
}
