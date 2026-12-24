import Foundation
import Synchronization
import WinSDK
import XCTest
@testable import NativeHarnessClient

final class WindowsHangWatchTests: XCTestCase {
    private final class Told: Sendable {
        let hangs = Mutex<[WindowsHang]>([])
    }

    private func watched(_ limits: WindowsHangWatch.Limits, reports: Int = 0,
                         _ work: (WindowsHangWatch) -> Void) -> [WindowsHang] {
        let told = Told()
        let watch = WindowsHangWatch(limits: limits) { hang in told.hangs.withLock { $0.append(hang) } }
        XCTAssertTrue(watch.start())
        work(watch)
        watch.turned(busy: false)
        answerMessages(for: 400)
        for _ in 0..<100 where told.hangs.withLock({ $0.count }) < reports { answerMessages(for: 100) }
        watch.stop()
        return told.hangs.withLock { $0 }
    }

    private func answerMessages(for milliseconds: Int) {
        let end = Date(timeIntervalSinceNow: Double(milliseconds) / 1000)
        var message = MSG()
        while Date() < end {
            while PeekMessageW(&message, nil, 0, 0, UINT(PM_REMOVE)) { DispatchMessageW(&message) }
            Sleep(5)
        }
    }

    func testAStandstillIsToldWithItsLength() throws {
        let hangs = watched(.init(asksAfter: 100, reportsFrom: 200, reportsOngoingFrom: 400), reports: 2) { watch in
            watch.turned(busy: true)
            Sleep(3_000)
        }
        XCTAssertEqual(hangs.map(\.isOngoing), [true, false])
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(hangs.first).milliseconds, 400)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(hangs.last).milliseconds, 2_950)
    }

    func testAnOpenMenuAndShortWorkAreNotStandstills() {
        let hangs = watched(.init(asksAfter: 100, reportsFrom: 3_000, reportsOngoingFrom: 10_000)) { watch in
            for _ in 0..<3 {
                watch.turned(busy: true)
                Sleep(50)
                watch.turned(busy: false)
            }
            watch.turned(busy: true)
            answerMessages(for: 4_000)
        }
        XCTAssertEqual(hangs, [])
    }

    func testTheLineSaysOnlyWhenAndHowLong() {
        let hang = WindowsHang(began: Date(timeIntervalSince1970: 0), milliseconds: 2_345)
        XCTAssertTrue(hang.line(app: "1.2.3").hasSuffix(" main thread busy 2345 ms (Yardlet 1.2.3)"))
        let ongoing = WindowsHang(began: Date(timeIntervalSince1970: 0), milliseconds: 10_000, isOngoing: true)
        XCTAssertTrue(ongoing.line(app: "1.2.3").hasSuffix(" main thread busy 10000 ms and still busy (Yardlet 1.2.3)"))
    }
}
