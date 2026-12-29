import SwiftUI

struct CalendarDayRunsList: View {
    let slots: [CalendarScheduleSlot]
    let calendar: Calendar
    let onOpenSchedule: (UUID) -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @State private var showsPast = false
    @State private var highlighted: String?
    @FocusState private var isFocused: Bool

    var body: some View {
        TimelineView(.everyMinute) { context in
            let lines = lines(now: context.date)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(L10n.string("Runs this day"))
                        .font(NewDesign.isOn ? .parity(.control, weight: .semibold, scale: scale)
                              : .system(size: 13 * scale, weight: .semibold))
                    Text(verbatim: "\(slots.count)")
                        .font(NewDesign.isOn ? .parity(.caption, scale: scale).monospacedDigit()
                              : .system(size: 12 * scale).monospacedDigit())
                        .foregroundStyle(.secondaryText)
                }
                .padding(.horizontal, 16 * scale)
                .frame(height: (NewDesign.isOn ? 44 : 40) * scale)
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(lines) { line in
                                row(line).id(line.id)
                            }
                        }
                        .padding(.horizontal, 6 * scale)
                        .padding(.bottom, 12 * scale)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: highlighted) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            }
        }
        .frame(width: CalendarEventDetail.width * scale)
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .leading) { Rectangle().fill(ParityTheme.separator).frame(width: 1) }
        .focusable(interactions: .edit)
        .focused($isFocused)
        .focusEffectDisabled()
        .onMacKeyPress(.nextItem) { move(by: 1) }
        .onMacKeyPress(.previousItem) { move(by: -1) }
        .onMacKeyPress(.chooseItem) { perform() }
        .onMacKeyPress(.chooseItemSpace) { perform() }
        .onChange(of: isFocused) { _, focused in
            if focused, highlighted == nil { highlighted = lines(now: Date()).first?.id }
        }
        .onChange(of: slots) { _, _ in
            if let id = highlighted, !lines(now: Date()).contains(where: { $0.id == id }) { highlighted = nil }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string("Runs this day"))
    }

    private func lines(now: Date) -> [CalendarRunLine] {
        CalendarRunLine.lines(slots, showsPast: showsPast, now: now)
    }

    @ViewBuilder
    private func row(_ line: CalendarRunLine) -> some View {
        let isHighlighted = isFocused && highlighted == line.id
        switch line {
        case let .past(count):
            CalendarDayRunRow(time: "", symbol: "checkmark",
                              title: showsPast ? L10n.string("Show less") : L10n.format("%lld past runs", count),
                              isPast: true, isHighlighted: isHighlighted) { showsPast.toggle() }
                .accessibilityValue(L10n.string(showsPast ? "Shown" : "Hidden"))
        case let .run(slot, isPast):
            CalendarDayRunRow(time: CalendarText.time(slot.at, calendar: calendar),
                              symbol: slot.isRecurring ? "clock.arrow.circlepath" : "clock", title: slot.name,
                              isPast: isPast, isHighlighted: isHighlighted) { onOpenSchedule(slot.scheduleID) }
                .accessibilityLabel(slot.name + ", " + CalendarText.time(slot.at, calendar: calendar))
                .accessibilityValue(L10n.string(slot.isRecurring ? "Recurring run" : "One-off run"))
                .accessibilityHint(L10n.string("Open the scheduled task"))
        }
    }

    private func move(by step: Int) -> KeyPress.Result {
        let ids = lines(now: Date()).map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let index = highlighted.flatMap { ids.firstIndex(of: $0) }
        highlighted = ids[index.map { min(max($0 + step, 0), ids.count - 1) } ?? (step > 0 ? 0 : ids.count - 1)]
        return .handled
    }

    private func perform() -> KeyPress.Result {
        guard let id = highlighted, let line = lines(now: Date()).first(where: { $0.id == id }) else { return .ignored }
        switch line {
        case .past: showsPast.toggle()
        case let .run(slot, _): onOpenSchedule(slot.scheduleID)
        }
        return .handled
    }
}

private struct CalendarDayRunRow: View {
    let time: String
    let symbol: String
    let title: String
    let isPast: Bool
    let isHighlighted: Bool
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @State private var isHovering = false

    var body: some View {
        if NewDesign.isOn {
            CalendarDesignRunRow(time: time, symbol: symbol, title: title, isPast: isPast, isHighlighted: isHighlighted,
                                 action: action)
        } else {
            legacy
        }
    }

    private var legacy: some View {
        Button(action: action) {
            HStack(spacing: 6 * scale) {
                Text(time)
                    .font(.system(size: 11.5 * scale).monospacedDigit())
                    .foregroundStyle(isPast ? AnyShapeStyle.tertiaryText : AnyShapeStyle.secondaryText)
                    .lineLimit(1)
                    .frame(width: 62 * scale, alignment: .leading)
                Image(systemName: symbol)
                    .font(.system(size: 10.5 * scale, weight: .medium))
                    .foregroundStyle(.secondaryText)
                    .frame(width: 15 * scale)
                Text(title)
                    .font(.system(size: 12.5 * scale))
                    .foregroundStyle(isPast ? AnyShapeStyle.secondaryText : AnyShapeStyle(.primary))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10 * scale)
            .frame(height: 28 * scale)
            .background(isHighlighted ? ParityTheme.selectedFill : isHovering ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}
