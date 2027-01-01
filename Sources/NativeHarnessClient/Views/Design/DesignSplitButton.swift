import SwiftUI

struct DesignSplitButton<Label: View, Choices: View>: View {
    var kind: DesignButtonStyle.Kind = .secondary
    let title: String
    var menuLabel: String
    var isEnabled = true
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @ViewBuilder let choices: () -> Choices

    @State private var isHoveringMain = false
    @State private var isHoveringMenu = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var isPrimary: Bool { kind == .primary }
    private var ink: Color { isPrimary ? ParityTheme.primaryActionForeground : ParityTheme.text }

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                label()
                    .font(.parity(.control, weight: .semibold, scale: interfaceScale))
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(ink)
                    .padding(.leading, DesignSplitButtonMetrics.leading)
                    .padding(.trailing, DesignSplitButtonMetrics.trailing)
                    .frame(maxHeight: .infinity)
                    .background { half(isHoveringMain) }
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .onHover { isHoveringMain = $0 }
            .accessibilityLabel(title)
            .designFocusRing(in: Capsule())
            Rectangle()
                .fill(isPrimary ? ParityTheme.primaryActionForeground.opacity(0.28) : ParityTheme.strongSeparator)
                .frame(width: DesignSplitButtonMetrics.dividerWidth, height: DesignSplitButtonMetrics.dividerHeight * interfaceScale)
                .accessibilityHidden(true)
            Menu { choices() } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: DesignSplitButtonMetrics.chevron * interfaceScale, weight: .bold))
                    .foregroundStyle(isPrimary ? ink : ParityTheme.text2)
                    .padding(.leading, DesignSplitButtonMetrics.menuLeading)
                    .padding(.trailing, DesignSplitButtonMetrics.menuTrailing)
                    .frame(maxHeight: .infinity)
                    .background { half(isHoveringMenu) }
                    .contentShape(.rect)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .onHover { isHoveringMenu = $0 }
            .accessibilityLabel(menuLabel)
            .help(menuLabel)
        }
        .frame(height: DesignMetrics.button * interfaceScale)
        .background(isPrimary ? ParityTheme.primaryActionFill : ParityTheme.selectedFill, in: .capsule)
        .clipShape(.capsule)
        .opacity(isEnabled ? 1 : DesignButtonMetrics.disabledOpacity)
        .parityPointer()
        .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: isHoveringMain || isHoveringMenu)
    }

    @ViewBuilder
    private func half(_ isOver: Bool) -> some View {
        if isOver, isEnabled {
            if isPrimary {
                Color.white.opacity(colorScheme == .dark ? 0.14 : 0.12)
            } else {
                ParityTheme.fillHover
            }
        }
    }
}
