import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsHomeCalendarTests: XCTestCase {
    private let folder = URL(filePath: "C:/work/shop", directoryHint: .isDirectory)
    private let accent = ThemeRGB(red: 0, green: 95, blue: 184)
    private let green = ThemeRGB(red: 40, green: 140, blue: 70)
    private let work = CalendarKey(accountID: UUID(), calendarID: "work")

    private func at(_ hours: Double) -> Date {
        Calendar(identifier: .gregorian).startOfDay(for: Date(timeIntervalSince1970: 1_790_000_000)).addingTimeInterval(hours * 3_600)
    }

    private func event(_ id: String, from start: Double, to end: Double, isAllDay: Bool = false,
                       response: CalendarResponse? = nil) -> CalendarEvent {
        CalendarEvent(id: CalendarEventKey(calendar: work, eventID: id), title: id, start: at(start), end: at(end),
                      isAllDay: isAllDay, response: response)
    }

    private var events: [CalendarEvent] {
        [event("holiday", from: 0, to: 24, isAllDay: true), event("ended", from: 9, to: 10),
         event("under way", from: 11.5, to: 12.5), event("asked", from: 14, to: 15, response: .needsAction)]
    }

    private lazy var morning: ScheduledTask = {
        var schedule = ScheduledTask(name: "Check", prompt: "-", trigger: .daily([ScheduleTime(hour: 9, minute: 15)]),
                                     destination: ScheduleDestination(harness: .codex), createdAt: at(-48))
        schedule.state.runs = [ScheduledTaskRun(slot: at(9.25), at: at(9.25), trigger: .scheduled, outcome: .started)]
        return schedule
    }()

    private func read(_ layout: DeskLayout, isBusy: Bool = true, unfolded: Set<DeskReading.Fold> = [],
                      mail: [MailThreadSummary] = []) -> DeskReading {
        var activity = NewTaskHomeActivity()
        activity.now = at(12)
        activity.schedules = [(morning, at(33.25))]
        if isBusy {
            activity.sessions = [SessionRecord(harness: .claudeCode, workspaceURL: folder, runtimeExecutableURL: folder,
                                               title: "Refactor", titleOrigin: .provider, status: .running, updatedAt: at(12))]
        }
        let calendar = DeskCalendar(events: events, colors: [work: green], accent: accent)
        var desk = activity.desk { _ in nil }
        desk.setEvents(calendar.events, now: activity.now)
        return DeskReading(desk, of: activity, layout: layout, unfolded: unfolded, mail: mail, calendar: calendar)
    }

    private func eventRows(_ reading: DeskReading) -> [DeskReading.EventRow] {
        (reading.sections[.today]?.rows ?? []).compactMap { if case let .event(row) = $0 { row } else { nil } }
    }

    func testTodayListsTheEventsWithTheRuns() throws {
        let reading = read(.two, isBusy: false)
        XCTAssertEqual(reading.placement, .quiet)
        XCTAssertNil(reading.axis)
        let rows = eventRows(reading)
        XCTAssertEqual(rows.map(\.title), ["holiday", "ended", "under way", "asked"])
        XCTAssertEqual(rows.map(\.time), [L10n.string("All day"), "09:00", "11:30", "14:00"])
        XCTAssertEqual(rows.map(\.isPast), [false, true, false, false])
        XCTAssertEqual(rows.map(\.note), [
            "", L10n.string("Event ended"), L10n.string("Event under way"),
            L10n.string("Not replied") + " · " + RelativeTime.ahead(at(14), of: at(12)),
        ])
        XCTAssertEqual(Set(rows.map(\.color)), [green])
        XCTAssertEqual(reading.sections[.today]?.count, L10n.format("%lld left with the calendar", 2))
        XCTAssertEqual(reading.sections[.today]?.rows.last,
                       .fold(.ran, words: L10n.format("%lld of today's runs already ran", 1)))
    }

    func testTheNarrowColumnKeepsNotReplied() throws {
        let reading = read(.two)
        XCTAssertEqual(reading.placement, .two)
        XCTAssertEqual(eventRows(reading).last?.note, L10n.string("Not replied"))
        XCTAssertEqual(eventRows(reading).first { $0.title == "under way" }?.note, L10n.string("Event under way"))
    }

    func testAWideHomeSetsTodayOnATimeAxis() throws {
        let thread = MailThreadSummary(id: MailThreadKey(accountID: UUID(), threadID: "1"), subject: "Lunch", senders: [],
                                       snippet: "", date: at(8), messageCount: 1, isUnread: true, isStarred: false,
                                       hasAttachments: false, hasDraft: false)
        let reading = read(.zones, mail: [thread])
        XCTAssertEqual(reading.placement, .zones)
        XCTAssertEqual(reading.sections[.today]?.rows.first, .mail(1, isFirst: true))
        XCTAssertEqual(reading.sections[.today]?.rows.count, 2)
        XCTAssertEqual(eventRows(reading).map(\.title), ["holiday"])
        let axis = try XCTUnwrap(reading.axis)
        XCTAssertEqual(axis.blocks.map(\.state.kind), [.event, .run, .event, .event])
        XCTAssertEqual(axis.blocks.map(\.state.isPast), [true, false, false, false])
        XCTAssertEqual(axis.blocks.last?.state.time, L10n.string("Not replied"))
        XCTAssertEqual(axis.blocks[1].choice, .ran)
        XCTAssertEqual(axis.blocks[0].choice, .event(events[1]))
        XCTAssertEqual(axis.now, at(12))

        let unfolded = read(.zones, unfolded: [.ran])
        XCTAssertEqual(unfolded.axis?.blocks[1].choice, .schedule(morning.id))
        XCTAssertEqual(unfolded.sections[.today]?.rows.last, .fold(.ran, words: L10n.string("Show less")))
    }

    func testTheAxisSpansTheDayAndSpreadsWhatIsLeft() {
        let day = DateInterval(start: at(0), end: at(24))
        func axis(_ events: [CalendarEvent]) -> DeskAxisLayout {
            DeskAxisLayout(events.map { .line(.event($0)) }, day: day)
        }
        XCTAssertEqual(axis([]).hours, 9...23)
        XCTAssertEqual(axis([event("early", from: 6.5, to: 7), event("late", from: 22, to: 23.5)]).hours, 6...24)
        XCTAssertEqual(axis([]).opening(at: at(12.4)), 11)
        XCTAssertEqual(axis([]).opening(at: at(7)), 9)
        XCTAssertEqual(DeskAxisLayout.hourHeight(column: 800, rest: 12), 66)
        XCTAssertEqual(DeskAxisLayout.hourHeight(column: 800, rest: 2), 132)
        XCTAssertEqual(DeskAxisLayout.hourHeight(column: 200, rest: 12), DeskAxisLayout.minimumHourHeight)

        let long = event("long", from: 9, to: 11), beside = event("beside", from: 10, to: 10.1)
        let frames = [long, beside].map { axis([long, beside]).frame(of: .line(.event($0)), width: 240, hourHeight: 60) }
        XCTAssertEqual(frames[0], CGRect(x: 40, y: 9, width: 98, height: 118))
        XCTAssertEqual(frames[1].minX, 140)
        XCTAssertEqual(frames[1].minY, 69)
        XCTAssertGreaterThanOrEqual(frames[1].height, DeskAxisLayout.shortest)
    }

    func testTheAxisGivesLargerWordsMoreRoom() {
        let day = DateInterval(start: at(0), end: at(24)), short = event("short", from: 10, to: 10.5)
        for factor in [1.0, 1.25, 1.5, 2, 2.25] {
            let text = WindowsTextScale(factor: factor), ratio = text.ratio(12)
            var layout = DeskAxisLayout([.line(.event(short))], day: day)
            layout.scale = CGFloat(ratio)
            let perHour = DeskAxisLayout.hourHeight(column: 200, rest: 12, scale: layout.scale)
            let frame = layout.frame(of: .line(.event(short)), width: 300, hourHeight: perHour)
            let hourName = text.size(11) * 2.4
            XCTAssertGreaterThan(Double(frame.minX), hourName, "the name of the hour stays beside the events")
            XCTAssertGreaterThanOrEqual(Double(frame.height), text.size(12) * 4 / 3, "half an hour holds its title")
            XCTAssertGreaterThanOrEqual(Double(layout.inset), 7 * ratio, "the first hour's name isn't cut at the top")
            XCTAssertFalse(DeskAxisWords(height: Double(frame.height), scale: ratio).showsTime)
        }
    }

    func testABlockShowsWhatItsHeightHolds() {
        XCTAssertEqual([18, 21.5, 22, 29, 30, 33, 34].map { DeskAxisWords(height: $0, scale: 1).isLow },
                       [true, true, false, false, false, false, false])
        XCTAssertEqual([29, 30, 33, 34].map { DeskAxisWords(height: $0, scale: 1).showsTime }, [false, true, true, true])
        XCTAssertEqual([29, 30, 33, 34].map { DeskAxisWords(height: $0, scale: 1).lines }, [1, 1, 1, 2])
        XCTAssertEqual(DeskAxisWords(height: 60, scale: 2).lines, 1)
        XCTAssertEqual(DeskAxisWords(height: 68, scale: 2).lines, 2)
    }
}
