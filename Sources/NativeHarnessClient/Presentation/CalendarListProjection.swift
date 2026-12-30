import Foundation

enum CalendarUpcomingItem: Identifiable, Equatable, Sendable {
    case event(CalendarEvent)
    case runs(count: Int, from: Date)

    var id: String {
        switch self {
        case let .event(event): DeskTodayItem.eventID(event.id) + " \(event.start.timeIntervalSinceReferenceDate)"
        case let .runs(_, from): "runs \(from.timeIntervalSinceReferenceDate)"
        }
    }

    var start: Date {
        switch self {
        case let .event(event): event.start
        case let .runs(_, from): from
        }
    }

    var isAllDay: Bool {
        if case let .event(event) = self { event.isAllDay } else { false }
    }
}

struct CalendarUpcomingDay: Equatable, Sendable {
    var day: Date
    var items: [CalendarUpcomingItem]

    static let limit = 8

    static func days(of events: [CalendarEvent], schedules: [ScheduledTask], in range: DateInterval, now: Date,
                     calendar: Calendar, schedulesCalendar: Calendar? = nil) -> [CalendarUpcomingDay] {
        let toCome = DateInterval(start: min(max(now, range.start), range.end), end: range.end)
        return days(of: events, slots: CalendarScheduleSlot.slots(of: schedules, in: toCome, calendar: schedulesCalendar ?? calendar),
                    in: range, now: now, calendar: calendar)
    }

    static func days(of events: [CalendarEvent], slots: [CalendarScheduleSlot], in range: DateInterval, now: Date,
                     calendar: Calendar) -> [CalendarUpcomingDay] {
        var items = events.filter { $0.end > now }.map(CalendarUpcomingItem.event)
        var runs: [(day: Date, count: Int, from: Date)] = []
        for slot in CalendarScheduleSlot.toCome(slots, from: now) {
            let day = calendar.startOfDay(for: slot.at)
            if runs.last?.day == day { runs[runs.count - 1].count += 1 } else { runs.append((day, 1, slot.at)) }
        }
        items += runs.map { .runs(count: $0.count, from: $0.from) }
        items = items.enumerated().sorted { one, other in
            let first = one.element, second = other.element
            let firstDay = calendar.startOfDay(for: max(first.start, range.start))
            let secondDay = calendar.startOfDay(for: max(second.start, range.start))
            if firstDay != secondDay { return firstDay < secondDay }
            if case .runs = first { return false }
            if case .runs = second { return true }
            if first.isAllDay != second.isAllDay { return first.isAllDay }
            return first.start != second.start ? first.start < second.start : one.offset < other.offset
        }.map(\.element)
        var days: [CalendarUpcomingDay] = []
        for item in items.prefix(limit) {
            let day = calendar.startOfDay(for: max(item.start, range.start))
            if days.last?.day == day {
                days[days.count - 1].items.append(item)
            } else {
                days.append(.init(day: day, items: [item]))
            }
        }
        return days
    }
}

struct CalendarGroup: Identifiable, Equatable, Sendable {
    var account: CalendarAccount
    var source: String
    var calendars: [CalendarInfo]
    var id: String { account.id.uuidString + " " + source }

    static func groups(of account: CalendarAccount, calendars: [CalendarInfo]) -> [CalendarGroup] {
        let own = calendars.filter { $0.id.accountID == account.id }
        guard account.provider == .apple else { return [CalendarGroup(account: account, source: "", calendars: own)] }
        return Dictionary(grouping: own, by: { $0.source ?? "" })
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { CalendarGroup(account: account, source: $0.key, calendars: $0.value) }
    }
}

struct CalendarDayItem: Identifiable, Equatable, Sendable {
    enum Content: Equatable, Sendable {
        case event(CalendarEvent)
        case run(CalendarScheduleSlot)
    }

    var content: Content
    var start: Date
    var end: Date
    var startHour: Double
    var endHour: Double
    var placement = CalendarDayLayout.Placement(column: 0, columns: 1)

    var id: String {
        switch content {
        case let .event(event): DeskTodayItem.eventID(event.id)
        case let .run(slot): slot.id
        }
    }

    static let minimumLength: TimeInterval = 20 * 60

    static func items(on day: Date, events: [CalendarEvent], runs: [CalendarScheduleSlot],
                      calendar: Calendar) -> [CalendarDayItem] {
        let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
        func item(_ content: Content, from start: Date, to end: Date) -> CalendarDayItem {
            CalendarDayItem(content: content, start: start, end: end,
                            startHour: CalendarHours.hour(of: start, on: day, calendar: calendar),
                            endHour: CalendarHours.hour(of: end, on: day, calendar: calendar))
        }
        var items = events.filter { !$0.isAllDay && $0.start < end && $0.end > day }
            .map { item(.event($0), from: max($0.start, day), to: min($0.end, end)) }
        items += runs.map { item(.run($0), from: $0.at, to: $0.at.addingTimeInterval(CalendarScheduleSlot.drawnLength)) }
        let placements = CalendarDayLayout.place(items.map { (key: $0.id, start: $0.start, end: $0.end) },
                                                 minimumLength: minimumLength)
        return items.map { item in
            var item = item
            item.placement = placements[item.id] ?? item.placement
            return item
        }
    }

    func frame(width: CGFloat, perHour: CGFloat, shortest: CGFloat) -> CGRect {
        let share = (width - 5) / CGFloat(placement.columns)
        let top = CGFloat(startHour) * perHour
        let height = max(CGFloat(endHour - startHour) * perHour - 2, shortest)
        return CGRect(x: 2.5 + CGFloat(placement.column) * share, y: top + 1, width: max(0, share - 1), height: height)
    }
}

struct CalendarAllDay: Equatable, Sendable {
    var events: [CalendarEvent]

    static let limit = 3

    var listed: [CalendarEvent] { Array(events.prefix(events.count > Self.limit ? Self.limit - 1 : Self.limit)) }
    var more: Int { events.count - listed.count }

    static func days(_ days: [Date], events: [CalendarEvent], calendar: Calendar) -> [CalendarAllDay] {
        days.map { day in
            let end = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            return CalendarAllDay(events: events.filter { $0.isAllDay && $0.start < end && $0.end > day })
        }
    }

    static func rows(_ days: [CalendarAllDay], runs: [CalendarDayRuns]) -> Int {
        min(days.map(\.events.count).max() ?? 0, limit) + (runs.contains { !$0.recurring.isEmpty } ? 1 : 0)
    }
}

enum CalendarHours {
    static func first(of events: [CalendarEvent], calendar: Calendar) -> Int {
        let earliest = events.filter { !$0.isAllDay }.map { calendar.component(.hour, from: $0.start) }.min() ?? 8
        return max(0, min(8, earliest))
    }

    static func hour(of date: Date, on day: Date, calendar: Calendar) -> Double {
        guard calendar.isDate(date, inSameDayAs: day) else { return date < day ? 0 : 24 }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }
}

enum CalendarRunLine: Identifiable, Equatable, Sendable {
    case past(count: Int)
    case run(CalendarScheduleSlot, isPast: Bool)

    var id: String {
        switch self {
        case .past: "past"
        case let .run(slot, _): slot.id
        }
    }

    static func lines(_ slots: [CalendarScheduleSlot], showsPast: Bool, now: Date) -> [CalendarRunLine] {
        let past = slots.prefix { $0.at < now }
        let toCome = slots.dropFirst(past.count).map { CalendarRunLine.run($0, isPast: false) }
        guard !past.isEmpty else { return toCome }
        return [.past(count: past.count)] + (showsPast ? past.map { .run($0, isPast: true) } : []) + toCome
    }
}

extension CalendarText {
    static func recurring(_ runs: [CalendarScheduleSlot], on day: Date, today: Date, now: Date, calendar: Calendar) -> String {
        let left = calendar.isDate(day, inSameDayAs: today) ? runs.count { $0.at >= now } : day > today ? runs.count : 0
        return left > 0 && left < runs.count ? L10n.format("%lld recurring runs · %lld left", runs.count, left)
            : L10n.format("%lld recurring runs", runs.count)
    }

    static func place(_ info: CalendarInfo, account: CalendarAccount?) -> String {
        guard let account else { return info.name }
        let owner = account.provider == .apple ? (info.source ?? account.displayName) : account.displayName
        return info.name == owner ? info.name : info.name + " · " + owner
    }

    static func answer(_ response: CalendarResponse?) -> String {
        switch response {
        case .accepted: L10n.string("You accepted this invitation.")
        case .declined: L10n.string("You declined this invitation.")
        case .tentative: L10n.string("You said maybe to this invitation.")
        case .needsAction, nil: L10n.string("You haven't replied to this invitation.")
        }
    }

    static func webLink(_ event: CalendarEvent, account: CalendarAccount) -> (title: String, url: URL)? {
        guard let url = event.webURL else { return nil }
        return switch account.provider {
        case .google: (L10n.string("Open in Google Calendar"), url)
        case .outlook: (L10n.string("Open in Outlook"), url)
        case .apple: nil
        }
    }

    static func people(_ event: CalendarEvent) -> String? {
        guard !event.attendees.isEmpty else { return nil }
        let count = event.attendees.count
        guard let organizer = event.organizer?.displayName, !organizer.isEmpty else { return L10n.format("%lld people", count) }
        return L10n.format("%lld people · organized by %@", count, organizer)
    }
}
