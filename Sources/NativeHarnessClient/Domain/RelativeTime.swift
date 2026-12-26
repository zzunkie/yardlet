import Foundation

enum RelativeTime {
    static func now(locale: Locale = .current) -> String {
        #if canImport(Darwin)
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = .named
        return formatter.localizedString(fromTimeInterval: 0)
        #else
        return Date().formatted(Date.RelativeFormatStyle(presentation: .named, locale: locale))
        #endif
    }

    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        let start = calendar.startOfDay(for: date), today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: start, to: today).day ?? 0
        guard (0..<7).contains(days) else {
            return date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .month(.abbreviated).day())
        }
        #if canImport(Darwin)
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.calendar = calendar
        formatter.dateTimeStyle = .named
        formatter.unitsStyle = .full
        return formatter.localizedString(from: DateComponents(day: -days))
        #else
        return Date.AnchoredRelativeFormatStyle(anchor: start, allowedFields: [.day], presentation: .named, unitsStyle: .wide,
                                                locale: locale, calendar: calendar).format(today)
        #endif
    }

    static func ago(_ date: Date, relativeTo now: Date, named: Bool = false, locale: Locale = .current) -> String {
        #if canImport(Darwin)
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.dateTimeStyle = named ? .named : .numeric
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: now)
        #else
        return Date.AnchoredRelativeFormatStyle(anchor: date, presentation: named ? .named : .numeric,
                                                unitsStyle: .abbreviated, locale: locale,
                                                capitalizationContext: .middleOfSentence).format(now)
        #endif
    }

    static func ahead(_ date: Date, of now: Date, locale: Locale = .current) -> String {
        #if canImport(Darwin)
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        return formatter.localizedString(for: date, relativeTo: now)
        #else
        return Date.AnchoredRelativeFormatStyle(anchor: date, presentation: .numeric, unitsStyle: .wide, locale: locale)
            .format(now)
        #endif
    }
}
