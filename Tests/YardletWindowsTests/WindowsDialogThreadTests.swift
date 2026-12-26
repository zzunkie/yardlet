import Foundation
import WinSDK
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDialogThreadTests: XCTestCase {
    private let chosen = [URL(filePath: #"C:\shop\list.csv"#, directoryHint: .notDirectory)]

    private func waitUntil(_ isDone: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !isDone() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(isDone())
    }

    func testTheAppGoesOnWhileADialogIsOpen() async throws {
        let closes = DispatchSemaphore(value: 0), chosen = chosen
        let main = GetCurrentThreadId()
        let first = Task {
            await WindowsDialogThread.ask(over: 0) { owner in
                closes.wait()
                return owner == nil && GetCurrentThreadId() != main ? chosen : nil
            }
        }
        try await waitUntil { WindowsDialogThread.isOpen(over: 0) }
        let second = await WindowsDialogThread.ask(over: 0) { _ in chosen }
        XCTAssertNil(second)
        XCTAssertTrue(WindowsDialogThread.isOpen(over: 0))
        closes.signal()
        let answer = await first.value
        XCTAssertEqual(answer, chosen)
        XCTAssertFalse(WindowsDialogThread.isOpen(over: 0))
        let next = await WindowsDialogThread.ask(over: 0) { _ in nil }
        XCTAssertNil(next)
    }

    func testACancelledDialogAnswersAtOnceAndOnlyOnce() async throws {
        let closes = DispatchSemaphore(value: 0), chosen = chosen
        let asked = Task {
            await WindowsDialogThread.ask(over: 0) { _ in
                closes.wait()
                return chosen
            }
        }
        try await waitUntil { WindowsDialogThread.isOpen(over: 0) }
        WindowsDialogThread.cancelAll()
        WindowsDialogThread.cancel(over: 0)
        let answer = await asked.value
        XCTAssertNil(answer)
        XCTAssertTrue(WindowsDialogThread.isOpen(over: 0))
        closes.signal()
        try await waitUntil { !WindowsDialogThread.isOpen(over: 0) }
    }

    func testNothingOpensOverAWindowThatIsGone() async throws {
        let window = try XCTUnwrap("STATIC".withCString(encodedAs: UTF16.self) {
            CreateWindowExW(0, $0, nil, 0, 0, 0, 10, 10, nil, nil, nil, nil)
        })
        DestroyWindow(window)
        let chosen = chosen
        let answer = await WindowsDialogThread.ask(over: UInt64(UInt(bitPattern: window))) { _ in chosen }
        XCTAssertNil(answer)
    }
}
