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

    var body: some View {
#if DEBUG
        let _ = ViewBodyCensus.note(.deskAxis)
#endif
        let layout = DeskAxisLayout(items, day: day)
        let hours = layout.hours
        let opening = openedOn ?? layout.opening(at: minute)
        let rest = hours.upperBound - opening
        GeometryReader { geometry in
            let hourHeight = DeskAxisLayout.hourHeight(column: geometry.size.height, rest: rest)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        ForEach(hours.lowerBound..<hours.upperBound, id: \.self) { hour in
                            Color.clear.frame(height: hourHeight).id(hour)
                        }
                        Color.clear.frame(height: max(DeskAxisLayout.inset, geometry.size.height - CGFloat(rest) * hourHeight))
                    }
                    .overlay(alignment: .topLeading) {
                        canvas(layout, hourHeight: hourHeight, width: geometry.size.width)
                    }
                }
                .scrollIndicators(.never)
                .onScrollGeometryChange(for: DeskAxisScroll.self, of: { DeskAxisScroll(column: $0.containerSize.height, offset: $0.contentOffset.y) }) { old, new in
                    if old.column != new.column {
                        scroll(proxy, to: topHour ?? opening)
                    } else if pendingScrolls == 0 {
                        let hourHeight = DeskAxisLayout.hourHeight(column: new.column, rest: rest)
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

    private func canvas(_ layout: DeskAxisLayout, hourHeight: CGFloat, width: CGFloat) -> some View {
        let hours = layout.hours, labelWidth = DeskAxisLayout.labelWidth
        return ZStack(alignment: .topLeading) {
            ForEach(Array(hours), id: \.self) { hour in
                let lineY = layout.line(at: hour, hourHeight: hourHeight)
                Rectangle()
                    .fill(ParityTheme.separator)
                    .frame(width: max(0, width - labelWidth), height: 1)
                    .offset(x: labelWidth, y: lineY)
                if hour < hours.upperBound {
                    Text(String(format: "%02d:00", hour))
                        .font(.system(size: 11 * scale).monospacedDigit())
                        .foregroundStyle(.secondaryText)
                        .offset(y: lineY - 6)
                        .accessibilityHidden(true)
                }
            }
            ForEach(items) { item in
                let frame = layout.frame(of: item, width: width, hourHeight: hourHeight)
                block(item, height: frame.height)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
            }
            if day.contains(minute) {
                let nowY = layout.offset(of: minute, hourHeight: hourHeight)
                HStack(spacing: 0) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Rectangle().fill(Color.red).frame(width: max(0, width - labelWidth), height: 1.5)
                }
                .offset(x: labelWidth - 5, y: nowY - 3.5)
                .accessibilityElement()
                .accessibilityLabel(L10n.format("Time axis now %@", DeskDay.time(minute)))
            }
        }
        .frame(width: width, height: layout.length(hourHeight: hourHeight), alignment: .topLeading)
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
                            .foregroundStyle(.secondaryText)
                            .lineLimit(1)
                    }
                }
                .foregroundStyle(isPast ? AnyShapeStyle.secondaryText : AnyShapeStyle(.primary))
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
            .accessibilityLabel(CalendarText.title(event) + ", " + DeskDay.time(event.start))
            .accessibilityValue(event.awaitsAnswer ? L10n.string("Not replied") : "")
        case let .line(.run(run)):
            Button { onOpenSchedule(run.schedule.id) } label: {
                runLabel(run.schedule.name, item: item,
                         style: run.kind == .failed ? AnyShapeStyle(.badTint) : isPast ? AnyShapeStyle.secondaryText : AnyShapeStyle(.primary))
            }
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityLabel(run.schedule.name + ", " + DeskDay.time(run.at))
            .accessibilityValue(run.kind.note)
        case let .ran(start, _, count):
            let title = L10n.format("%lld of today's runs already ran", count)
            Button(action: onShowRan) {
                runLabel(title, item: item, style: AnyShapeStyle.secondaryText)
            }
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityLabel(title + ", " + DeskDay.time(start))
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
}

private struct DeskAxisScroll: Equatable {
    let column: CGFloat
    let offset: CGFloat
}
