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
}
