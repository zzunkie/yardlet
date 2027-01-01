import SwiftUI

struct ModelPickerChip: View {
    let harness: HarnessKind
    let model: String?
    let effort: String?
    var isActive = false

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            face(model: model, effort: effort)
            face(model: model, effort: nil)
            face(model: nil, effort: nil)
        }
        .onHover { isHovering = $0 }
        .animation(ParityMotion.quick(reduceMotion: reduceMotion), value: isHovering)
    }

    private func face(model: String?, effort: String?) -> some View {
        HStack(spacing: 6) {
            HarnessIdentityIcon(harness: harness, size: DesignComposerMetrics.chipIcon * interfaceScale)
            if let model { Text(model).foregroundStyle(ParityTheme.text) }
            if let effort { Text(effort).foregroundStyle(ParityTheme.text2) }
            Image(systemName: "chevron.down")
                .font(.system(size: 8.5 * interfaceScale, weight: .bold))
                .foregroundStyle(ParityTheme.text2)
        }
        .font(.parity(.control, weight: .medium, scale: interfaceScale))
        .lineLimit(1)
        .fixedSize()
        .padding(.horizontal, DesignComposerMetrics.chipSide)
        .frame(height: DesignMetrics.small * interfaceScale)
        .background(isActive ? ParityTheme.selectedFill : isHovering && isEnabled ? ParityTheme.hoverFill : .clear,
                    in: .capsule)
        .opacity(isEnabled ? 1 : 0.4)
        .contentShape(.capsule)
    }
}

struct ModelPickerCapsule: View {
    let title: String
    var isInteractive = true

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 7) {
            Text(title).lineLimit(1).truncationMode(.middle)
            if isInteractive {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
                    .foregroundStyle(ParityTheme.text2)
                    .accessibilityHidden(true)
            }
        }
        .font(.parity(.control, weight: .medium, scale: interfaceScale))
        .foregroundStyle(isInteractive ? ParityTheme.text : ParityTheme.text2)
        .padding(.leading, isInteractive ? 13 : 4)
        .padding(.trailing, isInteractive ? 11 : 4)
        .frame(maxWidth: 150, alignment: .leading)
        .frame(height: DesignMetrics.small * interfaceScale)
        .background(isInteractive ? (isHovering ? ParityTheme.fillHover : ParityTheme.selectedFill) : .clear, in: .capsule)
        .contentShape(.capsule)
        .onHover { isHovering = $0 }
        .fixedSize()
    }
}
