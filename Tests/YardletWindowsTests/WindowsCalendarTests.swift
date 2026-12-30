import Foundation
import XCTest
@testable import NativeHarnessClient

private actor ShakyCalendar: CalendarAccountTransport {
    private let listed: [CalendarInfo]
    private var refused: Set<String> = []
    private var isAway = false
    private var reason = CalendarFailure.Kind.unavailable
    private var kept: [CalendarEvent] = []

    init(listed: [CalendarInfo]) { self.listed = listed }

    func refuse(_ ids: Set<String>) { refused = ids }
    func goAway(_ away: Bool, kind: CalendarFailure.Kind = .unavailable) {
        isAway = away
        reason = kind
    }
    func keep(_ events: [CalendarEvent]) { kept = events }
    func calendars() async throws -> [CalendarInfo] {
        if isAway { throw CalendarFailure(kind: reason, message: "No connection.") }
        return listed
    }
    func events(in calendar: CalendarInfo, from start: Date, to end: Date) async throws -> [CalendarEvent] {
        if refused.contains(calendar.id.calendarID) { throw CalendarFailure(kind: .unavailable, message: "No connection.") }
        return calendar.id.calendarID == "Work" ? kept : []
    }
    func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws {}
}

@MainActor
final class WindowsCalendarTests: XCTestCase {
    private let account = CalendarAccount(id: UUID(), provider: .google, address: "dana@example.com")
    private let day = Date(timeIntervalSince1970: 1_790_002_800)
    private let accent = ThemeRGB(red: 0, green: 95, blue: 184)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 1
        return calendar
    }

    private func at(_ hours: Double, on day: Date? = nil) -> Date {
        calendar.startOfDay(for: day ?? self.day).addingTimeInterval(hours * 3_600)
    }

    private func event(_ id: String, from start: Date, to end: Date, isAllDay: Bool = false,
                       response: CalendarResponse? = nil) -> CalendarEvent {
        let work = CalendarKey(accountID: account.id, calendarID: "work")
        return CalendarEvent(id: CalendarEventKey(calendar: work, eventID: id), title: id, start: start, end: end,
                             isAllDay: isAllDay, response: response)
    }

    private func blocks(selection: CalendarEventKey? = nil, opensSchedules: Bool = true) -> CalendarBlocks {
        CalendarBlocks(calendar: calendar, colors: [:], accent: accent, selection: selection, isDark: false,
                       opensSchedules: opensSchedules)
    }

    func testTheGridIsToldHowMuchLargerWordsAre() {
        var large = blocks()
        XCTAssertEqual(large.grid([at(0)], today: at(0), events: [], slots: [], now: at(12)).scale, 1)
        large.scale = 2
        XCTAssertEqual(large.grid([at(0)], today: at(0), events: [], slots: [], now: at(12)).scale, 2)
    }

    func testAWeekOfEventsIsMadeAFewBlocksAtATimeAndTheNextOneUsesThemAgain() {
        var spares = SpareParts<CalendarBlock.Kind, Int>(limit: 90), made = 0
        func fill(_ count: Int) -> [Int] {
            var left = count, passes: [Int] = [], shown: [Int] = []
            while left > 0 {
                var steps = CalendarBlockSteps(), placed = 0
                while left > 0, steps.hasRoom {
                    let spare = spares.take(.event)
                    if spare == nil { made += 1 }
                    steps.take(isNew: spare == nil)
                    shown.append(spare ?? made)
                    (left, placed) = (left - 1, placed + 1)
                }
                passes.append(placed)
            }
            XCTAssertEqual(Set(shown).count, count)
            XCTAssertNil(spares.take(.run))
            XCTAssertEqual(shown.map { spares.give($0, .event) }.count { $0 }, min(count, 90))
            return passes
        }
        XCTAssertEqual(fill(15), [15])
        XCTAssertEqual(fill(100), [30, 20, 20, 20, 10])
        XCTAssertEqual(made, 100)
        XCTAssertEqual(fill(80), [60, 20])
        XCTAssertEqual(made, 100)
        var whole = CalendarBlockSteps(isWhole: true)
        for _ in 0..<500 { whole.take(isNew: true) }
        XCTAssertTrue(whole.hasRoom)
    }

    func testADayHoldsItsEventsSideBySideAndItsOneOffRuns() throws {
        let long = event("long", from: at(9), to: at(11))
        let short = event("short", from: at(10), to: at(10.25), response: .needsAction)
        let slot = CalendarScheduleSlot(scheduleID: UUID(), name: "Report", at: at(14), isRecurring: false)
        let state = blocks(selection: long.id).grid([at(0)], today: at(0), events: [short, long], slots: [slot], now: at(12.51))
        let shown = try XCTUnwrap(state.days.first)
        XCTAssertEqual(shown.items.map(\.block.title), ["long", "short", "Report"])
        XCTAssertEqual(shown.items.map(\.place?.placement.columns), [2, 2, 1])
        XCTAssertEqual(shown.items.map(\.block.isSelected), [true, false, false])
        XCTAssertEqual(shown.items.map(\.block.awaitsAnswer), [false, true, false])
        XCTAssertNotNil(shown.items[0].block.time)
        XCTAssertNil(shown.items[1].block.time)
        XCTAssertEqual(shown.items[2].choice, .schedule(slot.scheduleID))
        XCTAssertEqual(state.firstHour, 8)
        XCTAssertEqual(try XCTUnwrap(state.now), 12.5, accuracy: 0.001)
        XCTAssertEqual(state.hours.count, 24)

        let elsewhere = blocks(opensSchedules: false).grid([at(0)], today: at(-24), events: [], slots: [slot], now: at(12))
        XCTAssertEqual(elsewhere.days.first?.items.first?.choice, .day(at(0)))
        XCTAssertNil(elsewhere.now)
    }

    func testATitleTakesASecondLineOnlyWhereTheTimeStillFitsBelow() throws {
        let hour = event("hour", from: at(9), to: at(10)), longer = event("longer", from: at(11), to: at(12.5))
        let state = blocks().grid([at(0)], today: at(0), events: [hour, longer], slots: [], now: at(8))
        let shown = try XCTUnwrap(state.days.first).items.map(\.block)
        XCTAssertEqual(shown.map(\.lines), [1, 2])
        XCTAssertFalse(shown.contains { $0.time == nil })
    }

    func testTheRowAboveTheHoursHoldsThreeAndCountsTheRest() throws {
        let events = (1...4).map { event("day \($0)", from: at(0), to: at(24), isAllDay: true) }
        let runs = [2.0, 13, 20].map { CalendarScheduleSlot(scheduleID: UUID(), name: "Check", at: at($0), isRecurring: true) }
        let three = blocks().grid([at(0)], today: at(0), events: Array(events.prefix(3)), slots: [], now: at(12))
        XCTAssertEqual(three.days.first?.allDay.count, 3)
        XCTAssertEqual(three.days.first?.more, 0)
        XCTAssertEqual(three.rows, 3)

        let four = blocks().grid([at(0)], today: at(0), events: events, slots: runs, now: at(12))
        let shown = try XCTUnwrap(four.days.first)
        XCTAssertEqual(shown.allDay.map(\.block.kind), [.allDay, .allDay, .recurring])
        XCTAssertEqual(shown.more, 2)
        XCTAssertEqual(four.rows, 4)
        XCTAssertEqual(shown.allDay.last?.block.title, L10n.format("%lld recurring runs · %lld left", 3, 2))
        XCTAssertTrue(shown.items.isEmpty)
    }

    func testWhatIsComingUpIsListedByDayWithTheRunsLast() {
        let schedule = ScheduledTask(name: "Check", prompt: "-", trigger: .daily([ScheduleTime(hour: 9, minute: 0)]),
                                     destination: ScheduleDestination(harness: .codex), createdAt: at(-48))
        let range = DateInterval(start: at(0), end: at(48))
        let events = [event("ended", from: at(1), to: at(2)), event("later", from: at(15), to: at(16)),
                      event("all day", from: at(0), to: at(24), isAllDay: true), event("tomorrow", from: at(30), to: at(31))]
        let days = CalendarUpcomingDay.days(of: events, schedules: [schedule], in: range, now: at(8), calendar: calendar)
        XCTAssertEqual(days.map(\.day), [at(0), at(24)])
        XCTAssertEqual(days.map(\.items), [
            [.event(events[2]), .event(events[1]), .runs(count: 1, from: at(9))],
            [.event(events[3]), .runs(count: 1, from: at(33))],
        ])
        let many = (0..<12).map { event("\($0)", from: at(10 + Double($0)), to: at(10.5 + Double($0))) }
        XCTAssertEqual(CalendarUpcomingDay.days(of: many, schedules: [], in: range, now: at(8), calendar: calendar)
            .flatMap(\.items).count, CalendarUpcomingDay.limit)
    }

    func testAllDayEventsKeepTheirOrderInTheListAndTheWeek() {
        let events = [event("Holiday", from: at(0), to: at(24), isAllDay: true),
                      event("Moving", from: at(0), to: at(48), isAllDay: true),
                      event("Early call", from: at(6), to: at(7)),
                      event("On call", from: at(24), to: at(48), isAllDay: true),
                      event("Visitors", from: at(24), to: at(48), isAllDay: true)]
        let range = DateInterval(start: at(0), end: at(48))
        let days = CalendarUpcomingDay.days(of: events, schedules: [], in: range, now: at(1), calendar: calendar)
        let titles = days.flatMap(\.items).map { item in
            if case let .event(event) = item { event.title } else { "" }
        }
        XCTAssertEqual(titles, ["Holiday", "Moving", "Early call", "On call", "Visitors"])
        XCTAssertEqual(CalendarAllDay.days([at(0)], events: events, calendar: calendar).first?.events.map(\.title),
                       ["Holiday", "Moving"])
        XCTAssertEqual(blocks().grid([at(0)], today: at(0), events: events, slots: [], now: at(12)).firstHour, 6)
    }

    func testTheRunsThatPassedFoldIntoOneLine() {
        let slots = [7.0, 8, 20].map { CalendarScheduleSlot(scheduleID: UUID(), name: "Check", at: at($0), isRecurring: true) }
        XCTAssertEqual(CalendarRunLine.lines(slots, showsPast: false, now: at(12)),
                       [.past(count: 2), .run(slots[2], isPast: false)])
        XCTAssertEqual(CalendarRunLine.lines(slots, showsPast: true, now: at(12)).count, 4)
        XCTAssertEqual(CalendarRunLine.lines(slots, showsPast: false, now: at(1)).count, 3)
    }

    func testChoosingAnEventShowsItsDays() {
        let window = CalendarWindowState(calendar: calendar, now: { [day] in day })
        let near = event("near", from: at(9), to: at(10)), far = event("far", from: at(24 * 20), to: at(24 * 20 + 1))
        let shown = window.range
        window.reveal(near)
        XCTAssertEqual(window.range, shown)
        XCTAssertEqual(window.selection, near.id)
        window.reveal(far)
        XCTAssertTrue(window.range.contains(far.start))
        XCTAssertEqual(window.span, .week)
        XCTAssertEqual(window.selection, far.id)

        let week = window.range
        let next = event("next week", from: week.end, to: week.end.addingTimeInterval(86_400), isAllDay: true)
        window.reveal(next)
        XCTAssertEqual(window.range.start, week.end)
        let ongoing = event("ongoing", from: week.start, to: week.end.addingTimeInterval(86_400), isAllDay: true)
        window.reveal(ongoing)
        XCTAssertEqual(window.range.start, week.end)
        XCTAssertEqual(window.selection, ongoing.id)
    }

    func testADayWithAClockChangeKeepsItsEventsAtTheirHours() throws {
        var berlin = calendar
        berlin.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        for (month, day, length) in [(3, 28, 24.0), (3, 29, 23.0), (10, 25, 25.0)] {
            let start = try XCTUnwrap(berlin.date(from: DateComponents(year: 2026, month: month, day: day)))
            let end = try XCTUnwrap(berlin.date(byAdding: .day, value: 1, to: start))
            XCTAssertEqual(end.timeIntervalSince(start) / 3_600, length)
            let nine = try XCTUnwrap(berlin.date(bySettingHour: 9, minute: 0, second: 0, of: start))
            let meeting = event("meeting", from: nine, to: nine.addingTimeInterval(5_400))
            let night = event("night", from: end.addingTimeInterval(-3_600), to: end.addingTimeInterval(7_200))
            let state = CalendarBlocks(calendar: berlin, colors: [:], accent: accent, isDark: false, opensSchedules: true)
                .grid([start], today: start, events: [meeting, night], slots: [], now: nine)
            let frames = try XCTUnwrap(state.days.first).items.compactMap { $0.place?.frame(width: 100, perHour: 10, shortest: 1) }
            XCTAssertEqual(frames.map(\.minY), [91, 231])
            XCTAssertEqual(frames.map(\.height), [13, 8])
            XCTAssertEqual(state.now, 9)
        }
    }

    func testTheShownDaysFollowTodayIntoTheNextOnes() {
        var time = at(20, on: at(24 * 5))
        let window = CalendarWindowState(calendar: calendar, now: { time })
        let week = window.range
        XCTAssertEqual(time.addingTimeInterval(4 * 3_600), week.end)
        time = week.end
        window.noteDayChanged()
        XCTAssertEqual(window.today, week.end)
        XCTAssertEqual(window.range.start, week.end)
        window.move(-1)
        XCTAssertFalse(window.showsToday)
        window.showToday()
        XCTAssertTrue(window.showsToday)

        window.show(time, as: .day)
        time = time.addingTimeInterval(86_400)
        window.noteDayChanged()
        XCTAssertEqual(window.days, [time])

        window.move(-3)
        let elsewhere = window.days
        time = time.addingTimeInterval(86_400)
        window.noteDayChanged()
        XCTAssertEqual(window.days, elsewhere)
    }

    func testAnEventNamesItsPlaceItsPeopleAndItsService() throws {
        var event = event("Review", from: at(9), to: at(10), response: .accepted)
        XCTAssertNil(CalendarText.people(event))
        XCTAssertNil(CalendarText.webLink(event, account: account))
        event.webURL = URL(string: "https://calendar.example.com/event")
        event.attendees = [CalendarPerson(name: "Kim", email: nil, response: nil),
                           CalendarPerson(name: nil, email: "a@b.example", response: nil)]
        event.organizer = CalendarPerson(name: "Kim", email: nil, response: nil)
        XCTAssertEqual(CalendarText.people(event), L10n.format("%lld people · organized by %@", 2, "Kim"))
        XCTAssertEqual(CalendarText.webLink(event, account: account)?.title, L10n.string("Open in Google Calendar"))
        let info = CalendarInfo(id: event.id.calendar, name: "Work")
        XCTAssertEqual(CalendarText.place(info, account: account), "Work · dana@example.com")
        XCTAssertEqual(CalendarText.answer(event.response), L10n.string("You accepted this invitation."))
    }

    private var twoCalendars: [CalendarInfo] {
        ["Work", "Team"].map { CalendarInfo(id: CalendarKey(accountID: account.id, calendarID: $0), name: $0) }
    }

    private func waitUntil(_ isDone: @MainActor () -> Bool) async throws {
        for _ in 0..<200 where !isDone() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(isDone())
    }

    func testAnOldWeeksReasonIsNotShownOverADayThatWasRead() async throws {
        let transport = ShakyCalendar(listed: twoCalendars), center = CalendarCenter(defaults: nil), viewer = UUID()
        let week = DateInterval(start: at(0), end: at(7 * 24)), day = DateInterval(start: at(24), end: at(48))
        center.setEnabled(true)
        center.setAccounts([(account, transport)])
        await transport.refuse(["Work"])
        center.show(week, for: viewer)
        try await waitUntil { center.failure(of: account.id) == "Work: No connection." }
        await transport.refuse([])
        center.show(day, for: viewer)
        try await waitUntil { center.failure(of: account.id) == nil && center.loading.isEmpty }
    }

    func testACalendarStartedOfflineIsReadOnceThereIsAConnection() async throws {
        let transport = ShakyCalendar(listed: twoCalendars), center = CalendarCenter(defaults: nil), viewer = UUID()
        let week = DateInterval(start: at(0), end: at(7 * 24)), next = DateInterval(start: at(7 * 24), end: at(14 * 24))
        center.setEnabled(true)
        center.setAccounts([(account, transport)])
        await transport.goAway(true)
        await transport.keep([event("Standup", from: at(9), to: at(10))])
        center.show(week, for: viewer)
        try await waitUntil { center.failure(of: account.id) == "No connection." && center.loading.isEmpty }
        await transport.goAway(false)
        center.show(next, for: viewer)
        try await waitUntil { center.failure(of: account.id) == nil && center.loading.isEmpty }
        XCTAssertEqual(center.calendars.map(\.name), ["Work", "Team"])
        center.show(week, for: viewer)
        try await waitUntil { center.events(in: week).map(\.title) == ["Standup"] }
    }

    func testEventsStayWhileTheirAccountCannotBeReached() async throws {
        let transport = ShakyCalendar(listed: twoCalendars), center = CalendarCenter(defaults: nil), viewer = UUID()
        let week = DateInterval(start: at(0), end: at(7 * 24)), next = DateInterval(start: at(7 * 24), end: at(14 * 24))
        func titles() -> [String] { center.events(in: week).map(\.title) }
        await transport.keep([event("Standup", from: at(9), to: at(10))])
        center.setEnabled(true)
        center.setAccounts([(account, transport)])
        center.show(week, for: viewer)
        try await waitUntil { titles() == ["Standup"] && center.loading.isEmpty }
        await transport.goAway(true)
        await center.refresh()
        XCTAssertEqual(titles(), ["Standup"])
        XCTAssertEqual(center.failure(of: account.id), "No connection.")
        await transport.goAway(false)
        await transport.refuse(["Work"])
        await center.refresh()
        XCTAssertEqual(titles(), ["Standup"])
        XCTAssertEqual(center.failure(of: account.id), "Work: No connection.")
        await transport.refuse([])
        await transport.goAway(true)
        await center.refresh()
        await transport.goAway(false)
        await transport.keep([event("Review", from: at(9), to: at(10))])
        center.show(next, for: viewer)
        try await waitUntil { center.failure(of: account.id) == nil && center.loading.isEmpty }
        center.show(week, for: viewer)
        try await waitUntil { titles() == ["Review"] }
        await transport.goAway(true, kind: .signInRequired)
        await center.refresh()
        XCTAssertEqual(titles(), [])
        center.setAccounts([])
        XCTAssertEqual(titles(), [])
    }

    func testAWeekThatCannotBeReadSaysWhyUntilItCan() async throws {
        let transport = ShakyCalendar(listed: twoCalendars), center = CalendarCenter(defaults: nil), viewer = UUID()
        let week = DateInterval(start: at(0), end: at(7 * 24)), next = DateInterval(start: at(7 * 24), end: at(14 * 24))
        center.setEnabled(true)
        center.setAccounts([(account, transport)])
        await transport.refuse(["Work", "Team"])
        center.show(week, for: viewer)
        try await waitUntil { center.failure(of: account.id) == "No connection." }
        await transport.refuse(["Team"])
        center.show(next, for: viewer)
        try await waitUntil { center.failure(of: account.id) == "Team: No connection." }
        await transport.refuse([])
        center.show(week, for: viewer)
        try await waitUntil { center.failure(of: account.id) == nil && center.loading.isEmpty }
        XCTAssertTrue(center.failures.isEmpty)
    }

    func testTheCalendarSwitchIsOfferedOnWindows() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WindowsCalendarTests-\(UUID().uuidString)"))
        let context = YardletSettingsContext(defaults: defaults, hasConnectors: true)
        XCTAssertTrue(YardletSetting.calendar.isShown(in: context))
        XCTAssertFalse(CalendarPreference.isOn(in: defaults))
    }
}
