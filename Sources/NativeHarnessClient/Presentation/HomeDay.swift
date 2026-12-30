import Foundation

enum HomeDay {
    struct Part: Equatable, Sendable {
        let text: String
        let isWeekday: Bool
    }

    struct NextEvent: Equatable, Sendable {
        let event: CalendarEvent
        let more: Int
    }

    static func parts(of date: Date, locale: Locale, calendar: Calendar = .autoupdatingCurrent) -> [Part] {
        var calendar = calendar
        calendar.locale = locale
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .month(.wide).day().weekday(.wide)
        let text = date.formatted(style.attributedStyle)
        var parts: [Part] = []
        for run in text.runs {
            let piece = String(text[run.range].characters)
            let isWeekday = run.attributes[AttributeScopes.FoundationAttributes.DateFieldAttribute.self] == .weekday
            if let last = parts.last, last.isWeekday == isWeekday {
                parts[parts.count - 1] = Part(text: last.text + piece, isWeekday: isWeekday)
            } else {
                parts.append(Part(text: piece, isWeekday: isWeekday))
            }
        }
        return parts
    }

    static func spoken(_ date: Date, locale: Locale, calendar: Calendar = .autoupdatingCurrent) -> String {
        parts(of: date, locale: locale, calendar: calendar).map(\.text).joined()
    }

    static func start(of date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        calendar.startOfDay(for: date)
    }

    static func nextMidnight(after date: Date, calendar: Calendar = .autoupdatingCurrent) -> Date {
        let start = calendar.startOfDay(for: date)
        return calendar.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86_400)
    }

    static func showsCompactDate(scrolledBy offset: Double, dateBottom: Double) -> Bool {
        dateBottom > 0 && offset >= dateBottom
    }

    static func nextEvent(in events: [CalendarEvent], now: Date, calendar: Calendar = .autoupdatingCurrent) -> NextEvent? {
        let end = nextMidnight(after: now, calendar: calendar)
        let left = events
            .filter { !$0.isAllDay && $0.end > now && $0.start < end }
            .sorted { $0.start != $1.start ? $0.start < $1.start : $0.title < $1.title }
        guard let next = left.first else { return nil }
        return NextEvent(event: next, more: left.count - 1)
    }
}

enum HomeNewsRow: Equatable, Identifiable, Sendable {
    case reply(SessionRecord)
    case family(parent: SessionRecord, children: [SessionRecord])

    var id: UUID {
        switch self {
        case let .reply(session): session.id
        case let .family(parent, _): parent.id
        }
    }

    var sessions: [SessionRecord] {
        switch self {
        case let .reply(session): [session]
        case let .family(_, children): children
        }
    }

    static func rows(finished: [SessionRecord], among sessions: [SessionRecord]) -> [HomeNewsRow] {
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func top(of session: SessionRecord) -> SessionRecord? {
            var current = session
            var seen: Set<UUID> = [session.id]
            while let parentID = current.parentTaskID, let parent = byID[parentID], seen.insert(parentID).inserted {
                current = parent
            }
            return current.id == session.id ? nil : current
        }
        var children: [UUID: [SessionRecord]] = [:]
        for session in finished {
            if let parent = top(of: session) { children[parent.id, default: []].append(session) }
        }
        var rows: [HomeNewsRow] = []
        var placed: Set<UUID> = []
        for session in finished {
            guard let parent = top(of: session), let family = children[parent.id], family.count > 1 else {
                rows.append(.reply(session))
                continue
            }
            if placed.insert(parent.id).inserted { rows.append(.family(parent: parent, children: family)) }
        }
        return rows
    }
}
