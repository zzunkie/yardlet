import SwiftUI

struct CalendarDesignDays: View {
    let days: [Date]
    let today: Date
    let events: [CalendarEvent]
    let slots: [CalendarScheduleSlot]
    let colors: [CalendarKey: Color]
    let selection: CalendarEventKey?
    let calendar: Calendar
    let onSelect: (CalendarEvent) -> Void
    let onOpenSchedule: (UUID) -> Void
    let onShowDay: (Date) -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @State private var topHour: Int?
    @State private var gridWidth: CGFloat?

    static let gutter: CGFloat = DesignCalendarMetrics.gutter
    static let hourNameRoom: CGFloat = 10
    static let hourHeight: CGFloat = DesignCalendarMetrics.hour

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.calendarDays)
#endif
        let runs = CalendarDayRuns.byDay(slots, days: days, calendar: calendar)
        VStack(spacing: 0) {
            dayNames
            allDayRow(runs)
            hours(runs)
        }
        .background(ParityTheme.canvas)
    }

    private var dayNames: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.gutter * scale)
            ForEach(days, id: \.self) { day in
                let isToday = calendar.isDate(day, inSameDayAs: today)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        weekday(day)
                        date(day, isToday: isToday)
                    }
                    .padding(.horizontal, 8 * scale)
                    VStack(spacing: 0) {
                        weekday(day).font(.parity(.caption, scale: scale))
                        date(day, isToday: isToday).frame(minWidth: 22 * scale, minHeight: 22 * scale)
                    }
                    date(day, isToday: isToday)
                }
                .font(.parity(.control, scale: scale).monospacedDigit())
                .lineLimit(1)
                .column(columnWidth)
                .clipped()
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Self.dayName(day, calendar: calendar))
                .accessibilityAddTraits(isToday ? [.isHeader, .isSelected] : .isHeader)
            }
            if columnWidth != nil { Spacer(minLength: 0) }
        }
        .frame(height: DesignCalendarMetrics.dayNames * scale)
        .overlay(alignment: .bottom) { DesignRule() }
    }

    static func dayName(_ day: Date, calendar: Calendar) -> String {
        "\(CalendarText.weekday(day, calendar: calendar)) \(calendar.component(.day, from: day))"
    }

    private func weekday(_ day: Date) -> some View {
        Text(CalendarText.weekday(day, calendar: calendar))
            .foregroundStyle(ParityTheme.text2)
            .fixedSize()
    }

    private func date(_ day: Date, isToday: Bool) -> some View {
        Text(String(calendar.component(.day, from: day)))
            .fontWeight(.semibold)
            .foregroundStyle(isToday ? ParityTheme.onAccent : ParityTheme.text)
            .fixedSize()
            .frame(minWidth: 25 * scale, minHeight: 25 * scale)
            .background { if isToday { Circle().fill(ParityTheme.accent) } }
    }

    private var columnWidth: CGFloat? {
        gridWidth.map { max(0, ($0 - Self.gutter * scale) / CGFloat(max(days.count, 1))) }
    }

    @ViewBuilder
    private func allDayRow(_ runs: [CalendarDayRuns]) -> some View {
        let perDay = CalendarAllDay.days(days, events: events, calendar: calendar)
        let rows = CalendarAllDay.rows(perDay, runs: runs)
        if rows > 0 {
            HStack(alignment: .top, spacing: 0) {
                Text(L10n.string("All day"))
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: (Self.gutter - 12) * scale, alignment: .trailing)
                    .padding(.trailing, 12 * scale)
                    .padding(.top, 6)
                ForEach(Array(zip(days.indices, perDay)), id: \.0) { index, list in
                    VStack(spacing: 2) {
                        ForEach(list.listed) { event in
                            CalendarDesignAllDayCard(event: event, color: color(of: event), isSelected: selection == event.id) {
                                onSelect(event)
                            }
                        }
                        if list.more > 0 {
                            Text(L10n.format("%lld more", list.more))
                                .font(.parity(.caption, scale: scale))
                                .foregroundStyle(ParityTheme.text2)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.leading, 8)
                                .frame(height: 20 * scale)
                        }
                        if index < runs.count, !runs[index].recurring.isEmpty {
                            recurringLine(runs[index].recurring, day: days[index])
                        }
                    }
                    .padding(.horizontal, 3)
                    .padding(.vertical, 4)
                    .column(columnWidth, alignment: .top)
                    .overlay(alignment: .leading) { if index > 0 { DesignRule(isVertical: true) } }
                }
                if columnWidth != nil { Spacer(minLength: 0) }
            }
            .frame(height: (CGFloat(rows) * 22 + 8) * scale, alignment: .top)
            .overlay(alignment: .bottom) { DesignRule() }
        }
    }

    @ViewBuilder
    private func recurringLine(_ runs: [CalendarScheduleSlot], day: Date) -> some View {
        if calendar.isDate(day, inSameDayAs: today) {
            TimelineView(.everyMinute) { context in recurringLine(runs, day: day, now: context.date) }
        } else {
            recurringLine(runs, day: day, now: today)
        }
    }

    private func recurringLine(_ runs: [CalendarScheduleSlot], day: Date, now: Date) -> some View {
        CalendarRecurringLine(text: CalendarText.recurring(runs, on: day, today: today, now: now, calendar: calendar)) { onShowDay(day) }
    }

    private func hours(_ runs: [CalendarDayRuns]) -> some View {
        ScrollView(.vertical) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in Color.clear.frame(height: Self.hourHeight * scale).id(hour) }
            }
            .scrollTargetLayout()
            .padding(.bottom, Self.hourNameRoom)
            .overlay(alignment: .topLeading) {
                GeometryReader { geometry in grid(width: geometry.size.width, runs: runs) }
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
                    .padding(.top, Self.hourNameRoom)
            }
        }
        .scrollIndicators(.automatic)
        .scrollPosition(id: $topHour, anchor: .top)
        .onAppear { if topHour == nil { topHour = CalendarHours.first(of: events, calendar: calendar) } }
    }

    private func grid(width: CGFloat, runs: [CalendarDayRuns]) -> some View {
        let perHour = Self.hourHeight * scale
        let gutter = Self.gutter * scale
        let columnWidth = max(0, (width - gutter) / CGFloat(max(days.count, 1)))
        return ZStack(alignment: .topLeading) {
            ForEach(0..<24, id: \.self) { hour in
                DesignRule()
                    .padding(.leading, gutter)
                    .offset(y: CGFloat(hour) * perHour)
                if hour > 0 {
                    Text(CalendarText.hour(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: today) ?? today,
                                           calendar: calendar))
                        .font(.parity(.caption, scale: scale).monospacedDigit())
                        .foregroundStyle(ParityTheme.text2)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: gutter - 12 * scale, alignment: .trailing)
                        .offset(y: CGFloat(hour) * perHour - 8 * scale)
                        .accessibilityHidden(true)
                }
            }
            ForEach(1..<max(days.count, 1), id: \.self) { index in
                DesignRule(isVertical: true)
                    .frame(height: perHour * 24)
                    .offset(x: gutter + CGFloat(index) * columnWidth)
            }
            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                dayItems(day, once: index < runs.count ? runs[index].once : [],
                         x: gutter + CGFloat(index) * columnWidth, width: columnWidth, perHour: perHour)
            }
            if let index = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: today) }) {
                CalendarDesignNowLine(day: days[index], calendar: calendar, perHour: perHour, width: columnWidth)
                    .offset(x: gutter + CGFloat(index) * columnWidth - 3.5)
            }
        }
    }

    private func dayItems(_ day: Date, once runs: [CalendarScheduleSlot], x: CGFloat, width: CGFloat,
                          perHour: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(CalendarDayItem.items(on: day, events: events, runs: runs, calendar: calendar)) { item in
                let rect = item.frame(width: width, perHour: perHour, shortest: 20 * scale)
                block(item, height: rect.height)
                    .frame(width: max(0, rect.width - 1), height: rect.height)
                    .offset(x: x + rect.minX + 1, y: rect.minY)
            }
        }
    }

    @ViewBuilder
    private func block(_ item: CalendarDayItem, height: CGFloat) -> some View {
        switch item.content {
        case let .event(event):
            CalendarDesignEventCard(event: event, color: color(of: event), isSelected: selection == event.id,
                                    showsDetail: height >= 38 * scale, calendar: calendar) { onSelect(event) }
        case let .run(slot):
            CalendarDesignRunCard(slot: slot, calendar: calendar) { onOpenSchedule(slot.scheduleID) }
        }
    }

    private func color(of event: CalendarEvent) -> Color {
        colors[event.id.calendar] ?? ParityTheme.accent
    }
}

private extension View {
    func column(_ width: CGFloat?, alignment: Alignment = .center) -> some View {
        frame(maxWidth: width ?? .infinity, alignment: alignment).layoutPriority(1)
    }
}
