import Foundation
import Observation
import UWP
import WinUI

@MainActor
final class CalendarPane {
    struct Doors {
        var schedules: @MainActor () -> [ScheduledTask]
        var schedulesCalendar: @MainActor () -> Foundation.Calendar? = { nil }
        var openSchedule: (@MainActor (UUID) -> Void)?
        var askAgent: @MainActor (String) -> Void
        var openLink: @MainActor (URL) -> Void
        var openConnectors: (@MainActor () -> Void)?
        var sidebar: SidebarListDoors?
    }

    private struct Drawing: Equatable {
        enum Side: Equatable {
            case none
            case event(CalendarEventPane.State)
            case runs([CalendarScheduleSlot], day: Date, now: Date)
        }

        var month: String
        var days: String
        var span: CalendarSpan
        var isReading: Bool
        var canShowToday: Bool
        var grid: CalendarDaysGrid.State
        var rail: [CalendarListRail.Entry]
        var side: Side
    }

    let view = Grid()
    let window = CalendarWindowState()
    var listView: ScrollViewer { rail.view }
    private let look = CalendarLook.current
    private let center: CalendarCenter
    private let doors: Doors
    private let log: QAEventLog
    private let month = SidebarStyle.label("", size: 15, color: WindowsTheme.text, semibold: true)
    private let dates = SidebarStyle.label("", size: 13)
    private lazy var heading = SidebarStyle.label(L10n.string("Calendar (sidebar)"), size: 14, color: WindowsTheme.text,
                                                  semibold: true)
    private let busy = Border()
    private let today: Button
    private let previous: Button
    private let next: Button
    private let spans = Border()
    private var shownSpan: CalendarSpan?
    private let rail: CalendarListRail
    private let railLine = Border()
    private let grid: CalendarDaysGrid
    private let side = Border()
    private var shownSide: Border?
    private let event: CalendarEventPane
    private let runs: CalendarRunsList
    private var drawn: Drawing?
    private var readRanges: [DateInterval] = []
    private var keptSlots = CalendarKeptSlots()
    private var ticking: Task<Void, Never>?
    private var generation = 0
    private var isShown = false

    init(center: CalendarCenter, doors: Doors, log: QAEventLog) {
        self.center = center
        self.doors = doors
        self.log = log
        let window = window, look = look
        let showToday: @MainActor () -> Void = { window.showToday() }
        today = look.isDesign ? DesignParts.button(L10n.string("Today"), size: .small, action: showToday)
            : ConversationStyle.grayButton(L10n.string("Today"), action: showToday)
        typealias Glyph = CalendarParts.Glyph
        previous = CalendarParts.toolButton(Glyph.previous, name: L10n.string("Previous week"),
                                            isDesign: look.isDesign) { window.move(-1) }
        next = CalendarParts.toolButton(Glyph.next, name: L10n.string("Next week"), isDesign: look.isDesign) { window.move(1) }
        let showDay: @MainActor (Date) -> Void = { day in
            window.show(day, as: .day)
            window.selection = nil
        }
        rail = CalendarListRail(center: center, doors: .init(
            selectEvent: { window.reveal($0) }, showRuns: showDay, openConnectors: doors.openConnectors))
        let grid = CalendarDaysGrid(look: look) { choice in
            switch choice {
            case let .event(key): window.selection = window.selection == key ? nil : key
            case let .schedule(id): doors.openSchedule?(id)
            case let .day(day): showDay(day)
            }
        }
        self.grid = grid
        let previous = previous
        event = CalendarEventPane(isDesign: look.isDesign, doors: .init(
            respond: { try await center.respond(to: $0, $1) },
            askAgent: { doors.askAgent(CalendarText.handoff($0, account: $1, calendar: window.calendar)) },
            openLink: doors.openLink, close: { isByKeys in
                let closed = window.selection
                window.selection = nil
                guard isByKeys, closed.map(grid.focus) != true else { return }
                _ = try? previous.focus(.programmatic)
            }))
        runs = CalendarRunsList(look: look, calendar: { window.calendar }, openSchedule: doors.openSchedule)
        layOut()
        followAccounts()
    }

    func show() {
        guard !isShown else { return }
        isShown = true
        window.noteDayChanged()
        follow()
        ticking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60 - Calendar.current.component(.second, from: Date())))
                guard !Task.isCancelled, let self else { return }
                self.window.noteDayChanged()
                self.follow()
            }
        }
        log.write("showing calendar")
    }

    func focus() { _ = try? previous.focus(.programmatic) }

    private func handOnKeyboard() {
        guard !WindowKeyboard.waits(for: view, { [weak self] in self?.handOnKeyboard() }) else { return }
        guard window.selection.map(grid.focus) != true, shownSide !== runs.view || !runs.focusFirst() else { return }
        focus()
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        generation += 1
        ticking?.cancel()
        ticking = nil
        readRanges = []
        center.stopShowing(for: window.daysViewer)
        center.stopShowing(for: window.upcomingViewer)
    }

    private var isBesideList: Bool { doors.sidebar == nil }

    private func closesEventWithEscape(in part: FrameworkElement) {
        part.keyDown.addHandler { [weak self] _, args in
            guard let self, let args, args.key == .escape, !args.handled, self.window.selection != nil else { return }
            args.handled = true
            if !args.keyStatus.wasKeyDown { self.event.close() }
        }
    }

    private func layOut() {
        if look.isDesign { closesEventWithEscape(in: view) }
        if !isBesideList {
            if look.isDesign { closesEventWithEscape(in: rail.view) }
            rail.view.width = .nan
            rail.view.background = SidebarStyle.clear
        }
        view.background = ComposerParts.clear
        MailParts.rows(view, [SidebarStyle.auto, SidebarStyle.star])
        today.verticalAlignment = .center
        busy.visibility = .collapsed
        spans.verticalAlignment = .center
        view.children.append(look.isDesign ? designBar() : bar())

        let columns = Grid()
        SidebarStyle.columns(columns, [SidebarStyle.auto, SidebarStyle.auto, SidebarStyle.star, SidebarStyle.auto])
        railLine.width = 1
        railLine.background = WindowsTheme.separator.brush
        if !look.isDesign { grid.view.margin = Thickness(left: 6, top: 0, right: 12, bottom: 0) }
        for (index, part) in ([rail.view, railLine, grid.view, side] as [FrameworkElement]).enumerated()
            where isBesideList || index > 1 {
            try? Grid.setColumn(part, Int32(index))
            columns.children.append(part)
        }
        try? Grid.setRow(columns, 1)
        view.children.append(columns)
        view.sizeChanged.addHandler { [weak self] _, _ in self?.fitRail() }
        WindowsTheme.followColors(self) { [weak self] in
            Task { @MainActor in self?.follow() }
        }
        TextScale.shared.follow(self) { [weak self] in
            guard let self else { return }
            for pane in [self.event.view, self.runs.view] { pane.width = CalendarParts.sideWidth }
            self.fitRail()
            self.drawn = nil
            self.follow()
        }
    }

    private func bar() -> Border {
        SidebarStyle.least(ComposerParts.controlHeight, of: today)
        today.padding = Thickness(left: 10, top: 0, right: 10, bottom: 0)
        today.fontSize = 12
        let title = ConversationStyle.row([month, dates], shortening: 1, spacing: 10)
        title.verticalAlignment = .center
        try? AutomationProperties.setHeadingLevel(month, .level2)
        let actions = ConversationStyle.row([busy, today, previous, next, spans], spacing: 10)
        let bar = MailParts.toolbar(title, [actions])
        bar.padding = Thickness(left: 12, top: 0, right: 12, bottom: 0)
        return bar
    }

    private func designBar() -> Border {
        ConversationStyle.steadyDigits(month)
        month.fontSize = Double(DesignTypeMetrics.caption)
        month.fontWeight = UWP.FontWeight(weight: 400)
        month.foreground = WindowsTheme.secondaryText.brush
        try? AutomationProperties.setAccessibilityView(month, .raw)
        try? AutomationProperties.setHeadingLevel(heading, .level2)
        let title = ConnectorSetupParts.column(spacing: 1, [heading, month])
        title.verticalAlignment = .center
        spans.margin = Thickness(left: 6, top: 0, right: 0, bottom: 0)
        let actions = ConversationStyle.row([busy, previous, today, next, spans], spacing: 8)
        let bar = MailParts.toolbar(title, [actions])
        bar.minHeight = Double(DesignBarMetrics.title)
        bar.borderThickness = Thickness(left: 0, top: 0, right: 0, bottom: 0)
        bar.padding = Thickness(left: 16, top: 0, right: 12, bottom: 0)
        return bar
    }

    private func fitRail() {
        let width = view.actualWidth
        guard width > 0 else { return }
        dates.visibility = width < 520 ? .collapsed : .visible
        guard isBesideList else { return }
        let room = width - CalendarListRail.width - (side.child == nil ? 0 : CalendarParts.sideWidth)
        let shows: Visibility = room < 320 ? .collapsed : .visible
        if rail.view.visibility != shows {
            let hadKeyboard = KeptKeyboard(in: rail.view) != nil
            rail.view.visibility = shows
            railLine.visibility = shows
            if hadKeyboard { handOnKeyboard() }
        }
    }

    private func followAccounts() {
        let isEnabled = withObservationTracking { center.isEnabled } onChange: { [weak self] in
            Task { @MainActor in self?.followAccounts() }
        }
        if !isEnabled { window.reset() }
    }

    private func follow() {
        guard isShown else { return }
        generation += 1
        let current = generation
        let isDark = view.actualTheme == .dark
        let (drawing, ranges) = withObservationTracking {
            (read(now: Date(), isDark: isDark), window.readRanges)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == current else { return }
                self.follow()
            }
        }
        draw(drawing)
        show(ranges)
    }

    private func show(_ ranges: [DateInterval]) {
        guard ranges != readRanges, let first = ranges.first else { return }
        readRanges = ranges
        center.show(first, for: window.daysViewer)
        if ranges.count > 1 {
            center.show(ranges[1], for: window.upcomingViewer)
        } else {
            center.stopShowing(for: window.upcomingViewer)
        }
    }

    private func read(now: Date, isDark: Bool) -> Drawing {
        let range = window.range, calendar = window.calendar
        let events = center.events(in: range)
        let schedules = center.showsSchedules ? doors.schedules() : []
        let kept = keptSlots.slots(of: schedules, in: [range, window.upcomingRange],
                                   calendar: doors.schedulesCalendar() ?? calendar)
        let slots = kept[0]
        let colors = CalendarParts.colors(of: center)
        let chosen = window.selection.flatMap { key in events.first { $0.id == key } }
        var side = Drawing.Side.none
        if let chosen {
            let account = center.account(chosen.id.calendar.accountID)
            let info = center.accountCalendars[chosen.id.calendar.accountID]?.first { $0.id == chosen.id.calendar }
            side = .event(.init(event: chosen, when: CalendarText.when(chosen, calendar: calendar),
                                place: info.map { CalendarText.place($0, account: account) }, account: account,
                                color: colors[chosen.id.calendar] ?? CalendarParts.color(nil),
                                scale: look.isDesign ? TextScale.shared.value : WindowsTextScale()))
        } else if window.span == .day, !slots.isEmpty {
            side = .runs(slots, day: range.start, now: calendar.startOfMinute(now))
        }
        let blocks = CalendarBlocks(calendar: calendar, colors: colors, accent: CalendarParts.color(nil),
                                    selection: window.selection, isDark: isDark, opensSchedules: doors.openSchedule != nil,
                                    scale: TextScale.shared.value.ratio(12), look: look)
        let isRead = center.shownEvents.keys.contains { $0.contains(range) }
        var grid = blocks.grid(window.days, today: window.today, events: events, slots: slots, now: now)
        grid.isRead = isRead
        return Drawing(
            month: CalendarText.month(range.start, calendar: calendar),
            days: CalendarText.days(range, span: window.span, calendar: calendar), span: window.span,
            isReading: center.loading.contains { $0.contains(range) } && !isRead,
            canShowToday: !(window.showsToday && window.span == .week),
            grid: grid,
            rail: CalendarListRail.entries(in: center, window: window, slots: kept[1], now: now), side: side)
    }

    private func draw(_ drawing: Drawing) {
        guard drawing != drawn else { return }
        if drawing.month != drawn?.month {
            month.text = drawing.month
            if look.isDesign { try? AutomationProperties.setName(heading, heading.text + ", " + drawing.month) }
        }
        if drawing.days != drawn?.days { dates.text = drawing.days }
        if drawing.isReading != drawn?.isReading {
            let ring = drawing.isReading ? readingRing() : nil
            busy.child = ring
            busy.visibility = ring == nil ? .collapsed : .visible
        }
        let keepsToday = !drawing.canShowToday && today.focusState != .unfocused
        if today.isEnabled != (drawing.canShowToday || keepsToday) { today.isEnabled.toggle() }
        today.opacity = keepsToday ? 0.5 : 1
        let leavesBlock = drawing.span != drawn?.span && KeptKeyboard(in: grid.view) != nil
        if drawing.span != drawn?.span { show(drawing.span) }
        grid.show(drawing.grid)
        rail.show(drawing.rail)
        if drawing.side != drawn?.side { show(drawing.side) }
        if leavesBlock { handOnKeyboard() }
        drawn = drawing
    }

    private func readingRing() -> FrameworkElement {
        let name = L10n.string("Reading the calendar…")
        guard !look.isDesign else { return DesignProgressParts.spinner(named: name) }
        let ring = ConversationStyle.spinner(size: 14)
        try? AutomationProperties.setName(ring, name)
        return ring
    }

    private static var spanOptions: [(value: String, title: String)] {
        [(value: "day", title: L10n.string("Calendar day")), (value: "week", title: L10n.string("Calendar week"))]
    }

    private lazy var switcher = DesignSwitcher(named: L10n.string("Calendar span"), options: Self.spanOptions,
                                               selected: "week") { [weak self] value in
        let chosen: CalendarSpan = value == "day" ? .day : .week
        self?.shownSpan = chosen
        self?.window.span = chosen
    }

    private func show(_ span: CalendarSpan) {
        if look.isDesign {
            if spans.child == nil { spans.child = switcher.view }
            shownSpan = span
            switcher.choose(span == .day ? "day" : "week")
        } else if span != shownSpan {
            shownSpan = span
            let options = Self.spanOptions
            spans.child = ChoiceSegments.make(named: L10n.string("Calendar span"), options: options,
                                              selected: span == .day ? "day" : "week") { [weak self] value in
                let chosen: CalendarSpan = value == "day" ? .day : .week
                self?.shownSpan = chosen
                self?.window.span = chosen
            }
        }
        MailParts.change(previous, glyph: CalendarParts.Glyph.previous,
                         name: L10n.string(span == .day ? "Previous day" : "Previous week"))
        MailParts.change(next, glyph: CalendarParts.Glyph.next, name: L10n.string(span == .day ? "Next day" : "Next week"))
    }

    private func show(_ side: Drawing.Side) {
        let shown: Border?
        switch side {
        case .none: shown = nil
        case let .event(state):
            event.show(state)
            shown = event.view
        case let .runs(slots, day, now):
            runs.show(slots, on: day, now: now)
            shown = runs.view
        }
        guard shownSide !== shown else { return }
        shownSide = shown
        self.side.child = shown
        fitRail()
    }
}

@MainActor
struct CalendarBlocks {
    var calendar: Calendar
    var colors: [CalendarKey: ThemeRGB]
    var accent: ThemeRGB
    var selection: CalendarEventKey?
    var isDark: Bool
    var opensSchedules: Bool
    var scale = 1.0
    var look = CalendarLook.plain

    func grid(_ days: [Date], today: Date, events: [CalendarEvent], slots: [CalendarScheduleSlot],
              now: Date) -> CalendarDaysGrid.State {
        let runs = CalendarDayRuns.byDay(slots, days: days, calendar: calendar)
        let allDay = CalendarAllDay.days(days, events: events, calendar: calendar)
        let shown = days.enumerated().map { index, day in
            let weekday = CalendarText.weekday(day, calendar: calendar), number = String(calendar.component(.day, from: day))
            var above = allDay[index].listed.map { self.allDay($0) }
            if !runs[index].recurring.isEmpty {
                above.append(recurring(runs[index].recurring, day: day, today: today, now: now))
            }
            return CalendarDaysGrid.Day(
                date: day, weekday: weekday, number: number, name: CalendarText.dayName(day, calendar: calendar),
                isToday: calendar.isDate(day, inSameDayAs: today), isWeekend: calendar.isDateInWeekend(day), accent: accent,
                isDark: isDark, allDay: above, more: allDay[index].more,
                items: CalendarDayItem.items(on: day, events: events, runs: runs[index].once, calendar: calendar)
                    .sorted { $0.start < $1.start }.map { item($0, day: day) })
        }
        return CalendarDaysGrid.State(
            days: shown,
            hours: (0..<24).map { hour in
                CalendarText.hour(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: today) ?? today, calendar: calendar)
            },
            rows: CalendarAllDay.rows(allDay, runs: runs), firstHour: CalendarHours.first(of: events, calendar: calendar),
            now: shown.contains(where: \.isToday) ? CalendarHours.hour(of: now, on: today, calendar: calendar) : nil,
            scale: scale)
    }

    private func color(_ event: CalendarEvent) -> ThemeRGB { colors[event.id.calendar] ?? accent }

    private func allDay(_ event: CalendarEvent) -> CalendarDaysGrid.Item {
        let title = CalendarText.title(event)
        return .init(id: DeskTodayItem.eventID(event.id), block: .init(
            kind: .allDay, title: title, name: title + ", " + L10n.string("All day"),
            tip: look.isDesign ? title : nil, color: color(event),
            isSelected: selection == event.id, awaitsAnswer: event.awaitsAnswer, isDark: isDark), choice: .event(event.id))
    }

    private func recurring(_ runs: [CalendarScheduleSlot], day: Date, today: Date, now: Date) -> CalendarDaysGrid.Item {
        let words = CalendarText.recurring(runs, on: day, today: today, now: now, calendar: calendar)
        return .init(id: "recurring", block: .init(
            kind: .recurring, title: words, name: words, hint: L10n.string("Show the day's runs"), color: accent,
            isDark: isDark), choice: .day(day))
    }

    private func item(_ item: CalendarDayItem, day: Date) -> CalendarDaysGrid.Item {
        let height = look.height(of: item)
        let isLow = height < 22
        switch item.content {
        case let .event(event):
            let title = CalendarText.title(event)
            return .init(id: item.id, block: .init(
                kind: .event, title: title,
                time: height < look.roomForTimes ? nil : look.isDesign ? CalendarText.startAndPlace(event, calendar: calendar)
                    : CalendarText.time(event.start, calendar: calendar),
                name: title + ", " + CalendarText.times(event.start, event.end, calendar: calendar),
                tip: look.isDesign ? title : nil, color: color(event),
                isSelected: selection == event.id, awaitsAnswer: event.awaitsAnswer, isLow: isLow,
                lines: look.roomForTwoLines.map { height >= $0 } == true ? 2 : 1, isDark: isDark),
                choice: .event(event.id), place: item)
        case let .run(slot):
            return .init(id: item.id, block: .init(
                kind: .run, title: slot.name, name: slot.name + ", " + CalendarText.time(slot.at, calendar: calendar),
                hint: L10n.string(opensSchedules ? "Open the scheduled task" : "Show the day's runs"),
                color: accent, isLow: isLow, isDark: isDark),
                choice: opensSchedules ? .schedule(slot.scheduleID) : .day(day), place: item)
        }
    }
}
