import Foundation
import XCTest
@testable import NativeHarnessClient

final class HomeDayTests: XCTestCase {
    private var seoul: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, _ second: Int = 0) -> Date {
        seoul.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute, second: second))!
    }

    func testTheDateSetsOnlyTheWeekdayApartInEachLanguage() {
        let day = date(30, 9)
        let korean = HomeDay.parts(of: day, locale: Locale(identifier: "ko_KR"), calendar: seoul)
        XCTAssertEqual(korean.map(\.text).joined(), "12월 30일 수요일")
        XCTAssertEqual(korean.filter(\.isWeekday).map(\.text), ["수요일"])
        XCTAssertFalse(korean[0].isWeekday)

        let english = HomeDay.parts(of: day, locale: Locale(identifier: "en_US"), calendar: seoul)
        XCTAssertEqual(english.map(\.text).joined(), "Wednesday, December 30")
        XCTAssertEqual(english.filter(\.isWeekday).map(\.text), ["Wednesday"])
        XCTAssertTrue(english[0].isWeekday)
    }

    func testTheDateTurnsOverAtMidnight() {
        let late = date(30, 23, 59, 30)
        XCTAssertEqual(HomeDay.nextMidnight(after: late, calendar: seoul), date(31, 0))
        XCTAssertEqual(HomeDay.start(of: late, calendar: seoul), date(30, 0))
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(HomeDay.spoken(HomeDay.nextMidnight(after: late, calendar: seoul), locale: english, calendar: seoul),
                       "Thursday, December 31")
    }

    func testTheTitleBarShowsTheDateOnceTheBigDateScrollsAway() {
        XCTAssertFalse(HomeDay.showsCompactDate(scrolledBy: 0, dateBottom: 60))
        XCTAssertFalse(HomeDay.showsCompactDate(scrolledBy: 59, dateBottom: 60))
        XCTAssertTrue(HomeDay.showsCompactDate(scrolledBy: 60, dateBottom: 60))
        XCTAssertFalse(HomeDay.showsCompactDate(scrolledBy: 200, dateBottom: 0), "Not before the date is laid out")
    }

    @MainActor func testTheTitleBarsDateFollowsTheDayOnlyWhileItShows() {
        let state = HomeTitleState()
        state.dayTurned(to: date(31, 0))
        XCTAssertNil(state.compactDate)
        state.compactDate = date(30, 23, 59)
        state.dayTurned(to: date(31, 0))
        XCTAssertEqual(state.compactDate, date(31, 0))
    }

    func testTheNextEventIsTheFirstOneStillAheadToday() {
        let key = CalendarKey(accountID: UUID(), calendarID: "work")
        func event(_ title: String, _ start: Date, hours: Double = 1, allDay: Bool = false) -> CalendarEvent {
            CalendarEvent(id: CalendarEventKey(calendar: key, eventID: title), title: title, start: start,
                          end: start.addingTimeInterval(hours * 3_600), isAllDay: allDay)
        }
        let now = date(30, 10, 30)
        let events = [
            event("Standup", date(30, 9)),
            event("Holiday", date(30, 0), hours: 24, allDay: true),
            event("Dinner", date(30, 19)),
            event("Customer call", date(30, 11)),
            event("Tomorrow", date(31, 9)),
            event("Review", date(30, 14)),
        ]
        let next = HomeDay.nextEvent(in: events, now: now, calendar: seoul)
        XCTAssertEqual(next?.event.title, "Customer call")
        XCTAssertEqual(next?.more, 2)
        XCTAssertNil(HomeDay.nextEvent(in: events, now: date(30, 22), calendar: seoul))
    }

    func testFinishedSubtasksOfOneTaskShareARow() {
        func task(_ title: String, parent: SessionRecord? = nil) -> SessionRecord {
            SessionRecord(harness: .codex, workspaceURL: URL(filePath: "/tmp/home-day"),
                          runtimeExecutableURL: URL(filePath: "/tmp/runtime"), title: title, parentTaskID: parent?.id)
        }
        let coordinator = task("Coordinate")
        let first = task("First", parent: coordinator)
        let middle = task("Middle", parent: coordinator)
        let nested = task("Nested", parent: middle)
        let alone = task("Alone")
        let lonely = task("Only child", parent: alone)
        let sessions = [coordinator, first, middle, nested, alone, lonely]

        let rows = HomeNewsRow.rows(finished: [alone, first, lonely, nested], among: sessions)
        XCTAssertEqual(rows, [.reply(alone), .family(parent: coordinator, children: [first, nested]), .reply(lonely)])
    }
}
