import SwiftUI

struct CalendarDesignTitleRow: View {
    let center: CalendarCenter
    @Bindable var window: CalendarWindowState
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.string("Calendar (sidebar)"))
                    .font(.parity(.body, weight: .semibold, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                Text(CalendarText.month(window.range.start, calendar: window.calendar))
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
            }
            .lineLimit(1)
            .fixedSize(horizontal: false, vertical: true)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            WindowDragRegion().frame(minWidth: 8, maxWidth: .infinity)
            if center.loading.contains(where: { $0.contains(window.range) }),
               !center.shownEvents.keys.contains(where: { $0.contains(window.range) }) {
                DesignSpinner(size: 12, label: L10n.string("Reading the calendar…"))
            }
            DesignIconButton(systemName: "chevron.left",
                             help: L10n.string(window.span == .day ? "Previous day" : "Previous week")) { window.move(-1) }
            Button(L10n.string("Today")) { window.showToday() }
                .designButton(.secondary, height: DesignMetrics.small)
                .disabled(window.showsToday && window.span == .week)
            DesignIconButton(systemName: "chevron.right",
                             help: L10n.string(window.span == .day ? "Next day" : "Next week")) { window.move(1) }
            DesignSegments(label: L10n.string("Calendar span"), options: [CalendarSpan.day, .week],
                           selection: $window.span) { span in
                L10n.string(span == .day ? "Calendar day" : "Calendar week")
            }
            .fixedSize()
            .padding(.leading, 6)
        }
    }
}
