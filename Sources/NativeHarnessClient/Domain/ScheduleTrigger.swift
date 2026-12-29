import Foundation

struct ScheduleTime: Codable, Hashable, Comparable, Sendable {
    var hour: Int
    var minute: Int

    init(hour: Int, minute: Int) {
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
    }

    static func < (lhs: ScheduleTime, rhs: ScheduleTime) -> Bool {
        (lhs.hour, lhs.minute) < (rhs.hour, rhs.minute)
    }

    var text: String { String(format: "%02d:%02d", hour, minute) }

    init?(text: String) {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let hour = Int(parts[0]), let minute = Int(parts[1]),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        self.init(hour: hour, minute: minute)
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(text)
    }

    init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let time = ScheduleTime(text: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a time: \(text)"))
        }
        self = time
    }

    static func ordered(_ times: some Sequence<ScheduleTime>) -> [ScheduleTime] {
        Set(times).sorted()
    }

    var minuteOfDay: Int { hour * 60 + minute }

    func minutes(from other: ScheduleTime) -> Int {
        let gap = abs(minuteOfDay - other.minuteOfDay)
        return min(gap, 1_440 - gap)
    }
}

enum ScheduleWeekday: Int, Codable, CaseIterable, Comparable, Sendable {
    case sunday = 1, monday, tuesday, wednesday, thursday, friday, saturday

    static let weekdays: Set<ScheduleWeekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    static let everyDay = Set(allCases)

    static func ordered(_ days: Set<ScheduleWeekday>, calendar: Calendar = .current) -> [ScheduleWeekday] {
        let first = calendar.firstWeekday
        return days.sorted { ($0.rawValue - first + 7) % 7 < ($1.rawValue - first + 7) % 7 }
    }

    static func < (lhs: ScheduleWeekday, rhs: ScheduleWeekday) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum ScheduleTrigger: Hashable, Sendable {
    case daily([ScheduleTime])
    case weekly(days: Set<ScheduleWeekday>, times: [ScheduleTime])
    case interval(hours: Int, anchor: Date, days: Set<ScheduleWeekday>)
    case once(Date)

    static let intervalHours = 1...24
    static let maxTimes = 24
    static let minutesBetweenTimes = 60

    static func daily(_ time: ScheduleTime) -> ScheduleTrigger { .daily([time]) }

    static func weekly(days: Set<ScheduleWeekday>, time: ScheduleTime) -> ScheduleTrigger {
        .weekly(days: days, times: [time])
    }

    var isRecurring: Bool {
        if case .once = self { return false }
        return true
    }

    var isValid: Bool {
        switch self {
        case let .daily(times): Self.timesAreValid(times)
        case let .weekly(days, times): !days.isEmpty && Self.timesAreValid(times)
        case let .interval(hours, _, _): Self.intervalHours.contains(hours)
        case .once: true
        }
    }

    static func timesAreValid(_ times: [ScheduleTime]) -> Bool {
        guard (1...maxTimes).contains(times.count) else { return false }
        let minutes = times.map(\.minuteOfDay).sorted()
        return zip(minutes, minutes.dropFirst() + [minutes[0] + 1_440]).allSatisfy { $1 - $0 >= minutesBetweenTimes }
    }
}

extension ScheduleTrigger {
    func nextSlot(after date: Date, calendar: Calendar) -> Date? {
        switch self {
        case let .daily(times):
            return Self.nextWallClockSlot(after: date, times: times, days: ScheduleWeekday.everyDay, calendar: calendar)
        case let .weekly(days, times):
            return Self.nextWallClockSlot(after: date, times: times, days: days, calendar: calendar)
        case let .interval(hours, anchor, days):
            let step = TimeInterval(max(hours, 1) * 3_600)
            var index = date < anchor ? 0 : Int(floor(date.timeIntervalSince(anchor) / step)) + 1
            for _ in 0...(7 * 24) {
                let slot = anchor.addingTimeInterval(Double(index) * step)
                if slot > date, Self.allows(days, slot, calendar: calendar) { return slot }
                index += 1
            }
            return nil
        case let .once(moment):
            return moment > date ? moment : nil
        }
    }

    func slots(after date: Date, before end: Date, limit: Int, calendar: Calendar) -> [Date] {
        switch self {
        case let .daily(times):
            return Self.wallClockSlots(after: date, before: end, limit: limit, times: times, days: ScheduleWeekday.everyDay,
                                       calendar: calendar)
        case let .weekly(days, times):
            return Self.wallClockSlots(after: date, before: end, limit: limit, times: times, days: days, calendar: calendar)
        case .interval, .once:
            var slots: [Date] = [], cursor = date
            while slots.count < limit, let next = nextSlot(after: cursor, calendar: calendar), next < end {
                slots.append(next)
                cursor = next
            }
            return slots
        }
    }

    func latestSlot(after lower: Date, notAfter upper: Date, calendar: Calendar) -> Date? {
        guard lower < upper else { return nil }
        switch self {
        case let .daily(times):
            return Self.latestWallClockSlot(after: lower, notAfter: upper, times: times, days: ScheduleWeekday.everyDay,
                                            calendar: calendar)
        case let .weekly(days, times):
            return Self.latestWallClockSlot(after: lower, notAfter: upper, times: times, days: days, calendar: calendar)
        case let .interval(hours, anchor, days):
            guard upper >= anchor else { return nil }
            let step = TimeInterval(max(hours, 1) * 3_600)
            var index = Int(floor(upper.timeIntervalSince(anchor) / step))
            while index >= 0 {
                let slot = anchor.addingTimeInterval(Double(index) * step)
                if slot <= lower { return nil }
                if Self.allows(days, slot, calendar: calendar) { return slot }
                index -= 1
            }
            return nil
        case let .once(moment):
            return moment > lower && moment <= upper ? moment : nil
        }
    }

    private static func allows(_ days: Set<ScheduleWeekday>, _ date: Date, calendar: Calendar) -> Bool {
        days.isEmpty || ScheduleWeekday(rawValue: calendar.component(.weekday, from: date)).map(days.contains) == true
    }

    static func slot(on day: Date, time: ScheduleTime, calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: calendar.startOfDay(for: day),
                      matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }

    private static func nextWallClockSlot(after date: Date, times: [ScheduleTime], days: Set<ScheduleWeekday>,
                                          calendar: Calendar) -> Date? {
        guard !days.isEmpty, !times.isEmpty else { return nil }
        let start = calendar.startOfDay(for: date)
        for offset in 0...8 {
            guard let day = calendar.date(byAdding: .day, value: offset, to: start),
                  allows(days, day, calendar: calendar) else { continue }
            let slots = times.compactMap { slot(on: day, time: $0, calendar: calendar) }
            if let next = slots.filter({ $0 > date }).min() { return next }
        }
        return nil
    }

    private static func wallClockSlots(after date: Date, before end: Date, limit: Int, times: [ScheduleTime],
                                       days: Set<ScheduleWeekday>, calendar: Calendar) -> [Date] {
        guard !days.isEmpty, !times.isEmpty else { return [] }
        var slots: [Date] = [], last = date
        var day = calendar.startOfDay(for: date)
        while day < end, slots.count < limit {
            guard let after = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            let next = calendar.startOfDay(for: after)
            if allows(days, day, calendar: calendar) {
                for slot in times.compactMap({ slot(on: day, time: $0, calendar: calendar) }).sorted() where slot > last {
                    guard slot < end, slots.count < limit else { return slots }
                    slots.append(slot)
                    last = slot
                }
            }
            guard next > day else { break }
            day = next
        }
        return slots
    }

    private static func latestWallClockSlot(after lower: Date, notAfter upper: Date, times: [ScheduleTime],
                                            days: Set<ScheduleWeekday>, calendar: Calendar) -> Date? {
        guard !days.isEmpty, !times.isEmpty else { return nil }
        let start = calendar.startOfDay(for: upper)
        for offset in 0...400 {
            guard let day = calendar.date(byAdding: .day, value: -offset, to: start) else { return nil }
            let slots = times.compactMap { slot(on: day, time: $0, calendar: calendar) }
            guard let slot = slots.filter({ $0 <= upper }).max() else { continue }
            if slot <= lower { return nil }
            if allows(days, day, calendar: calendar) { return slot }
        }
        return nil
    }
}

extension ScheduleTrigger: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, time, times, days, hours, anchor, at
    }

    private enum Kind: String, Codable {
        case daily, weekly, interval, once
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .daily(times):
            try container.encode(Kind.daily, forKey: .kind)
            try Self.encode(times, in: &container)
        case let .weekly(days, times):
            try container.encode(Kind.weekly, forKey: .kind)
            try container.encode(days.map(\.rawValue).sorted(), forKey: .days)
            try Self.encode(times, in: &container)
        case let .interval(hours, anchor, days):
            try container.encode(Kind.interval, forKey: .kind)
            try container.encode(hours, forKey: .hours)
            try container.encode(anchor, forKey: .anchor)
            if !days.isEmpty { try container.encode(days.map(\.rawValue).sorted(), forKey: .days) }
        case let .once(moment):
            try container.encode(Kind.once, forKey: .kind)
            try container.encode(moment, forKey: .at)
        }
    }

    private static func encode(_ times: [ScheduleTime], in container: inout KeyedEncodingContainer<CodingKeys>) throws {
        let times = ScheduleTime.ordered(times)
        try container.encodeIfPresent(times.first, forKey: .time)
        if times.count > 1 { try container.encode(times, forKey: .times) }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        func days() throws -> Set<ScheduleWeekday> {
            Set(try container.decodeIfPresent([Int].self, forKey: .days)?.compactMap(ScheduleWeekday.init(rawValue:)) ?? [])
        }
        func times() throws -> [ScheduleTime] {
            let times = try container.decodeIfPresent([ScheduleTime].self, forKey: .times) ?? []
            return times.isEmpty ? [try container.decode(ScheduleTime.self, forKey: .time)] : ScheduleTime.ordered(times)
        }
        switch try container.decode(Kind.self, forKey: .kind) {
        case .daily:
            self = .daily(try times())
        case .weekly:
            self = .weekly(days: try days(), times: try times())
        case .interval:
            self = .interval(hours: try container.decode(Int.self, forKey: .hours),
                             anchor: try container.decode(Date.self, forKey: .anchor), days: try days())
        case .once:
            self = .once(try container.decode(Date.self, forKey: .at))
        }
    }
}
