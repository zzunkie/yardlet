import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignCalendarTests: XCTestCase {
    private let accent = ThemeRGB(red: 0, green: 95, blue: 184)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }

    private var day: Date { calendar.startOfDay(for: Date(timeIntervalSince1970: 1_790_002_800)) }

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func event(_ id: String, from start: Double, to end: Double, place: String? = nil, isAllDay: Bool = false,
                       response: CalendarResponse? = nil) -> CalendarEvent {
        let key = CalendarEventKey(calendar: CalendarKey(accountID: UUID(), calendarID: "work"), eventID: id)
        var event = CalendarEvent(id: key, title: id, start: day.addingTimeInterval(start * 3_600),
                                  end: day.addingTimeInterval(end * 3_600), isAllDay: isAllDay, response: response)
        event.location = place
        return event
    }

    private func shown(_ events: [CalendarEvent], look: CalendarLook) throws -> CalendarDaysGrid.Day {
        let blocks = CalendarBlocks(calendar: calendar, colors: [:], accent: accent, isDark: false,
                                    opensSchedules: true, look: look)
        return try XCTUnwrap(blocks.grid([day], today: day, events: events, slots: [], now: day).days.first)
    }

    func testTheCalendarKeepsItsSizesUntilItsPartIsShown() {
        XCTAssertEqual(CalendarLook.current, .plain)
        NewDesign.isOn = true
        NewDesign.parts = [.colors]
        XCTAssertEqual(CalendarLook.current, .plain)
        NewDesign.parts = [.calendar]
        XCTAssertEqual(CalendarLook.current, .design)
        let plain = CalendarLook.plain, design = CalendarLook.design
        XCTAssertEqual([plain.gutter, plain.perHour, plain.nameHeight, plain.shortest, plain.listRow], [60, 46, 40, 18, 30])
        XCTAssertEqual([design.gutter, design.perHour, design.nameHeight, design.shortest, design.listRow], [66, 54, 44, 20, 32])
    }

    func testTheRowAboveTheHoursGoesOnlyInTheNewDesign() {
        let plain = CalendarLook.plain, design = CalendarLook.design
        XCTAssertEqual([0, 1, 3].map { plain.allDayHeight(rows: $0, scale: 1) }, [26, 28, 72])
        XCTAssertEqual(plain.allDayHeight(rows: 0, scale: 2), 52)
        XCTAssertEqual([0, 1, 3].map { design.allDayHeight(rows: $0, scale: 1) }, [0, 30, 74])
        XCTAssertEqual(design.allDayHeight(rows: 1, scale: 2), 50)
    }

    func testAnEventSaysItsTimeAndPlaceWhereBothFit() throws {
        let events = [event("half", from: 9, to: 9.5, place: "Room 1"), event("hour", from: 10, to: 11, place: " Room 2 "),
                      event("bare", from: 12, to: 14, place: " ")]
        func time(_ event: CalendarEvent) -> String { CalendarText.time(event.start, calendar: calendar) }
        let design = try shown(events, look: .design).items.map(\.block)
        XCTAssertEqual(design.map(\.time), [nil, time(events[1]) + " · Room 2", time(events[2])])
        XCTAssertEqual(design.map(\.lines), [1, 1, 1])
        XCTAssertEqual(design.map(\.tip), ["half", "hour", "bare"])
        let plain = try shown(events, look: .plain).items.map(\.block)
        XCTAssertEqual(plain.map(\.time), [nil, time(events[1]), time(events[2])])
        XCTAssertEqual(plain.map(\.lines), [1, 1, 2])
        XCTAssertEqual(plain.map(\.tip), [nil, nil, nil])
        XCTAssertEqual(plain.map(\.name), design.map(\.name))
    }

    func testAllDayEventsAndNamesStayTheSameInBothDesigns() throws {
        let events = [event("Holiday", from: 0, to: 24, isAllDay: true, response: .needsAction)]
        let design = try shown(events, look: .design), plain = try shown(events, look: .plain)
        XCTAssertEqual(design.name, CalendarText.dayName(day, calendar: calendar))
        XCTAssertEqual(design.name, plain.name)
        XCTAssertEqual(design.allDay.map(\.block.name), plain.allDay.map(\.block.name))
        XCTAssertEqual(design.allDay.map(\.block.awaitsAnswer), [true])
        XCTAssertEqual(design.allDay.first?.block.tip, "Holiday")
    }

    func testABlockKeepsItsOldShapeBesideTheNewOne() {
        let kinds: [CalendarBlock.Kind] = [.event, .allDay, .run, .recurring]
        let plain = kinds.map { CalendarBlockLook($0, isDesign: false) }
        let design = kinds.map { CalendarBlockLook($0, isDesign: true) }
        XCTAssertEqual(plain.map(\.radius), [6, 6, 6, 6])
        XCTAssertEqual(plain.map(\.titleSize), [12, 11.5, 10.5, 11])
        XCTAssertEqual(plain.map(\.leading), [8, 8, 6, 6])
        XCTAssertEqual(plain.map(\.trailing), [5, 5, 3, 5])
        XCTAssertEqual(design.map(\.radius), [9, 7, 7, 7])
        XCTAssertEqual(design.map(\.titleSize), [12, 12, 12, 11])
        XCTAssertEqual(design.map(\.leading), [11, 11, 7, 6])
    }
}
