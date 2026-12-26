import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsScheduleDaysTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        return calendar
    }

    private func date(_ words: String, _ calendar: Calendar) throws -> Date {
        let parts = words.split { "- :".contains($0) }.compactMap { Int($0) }
        return try XCTUnwrap(calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                                                hour: parts[3], minute: parts[4])))
    }

    private func words(_ date: Date, _ calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%d-%02d-%02d %02d:%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0, parts.hour ?? 0,
                      parts.minute ?? 0)
    }

    private func choices(_ part: ScheduleDatePart, for moment: String, now: String, in zone: String) throws -> [String] {
        let calendar = try calendar(zone)
        return try part.choices(for: date(moment, calendar), now: date(now, calendar), calendar: calendar)
            .map { words($0, calendar) }
    }

    func testTheDayTheClocksGoForwardIsOfferedOnce() throws {
        let days = try choices(.day, for: "2027-03-10 02:30", now: "2027-03-01 12:00", in: "America/New_York")
        XCTAssertEqual(days.map { String($0.prefix(10)) }, (1...31).map { String(format: "2027-03-%02d", $0) })
        XCTAssertTrue(days.enumerated().allSatisfy { $0.offset == 13 || $0.element.hasSuffix(" 02:30") }, "\(days)")
    }

    func testTheDayTheClocksGoBackIsOfferedOnce() throws {
        let days = try choices(.day, for: "2027-11-05 01:30", now: "2027-11-01 00:00", in: "America/New_York")
        XCTAssertEqual(days, (1...30).map { String(format: "2027-11-%02d 01:30", $0) })
    }

    func testTheLastDayOfAShorterMonthIsOffered() throws {
        XCTAssertEqual(try choices(.month, for: "2028-10-31 09:00", now: "2028-01-15 23:59", in: "Asia/Seoul"),
                       ["01-31", "02-29", "03-31", "04-30", "05-31", "06-30", "07-31", "08-31", "09-30", "10-31", "11-30",
                        "12-31"]
                           .map { "2028-\($0) 09:00" })
    }

    func testALeapDayComesBackInItsYears() throws {
        let years = try choices(.year, for: "2028-02-29 09:00", now: "2028-01-10 08:00", in: "Asia/Seoul")
        XCTAssertEqual(years.count, ScheduleDatePart.yearsAhead + 1)
        XCTAssertEqual(years.prefix(5).map { String($0.prefix(10)) },
                       ["2028-02-29", "2029-02-28", "2030-02-28", "2031-02-28", "2032-02-29"])
    }

    func testAPassedMomentKeepsItselfBesideTheDaysToCome() throws {
        let now = "2026-12-30 15:00"
        XCTAssertEqual(try choices(.day, for: "2026-12-10 09:07", now: now, in: "Asia/Seoul"),
                       ["2026-12-10 09:07", "2026-12-30 09:07", "2026-12-31 09:07"])
        XCTAssertEqual(try choices(.month, for: "2026-11-30 09:07", now: now, in: "Asia/Seoul"),
                       ["2026-11-30 09:07", "2026-12-30 09:07"])
        XCTAssertEqual(try choices(.year, for: "2025-06-15 09:07", now: now, in: "Asia/Seoul").prefix(3),
                       ["2025-06-15 09:07", "2026-12-30 09:07", "2027-06-15 09:07"])
    }

    func testTheYearGoesOnFromAMomentFarAhead() throws {
        let years = try choices(.year, for: "2060-01-01 00:00", now: "2026-12-31 23:59", in: "Asia/Seoul")
        XCTAssertEqual(years.count, 2_060 - 2_026 + 1)
        XCTAssertEqual(years.first, "2026-12-31 00:00")
        XCTAssertEqual(years.last, "2060-01-01 00:00")
    }

    func testMinutesAreReadInAnyDigits() {
        XCTAssertEqual(ScheduleClock.minute(from: "０７"), 7)
        XCTAssertEqual(ScheduleClock.minute(from: "\u{664}\u{665}"), 45)
        XCTAssertEqual(ScheduleClock.minute(from: "\t5 "), 5)
        for text in ["十", "5 5", "+5", "5.", "６０", "😀", "00000005"] { XCTAssertNil(ScheduleClock.minute(from: text), text) }
    }

    func testWordsInAPatternAreNoPartOfTheTime() {
        XCTAssertEqual(ScheduleClock.fields(of: "h 'o''clock' a"), ["h", "a"])
        XCTAssertEqual(ScheduleClock.fields(of: ""), [])
        let clock = ScheduleClock(pattern: "'at' h:mm b", periods: ["오전", "오후"])
        XCTAssertFalse(clock.startsWithPeriod)
        XCTAssertEqual(clock.periods, ["오전", "오후"])
        XCTAssertTrue(ScheduleClock(pattern: "B h시 mm분", periods: ["오전", "오후"]).startsWithPeriod)
    }
}
