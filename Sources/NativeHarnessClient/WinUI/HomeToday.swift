import Foundation

@MainActor
final class HomeToday {
    struct Reading {
        var mail: [MailThreadSummary] = []
        var day: DateInterval?
        var calendar: DeskCalendar?
    }

    private let mailbox: MailboxCenter
    private let calendar: CalendarCenter
    private let viewer = UUID()
    private var shownDay: DateInterval?

    init(mailbox: MailboxCenter, calendar: CalendarCenter) {
        self.mailbox = mailbox
        self.calendar = calendar
    }

    func read(now: Date, accent: ThemeRGB, isDark: Bool, isAllowed: Bool = true) -> Reading {
        guard isAllowed else { return Reading() }
        var reading = Reading()
        if mailbox.isEnabled { reading.mail = DeskProjection.unreadMail(mailbox.threads) }
        if calendar.isEnabled {
            let day = DeskProjection.today(of: now)
            reading.day = day
            reading.calendar = DeskCalendar(events: calendar.events(in: day), colors: CalendarParts.colors(of: calendar),
                                            accent: accent, isDark: isDark)
        }
        return reading
    }

    func show(_ day: DateInterval?) {
        guard day != shownDay else { return }
        shownDay = day
        if let day { calendar.show(day, for: viewer) } else { calendar.stopShowing(for: viewer) }
    }
}
