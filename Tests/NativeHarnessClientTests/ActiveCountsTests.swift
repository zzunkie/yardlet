import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class ActiveCountsTests: XCTestCase {
    private final class Sent: @unchecked Sendable {
        private let lock = NSLock()
        private var pings: [ActiveCounter.Ping] = []
        var delivers = true

        func record(_ ping: ActiveCounter.Ping) -> Bool {
            lock.withLock {
                pings.append(ping)
                return delivers
            }
        }

        var all: [ActiveCounter.Ping] { lock.withLock { pings } }
    }

    private func utc(_ text: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: text))
    }

    private func counter(_ defaults: UserDefaults, sent: Sent, now: @escaping () -> Date = Date.init,
                         firstCheck: Duration = .seconds(300), interval: Duration = .seconds(3600)) -> ActiveCounter {
        ActiveCounter(platform: "macos", version: "0.11.32", defaults: defaults, firstCheck: firstCheck,
                      interval: interval, now: now, send: { sent.record($0) })
    }

    func testPeriodsAreUTCDaysISOWeeksAndMonthsAcrossTheYearsEnd() throws {
        let cases: [(String, String, String, String)] = [
            ("2025-12-29T00:00:00Z", "2025-12-29", "2026-W01", "2025-12"),
            ("2026-12-31T12:00:00Z", "2026-12-31", "2026-W53", "2026-12"),
            ("2027-01-01T00:00:00Z", "2027-01-01", "2026-W53", "2027-01"),
            ("2026-12-31T23:30:00-05:00", "2027-01-01", "2026-W53", "2027-01"),
            ("2027-01-04T00:00:00Z", "2027-01-04", "2027-W01", "2027-01"),
        ]
        for (instant, day, week, month) in cases {
            let periods = ActivePeriods(try utc(instant))
            XCTAssertEqual([periods.day, periods.week, periods.month], [day, week, month], instant)
        }
    }

    func testAPingCarriesOnlyNewPeriodsAndIsRecordedOnlyWhenDelivered() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("ActiveCountsTests.periods")))
        let sent = Sent()
        var now = try utc("2026-12-30T10:00:00Z")
        let counter = counter(defaults, sent: sent, now: { now })

        sent.delivers = false
        await counter.check()
        XCTAssertNil(defaults.string(forKey: ActiveCountPreference.dayKey), "A failed ping records nothing")
        sent.delivers = true
        await counter.check()
        await counter.check()
        now = try utc("2026-12-31T08:00:00Z")
        await counter.check()
        now = try utc("2027-01-01T08:00:00Z")
        await counter.check()
        now = try utc("2027-01-04T08:00:00Z")
        await counter.check()

        XCTAssertEqual(sent.all.map { [$0.d, $0.w, $0.m] }, [
            [true, true, true], [true, true, true],
            [true, false, false],
            [true, false, true],
            [true, true, false],
        ])
        XCTAssertTrue(sent.all.allSatisfy { $0.platform == "macos" && $0.version == "0.11.32" })
        XCTAssertEqual(defaults.string(forKey: ActiveCountPreference.weekKey), "2027-W01")
    }

    func testTheFirstCheckWaitsAndTurningOffStopsAndForgets() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("ActiveCountsTests.loop")))
        let sent = Sent()
        let waiting = counter(defaults, sent: sent)
        waiting.start()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(sent.all.isEmpty, "Nothing is sent before the first check")
        waiting.stop()

        let counter = counter(defaults, sent: sent, firstCheck: .milliseconds(20), interval: .milliseconds(20))
        counter.start()
        try await waitUntil { defaults.string(forKey: ActiveCountPreference.monthKey) != nil }
        XCTAssertEqual(sent.all.count, 1, "Later checks in the same day send nothing")

        ActiveCountPreference.setOn(false, in: defaults)
        XCTAssertFalse(counter.isRunning)
        XCTAssertTrue(ActiveCountPreference.periodKeys.allSatisfy { defaults.object(forKey: $0) == nil })
        await counter.check()
        XCTAssertEqual(sent.all.count, 1)
        XCTAssertEqual(YardletSetting.anonymousActiveCounts.value(in: YardletSettingsContext(defaults: defaults)),
                       YardletSetting.off)

        _ = await YardletSetting.anonymousActiveCounts.set(YardletSetting.on, in: YardletSettingsContext(defaults: defaults))
        XCTAssertTrue(counter.isRunning)
        try await waitUntil { sent.all.count == 2 }
        counter.stop()
    }

    func testOnlyAReleaseOutsideTestsQAAndCISends() throws {
        XCTAssertNil(ActiveCounter.release(version: "0.11.32", isRelease: true, environment: [:]), "Tests never send")
        XCTAssertNil(ActiveCounter.release(version: "0.11.32", isRelease: false, environment: [:]))
        for valid in ["0.11.32", "1.0", "1.2.3.4"] { XCTAssertTrue(ActiveCounter.isVersion(valid), valid) }
        for invalid in ["1", "0.11.32-beta", "1.2.3.4.5", "12345.0", "1..2", "١.٢"] {
            XCTAssertFalse(ActiveCounter.isVersion(invalid), invalid)
        }
    }

    func testThePingIsAnAnonymousJSONPostToTheSite() throws {
        let ping = ActiveCounter.Ping(platform: "windows", arch: "x86_64", version: "0.11.32", d: true, w: false, m: true)
        let request = ActiveCounter.request(for: ping)
        XCTAssertEqual(request.url?.absoluteString, "https://yardlet.app/_p")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.timeoutInterval, 15)
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Yardlet/0.11.32")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["platform", "arch", "version", "d", "w", "m"])
        XCTAssertLessThanOrEqual(try XCTUnwrap(request.httpBody).count, 256)
    }
}
