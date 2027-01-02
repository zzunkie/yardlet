import SwiftUI

struct ModelPickerRecentButton: View {
    let recent: ModelPickerLayout.Recent
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        Button(action: action) {
            HStack(spacing: 8) {
                HarnessIdentityIcon(harness: recent.combination.harness, size: 16 * interfaceScale)
                VStack(alignment: .leading, spacing: 1) {
                    Text(recent.modelName)
                        .font(.parity(.control, weight: .medium, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text)
                    if let effort = recent.effortName {
                        Text(effort).font(.parity(.caption, scale: interfaceScale)).foregroundStyle(ParityTheme.text2)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 4)
                Text(recent.key)
                    .font(.parity(.caption, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text2)
                    .fixedSize()
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: DesignPickerMetrics.recent * interfaceScale)
            .background {
                if recent.isCurrent {
                    Color.clear.designPlate(13, isLifted: true)
                } else {
                    shape.fill(isHovering ? ParityTheme.selectedFill : ParityTheme.hoverFill)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityLabel([recent.combination.harness.displayName, recent.modelName, recent.effortName]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(recent.isCurrent ? .isSelected : [])
    }
}

struct ModelPickerHarnessButton: View {
    let row: ModelPickerLayout.HarnessRow
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                HarnessIdentityIcon(harness: row.harness, size: 18 * interfaceScale)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.harness.displayName)
                        .font(.parity(.control, weight: row.isSelected ? .medium : .regular, scale: interfaceScale))
                        .foregroundStyle(row.isEnabled ? ParityTheme.text : ParityTheme.text2)
                    if let note = row.note {
                        Text(note)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(row.isEnabled ? ParityTheme.statusWarning : ParityTheme.text2)
                    } else {
                        ForEach(row.limits) { limit in
                            Text(limit.text)
                                .font(.parity(.caption, scale: interfaceScale).monospacedDigit())
                                .foregroundStyle(limit.isWarning ? ParityTheme.statusWarning : ParityTheme.text2)
                        }
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if row.isNow {
                    Text(L10n.string("Now"))
                        .font(.parity(.caption, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text2)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 10)
            .frame(height: row.height * interfaceScale)
            .background {
                if row.isSelected {
                    Color.clear.designPlate(12, isLifted: true)
                } else if isHovering {
                    shape.fill(ParityTheme.hoverFill)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .designFocusRing(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .parityPointer()
        .onHover { isHovering = $0 && row.isEnabled }
        .disabled(!row.isEnabled)
        .accessibilityAddTraits(row.isSelected ? .isSelected : [])
    }
}

struct ModelPickerModelButton: View {
    let row: ModelPickerLayout.Row
    var isHighlighted = false
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name)
                        .font(.parity(.control, weight: row.isSelected ? .medium : .regular, scale: interfaceScale))
                        .foregroundStyle(ParityTheme.text)
                    if let detail = row.detail {
                        Text(detail).font(.parity(.caption, scale: interfaceScale)).foregroundStyle(ParityTheme.text2)
                    }
                }
                .lineLimit(1)
                Spacer(minLength: 8)
                if row.isSelected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11.5 * interfaceScale, weight: .semibold))
                        .foregroundStyle(ParityTheme.text)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .frame(height: (row.detail == nil ? DesignPickerMetrics.row : DesignPickerMetrics.detailRow) * interfaceScale)
            .background(row.isSelected ? ParityTheme.selectedFill : isHovering || isHighlighted ? ParityTheme.hoverFill : .clear,
                        in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(row.isSelected ? .isSelected : [])
    }
}

struct ModelPickerManageRow: View {
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "plus")
                    .font(.system(size: 12 * interfaceScale, weight: .medium))
                    .frame(width: 18 * interfaceScale)
                Text(L10n.string("Manage harnesses")).font(.parity(.control, scale: interfaceScale))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isHovering ? ParityTheme.text : ParityTheme.text2)
            .padding(.horizontal, 10)
            .frame(height: 34 * interfaceScale)
            .background(isHovering ? ParityTheme.hoverFill : .clear, in: .rect(cornerRadius: 12, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .designFocusRing(in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .parityPointer()
        .onHover { isHovering = $0 }
    }
}
