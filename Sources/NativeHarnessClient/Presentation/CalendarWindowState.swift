import Foundation
import Observation

enum CalendarSpan: String, Hashable, Sendable {
    case day
    case week
}

@MainActor @Observable
final class CalendarWindowState {
    var span: CalendarSpan = .week
    private(set) var anchor: Date
    var selection: CalendarEventKey?
    private(set) var today: Date
    @ObservationIgnored let daysViewer = UUID()
    @ObservationIgnored let upcomingViewer = UUID()
    @ObservationIgnored private let setCalendar: Calendar?
    @ObservationIgnored private let now: () -> Date

    static let upcomingDays = 7

    var calendar: Calendar { setCalendar ?? .autoupdatingCurrent }

    init(calendar setCalendar: Calendar? = nil, now: @escaping () -> Date = { Date() }) {
        self.setCalendar = setCalendar
        self.now = now
        let calendar = setCalendar ?? .autoupdatingCurrent
        anchor = calendar.startOfDay(for: now())
        today = calendar.startOfDay(for: now())
    }

    var days: [Date] {
        let range = range
        var days: [Date] = []
        var day = range.start
        while day < range.end, days.count < 7 {
            days.append(day)
            day = calendar.date(byAdding: .day, value: 1, to: day) ?? range.end
        }
        return days
    }

    var range: DateInterval {
        switch span {
        case .day:
            return DateInterval(start: anchor, end: calendar.date(byAdding: .day, value: 1, to: anchor) ?? anchor.addingTimeInterval(86_400))
        case .week:
            return calendar.dateInterval(of: .weekOfYear, for: anchor)
                ?? DateInterval(start: anchor, duration: 7 * 86_400)
        }
    }

    var upcomingRange: DateInterval {
        DateInterval(start: today, end: calendar.date(byAdding: .day, value: Self.upcomingDays, to: today)
                     ?? today.addingTimeInterval(Double(Self.upcomingDays) * 86_400))
    }

    var readRanges: [DateInterval] {
        let shown = range, upcoming = upcomingRange
        guard shown.start <= upcoming.end, upcoming.start <= shown.end else { return [shown, upcoming] }
        return [DateInterval(start: min(shown.start, upcoming.start), end: max(shown.end, upcoming.end))]
    }

    var showsToday: Bool { shows(today) }

    func move(_ steps: Int) {
        anchor = calendar.date(byAdding: span == .day ? .day : .weekOfYear, value: steps, to: anchor) ?? anchor
        selection = nil
    }

    func showToday() {
        anchor = today
    }

    func show(_ day: Date, as span: CalendarSpan) {
        anchor = calendar.startOfDay(for: day)
        self.span = span
    }

    func reveal(_ event: CalendarEvent) {
        if !event.overlaps(range) { show(event.start, as: span) }
        selection = event.id
    }

    func noteDayChanged() {
        let start = calendar.startOfDay(for: now())
        guard start != today else { return }
        if shows(today) && !shows(start) { anchor = start }
        today = start
    }

    private func shows(_ day: Date) -> Bool { range.start <= day && day < range.end }

    func reset() {
        today = calendar.startOfDay(for: now())
        anchor = today
        span = .week
        selection = nil
    }
}

struct CalendarScheduleSlot: Identifiable, Hashable, Sendable {
    let scheduleID: UUID
    let name: String
    let at: Date
    let isRecurring: Bool

    var id: String { scheduleID.uuidString + " \(at.timeIntervalSinceReferenceDate)" }

    static let drawnLength: TimeInterval = 25 * 60

    static func slots(of schedules: [ScheduledTask], in range: DateInterval, calendar: Calendar,
                      limit: Int = 200) -> [CalendarScheduleSlot] {
        var slots: [CalendarScheduleSlot] = []
        for schedule in schedules where schedule.isEnabled {
            let start = max(range.start, calendar.startOfMinute(schedule.createdAt)).addingTimeInterval(-earlier)
            slots += schedule.trigger.slots(after: start, before: range.end, limit: limit, calendar: calendar).map {
                CalendarScheduleSlot(scheduleID: schedule.id, name: schedule.name, at: $0,
                                     isRecurring: schedule.trigger.isRecurring)
            }
        }
        return slots.sorted { $0.at < $1.at }
    }

    static func toCome(_ slots: [CalendarScheduleSlot], from now: Date) -> [CalendarScheduleSlot] {
        slots.filter { $0.at > now.addingTimeInterval(-earlier) }
    }

    private static let earlier: TimeInterval = 0.001
}

struct CalendarKeptSlots {
    private struct Schedule: Equatable {
        var id: UUID
        var name: String
        var trigger: ScheduleTrigger
        var isEnabled: Bool
        var createdAt: Date

        init(_ schedule: ScheduledTask) {
            id = schedule.id
            name = schedule.name
            trigger = schedule.trigger
            isEnabled = schedule.isEnabled
            createdAt = schedule.createdAt
        }
    }

    private struct Question: Equatable {
        var schedules: [Schedule]
        var calendar: Calendar.Identifier
        var timeZone: String
    }

    private var question: Question?
    private var kept: [DateInterval: [CalendarScheduleSlot]] = [:]
    private(set) var reads = 0

    mutating func slots(of schedules: [ScheduledTask], in ranges: [DateInterval], calendar: Calendar) -> [[CalendarScheduleSlot]] {
        let asked = Question(schedules: schedules.map(Schedule.init), calendar: calendar.identifier,
                             timeZone: calendar.timeZone.identifier)
        if asked != question { kept = [:] }
        question = asked
        let slots = ranges.map { range in
            if let known = kept[range] { return known }
            let read = CalendarScheduleSlot.slots(of: schedules, in: range, calendar: calendar)
            kept[range] = read
            reads += 1
            return read
        }
        kept = kept.filter { ranges.contains($0.key) }
        return slots
    }
}

struct CalendarDayRuns: Hashable, Sendable {
    var recurring: [CalendarScheduleSlot] = []
    var once: [CalendarScheduleSlot] = []

    static func byDay(_ slots: [CalendarScheduleSlot], days: [Date], calendar: Calendar) -> [CalendarDayRuns] {
        var result = Array(repeating: CalendarDayRuns(), count: days.count)
        guard let first = days.first else { return result }
        var index = 0
        var end = dayEnd(of: first, calendar: calendar)
        for slot in slots where slot.at >= first {
            while slot.at >= end {
                index += 1
                guard index < days.count else { return result }
                end = dayEnd(of: days[index], calendar: calendar)
            }
            if slot.isRecurring { result[index].recurring.append(slot) } else { result[index].once.append(slot) }
        }
        return result
    }

    private static func dayEnd(of day: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
    }
}

enum CalendarDayLayout {
    struct Placement: Hashable, Sendable {
        var column: Int
        var columns: Int
    }

    static func place<Key: Hashable>(_ items: [(key: Key, start: Date, end: Date)],
                                     minimumLength: TimeInterval) -> [Key: Placement] {
        let sorted = items.map { (key: $0.key, start: $0.start, end: max($0.end, $0.start.addingTimeInterval(minimumLength))) }
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.end > $1.end }
        var placements: [Key: Placement] = [:]
        var group: [(key: Key, column: Int)] = []
        var columnEnds: [Date] = []
        var groupEnd = Date.distantPast
        func close() {
            for member in group { placements[member.key] = Placement(column: member.column, columns: columnEnds.count) }
            group = []
            columnEnds = []
        }
        for item in sorted {
            if item.start >= groupEnd { close() }
            let column = columnEnds.firstIndex { $0 <= item.start } ?? columnEnds.count
            if column == columnEnds.count { columnEnds.append(item.end) } else { columnEnds[column] = item.end }
            group.append((item.key, column))
            groupEnd = max(groupEnd, item.end)
        }
        close()
        return placements
    }
}

@MainActor
enum CalendarText {
    private static var intervals: [String: DateIntervalFormatter] = [:]

    private static func format(_ date: Date, _ template: String, calendar: Calendar) -> String {
        ScheduleDateFormatters.shared.formatter(.template(template), calendar: calendar).string(from: date)
    }

    private static func interval(_ start: Date, _ end: Date, _ template: String, calendar: Calendar) -> String {
        let formatter = intervals[template] ?? {
            let formatter = DateIntervalFormatter()
            formatter.dateTemplate = template
            intervals[template] = formatter
            return formatter
        }()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = .current
        return formatter.string(from: start, to: end)
    }

    static func month(_ date: Date, calendar: Calendar) -> String { format(date, "yMMMM", calendar: calendar) }

    static func days(_ range: DateInterval, span: CalendarSpan, calendar: Calendar) -> String {
        switch span {
        case .day: format(range.start, "MMMdEEEE", calendar: calendar)
        case .week: interval(range.start, range.end.addingTimeInterval(-1), "MMMd", calendar: calendar)
        }
    }

    static func weekday(_ date: Date, calendar: Calendar) -> String { format(date, "EEE", calendar: calendar) }

    static func dayName(_ day: Date, calendar: Calendar) -> String {
        "\(weekday(day, calendar: calendar)) \(calendar.component(.day, from: day))"
    }

    static func startAndPlace(_ event: CalendarEvent, calendar: Calendar) -> String {
        let time = time(event.start, calendar: calendar)
        let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return location.isEmpty ? time : "\(time) · \(location)"
    }

    static func hour(_ date: Date, calendar: Calendar) -> String { format(date, "j", calendar: calendar) }

    static func time(_ date: Date, calendar: Calendar) -> String { format(date, "jmm", calendar: calendar) }

    static func times(_ start: Date, _ end: Date, calendar: Calendar) -> String {
        interval(start, end, "jmm", calendar: calendar)
    }

    static func day(_ date: Date, today: Date, calendar: Calendar) -> String {
        if calendar.isDate(date, inSameDayAs: today) { return L10n.string("Today") }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: today), calendar.isDate(date, inSameDayAs: tomorrow) {
            return L10n.string("Tomorrow")
        }
        return format(date, "MMMdEEE", calendar: calendar)
    }

    static func when(_ event: CalendarEvent, calendar: Calendar) -> String {
        guard event.isAllDay else {
            let day = format(event.start, "MMMMdEEEE", calendar: calendar)
            return calendar.isDate(event.start, inSameDayAs: event.end.addingTimeInterval(-1))
                ? day + " · " + times(event.start, event.end, calendar: calendar)
                : interval(event.start, event.end, "MMMdEEEjmm", calendar: calendar)
        }
        let last = event.end.addingTimeInterval(-1)
        let days = calendar.isDate(event.start, inSameDayAs: last)
            ? format(event.start, "MMMMdEEEE", calendar: calendar)
            : interval(event.start, last, "MMMdEEE", calendar: calendar)
        return days + " · " + L10n.string("All day")
    }

    static func handoff(_ event: CalendarEvent, account: CalendarAccount, calendar: Calendar) -> String {
        let tool = account.connectorSlug.map { "`\($0)_get_event`" } ?? account.provider.serviceName
        let reference: String = switch account.provider {
        case .google, .outlook:
            L10n.format("Calendar handoff %@ %@ %@ %@", account.address ?? "", event.id.calendar.calendarID, event.id.eventID, tool)
        case .apple:
            L10n.format("Calendar handoff Mac %@ %@", event.id.occurrence.map {
                "\(event.id.eventID)@\(CalendarTime.rfc3339($0, in: TimeZone(identifier: "UTC")!))"
            } ?? event.id.eventID, tool)
        }
        return [L10n.format("Calendar event %@", title(event)), L10n.format("Calendar event time %@", when(event, calendar: calendar)),
                reference].joined(separator: "\n") + "\n\n"
    }

    static func title(_ event: CalendarEvent) -> String {
        event.title.isEmpty ? L10n.string("(No title)") : event.title
    }

    static func conference(_ url: URL) -> String {
        let host = url.host()?.lowercased() ?? ""
        if host.hasSuffix("meet.google.com") { return "Google Meet" }
        if host.contains("teams.microsoft") || host.contains("teams.live") { return "Microsoft Teams" }
        if host.hasSuffix("zoom.us") { return "Zoom" }
        if host.hasSuffix("webex.com") { return "Webex" }
        return L10n.string("Join online")
    }

    static func account(_ account: CalendarAccount, source: String?) -> String {
        switch account.provider {
        case .google: (account.address ?? "") + " · Google"
        case .outlook: (account.address ?? "") + " · Outlook"
        case .apple: [L10n.string("Mac Calendar"), source].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        }
    }
}

extension Calendar {
    func startOfMinute(_ date: Date) -> Date {
        dateInterval(of: .minute, for: date)?.start ?? date
    }
}
