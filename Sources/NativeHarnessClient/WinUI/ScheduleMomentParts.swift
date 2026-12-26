import Foundation

struct ScheduleClock: Equatable {
    var periods: [String] = []
    var startsWithPeriod = false

    init(pattern: String, periods: [String]) {
        let fields = Self.fields(of: pattern)
        guard let period = fields.firstIndex(where: { "abB".contains($0) }) else { return }
        self.periods = periods
        startsWithPeriod = period < fields.firstIndex { "hHkK".contains($0) } ?? 0
    }

    init(calendar: Calendar) {
        let formatter = ScheduleDateFormatters.shared.formatter(.template("jmm"), calendar: calendar)
        self.init(pattern: formatter.dateFormat ?? "", periods: [formatter.amSymbol, formatter.pmSymbol])
    }

    var hours: [String] {
        periods.isEmpty ? (0..<24).map { String(format: "%02d", $0) } : (0..<12).map { "\($0 == 0 ? 12 : $0)" }
    }

    func hourIndex(of time: ScheduleTime) -> Int { periods.isEmpty ? time.hour : time.hour % 12 }

    func periodIndex(of time: ScheduleTime) -> Int { time.hour / 12 }

    func hour(_ index: Int, period: Int) -> Int { periods.isEmpty ? index : period * 12 + index }

    static func minute(from text: String) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespaces).map(\.wholeNumberValue)
        guard (1...2).contains(digits.count) else { return nil }
        var minute = 0
        for digit in digits {
            guard let digit, digit < 10 else { return nil }
            minute = minute * 10 + digit
        }
        return minute < 60 ? minute : nil
    }

    static func fields(of pattern: String) -> [Character] {
        var isQuoted = false
        return Array(pattern).filter { character in
            if character == "'" { isQuoted.toggle() }
            return !isQuoted && character.isLetter
        }
    }
}

enum ScheduleDatePart: CaseIterable {
    case year, month, day

    static let yearsAhead = 10

    var name: String {
        switch self {
        case .year: L10n.string("Year")
        case .month: L10n.string("Month")
        case .day: L10n.string("Day")
        }
    }

    private var component: Calendar.Component {
        switch self {
        case .year: .year
        case .month: .month
        case .day: .day
        }
    }

    private var template: String {
        switch self {
        case .year: "y"
        case .month: "MMM"
        case .day: "dEEE"
        }
    }

    static func ordered(pattern: String) -> [ScheduleDatePart] {
        let fields = ScheduleClock.fields(of: pattern)
        func place(_ part: ScheduleDatePart) -> Int {
            let symbols = switch part {
            case .year: "yu"
            case .month: "ML"
            case .day: "d"
            }
            return fields.firstIndex { symbols.contains($0) } ?? fields.count
        }
        return allCases.sorted { place($0) < place($1) }
    }

    static func ordered(calendar: Calendar) -> [ScheduleDatePart] {
        ordered(pattern: ScheduleDateFormatters.shared.formatter(.template("yMMMd"), calendar: calendar).dateFormat ?? "")
    }

    func value(of moment: Date, calendar: Calendar) -> Int { calendar.component(component, from: moment) }

    func title(of moment: Date, calendar: Calendar) -> String {
        ScheduleDateFormatters.shared.formatter(.template(template), calendar: calendar).string(from: moment)
    }

    func choices(for moment: Date, now: Date, calendar: Calendar) -> [Date] {
        let current = value(of: moment, calendar: calendar), today = calendar.startOfDay(for: now)
        let values: Range<Int> = switch self {
        case .year:
            min(value(of: now, calendar: calendar), current)
                ..< max(value(of: now, calendar: calendar) + Self.yearsAhead, current) + 1
        case .month: calendar.range(of: .month, in: .year, for: moment) ?? current..<current + 1
        case .day: calendar.range(of: .day, in: .month, for: moment) ?? current..<current + 1
        }
        return values.compactMap { value in
            guard value != current else { return moment }
            guard let other = calendar.date(byAdding: component, value: value - current, to: moment),
                  let whole = calendar.dateInterval(of: component, for: other), whole.end > today else { return nil }
            guard other < today else { return other }
            let time = calendar.dateComponents([.hour, .minute], from: moment)
            return calendar.date(bySettingHour: time.hour ?? 0, minute: time.minute ?? 0, second: 0, of: today) ?? other
        }
    }
}
