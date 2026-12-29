import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsCalendarSlotTests: XCTestCase {
    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: zone))
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private func date(_ calendar: Calendar, _ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
    }

    private func schedule(_ trigger: ScheduleTrigger, since createdAt: Date) -> ScheduledTask {
        ScheduledTask(name: "Check", prompt: "-", trigger: trigger, destination: ScheduleDestination(harness: .codex),
                      createdAt: createdAt)
    }

    private func oneByOne(_ schedule: ScheduledTask, in range: DateInterval, calendar: Calendar) -> [Date] {
        var slots: [Date] = []
        var cursor = max(range.start, calendar.startOfMinute(schedule.createdAt)).addingTimeInterval(-0.001)
        while slots.count < 200, let next = schedule.trigger.nextSlot(after: cursor, calendar: calendar), next < range.end {
            slots.append(next)
            cursor = next
        }
        return slots
    }

    private func compareAYear(in zone: String) throws {
        let calendar = try calendar(zone), start = try date(calendar, 2026, 1, 1)
        let times = [(0, 0), (0, 30), (2, 30), (23, 59)].map { ScheduleTime(hour: $0.0, minute: $0.1) }
        let triggers: [ScheduleTrigger] = [
            .daily(ScheduleTime(hour: 0, minute: 0)), .daily(times.reversed()),
            .weekly(days: [.sunday], time: ScheduleTime(hour: 2, minute: 30)), .weekly(days: ScheduleWeekday.weekdays, times: times),
            .interval(hours: 1, anchor: start.addingTimeInterval(1_800), days: []),
            .interval(hours: 7, anchor: start, days: [.saturday, .sunday]), .once(try date(calendar, 2026, 7, 1, 9)),
        ]
        let tasks = triggers.map { schedule($0, since: start.addingTimeInterval(-86_400)) }
        func compare(from first: Date, days: Int, isLater: Bool) throws -> Int {
            let range = DateInterval(start: first, end: try XCTUnwrap(calendar.date(byAdding: .day, value: days, to: first)))
            let now = first.addingTimeInterval(isLater ? 9_000 : 0)
            return tasks.reduce(0) { count, task in
                let slots = CalendarScheduleSlot.toCome(CalendarScheduleSlot.slots(of: [task], in: range, calendar: calendar), from: now)
                XCTAssertEqual(slots.map(\.at), oneByOne(task, in: DateInterval(start: now, end: range.end), calendar: calendar),
                               "\(zone) \(first) \(task.trigger)")
                return count + slots.count
            }
        }
        var day = start, compared = 0
        for index in 0..<365 {
            compared += try compare(from: day, days: 1, isLater: !index.isMultiple(of: 2))
            if index.isMultiple(of: 28) { compared += try compare(from: day, days: 7, isLater: true) }
            day = calendar.startOfDay(for: try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day)))
        }
        XCTAssertGreaterThan(compared, 10_000)
    }

    func testAYearOfRunsIsTheSameWithoutSummerTime() throws { try compareAYear(in: "Asia/Seoul") }

    func testAYearOfRunsIsTheSameWhereTheClockChangesAtTwo() throws { try compareAYear(in: "America/Los_Angeles") }

    func testAYearOfRunsIsTheSameWhereTheClockChangesAtMidnight() throws { try compareAYear(in: "America/Havana") }

    func testAScheduleThatIsNewShowsNoRunsBeforeIt() throws {
        let calendar = try calendar("Asia/Seoul"), day = try date(calendar, 2026, 10, 12)
        let task = schedule(.daily([ScheduleTime(hour: 9, minute: 0), ScheduleTime(hour: 15, minute: 0)]),
                            since: day.addingTimeInterval(9 * 3_600 + 20))
        let slots = CalendarScheduleSlot.slots(of: [task], in: DateInterval(start: day, duration: 86_400), calendar: calendar)
        XCTAssertEqual(slots.map(\.at), [9.0, 15].map { day.addingTimeInterval($0 * 3_600) })
        var later = task
        later.createdAt = day.addingTimeInterval(9 * 3_600 + 60)
        XCTAssertEqual(CalendarScheduleSlot.slots(of: [later], in: DateInterval(start: day, duration: 86_400), calendar: calendar)
            .map(\.at), [day.addingTimeInterval(15 * 3_600)])
    }

    func testRunsAreWorkedOutOnceUntilAScheduleOrTheDayChanges() throws {
        let seoul = try calendar("Asia/Seoul"), day = try date(seoul, 2026, 10, 12)
        let week = DateInterval(start: day, duration: 7 * 86_400)
        let tomorrow = DateInterval(start: day.addingTimeInterval(86_400), duration: 7 * 86_400)
        var tasks = [schedule(.daily(ScheduleTime(hour: 0, minute: 0)), since: day.addingTimeInterval(-86_400)),
                     schedule(.daily(ScheduleTime(hour: 9, minute: 0)), since: day.addingTimeInterval(-86_400))]
        var kept = CalendarKeptSlots()
        func counts(_ ranges: [DateInterval], _ calendar: Calendar) -> [Int] {
            kept.slots(of: tasks, in: ranges, calendar: calendar).map(\.count)
        }
        XCTAssertEqual(counts([week, week], seoul), [14, 14])
        XCTAssertEqual(kept.reads, 1)
        tasks[0].state.scanFloor = day
        XCTAssertEqual(counts([week, tomorrow], seoul), [14, 14])
        XCTAssertEqual(kept.reads, 2)
        XCTAssertEqual(counts([week, tomorrow], seoul), [14, 14])
        XCTAssertEqual(kept.reads, 2)

        tasks[1].isEnabled = false
        XCTAssertEqual(counts([week], seoul), [7])
        tasks[1].isEnabled = true
        tasks[1].trigger = .weekly(days: [.monday], time: ScheduleTime(hour: 9, minute: 0))
        XCTAssertEqual(counts([week], seoul), [8])
        tasks[1].name = "Report"
        XCTAssertEqual(kept.slots(of: tasks, in: [week], calendar: seoul)[0].filter { $0.name == "Report" }.count, 1)
        tasks.remove(at: 0)
        XCTAssertEqual(counts([week], seoul), [1])
        let before = kept.reads
        _ = counts([week], try calendar("America/Los_Angeles"))
        XCTAssertEqual(kept.reads, before + 1)
    }
}
