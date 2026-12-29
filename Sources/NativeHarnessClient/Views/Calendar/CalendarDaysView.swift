import SwiftUI

struct CalendarDaysView: View {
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
    @Environment(\.colorScheme) private var colorScheme
    @State private var topHour: Int?

    static let gutter: CGFloat = 60
    static let hourNameRoom: CGFloat = 10
    static let hourHeight: CGFloat = 46

    var body: some View {
        if NewDesign.isOn {
            CalendarDesignDays(days: days, today: today, events: events, slots: slots, colors: colors, selection: selection,
                               calendar: calendar, onSelect: onSelect, onOpenSchedule: onOpenSchedule, onShowDay: onShowDay)
        } else {
            legacy
        }
    }

    @ViewBuilder private var legacy: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.calendarDays)
#endif
        let runs = CalendarDayRuns.byDay(slots, days: days, calendar: calendar)
        VStack(spacing: 0) {
            dayNames
            allDayRow(runs)
            Rectangle().fill(ParityTheme.strongSeparator).frame(height: 1)
            hours(runs)
        }
    }

    private var dayNames: some View {
        HStack(spacing: 0) {
            Color.clear.frame(width: Self.gutter)
            ForEach(days, id: \.self) { day in
                let isToday = calendar.isDate(day, inSameDayAs: today)
                let isWeekend = calendar.isDateInWeekend(day)
                HStack(alignment: .center, spacing: 5) {
                    Text(CalendarText.weekday(day, calendar: calendar))
                        .font(.system(size: 12 * scale, weight: isToday ? .semibold : .medium))
                        .foregroundStyle(isToday ? AnyShapeStyle(ParityTheme.accentText) : AnyShapeStyle.secondaryText)
                    Text(String(calendar.component(.day, from: day)))
                        .font(.system(size: isToday ? 13.5 * scale : 15 * scale, weight: isToday ? .semibold : .medium).monospacedDigit())
                        .foregroundStyle(isToday ? AnyShapeStyle(ParityTheme.onAccentButton)
                                         : isWeekend ? AnyShapeStyle.secondaryText : AnyShapeStyle(.primary))
                        .frame(minWidth: isToday ? 24 * scale : 0, minHeight: isToday ? 24 * scale : 0)
                        .background {
                            if isToday {
                                Circle().fill(ParityTheme.accentButtonFill)
                            }
                        }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }
        }
        .frame(height: 40 * scale)
    }

    private func allDayRow(_ runs: [CalendarDayRuns]) -> some View {
        let perDay = CalendarAllDay.days(days, events: events, calendar: calendar)
        let rows = CalendarAllDay.rows(perDay, runs: runs)
        return HStack(alignment: .top, spacing: 0) {
            Text(L10n.string("All day"))
                .font(.system(size: 10.5 * scale))
                .foregroundStyle(.tertiaryText)
                .lineLimit(1)
                .frame(width: Self.gutter - 8, alignment: .trailing)
                .padding(.trailing, 8)
                .padding(.top, 5)
            ForEach(Array(zip(days.indices, perDay)), id: \.0) { index, list in
                VStack(spacing: 2) {
                    ForEach(list.listed) { event in
                        CalendarAllDayBlock(event: event, color: color(of: event), isSelected: selection == event.id) { onSelect(event) }
                    }
                    if list.more > 0 {
                        Text(L10n.format("%lld more", list.more))
                            .font(.system(size: 11 * scale))
                            .foregroundStyle(.secondaryText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 6)
                            .frame(height: 20 * scale)
                    }
                    if index < runs.count, !runs[index].recurring.isEmpty {
                        recurringLine(runs[index].recurring, day: days[index])
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .top)
                .overlay(alignment: .leading) { Rectangle().fill(ParityTheme.separator).frame(width: 1) }
            }
        }
        .frame(height: max(26, CGFloat(rows) * 22 + 6) * scale, alignment: .top)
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
                    .padding(.top, Self.hourNameRoom)
            }
        }
        .scrollPosition(id: $topHour, anchor: .top)
        .onAppear { if topHour == nil { topHour = CalendarHours.first(of: events, calendar: calendar) } }
    }

    private func grid(width: CGFloat, runs: [CalendarDayRuns]) -> some View {
        let perHour = Self.hourHeight * scale
        let columnWidth = max(0, (width - Self.gutter) / CGFloat(max(days.count, 1)))
        return ZStack(alignment: .topLeading) {
            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                let isToday = calendar.isDate(day, inSameDayAs: today)
                let isWeekend = calendar.isDateInWeekend(day)
                if isToday {
                    Rectangle()
                        .fill(ParityTheme.accent.opacity(colorScheme == .dark ? 0.065 : 0.04))
                        .frame(width: columnWidth, height: perHour * 24)
                        .offset(x: Self.gutter + CGFloat(index) * columnWidth)
                        .allowsHitTesting(false)
                } else if isWeekend {
                    Rectangle()
                        .fill(ParityTheme.subtleFill)
                        .frame(width: columnWidth, height: perHour * 24)
                        .offset(x: Self.gutter + CGFloat(index) * columnWidth)
                        .allowsHitTesting(false)
                }
            }
            ForEach(0..<24, id: \.self) { hour in
                Rectangle().fill(ParityTheme.separator).frame(height: 1)
                    .padding(.leading, Self.gutter)
                    .offset(y: CGFloat(hour) * perHour)
                if hour > 0 {
                    Text(CalendarText.hour(calendar.date(bySettingHour: hour, minute: 0, second: 0, of: today) ?? today, calendar: calendar))
                        .font(.system(size: 11 * scale).monospacedDigit())
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                        .frame(width: Self.gutter - 8, alignment: .trailing)
                        .offset(y: CGFloat(hour) * perHour - 7 * scale)
                        .accessibilityHidden(true)
                }
            }
            ForEach(0...days.count, id: \.self) { index in
                Rectangle().fill(ParityTheme.separator).frame(width: 1, height: perHour * 24)
                    .offset(x: Self.gutter + CGFloat(index) * columnWidth)
            }
            ForEach(Array(days.enumerated()), id: \.element) { index, day in
                dayItems(day, once: index < runs.count ? runs[index].once : [],
                         x: Self.gutter + CGFloat(index) * columnWidth, width: columnWidth, perHour: perHour)
            }
            if let index = days.firstIndex(where: { calendar.isDate($0, inSameDayAs: today) }) {
                CalendarNowLine(day: days[index], calendar: calendar, perHour: perHour, width: columnWidth)
                    .offset(x: Self.gutter + CGFloat(index) * columnWidth - 3.5)
            }
        }
    }

    private func dayItems(_ day: Date, once runs: [CalendarScheduleSlot], x: CGFloat, width: CGFloat,
                          perHour: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(CalendarDayItem.items(on: day, events: events, runs: runs, calendar: calendar)) { item in
                let rect = item.frame(width: width, perHour: perHour, shortest: 18 * scale)
                block(item, height: rect.height)
                    .frame(width: rect.width, height: rect.height)
                    .offset(x: x + rect.minX, y: rect.minY)
            }
        }
    }

    @ViewBuilder
    private func block(_ item: CalendarDayItem, height: CGFloat) -> some View {
        switch item.content {
        case let .event(event):
            CalendarEventBlock(event: event, color: color(of: event), isSelected: selection == event.id,
                               showsTimes: height >= 34 * scale, calendar: calendar) { onSelect(event) }
        case let .run(slot):
            CalendarRunBlock(slot: slot, calendar: calendar) { onOpenSchedule(slot.scheduleID) }
        }
    }

    private func color(of event: CalendarEvent) -> Color {
        colors[event.id.calendar] ?? ParityTheme.accent
    }
}

private struct CalendarNowLine: View {
    let day: Date
    let calendar: Calendar
    let perHour: CGFloat
    let width: CGFloat

    var body: some View {
        TimelineView(.everyMinute) { context in
            let hours = CalendarHours.hour(of: context.date, on: day, calendar: calendar)
            HStack(spacing: 0) {
                Circle().fill(Color.red).frame(width: 7, height: 7)
                Rectangle().fill(Color.red).frame(width: max(0, width - 3), height: 1.5)
            }
            .offset(y: CGFloat(hours) * perHour - 3.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct CalendarEventBlock: View {
    let event: CalendarEvent
    let color: Color
    let isSelected: Bool
    let showsTimes: Bool
    let calendar: Calendar
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1.5) {
                Text(CalendarText.title(event))
                    .font(.system(size: 12 * scale, weight: .semibold))
                    .lineLimit(showsTimes ? 2 : 1)
                if showsTimes {
                    Text(CalendarText.time(event.start, calendar: calendar))
                        .font(.system(size: 11 * scale).monospacedDigit())
                        .foregroundStyle(.secondaryText)
                        .lineLimit(1)
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 4)
            .padding(.top, 3)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background { background }
            .clipShape(RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous))
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(CalendarText.title(event) + ", " + CalendarText.times(event.start, event.end, calendar: calendar))
        .accessibilityValue(event.awaitsAnswer ? L10n.string("Not replied") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var background: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        let isDark = colorScheme == .dark
        if event.awaitsAnswer {
            ZStack {
                shape.fill(color.opacity(isSelected ? (isDark ? 0.30 : 0.22) : (isDark ? 0.14 : 0.08)))
                CalendarDiagonalStripes(spacing: 8)
                    .stroke(color.opacity(isDark ? 0.24 : 0.16), lineWidth: 1)
            }
            .overlay(shape.strokeBorder(color, style: StrokeStyle(lineWidth: isSelected ? 2 : 1.25, dash: isSelected ? [] : [4, 2])))
        } else {
            shape.fill(color.opacity(isSelected ? (isDark ? 0.40 : 0.32) : (isDark ? 0.26 : 0.17)))
                .overlay(shape.strokeBorder(color.opacity(isSelected ? 0.65 : 0.30), lineWidth: 0.5))
                .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
        }
    }
}

struct CalendarAllDayBlock: View {
    let event: CalendarEvent
    let color: Color
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        let isDark = colorScheme == .dark
        Button(action: action) {
            Text(CalendarText.title(event))
                .font(.system(size: 11.5 * scale, weight: .semibold))
                .lineLimit(1)
                .padding(.leading, 8)
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 20 * scale)
                .background {
                    shape.fill(color.opacity(isSelected ? (isDark ? 0.40 : 0.32) : (isDark ? 0.26 : 0.18)))
                        .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 3) }
                }
                .clipShape(shape)
                .overlay {
                    if event.awaitsAnswer {
                        shape.strokeBorder(color, style: StrokeStyle(lineWidth: 1, dash: [4, 2]))
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(CalendarText.title(event) + ", " + L10n.string("All day"))
        .accessibilityValue(event.awaitsAnswer ? L10n.string("Not replied") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct CalendarDiagonalStripes: Shape {
    var spacing: CGFloat = 7

    func path(in rect: CGRect) -> Path {
        var path = Path()
        guard rect.width > 0, rect.height > 0 else { return path }
        var x = -rect.height
        while x < rect.width + rect.height {
            path.move(to: CGPoint(x: x, y: rect.maxY))
            path.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
            x += spacing
        }
        return path
    }
}

struct CalendarRunBlock: View {
    let slot: CalendarScheduleSlot
    let calendar: Calendar
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: 3) {
                Image(systemName: "clock").font(.system(size: 8.5 * scale, weight: .semibold))
                Text(slot.name).font(.system(size: 10.5 * scale, weight: .medium)).lineLimit(1)
            }
            .foregroundStyle(.secondaryText)
            .padding(.leading, 6)
            .padding(.trailing, 3)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                ZStack {
                    shape.fill(ParityTheme.subtleFill)
                    CalendarDiagonalStripes()
                        .stroke(Color.primary.opacity(0.055), lineWidth: 1)
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(ParityTheme.separator, lineWidth: 1))
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(L10n.string("Open the scheduled task"))
        .accessibilityLabel(slot.name + ", " + CalendarText.time(slot.at, calendar: calendar))
        .accessibilityHint(L10n.string("Open the scheduled task"))
    }
}

struct CalendarRecurringLine: View {
    let text: String
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "clock.arrow.circlepath").font(.system(size: 9 * scale, weight: .semibold))
                Text(text).font(.system(size: 11 * scale, weight: .medium).monospacedDigit()).lineLimit(1)
            }
            .foregroundStyle(.secondaryText)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 20 * scale)
            .background {
                ZStack {
                    shape.fill(ParityTheme.subtleFill)
                    CalendarDiagonalStripes()
                        .stroke(Color.primary.opacity(0.05), lineWidth: 1)
                }
                .clipShape(shape)
                .overlay(shape.strokeBorder(ParityTheme.separator, lineWidth: 1))
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(L10n.string("Show the day's runs"))
        .accessibilityLabel(text)
        .accessibilityHint(L10n.string("Show the day's runs"))
    }
}

extension Color {
    init?(calendarHex: String?) {
        guard let hex = calendarHex?.trimmingCharacters(in: CharacterSet(charactersIn: "#")), hex.count == 6,
              let value = UInt32(hex, radix: 16) else { return nil }
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
