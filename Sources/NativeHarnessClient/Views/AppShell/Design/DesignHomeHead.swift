import SwiftUI

@MainActor @Observable
final class HomeTitleState {
    var compactDate: Date?

    func dayTurned(to now: Date) {
        if compactDate != nil { compactDate = now }
    }
}

extension EnvironmentValues {
    @Entry var homeTitle: HomeTitleState?
}

struct DesignHomeDate: View {
    let date: Date
    var size: CGFloat = DesignHomeMetrics.date
    var weight: Font.Weight = .bold
    @Environment(\.locale) private var locale
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Text(attributed)
            .font(.system(size: size * interfaceScale, weight: weight))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(HomeDay.spoken(date, locale: locale))
    }

    private var attributed: AttributedString {
        var text = AttributedString()
        for part in HomeDay.parts(of: date, locale: locale) {
            var piece = AttributedString(part.text)
            piece.foregroundColor = part.isWeekday ? ParityTheme.text2 : ParityTheme.text
            text += piece
        }
        return text
    }
}

struct DesignHomeHead: View {
    nonisolated static let scrollSpace = "DesignHomeScroll"
    let date: Date
    let next: HomeDay.NextEvent?
    let onOpenEvent: (CalendarEvent) -> Void
    var onDateBottom: (CGFloat) -> Void = { _ in }
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            DesignHomeDate(date: date)
                .accessibilityAddTraits(.isHeader)
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.scrollSpace)).maxY } action: { onDateBottom($0) }
            if let next { eventLine(next) }
        }
    }

    private func eventLine(_ next: HomeDay.NextEvent) -> some View {
        Button { onOpenEvent(next.event) } label: {
            HStack(spacing: 7) {
                Image(systemName: "calendar")
                    .font(.system(size: 13 * interfaceScale, weight: .medium))
                    .accessibilityHidden(true)
                Text(next.event.start, format: .dateTime.hour().minute())
                    .monospacedDigit()
                Text(CalendarText.title(next.event))
                    .lineLimit(1)
                if next.more > 0 {
                    Text(L10n.format("%lld more today", next.more))
                        .foregroundStyle(ParityTheme.text2)
                        .fixedSize()
                }
            }
            .font(.parity(.body, weight: .medium, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(L10n.string("Open in Calendar"))
        .accessibilityHint(L10n.string("Open in Calendar"))
    }
}

struct DesignHomeTitleDate: View {
    let state: HomeTitleState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            if let date = state.compactDate {
                DesignHomeDate(date: date, size: ParityType.control.size, weight: .semibold)
                    .padding(.leading, ParitySpace.s4)
                    .transition(.opacity)
                    .allowsHitTesting(false)
            }
            WindowDragRegion().frame(minWidth: ParitySpace.s8, maxWidth: .infinity)
        }
        .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: state.compactDate != nil)
    }
}
