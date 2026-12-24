import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsScheduleEditorTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }()

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func days(_ dates: [Date]) -> [String] {
        dates.map {
            let parts = calendar.dateComponents([.year, .month, .day], from: $0)
            return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
        }
    }

    func testTheClockOffersTheHoursOfTheRegion() {
        let whole = ScheduleClock(pattern: "HH:mm", periods: ["AM", "PM"])
        XCTAssertEqual(whole.periods, [])
        XCTAssertEqual(whole.hours.count, 24)
        XCTAssertEqual(whole.hours.first, "00")
        XCTAssertEqual(whole.hour(whole.hourIndex(of: .init(hour: 17, minute: 5)), period: 0), 17)

        let half = ScheduleClock(pattern: "h:mm a", periods: ["AM", "PM"])
        XCTAssertEqual(half.periods, ["AM", "PM"])
        XCTAssertFalse(half.startsWithPeriod)
        XCTAssertEqual(half.hours, ["12", "1", "2", "3", "4", "5", "6", "7", "8", "9", "10", "11"])
        for hour in 0..<24 {
            let time = ScheduleTime(hour: hour, minute: 0)
            XCTAssertEqual(half.hour(half.hourIndex(of: time), period: half.periodIndex(of: time)), hour)
        }
        XCTAssertEqual(half.hours[half.hourIndex(of: .init(hour: 12, minute: 0))], "12")
        XCTAssertTrue(ScheduleClock(pattern: "a h:mm", periods: ["오전", "오후"]).startsWithPeriod)
        XCTAssertEqual(ScheduleClock(pattern: "HH 'h' mm", periods: ["AM", "PM"]).periods, [])
    }

    func testAMinuteIsOneOrTwoDigitsBelowSixty() {
        XCTAssertEqual(ScheduleClock.minute(from: "07"), 7)
        XCTAssertEqual(ScheduleClock.minute(from: "7"), 7)
        XCTAssertEqual(ScheduleClock.minute(from: " 59 "), 59)
        for text in ["", "60", "007", "-1", "1a", "½"] { XCTAssertNil(ScheduleClock.minute(from: text), text) }
    }

    func testTheDateIsAskedInTheOrderOfTheRegion() {
        XCTAssertEqual(ScheduleDatePart.ordered(pattern: "y년 MMM d일"), [.year, .month, .day])
        XCTAssertEqual(ScheduleDatePart.ordered(pattern: "MMM d, y"), [.month, .day, .year])
        XCTAssertEqual(ScheduleDatePart.ordered(pattern: "d 'de' MMM 'de' y"), [.day, .month, .year])
    }

    func testOnlyDaysFromTodayOnAreOffered() throws {
        let now = try date(2026, 12, 30, 15), moment = try date(2026, 12, 31, 9, 7)
        XCTAssertEqual(days(ScheduleDatePart.day.choices(for: moment, now: now, calendar: calendar)), ["2026-12-30", "2026-12-31"])
        XCTAssertEqual(days(ScheduleDatePart.month.choices(for: moment, now: now, calendar: calendar)), ["2026-12-31"])
        let years = ScheduleDatePart.year.choices(for: moment, now: now, calendar: calendar)
        XCTAssertEqual(years.count, ScheduleDatePart.yearsAhead + 1)
        XCTAssertEqual(days(years).last, "2036-12-31")
        XCTAssertEqual(calendar.component(.minute, from: years[5]), 7)
    }

    func testAnotherMonthKeepsADayItHasAndNeverGoesBeforeToday() throws {
        let now = try date(2027, 1, 20, 15), late = try date(2027, 3, 31, 9)
        XCTAssertEqual(days(ScheduleDatePart.month.choices(for: late, now: now, calendar: calendar)).prefix(4),
                       ["2027-1-31", "2027-2-28", "2027-3-31", "2027-4-30"])
        let early = try date(2027, 2, 3, 9, 41)
        let january = try XCTUnwrap(ScheduleDatePart.month.choices(for: early, now: now, calendar: calendar).first)
        XCTAssertEqual(january, try date(2027, 1, 20, 9, 41))
    }

    func testAScheduleRunsInThePlaceThatWasChosen() {
        let id = UUID()
        let places: [ScheduleDraft.Place] = [
            .project(id), .folder(#"C:\work\project:shop"#), .folder(#"\\server\share\가게"#), .folder("chat"),
            .folder("project:\(id)"), .chat,
        ]
        XCTAssertEqual(places.map { ScheduleEditorDialog.place(from: ScheduleEditorDialog.placeKey($0)) }, places)
        XCTAssertEqual(Set(places.map(ScheduleEditorDialog.placeKey)).count, places.count)
        XCTAssertEqual(ScheduleEditorDialog.place(from: "project:gone"), .chat)
    }

    func testTasksAreFoundByTheirTitleAndProject() {
        let items = [("Tidy the notes", "Garden"), ("Water plants", "Garden"), ("Notes of today", "House")].map {
            ScheduleTaskPicker.Item(id: UUID(), title: $0.0, place: $0.1, harness: .codex)
        }
        XCTAssertEqual(ScheduleTaskPicker.found(items, query: "  "), items)
        XCTAssertEqual(ScheduleTaskPicker.found(items, query: "notes"), [items[0], items[2]])
        XCTAssertEqual(ScheduleTaskPicker.found(items, query: "NOTES gard"), [items[0]])
        XCTAssertEqual(ScheduleTaskPicker.found(items, query: "nothing"), [])
    }
}
