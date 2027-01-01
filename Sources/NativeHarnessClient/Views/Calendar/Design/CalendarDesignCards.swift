import SwiftUI

struct CalendarDesignEventCard: View {
    let event: CalendarEvent
    let color: Color
    let isSelected: Bool
    let showsDetail: Bool
    let calendar: Calendar
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    private var detail: String {
        let time = CalendarText.time(event.start, calendar: calendar)
        guard let location = event.location?.trimmingCharacters(in: .whitespacesAndNewlines), !location.isEmpty else { return time }
        return "\(time) · \(location)"
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: DesignCalendarMetrics.eventRadius, style: .continuous)
        Button(action: action) {
            VStack(alignment: .leading, spacing: 1) {
                Text(CalendarText.title(event))
                    .font(.parity(.caption, weight: .semibold, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                if showsDetail {
                    Text(detail)
                        .font(.parity(.caption, scale: scale).monospacedDigit())
                        .foregroundStyle(ParityTheme.text2)
                }
            }
            .lineLimit(1)
            .padding(.leading, 11)
            .padding(.trailing, 6)
            .padding(.top, showsDetail ? 6 : 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                if isSelected { Color.clear.designPlate(DesignCalendarMetrics.eventRadius) } else { shape.fill(ParityTheme.card) }
            }
            .overlay(alignment: .leading) {
                Capsule().fill(color).frame(width: DesignCalendarMetrics.eventBar)
                    .padding(.vertical, showsDetail ? 6 : 3).padding(.leading, 4)
            }
            .overlay {
                if event.awaitsAnswer {
                    shape.strokeBorder(ParityTheme.text2, style: StrokeStyle(lineWidth: 1, dash: [4, 2]))
                }
            }
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(CalendarText.title(event))
        .accessibilityLabel(CalendarText.title(event) + ", " + CalendarText.times(event.start, event.end, calendar: calendar))
        .accessibilityValue(event.awaitsAnswer ? L10n.string("Not replied") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct CalendarDesignAllDayCard: View {
    let event: CalendarEvent
    let color: Color
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        Button(action: action) {
            Text(CalendarText.title(event))
                .font(.parity(.caption, weight: .semibold, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .lineLimit(1)
                .padding(.leading, 11)
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 20 * scale)
                .background {
                    if isSelected { Color.clear.designPlate(ParityRadius.control) } else { shape.fill(ParityTheme.card) }
                }
                .overlay(alignment: .leading) {
                    Capsule().fill(color).frame(width: DesignCalendarMetrics.eventBar).padding(.vertical, 4).padding(.leading, 4)
                }
                .overlay {
                    if event.awaitsAnswer {
                        shape.strokeBorder(ParityTheme.text2, style: StrokeStyle(lineWidth: 1, dash: [4, 2]))
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(CalendarText.title(event))
        .accessibilityLabel(CalendarText.title(event) + ", " + L10n.string("All day"))
        .accessibilityValue(event.awaitsAnswer ? L10n.string("Not replied") : "")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct CalendarDesignRunCard: View {
    let slot: CalendarScheduleSlot
    let calendar: Calendar
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ParityRadius.control, style: .continuous)
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "clock").font(.system(size: 9 * scale, weight: .semibold)).accessibilityHidden(true)
                Text(slot.name).font(.parity(.caption, scale: scale)).lineLimit(1)
            }
            .foregroundStyle(ParityTheme.text2)
            .padding(.leading, 7)
            .padding(.trailing, 4)
            .padding(.top, 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(ParityTheme.well, in: shape)
            .overlay(shape.strokeBorder(ParityTheme.separator, lineWidth: 1))
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(L10n.string("Open the scheduled task"))
        .accessibilityLabel(slot.name + ", " + CalendarText.time(slot.at, calendar: calendar))
        .accessibilityHint(L10n.string("Open the scheduled task"))
    }
}

struct CalendarDesignNowLine: View {
    let day: Date
    let calendar: Calendar
    let perHour: CGFloat
    let width: CGFloat

    var body: some View {
        TimelineView(.everyMinute) { context in
            let hours = CalendarHours.hour(of: context.date, on: day, calendar: calendar)
            HStack(spacing: 0) {
                Circle().fill(ParityTheme.statusBad).frame(width: 7, height: 7)
                ParityTheme.statusBad.frame(width: max(0, width - 3), height: 1.5)
            }
            .offset(y: CGFloat(hours) * perHour - 3.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
