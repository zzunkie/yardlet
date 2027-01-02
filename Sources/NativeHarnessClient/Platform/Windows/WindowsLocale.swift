import Foundation
import Synchronization
import WinSDK

enum WindowsLocale {
    private struct Region {
        let locale: Locale
        let calendar: Calendar

        init(_ identifier: String, firstWeekday: Int?) {
            locale = Locale(identifier: identifier)
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = locale
            calendar.timeZone = .autoupdatingCurrent
            if let firstWeekday { calendar.firstWeekday = firstWeekday }
            self.calendar = calendar
        }
    }

    private static let region = Mutex(Region(systemIdentifier(), firstWeekday: systemFirstWeekday()))

    static var current: Locale { region.withLock { $0.locale } }

    static var calendar: Calendar { region.withLock { $0.calendar } }

    static func adoptIfChanged() -> String? {
        use(systemIdentifier(), firstWeekday: systemFirstWeekday()) ? "region: now \(current.identifier)" : nil
    }

    static func use(_ identifier: String, firstWeekday: Int? = nil) -> Bool {
        let isNew = region.withLock { region in
            let next = Region(identifier, firstWeekday: firstWeekday)
            guard region.locale.identifier != next.locale.identifier
                    || region.calendar.firstWeekday != next.calendar.firstWeekday else { return false }
            region = next
            return true
        }
        if isNew { NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil) }
        return isNew
    }

    static func identifier(computer: String, shown: String?, shortTime: String = "") -> String {
        let joined = identifier(computer: computer, shown: shown)
        guard let countsTo24 = countsTo24(shortTime) else { return joined }
        let own = Locale(identifier: joined).hourCycle
        guard countsTo24 != (own == .zeroToTwentyThree || own == .oneToTwentyFour) else { return joined }
        return joined.prefix { $0 != "_" } + "-u-hc-" + (countsTo24 ? "h23" : "h12")
    }

    private static func identifier(computer: String, shown: String?) -> String {
        let locale = Locale(identifier: computer)
        guard let shown else { return computer }
        let own = locale.language, language = Locale(identifier: shown).language
        guard language.languageCode != nil, language.languageCode != own.languageCode || language.script != own.script
        else { return computer }
        return ([shown] + (locale.region.map { [$0.identifier] } ?? [])).joined(separator: "-")
    }

    private static func countsTo24(_ shortTime: String) -> Bool? {
        let pieces = shortTime.split(separator: "'", omittingEmptySubsequences: false)
        let letters = stride(from: 0, to: pieces.count, by: 2).map { pieces[$0] }.joined()
        return letters.contains("H") ? true : letters.contains("h") ? false : nil
    }

    private static func systemIdentifier() -> String {
        identifier(computer: computerIdentifier(), shown: L10n.shownLocalization, shortTime: shortTime())
    }

    private static func shortTime() -> String { setting(LCTYPE(LOCALE_SSHORTTIME)) }

    static func firstWeekday(_ setting: String) -> Int? {
        Int(setting).flatMap { (0...6).contains($0) ? ($0 + 1) % 7 + 1 : nil }
    }

    private static func systemFirstWeekday() -> Int? { firstWeekday(setting(LCTYPE(LOCALE_IFIRSTDAYOFWEEK))) }

    static var paperSetting: String { setting(LCTYPE(LOCALE_IPAPERSIZE)) }

    private static func setting(_ type: LCTYPE) -> String {
        var buffer = [WCHAR](repeating: 0, count: 80)
        let count = GetLocaleInfoEx(nil, type, &buffer, Int32(buffer.count))
        return count > 1 ? String(decoding: buffer.prefix(Int(count) - 1), as: UTF16.self) : ""
    }

    private static func computerIdentifier() -> String {
        var buffer = [WCHAR](repeating: 0, count: Int(LOCALE_NAME_MAX_LENGTH))
        let count = GetUserDefaultLocaleName(&buffer, Int32(buffer.count))
        return count > 1 ? String(decoding: buffer.prefix(Int(count) - 1), as: UTF16.self) : "en-001"
    }

    static func size(_ bytes: Int64, _ style: ByteCountFormatStyle.Style, locale: Locale = current) -> String {
        ByteCountFormatStyle(style: style, locale: locale).format(bytes).replacingOccurrences(of: "kB", with: "KB")
    }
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

extension FormatStyle where Self == FloatingPointFormatStyle<Double> {
    static var number: FloatingPointFormatStyle<Double> { FloatingPointFormatStyle<Double>(locale: WindowsLocale.current) }
}

extension FormatStyle where Self == FloatingPointFormatStyle<Double>.Percent {
    static var percent: FloatingPointFormatStyle<Double>.Percent { .init(locale: WindowsLocale.current) }
}

extension FormatStyle where Self == IntegerFormatStyle<Int> {
    static var number: IntegerFormatStyle<Int> { IntegerFormatStyle<Int>(locale: WindowsLocale.current) }
}

extension Sequence where Element == String {
    func formatted(_ style: ListFormatStyle<StringStyle, Self>) -> String {
        style.locale(WindowsLocale.current).format(self)
    }
}

extension ByteCountFormatter {
    static func string(fromByteCount count: Int64, countStyle: CountStyle) -> String {
        let style: ByteCountFormatStyle.Style = switch countStyle {
        case .memory: .memory
        case .decimal: .decimal
        case .binary: .binary
        default: .file
        }
        return WindowsLocale.size(count, style)
    }
}
