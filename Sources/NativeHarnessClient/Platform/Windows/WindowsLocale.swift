import Foundation
import WinSDK

enum WindowsLocale {
    static let current = Locale(identifier: identifier(computer: computerIdentifier(), shown: L10n.shownLocalization))

    static func identifier(computer: String, shown: String?) -> String {
        let locale = Locale(identifier: computer)
        guard let shown, let language = Locale(identifier: shown).language.languageCode,
              language != locale.language.languageCode else { return computer }
        return ([shown] + (locale.region.map { [$0.identifier] } ?? [])).joined(separator: "-")
    }

    private static func computerIdentifier() -> String {
        var buffer = [WCHAR](repeating: 0, count: Int(LOCALE_NAME_MAX_LENGTH))
        let count = GetUserDefaultLocaleName(&buffer, Int32(buffer.count))
        return count > 1 ? String(decoding: buffer.prefix(Int(count) - 1), as: UTF16.self) : "en-001"
    }

    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = current
        calendar.timeZone = .autoupdatingCurrent
        return calendar
    }()
}

extension Locale {
    static var current: Locale { WindowsLocale.current }
    static var autoupdatingCurrent: Locale { WindowsLocale.current }
}

extension Calendar {
    static var current: Calendar { WindowsLocale.calendar }
    static var autoupdatingCurrent: Calendar { WindowsLocale.calendar }
}

extension Date {
    func formatted(date: FormatStyle.DateStyle, time: FormatStyle.TimeStyle) -> String {
        FormatStyle(date: date, time: time, locale: WindowsLocale.current).format(self)
    }
}

extension FormatStyle where Self == Date.FormatStyle {
    static var dateTime: Date.FormatStyle { Date.FormatStyle(locale: WindowsLocale.current) }
}

extension FormatStyle where Self == Date.RelativeFormatStyle {
    static func relative(presentation: Date.RelativeFormatStyle.Presentation,
                         unitsStyle: Date.RelativeFormatStyle.UnitsStyle = .wide) -> Date.RelativeFormatStyle {
        Date.RelativeFormatStyle(presentation: presentation, unitsStyle: unitsStyle, locale: WindowsLocale.current)
    }
}

extension FormatStyle where Self == Duration.UnitsFormatStyle {
    static func units(allowed: Set<Duration.UnitsFormatStyle.Unit>, width: Duration.UnitsFormatStyle.UnitWidth,
                      maximumUnitCount: Int? = nil) -> Duration.UnitsFormatStyle {
        Duration.UnitsFormatStyle(allowedUnits: allowed, width: width, maximumUnitCount: maximumUnitCount)
            .locale(WindowsLocale.current)
    }
}
