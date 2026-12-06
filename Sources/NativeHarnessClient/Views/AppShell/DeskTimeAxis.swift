import SwiftUI

struct DeskTimeAxis: View, @MainActor Equatable {
    let items: [DeskAxisItem]
    let colors: [CalendarKey: Color]
    let minute: Date
    let day: DateInterval
    var highlighted: String?
    let onOpenEvent: (CalendarEvent) -> Void
    let onOpenSchedule: (UUID) -> Void
    var onShowRan: () -> Void = {}
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.colorScheme) private var colorScheme
    @State private var openedOn: Int?
    @State private var topHour: Int?
    @State private var pendingScrolls = 0

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.items == rhs.items && lhs.colors == rhs.colors && lhs.minute == rhs.minute && lhs.day == rhs.day
            && lhs.highlighted == rhs.highlighted
    }

    static let hours = 9...23
    static let minimumHourHeight: CGFloat = 44
    static let fewestHours = 6
    static let labelWidth: CGFloat = 38
    private static let inset: CGFloat = 8

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.deskAxis)
#endif
        let calendar = Calendar.current
        let hours = shownHours(calendar: calendar)
        let opening = openedOn ?? min(max(hours.lowerBound, Int(hour(of: minute, calendar: calendar)) - 1), hours.upperBound - 1)
        let rest = hours.upperBound - opening
        GeometryReader { geometry in
            let hourHeight = Self.hourHeight(column: geometry.size.height, rest: rest)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(hours.lowerBound..<hours.upperBound, id: \.self) { hour in
                            Color.clear.frame(height: hourHeight).id(hour)
                        }
                        Color.clear.frame(height: max(Self.inset, geometry.size.height - CGFloat(rest) * hourHeight))
                    }
                    .overlay(alignment: .topLeading) {
                        canvas(hours: hours, hourHeight: hourHeight, width: geometry.size.width, calendar: calendar)
                    }
                }
                .scrollIndicators(.never)
                .onScrollGeometryChange(for: DeskAxisScroll.self, of: { DeskAxisScroll(column: $0.containerSize.height, offset: $0.contentOffset.y) }) { old, new in
                    if old.column != new.column {
                        scroll(proxy, to: topHour ?? opening)
                    } else if pendingScrolls == 0 {
                        let hourHeight = Self.hourHeight(column: new.column, rest: rest)
                        topHour = hours.lowerBound + Int((new.offset / hourHeight).rounded())
                    }
                }
                .onAppear {
                    guard openedOn == nil else { return }
                    openedOn = opening
                    topHour = opening
                    scroll(proxy, to: opening)
                }
            }
        }
    }

    private func scroll(_ proxy: ScrollViewProxy, to hour: Int) {
        pendingScrolls += 1
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                proxy.scrollTo(hour, anchor: .top)
                pendingScrolls -= 1
            }
        }
    }

    static func hourHeight(column: CGFloat, rest: Int) -> CGFloat {
        max(minimumHourHeight, ((column - inset) / CGFloat(max(rest, fewestHours))).rounded(.down))
    }

    private func canvas(hours: ClosedRange<Int>, hourHeight: CGFloat, width: CGFloat, calendar: Calendar) -> some View {
        let y = { (date: Date) -> CGFloat in
            Self.inset + CGFloat(hour(of: date, calendar: calendar) - Double(hours.lowerBound)) * hourHeight
        }
        let placements = CalendarDayLayout.place(items.map { (key: $0.id, start: $0.start, end: $0.end) },
                                                 minimumLength: CalendarScheduleSlot.drawnLength)
        let blocksWidth = width - Self.labelWidth - 2
        return ZStack(alignment: .topLeading) {
            ForEach(Array(hours), id: \.self) { hour in
                let lineY = Self.inset + CGFloat(hour - hours.lowerBound) * hourHeight
                Rectangle()
                    .fill(ParityTheme.separator)
                    .frame(width: max(0, width - Self.labelWidth), height: 1)
                    .offset(x: Self.labelWidth, y: lineY)
                if hour < hours.upperBound {
                    Text(String(format: "%02d:00", hour))
                        .font(.system(size: 11 * scale).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .offset(y: lineY - 6)
                        .accessibilityHidden(true)
                }
            }
            ForEach(items) { item in
                let placement = placements[item.id] ?? .init(column: 0, columns: 1)
                let columnWidth = blocksWidth / CGFloat(max(1, placement.columns))
                let top = y(max(item.start, day.start))
                let height = max(18, y(min(max(item.end, item.start.addingTimeInterval(CalendarScheduleSlot.drawnLength)), day.end)) - top - 2)
                block(item, height: height)
                    .frame(width: max(0, columnWidth - 2), height: height)
                    .offset(x: Self.labelWidth + 2 + CGFloat(placement.column) * columnWidth, y: top + 1)
            }
            if day.contains(minute) {
                let nowY = y(minute)
                HStack(spacing: 0) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Rectangle().fill(Color.red).frame(width: max(0, width - Self.labelWidth), height: 1.5)
                }
                .offset(x: Self.labelWidth - 5, y: nowY - 3.5)
                .accessibilityElement()
                .accessibilityLabel(L10n.format("Time axis now %@", DeskTodayZone.time(minute)))
            }
        }
        .frame(width: width, height: Self.inset + hourHeight * CGFloat(hours.count - 1), alignment: .topLeading)
    }

    @ViewBuilder
    private func block(_ item: DeskAxisItem, height: CGFloat) -> some View {
        let isPast = item.end <= minute
        switch item {
        case let .line(.event(event)):
            let color = colors[event.id.calendar] ?? ParityTheme.accent
            let isDark = colorScheme == .dark
            let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
            Button { onOpenEvent(event) } label: {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text(CalendarText.title(event))
                        .font(.system(size: 11.5 * scale, weight: .semibold))
                        .lineLimit(height >= 34 ? 2 : 1)
                    if event.awaitsAnswer, height >= 30 {
                        Text(L10n.string("Not replied"))
                            .font(.system(size: 10 * scale, weight: .medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(isPast ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .padding(.top, 3)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background {
                    if event.awaitsAnswer {
                        ZStack {
                            shape.fill(color.opacity(isDark ? 0.14 : 0.08))
                            CalendarDiagonalStripes(spacing: 8)
                                .stroke(color.opacity(isDark ? 0.24 : 0.16), lineWidth: 1)
                        }
                        .clipShape(shape)
                    } else {
                        shape
                            .fill(color.opacity(isPast ? (isDark ? 0.14 : 0.10) : (isDark ? 0.25 : 0.16)))
                            .overlay(shape.strokeBorder(color.opacity(isPast ? 0.18 : 0.28), lineWidth: 0.5))
                            .overlay(alignment: .leading) { Rectangle().fill(color.opacity(isPast ? 0.5 : 1)).frame(width: 3) }
                            .clipShape(shape)
                    }
                }
                .overlay {
                    if event.awaitsAnswer {
                        shape.strokeBorder(color, style: StrokeStyle(lineWidth: 1.25, dash: [4, 2]))
                    }
                }
                .opacity(isPast ? 0.62 : 1)
                .overlay { highlight(item) }
                .contentShape(shape)
            }
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityLabel(CalendarText.title(event) + ", " + DeskTodayZone.time(event.start))
            .accessibilityValue(event.awaitsAnswer ? L10n.string("Not replied") : "")
        case let .line(.run(run)):
            Button { onOpenSchedule(run.schedule.id) } label: {
                runLabel(run.schedule.name, item: item,
                         style: run.kind == .failed ? AnyShapeStyle(.red) : isPast ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
            }
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityLabel(run.schedule.name + ", " + DeskTodayZone.time(run.at))
            .accessibilityValue(DeskTodayZone.note(run.kind))
        case let .ran(start, _, count):
            let title = L10n.format("%lld of today's runs already ran", count)
            Button(action: onShowRan) {
                runLabel(title, item: item, style: AnyShapeStyle(.secondary))
            }
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityLabel(title + ", " + DeskTodayZone.time(start))
        }
    }

    private func runLabel(_ name: String, item: DeskAxisItem, style: AnyShapeStyle) -> some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        return HStack(spacing: 4) {
            Image(systemName: "clock").font(.system(size: 9 * scale, weight: .semibold))
            Text(name).font(.system(size: 11 * scale, weight: .medium)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(style)
        .padding(.horizontal, 6)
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
        .overlay { highlight(item) }
        .contentShape(shape)
    }

    @ViewBuilder
    private func highlight(_ item: DeskAxisItem) -> some View {
        if highlighted == item.id {
            RoundedRectangle(cornerRadius: 4).strokeBorder(ParityTheme.accent, lineWidth: 2)
        }
    }

    private func shownHours(calendar: Calendar) -> ClosedRange<Int> {
        var first = Self.hours.lowerBound, last = Self.hours.upperBound
        for item in items {
            first = min(first, Int(hour(of: max(item.start, day.start), calendar: calendar)))
            last = max(last, Int(hour(of: min(item.end, day.end), calendar: calendar).rounded(.up)))
        }
        return min(first, 23)...min(max(last, first + 1), 24)
    }

    private func hour(of date: Date, calendar: Calendar) -> Double {
        if date >= day.end { return 24 }
        if date <= day.start { return 0 }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return Double(parts.hour ?? 0) + Double(parts.minute ?? 0) / 60
    }
}

private struct DeskAxisScroll: Equatable {
    let column: CGFloat
    let offset: CGFloat
}
