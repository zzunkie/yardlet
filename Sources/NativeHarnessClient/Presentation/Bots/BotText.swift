import Foundation

enum BotText {
    static func when(_ spec: String, now: Date = Date()) -> String {
        BotScheduleWhen.trigger(spec, anchor: now).map { ScheduleText.summary($0, now: now) } ?? spec
    }

    static func when(_ promise: BotPromise, now: Date = Date()) -> String {
        promise.trigger.map { ScheduleText.summary($0, now: now) } ?? when(promise.whenSpec, now: now)
    }

    static func speaks(_ sketch: BotSketch) -> String {
        switch (sketch.speaksFirst, sketch.schedule?.isOn == true ? sketch.schedule : nil) {
        case let (.whenNeeded, schedule?): L10n.format("%@, only when there is something for you", when(schedule.when))
        case let (.never, schedule?): when(schedule.when)
        case (.whenNeeded, nil): L10n.string("Only when there is something for you")
        case (.never, nil): L10n.string("Only when you talk to it")
        }
    }

    static func cannotReadMailOrCalendar(_ agent: String) -> String {
        L10n.format("%@ can't be used for a bot that reads mail or calendars. Choose another AI under Replies from.", agent)
    }

    static func reason(_ reason: BotAgentFitReason) -> String {
        switch reason {
        case .connectorsStayOn:
            L10n.string("Its own connectors stay on, so it can't be used for a bot that reads mail or calendars")
        case .shellAndWebStayOpen:
            L10n.string("It can't stop before sending, so it can't be used for a bot that reads mail or calendars")
        }
    }

    static func device(_ name: String) -> String {
        L10n.format("Replies on %@", name)
    }

    static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return L10n.string("Today") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return L10n.string("Yesterday")
        }
        return date.formatted(.dateTime.month(.abbreviated).day())
    }

    static func dateRule(_ date: Date, now: Date = Date(), calendar: Calendar = .autoupdatingCurrent) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        return day(date, now: now, calendar: calendar) + " " + time
    }

    static func activity(_ entry: BotActivity) -> String? {
        let summary = entry.summary
        if entry.kind.hasPrefix("sent.") { return sent(summary) }
        switch entry.kind {
        case BotActivityKind.promiseMade: return L10n.format("Promised: %@", summary)
        case BotActivityKind.promiseKept: return L10n.format("Did: %@", summary)
        case BotActivityKind.promiseCancelled: return L10n.format("Dropped: %@", summary)
        case BotActivityKind.promisePaused: return L10n.format("Paused after it kept failing: %@", summary)
        case BotActivityKind.checkedNothing: return L10n.string("Checked, nothing to tell you")
        case BotActivityKind.memoryTidied: return L10n.string("Tidied what it knows")
        case BotActivityKind.memoryTidyUndone: return L10n.string("Put back what it tidied")
        case BotActivityKind.digestUnopened: return L10n.format("You haven't opened: %@", summary)
        case BotActivityKind.eventWoke: return L10n.format("Looked because of: %@", summary)
        case BotActivityKind.blocked: return L10n.format("Stopped: %@", summary)
        default: return nil
        }
    }

    static func sent(_ summary: String) -> String {
        guard summary.hasPrefix("Sent "), let colon = summary.range(of: ": "),
              let to = summary[..<colon.lowerBound].range(of: " to ") else { return summary }
        return L10n.format("Sent “%@” to %@", String(summary[colon.upperBound...]),
                           String(summary[to.upperBound..<colon.lowerBound]))
    }

    static func countdown(until: Date, now: Date) -> String {
        let seconds = max(0, Int(until.timeIntervalSince(now).rounded(.up)))
        return L10n.format("Sending in %llds", Int64(seconds))
    }

    static func share(_ value: Double) -> String {
        value.formatted(.percent.precision(.fractionLength(0...1)))
    }
}
