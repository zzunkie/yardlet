import Foundation

enum ScheduleText {
    static func summary(_ trigger: ScheduleTrigger, calendar: Calendar = .autoupdatingCurrent,
                        now: Date = Date()) -> String {
        switch trigger {
        case let .daily(times):
            return L10n.format("Every day at %@", timeList(times, calendar: calendar))
        case let .weekly(days, times):
            let at = timeList(times, calendar: calendar)
            if days == ScheduleWeekday.everyDay { return L10n.format("Every day at %@", at) }
            if days == ScheduleWeekday.weekdays { return L10n.format("Weekdays at %@", at) }
            return L10n.format("Every %@ at %@", dayList(days, calendar: calendar), at)
        case let .interval(hours, _, days):
            let every = hours == 1 ? L10n.string("Every hour") : L10n.format("Every %lld hours", Int64(hours))
            guard !days.isEmpty, days != ScheduleWeekday.everyDay else { return every }
            let on = days == ScheduleWeekday.weekdays ? L10n.string("Weekdays") : dayList(days, calendar: calendar)
            return L10n.format("%@ on %@", every, on)
        case let .once(date):
            return L10n.format("Once, %@", moment(date, relativeTo: now, calendar: calendar))
        }
    }

    static func dayList(_ days: Set<ScheduleWeekday>, calendar: Calendar = .autoupdatingCurrent) -> String {
        let symbols = calendar.shortWeekdaySymbols
        return ScheduleWeekday.ordered(days, calendar: calendar)
            .map { symbols[$0.rawValue - 1] }
            .joined(separator: ", ")
    }

    static func timeList(_ times: [ScheduleTime], calendar: Calendar = .autoupdatingCurrent) -> String {
        ScheduleTime.ordered(times).map { timeText($0, calendar: calendar) }.joined(separator: ", ")
    }

    static func timeText(_ time: ScheduleTime, calendar: Calendar = .autoupdatingCurrent) -> String {
        let date = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0,
                                 of: calendar.startOfDay(for: Date())) ?? Date()
        return ScheduleDateFormatters.shared.formatter(.time, calendar: calendar).string(from: date)
    }

    static func moment(_ date: Date, relativeTo now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        if (-1...1).contains(days) { return relativeDay(date, days: days, calendar: calendar) }
        let style: ScheduleDateFormatters.Style = if (2...6).contains(days) {
            .template("EEE jmm")
        } else if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            .template("MMMd EEE jmm")
        } else {
            .template("yMMMd jmm")
        }
        return ScheduleDateFormatters.shared.formatter(style, calendar: calendar).string(from: date)
    }

    private static func relativeDay(_ date: Date, days: Int, calendar: Calendar) -> String {
#if os(Windows)
        let time = ScheduleDateFormatters.shared.formatter(.time, calendar: calendar).string(from: date)
        return switch days {
        case ..<0: L10n.format("Yesterday %@", time)
        case 0: L10n.format("Today %@", time)
        default: L10n.format("Tomorrow %@", time)
        }
#else
        return ScheduleDateFormatters.shared.formatter(.relativeDay, calendar: calendar).string(from: date)
#endif
    }

    static func runTitle(_ name: String, at date: Date, calendar: Calendar = .autoupdatingCurrent) -> String {
        let formatter = ScheduleDateFormatters.shared.formatter(.template("MMMd jmm"), calendar: calendar)
        return "\(name) · \(formatter.string(from: date))"
    }

    static var cutOff: String { L10n.string("Cut off: Yardlet closed while it was starting") }

    static func status(_ schedule: ScheduledTask, nextRun: Date?, isStarting: Bool, now: Date = Date(),
                       calendar: Calendar = .autoupdatingCurrent) -> String {
        if isStarting { return L10n.string("Starting a run…") }
        switch schedule.state.stopReason {
        case .repeatedFailures?:
            return L10n.format("Turned off after %lld failed starts", Int64(ScheduleRunPolicy.failureLimit))
        case .finished?:
            return L10n.string("Ran once")
        case .expired? where schedule.wasCutOff:
            return cutOff
        case .expired?:
            return L10n.string("Its time passed while it could not run")
        case nil:
            break
        }
        guard schedule.isEnabled else { return L10n.string("Paused") }
        if let waiting = waiting(schedule) { return waiting }
        guard let nextRun else { return L10n.string("No next run") }
        return L10n.format("Next run %@", moment(nextRun, relativeTo: now, calendar: calendar))
    }

    static func waiting(_ schedule: ScheduledTask) -> String? {
        switch schedule.state.wait?.reason {
        case .network?: L10n.string("Waiting for the network")
        case .drive?: L10n.string("Waiting for the folder’s drive")
        case nil:
            schedule.state.runs.contains { $0.outcome == .deferred } ? L10n.string("Waiting until the task is available") : nil
        }
    }

    static func cadence(_ trigger: ScheduleTrigger, calendar: Calendar = .autoupdatingCurrent) -> String {
        switch trigger {
        case .daily:
            return L10n.string("Every day")
        case let .weekly(days, _):
            if days == ScheduleWeekday.everyDay { return L10n.string("Every day") }
            if days == ScheduleWeekday.weekdays { return L10n.string("Weekdays") }
            return L10n.format("Every %@", dayList(days, calendar: calendar))
        case let .interval(hours, _, _):
            return hours == 1 ? L10n.string("Every hour") : L10n.format("Every %lld hours", Int64(hours))
        case .once:
            return L10n.string("Once")
        }
    }

    static func row(_ schedule: ScheduledTask, nextRun: Date?, isStarting: Bool, now: Date = Date(),
                    calendar: Calendar = .autoupdatingCurrent) -> String {
        if isStarting { return L10n.string("Starting a run…") }
        let cadence = cadence(schedule.trigger, calendar: calendar)
        switch schedule.state.stopReason {
        case .finished?:
            return schedule.state.lastRunAt.map { L10n.format("Ran %@", moment($0, relativeTo: now, calendar: calendar)) }
                ?? L10n.string("Ran once")
        case .repeatedFailures?, .expired?:
            return status(schedule, nextRun: nil, isStarting: false, now: now, calendar: calendar)
        case nil:
            break
        }
        guard schedule.isEnabled else { return "\(L10n.string("Paused")) · \(cadence)" }
        if let waiting = waiting(schedule) { return waiting }
        guard let nextRun else { return "\(L10n.string("No next run")) · \(cadence)" }
        return "\(moment(nextRun, relativeTo: now, calendar: calendar)) · \(cadence)"
    }

    static func listRow(_ schedule: ScheduledTask, nextRun: Date?, isStarting: Bool, now: Date = Date(),
                        calendar: Calendar = .autoupdatingCurrent) -> (time: String?, line: String) {
        guard !isStarting, schedule.isEnabled, schedule.state.stopReason == nil, let nextRun,
              waiting(schedule) == nil else {
            return (nil, row(schedule, nextRun: nextRun, isStarting: isStarting, now: now, calendar: calendar))
        }
        return (time(nextRun, in: ScheduleListSections.Day(nextRun, now: now, calendar: calendar), calendar: calendar),
                cadence(schedule.trigger, calendar: calendar))
    }

    static func time(_ date: Date, in day: ScheduleListSections.Day, calendar: Calendar = .autoupdatingCurrent) -> String {
        let style: ScheduleDateFormatters.Style = switch day {
        case .today, .tomorrow: .time
        case .nextSevenDays: .template("EEE jmm")
        case .later: .template("MMMd")
        }
        return ScheduleDateFormatters.shared.formatter(style, calendar: calendar).string(from: date)
    }

    static func shortMoment(_ date: Date, relativeTo now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        let day = ScheduleListSections.Day(date, now: now, calendar: calendar)
        guard day == .tomorrow else { return time(date, in: day, calendar: calendar) }
        return relativeDay(date, days: 1, calendar: calendar)
    }

    static func title(of day: ScheduleListSections.Day) -> String {
        switch day {
        case .today: L10n.string("Today")
        case .tomorrow: L10n.string("Tomorrow")
        case .nextSevenDays: L10n.string("Next 7 days")
        case .later: L10n.string("Later")
        }
    }

    static func railDetail(_ schedule: ScheduledTask, nextRun: Date?, now: Date = Date(),
                           calendar: Calendar = .autoupdatingCurrent) -> String {
        guard schedule.isEnabled, schedule.state.stopReason == nil,
              waiting(schedule) == nil else {
            return row(schedule, nextRun: nil, isStarting: false, now: now, calendar: calendar)
        }
        let repeats = schedule.trigger.isRecurring ? summary(schedule.trigger, calendar: calendar, now: now)
            : L10n.string("Once")
        guard let nextRun else { return repeats }
        return "\(repeats) · \(SessionJobText.nextRun(at: nextRun, now: now))"
    }

    static func lastRun(_ schedule: ScheduledTask, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String? {
        schedule.state.lastRunAt.map { lastRun(at: $0, now: now, calendar: calendar) }
    }

    static func lastRun(at date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        L10n.format("Last run %@", moment(date, relativeTo: now, calendar: calendar))
    }

    static func latestRun(_ run: ScheduledTaskRun, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        let when = lastRun(at: run.at, now: now, calendar: calendar)
        switch run.outcome {
        case .started: return when
        case .deferred: return L10n.string("Waiting until the task is available")
        case .expired: return L10n.string("Missed: the task was unavailable for 24 hours")
        case .skipped where run.isOffline == true: return "\(when) · \(offline)"
        case .skipped: return "\(when) · \(skipReason(run.skipReason ?? .previousRunActive))"
        case .failed where run.isCutOff == true: return "\(when) · \(cutOff)"
        case .failed: return "\(when) · \(couldNotStart(run.failure ?? ""))"
        }
    }

    static func skipReason(_ reason: ScheduledTaskRun.SkipReason) -> String {
        switch reason {
        case .previousRunActive: L10n.string("Skipped: the previous run is still going")
        case .targetBusy: L10n.string("Skipped: the task was busy")
        }
    }

    static var offline: String { L10n.string("Not started: no internet connection") }

    static func couldNotStart(_ message: String) -> String {
        message.isEmpty ? L10n.string("Could not start") : L10n.format("Could not start: %@", message)
    }

    static func trigger(_ trigger: ScheduledTaskRun.Trigger) -> String {
        switch trigger {
        case .scheduled: L10n.string("On schedule")
        case .missed: L10n.string("Missed, ran late")
        case .manual: L10n.string("Run now")
        case .event: L10n.string("Started by an event")
        }
    }

    static func origin(_ origin: ScheduleOrigin) -> String {
        switch origin.app {
        case .claudeApp: L10n.string("Imported from the Claude app.")
        case .codexApp: L10n.string("Imported from the Codex app.")
        }
    }
}

final class ScheduleDateFormatters: @unchecked Sendable {
    enum Style: Hashable {
        case time
        case relativeDay
        case template(String)
    }

    private struct Key: Hashable {
        let style: Style
        let calendar: Calendar
        let timeZone: TimeZone
        let locale: Locale
    }

    static let shared = ScheduleDateFormatters()

    private let lock = NSLock()
    private var formatters: [Key: DateFormatter] = [:]
    private var observers: [NSObjectProtocol] = []

    private init() {
        observers = [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.removeAll()
            }
        }
    }

    private func removeAll() {
        lock.withLock { formatters.removeAll() }
    }

    func formatter(_ style: Style, calendar: Calendar) -> DateFormatter {
        let key = Key(style: style, calendar: calendar, timeZone: calendar.timeZone, locale: .current)
        return lock.withLock {
            if let kept = formatters[key] { return kept }
            let formatter = DateFormatter()
            formatter.locale = key.locale
            formatter.calendar = calendar
            formatter.timeZone = key.timeZone
            switch style {
            case .time:
                formatter.dateStyle = .none
                formatter.timeStyle = .short
            case .relativeDay:
                formatter.doesRelativeDateFormatting = true
                formatter.dateStyle = .medium
                formatter.timeStyle = .short
            case let .template(template):
                formatter.setLocalizedDateFormatFromTemplate(template)
            }
            formatters[key] = formatter
            return formatter
        }
    }
}
