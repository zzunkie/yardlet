import SwiftUI

struct SessionRailInfoGroupView<Menu: View, Content: View>: View {
    let group: SessionRailInfoGroup
    var trailing: String?
    let isFolded: Bool
    let onToggle: () -> Void
    @ViewBuilder let menu: () -> Menu
    @ViewBuilder let content: () -> Content

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button(action: onToggle) {
                HStack(spacing: 5) {
                    Text(group.title).font(.parity(.caption, weight: .medium, scale: interfaceScale))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 8 * interfaceScale, weight: .bold))
                        .rotationEffect(.degrees(isFolded ? 0 : 90))
                        .opacity(isHovering || isFolded ? 1 : 0)
                        .accessibilityHidden(true)
                    Spacer(minLength: ParitySpace.s8)
                    if let trailing {
                        Text(trailing).font(.parity(.caption, scale: interfaceScale)).monospacedDigit().lineLimit(1)
                    }
                }
                .foregroundStyle(ParityTheme.text2)
                .padding(.horizontal, ParitySpace.s12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .parityPointer()
            .onHover { isHovering = $0 }
            .contextMenu { menu() }
            .accessibilityLabel(group.title)
            .accessibilityValue(isFolded ? [L10n.string("Collapsed"), trailing].compactMap { $0 }.joined(separator: ", ")
                                         : L10n.string("Expanded"))
            .accessibilityHint(L10n.string("Option-click folds or opens every card"))
            if !isFolded {
                VStack(alignment: .leading, spacing: 0) { content() }
                    .font(.parity(.control, scale: interfaceScale))
                    .foregroundStyle(ParityTheme.text)
                    .padding(.vertical, ParitySpace.s4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .designPlate(ParityRadius.surface)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(group.title)
    }
}

struct SessionRailInfoRow<Trailing: View>: View {
    var systemName: String?
    let title: String
    var opens = false
    var action: (() -> Void)?
    var help: String?
    @ViewBuilder var trailing: () -> Trailing

    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        if let action {
            Button(action: action) { face.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .parityPointer()
                .onHover { isHovering = $0 }
                .help(help ?? title)
        } else {
            face.help(help ?? "")
        }
    }

    private var face: some View {
        HStack(spacing: 9) {
            if let systemName {
                Image(systemName: systemName)
                    .font(.system(size: 12.5 * interfaceScale, weight: .medium))
                    .foregroundStyle(ParityTheme.text2)
                    .frame(width: 17 * interfaceScale)
                    .accessibilityHidden(true)
            }
            Text(title).lineLimit(1).truncationMode(.middle).foregroundStyle(ParityTheme.text)
                .fixedSize(horizontal: systemName == nil, vertical: false)
            Spacer(minLength: 0)
            trailing().layoutPriority(systemName == nil ? 1 : 0)
            if opens {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9 * interfaceScale, weight: .bold))
                    .foregroundStyle(ParityTheme.text2)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, ParitySpace.s12)
        .frame(minHeight: DesignMetrics.infoLine * interfaceScale)
        .background {
            if isHovering, action != nil {
                RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
                    .fill(ParityTheme.hoverFill).padding(.horizontal, ParitySpace.s4)
            }
        }
    }
}

extension SessionRailInfoRow where Trailing == EmptyView {
    init(systemName: String?, title: String, opens: Bool = false, action: (() -> Void)? = nil, help: String? = nil) {
        self.init(systemName: systemName, title: title, opens: opens, action: action, help: help) { EmptyView() }
    }
}

struct SessionRailInfoValue: View {
    let text: String
    var tint: Color = ParityTheme.text2
    var picks = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: 5) {
            Text(text).lineLimit(1).truncationMode(.middle)
            if picks {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5 * interfaceScale, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .monospacedDigit()
        .foregroundStyle(tint)
    }
}

struct SessionRailInfoChange: View {
    let additions: Int
    let deletions: Int

    var body: some View {
        HStack(spacing: 5) {
            Text(verbatim: "+\(additions)").foregroundStyle(ParityTheme.statusSuccess)
            Text(verbatim: "−\(deletions)").foregroundStyle(ParityTheme.statusBad)
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

struct SessionRailInfoMeterRow: View {
    let title: String
    let value: String
    var fraction: Double?
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        VStack(spacing: 7) {
            HStack(spacing: ParitySpace.s8) {
                Text(title).lineLimit(1).foregroundStyle(ParityTheme.text)
                Spacer(minLength: ParitySpace.s8)
                Text(value)
                    .font(.parity(.caption, scale: interfaceScale))
                    .monospacedDigit()
                    .lineLimit(1)
                    .foregroundStyle((fraction ?? 0) >= 0.8 ? ParityTheme.statusWarning : ParityTheme.text2)
            }
            if let fraction { DesignMeter(label: title, value: fraction) }
        }
        .padding(.horizontal, ParitySpace.s12)
        .padding(.vertical, ParitySpace.s8)
        .accessibilityElement(children: .combine)
    }
}
