import Foundation
import UWP
import WinUI

@MainActor
final class CalendarListRail {
    enum Row: Equatable {
        case heading(String, top: Double)
        case day(String)
        case note(String)
        case event(CalendarEvent, color: ThemeRGB, time: String, isSelected: Bool)
        case runs(count: Int, from: Date, time: String)
        case group(String)
        case calendar(CalendarInfo, color: ThemeRGB, isOn: Bool)
        case schedules(isOn: Bool)
        case failure(String)
        case noAccounts
        case accountsRefused(String)
    }

    struct Doors {
        var selectEvent: @MainActor (CalendarEvent) -> Void
        var showRuns: @MainActor (Date) -> Void
        var openConnectors: (@MainActor () -> Void)?
    }

    typealias Entry = KeyedRows<Row>.Entry

    static let width: Double = 224

    let view = ScrollViewer()
    private let center: CalendarCenter
    private let doors: Doors
    private lazy var rows = KeyedRows<Row>(spacing: 1) { [unowned self] in self.make($0.row) }

    init(center: CalendarCenter, doors: Doors) {
        self.center = center
        self.doors = doors
        view.width = Self.width
        view.background = WindowsTheme.innerRail.brush
        view.verticalScrollBarVisibility = .auto
        view.horizontalScrollBarVisibility = .disabled
        rows.view.margin = Thickness(left: 6, top: 10, right: 6, bottom: 12)
        view.content = rows.view
        try? AutomationProperties.setName(view, L10n.string("Calendars"))
    }

    static func entries(in center: CalendarCenter, window: CalendarWindowState, slots: [CalendarScheduleSlot],
                        now: Date) -> [Entry] {
        var entries: [Entry] = []
        if center.accounts.isEmpty {
            let entry = switch center.accountsReading {
            case .known: Entry(id: "none", row: .noAccounts)
            case .reading: Entry(id: "reading", row: .note(L10n.string("Reading the calendar…")))
            case let .refused(reason): Entry(id: "refused", row: .accountsRefused(reason))
            }
            entries.append(entry)
        } else {
            entries.append(Entry(id: "upcoming", row: .heading(L10n.string("Upcoming"), top: 0)))
            entries += upcoming(in: center, window: window, slots: slots, now: now)
            entries.append(Entry(id: "calendars", row: .heading(L10n.string("Calendars"), top: 14)))
            entries += calendars(in: center)
        }
        entries.append(Entry(id: "Yardlet", row: .heading("Yardlet", top: center.accounts.isEmpty ? 0 : 8)))
        entries.append(Entry(id: "schedules", row: .schedules(isOn: center.showsSchedules)))
        return entries
    }

    private static func upcoming(in center: CalendarCenter, window: CalendarWindowState, slots: [CalendarScheduleSlot],
                                 now: Date) -> [Entry] {
        let days = CalendarUpcomingDay.days(of: center.events(in: window.upcomingRange), slots: slots,
                                            in: window.upcomingRange, now: now, calendar: window.calendar)
        guard !days.isEmpty else {
            let words = L10n.string(center.loading.isEmpty ? "Nothing in the coming days" : "Reading the calendar…")
            return [Entry(id: "nothing", row: .note(words))]
        }
        let colors = CalendarParts.colors(of: center)
        return days.flatMap { day in
            [Entry(id: "day \(day.day.timeIntervalSinceReferenceDate)",
                   row: .day(CalendarText.day(day.day, today: window.today, calendar: window.calendar)))]
                + day.items.map { item in Entry(id: item.id, row: row(item, colors: colors, window: window)) }
        }
    }

    private static func row(_ item: CalendarUpcomingItem, colors: [CalendarKey: ThemeRGB], window: CalendarWindowState) -> Row {
        switch item {
        case let .event(event):
            .event(event, color: colors[event.id.calendar] ?? CalendarParts.color(nil),
                   time: event.isAllDay ? L10n.string("All day") : CalendarText.time(event.start, calendar: window.calendar),
                   isSelected: window.selection == event.id)
        case let .runs(count, from):
            .runs(count: count, from: from,
                  time: L10n.format("from %@", CalendarText.time(from, calendar: window.calendar)))
        }
    }

    private static func calendars(in center: CalendarCenter) -> [Entry] {
        center.accounts.flatMap { account -> [Entry] in
            var entries: [Entry] = []
            for group in CalendarGroup.groups(of: account, calendars: center.calendars) {
                entries.append(Entry(id: "group " + group.id, row: .group(CalendarText.account(account, source: group.source))))
                entries += group.calendars.map { calendar in
                    Entry(id: "calendar \(calendar.id.accountID.uuidString) \(calendar.id.calendarID)",
                          row: .calendar(calendar, color: CalendarParts.color(calendar.color), isOn: center.isShown(calendar)))
                }
            }
            if let failure = center.failure(of: account.id) {
                entries.append(Entry(id: "failure " + account.id.uuidString, row: .failure(failure)))
            }
            return entries
        }
    }

    func show(_ entries: [Entry]) {
        rows.show(entries)
    }

    private func make(_ row: Row) -> FrameworkElement {
        switch row {
        case let .heading(title, top):
            let words = heading(title, semibold: true)
            words.margin = Thickness(left: 9, top: top + 6, right: 8, bottom: 6)
            return words
        case let .day(title):
            let words = heading(title)
            words.margin = Thickness(left: SidebarStyle.gutterWidth, top: 3, right: 8, bottom: 3)
            return words
        case let .group(title):
            let words = MiddleLabel(title, size: SidebarStyle.labelFontSize, weight: 400, level: .level4).view
            words.margin = Thickness(left: 9, top: 4, right: 8, bottom: 4)
            return words
        case let .note(words):
            let note = SidebarStyle.label(words)
            note.margin = Thickness(left: SidebarStyle.gutterWidth, top: 6, right: 8, bottom: 6)
            return note
        case let .event(event, color, time, isSelected):
            let mark = WinUI.Rectangle()
            mark.width = 3
            mark.height = 14
            mark.radiusX = 1.5
            mark.radiusY = 1.5
            mark.fill = CalendarParts.brush(color, 1)
            let title = CalendarText.title(event), note = event.awaitsAnswer ? L10n.string("Not replied") : nil
            let button = CalendarParts.rowButton(
                name: [title, note, time].compactMap { $0 }.joined(separator: ", "), isSelected: isSelected,
                status: isSelected ? L10n.string("Selected") : nil) { [doors] in doors.selectEvent(event) }
            button.content = line(mark, title: title, note: note, time: time, isSelected: isSelected)
            return button
        case let .runs(count, from, time):
            let title = L10n.format("%lld scheduled runs", count)
            let button = CalendarParts.rowButton(name: title + ", " + time) { [doors] in doors.showRuns(from) }
            try? AutomationProperties.setHelpText(button, L10n.string("Show the day's runs"))
            button.content = line(SidebarStyle.glyph(CalendarParts.Glyph.clock, size: 11, color: WindowsTheme.secondaryText),
                                  title: title, note: nil, time: time)
            return button
        case let .calendar(calendar, color, isOn):
            return toggle(calendar.name, color: CalendarParts.brush(color, 1), isOn: isOn) { [center] in
                center.setShown(!center.isShown(calendar), for: calendar)
            }
        case let .schedules(isOn):
            let gray = WindowsTheme.secondaryText.brush
            return toggle(L10n.string("Scheduled runs"), color: gray, check: CalendarParts.quietCheck, isOn: isOn,
                          showsClock: true) { [center] in
                center.setShowsSchedules(!center.showsSchedules)
            }
        case let .failure(message):
            let words = SidebarStyle.label(message)
            WholeWords.wrap(words)
            guard let open = doors.openConnectors else {
                words.margin = Thickness(left: SidebarStyle.gutterWidth, top: 4, right: 8, bottom: 4)
                return words
            }
            words.margin = Thickness(left: 0, top: 4, right: 0, bottom: 4)
            let button = CalendarParts.rowButton(name: message, leading: SidebarStyle.gutterWidth, action: open)
            try? AutomationProperties.setHelpText(button, L10n.string("Opens Settings › Connectors"))
            button.content = words
            return button
        case .noAccounts:
            return advice(L10n.string(
                "Connect Google Calendar or Outlook Calendar in Settings › Connectors to see your calendars here."),
                          button: doors.openConnectors.map { open in
                              ConversationStyle.grayButton(L10n.string("Open Connectors")) { open() }
                          })
        case let .accountsRefused(reason):
            return advice(reason, button: ConversationStyle.grayButton(L10n.string("Try again")) { [center] in
                center.readAccountsAgain?()
            })
        }
    }

    private func advice(_ message: String, button: Button?) -> FrameworkElement {
        let words = SidebarStyle.label(message)
        WholeWords.wrap(words)
        var parts: [UIElement] = [words]
        if let button { parts.append(button) }
        let stack = ConnectorSetupParts.column(spacing: 8, parts)
        stack.margin = Thickness(left: 9, top: 4, right: 8, bottom: 12)
        return stack
    }

    private func heading(_ title: String, semibold: Bool = false) -> TextBlock {
        let words = SidebarStyle.label(title, semibold: semibold)
        try? AutomationProperties.setHeadingLevel(words, semibold ? .level3 : .level4)
        return words
    }

    private func line(_ mark: FrameworkElement, title: String, note: String?, time: String, isSelected: Bool = false) -> Grid {
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.star, SidebarStyle.auto,
                                   SidebarStyle.auto])
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        let words = SidebarStyle.label(title, size: SidebarStyle.titleFontSize, color: WindowsTheme.text)
        if isSelected { words.fontWeight = UWP.FontWeight(weight: 500) }
        let unanswered = SidebarStyle.label(note ?? "", size: 11, color: SidebarStyle.orange)
        unanswered.fontWeight = UWP.FontWeight(weight: 500)
        unanswered.margin = Thickness(left: note == nil ? 0 : 6, top: 0, right: 0, bottom: 0)
        let ending = ConversationStyle.steady(SidebarStyle.label(time))
        ending.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        for (column, element) in ([mark, words, unanswered, ending] as [FrameworkElement]).enumerated() {
            try? Grid.setColumn(element, Int32(column))
            row.children.append(element)
        }
        return row
    }

    private func toggle(_ title: String, color: SolidColorBrush, check: ThemeColor = ComposerParts.white, isOn: Bool,
                        showsClock: Bool = false, action: @escaping @MainActor () -> Void) -> Button {
        let button = CalendarParts.rowButton(name: title, status: L10n.string(isOn ? "Shown" : "Hidden"), action: action)
        let row = Grid()
        SidebarStyle.columns(row, [SidebarStyle.pixels(SidebarStyle.gutterWidth), SidebarStyle.auto, SidebarStyle.star])
        let mark = Grid()
        let box = SidebarStyle.glyph(isOn ? CalendarParts.Glyph.checked : CalendarParts.Glyph.unchecked, size: 14,
                                     color: WindowsTheme.secondaryText)
        if isOn { box.foreground = color }
        mark.children.append(box)
        if isOn { mark.children.append(SidebarStyle.glyph(CalendarParts.Glyph.check, size: 9, color: check)) }
        mark.horizontalAlignment = .center
        mark.verticalAlignment = .center
        row.children.append(mark)
        if showsClock {
            let clock = SidebarStyle.glyph(CalendarParts.Glyph.clock, size: 11, color: WindowsTheme.secondaryText)
            clock.margin = Thickness(left: 0, top: 0, right: 5, bottom: 0)
            try? Grid.setColumn(clock, 1)
            row.children.append(clock)
        }
        let words = SidebarStyle.label(title, size: SidebarStyle.titleFontSize,
                                       color: isOn ? WindowsTheme.text : WindowsTheme.secondaryText)
        try? Grid.setColumn(words, 2)
        row.children.append(words)
        button.content = row
        return button
    }
}
