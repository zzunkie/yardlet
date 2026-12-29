import SwiftUI

struct CalendarDesignRunRow: View {
    let time: String
    let symbol: String
    let title: String
    let isPast: Bool
    let isHighlighted: Bool
    let action: () -> Void
    @Environment(\.yardletInterfaceScale) private var scale
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(time)
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(1)
                    .frame(width: 62 * scale, alignment: .leading)
                Image(systemName: symbol)
                    .font(.system(size: 11 * scale, weight: .medium))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 15 * scale)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(isPast ? ParityTheme.text2 : ParityTheme.text)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .frame(height: DesignMetrics.line * scale)
            .background {
                let shape = RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
                if isHighlighted { Color.clear.designPlate(ParityRadius.row, isLifted: true) } else if isHovering { shape.fill(ParityTheme.hoverFill) }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(title)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isHighlighted ? .isSelected : [])
    }
}
