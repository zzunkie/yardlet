import SwiftUI

struct SessionRailInfoRow<Trailing: View>: View {
    var systemName: String?
    let title: String
    var isStrong = false
    var action: (() -> Void)?
    var help: String?
    @ViewBuilder var trailing: () -> Trailing

    @State private var isHovering = false

    var body: some View {
        if let action {
            Button(action: action) {
                SessionRailInfoFace(isHovering: isHovering) { icon } title: { titleText } trailing: { trailing() }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .parityPointer()
            .onHover { isHovering = $0 }
            .help(help ?? title)
        } else {
            SessionRailInfoFace(isHovering: false) { icon } title: { titleText } trailing: { trailing() }
                .help(help ?? "")
        }
    }

    @ViewBuilder private var icon: some View {
        if let systemName { SessionRailInfoSymbol(systemName: systemName) }
    }

    private var titleText: some View {
        Text(title).fontWeight(isStrong ? .semibold : .regular)
    }
}

extension SessionRailInfoRow where Trailing == EmptyView {
    init(systemName: String?, title: String, isStrong: Bool = false, action: (() -> Void)? = nil, help: String? = nil) {
        self.init(systemName: systemName, title: title, isStrong: isStrong, action: action, help: help) { EmptyView() }
    }
}

enum SessionRailInfoLayout {
    static let icon: CGFloat = DesignRailInfoMetrics.icon
    static let iconGap: CGFloat = DesignRailInfoMetrics.iconGap

    static func titleLeading(_ scale: CGFloat) -> CGFloat {
        SessionRailInfoGroup.titleLeading(inset: ParitySpace.s12, icon: icon, gap: iconGap, scale: scale)
    }
}

struct SessionRailInfoFace<Icon: View, Title: View, Trailing: View>: View {
    var isHovering = false
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let title: () -> Title
    @ViewBuilder let trailing: () -> Trailing
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        HStack(spacing: SessionRailInfoLayout.iconGap) {
            Color.clear.frame(width: SessionRailInfoLayout.icon * interfaceScale, height: 1).overlay { icon() }
            title()
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(ParityTheme.text)
            Spacer(minLength: 6)
            trailing()
        }
        .font(.parity(.body, scale: interfaceScale))
        .padding(.horizontal, ParitySpace.s12)
        .frame(minHeight: DesignMetrics.infoLine * interfaceScale)
        .background {
            if isHovering {
                RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
                    .fill(ParityTheme.hoverFill).padding(.horizontal, ParitySpace.s4)
            }
        }
    }
}

struct SessionRailInfoSymbol: View {
    let systemName: String
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: DesignRailInfoMetrics.glyph * interfaceScale, weight: .medium))
            .foregroundStyle(ParityTheme.text2)
            .accessibilityHidden(true)
    }
}

struct SessionRailInfoMenuRow<Icon: View, Trailing: View, Items: View>: View {
    let title: String
    var help: String?
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var items: () -> Items
    @ViewBuilder var trailing: () -> Trailing

    @State private var isHovering = false

    var body: some View {
        Menu(content: items) {
            SessionRailInfoFace(isHovering: isHovering, icon: icon, title: { Text(title) }, trailing: trailing)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .parityPointer()
        .onHover { isHovering = $0 }
        .help(help ?? title)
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
                    .font(.system(size: 9 * interfaceScale, weight: .semibold))
                    .accessibilityHidden(true)
            }
        }
        .font(.parity(.caption, scale: interfaceScale))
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

struct SessionRailInfoLabel: View {
    let text: String
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        Text(text)
            .font(.parity(.caption, weight: .medium, scale: interfaceScale))
            .foregroundStyle(ParityTheme.text2)
            .lineLimit(1)
            .padding(.horizontal, ParitySpace.s12)
            .frame(maxWidth: .infinity, minHeight: 24 * interfaceScale, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SessionRailInfoSplit: View {
    var body: some View {
        DesignRule()
            .padding(.vertical, DesignRailInfoMetrics.splitSpace)
            .padding(.horizontal, ParitySpace.s12)
    }
}

struct SessionRailInfoLimits: View {
    let limits: [SessionRailInfoUsage.Limit]
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 0) {
                ForEach(limits) { limit in
                    GridRow {
                        Text(limit.label)
                            .foregroundStyle(ParityTheme.text2)
                            .lineLimit(1)
                            .fixedSize()
                        meter(limit)
                        percent(limit)
                    }
                    .frame(minHeight: 26 * interfaceScale)
                    .limitHelp(limit)
                }
            }
            VStack(alignment: .leading, spacing: 4 * interfaceScale) {
                ForEach(limits) { limit in
                    VStack(alignment: .leading, spacing: 2 * interfaceScale) {
                        Text(limit.label)
                            .foregroundStyle(ParityTheme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 10) {
                            meter(limit)
                            percent(limit)
                        }
                        .frame(minHeight: 22 * interfaceScale)
                    }
                    .limitHelp(limit)
                }
            }
        }
        .font(.parity(.control, scale: interfaceScale))
        .padding(.leading, SessionRailInfoLayout.titleLeading(interfaceScale))
        .padding(.trailing, ParitySpace.s12)
    }

    private func meter(_ limit: SessionRailInfoUsage.Limit) -> some View {
        DesignMeter(label: limit.name, value: limit.fraction, warns: limit.isLow)
            .frame(minWidth: 44 * interfaceScale)
    }

    private func percent(_ limit: SessionRailInfoUsage.Limit) -> some View {
        Text(limit.text)
            .fontWeight(limit.isLow ? .semibold : .regular)
            .monospacedDigit()
            .foregroundStyle(limit.isLow ? ParityTheme.statusWarning : ParityTheme.text)
            .frame(minWidth: 34 * interfaceScale, alignment: .trailing)
            .fixedSize()
    }
}

private extension View {
    func limitHelp(_ limit: SessionRailInfoUsage.Limit) -> some View {
        help(limit.resetsAt.map { "\(limit.name) · " + L10n.format("Resets %@", ProviderNoticeText.resetTime($0)) }
             ?? limit.name)
            .accessibilityElement(children: .combine)
    }
}

private struct SessionRailInfoInset: ViewModifier {
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    func body(content: Content) -> some View {
        content
            .font(.parity(.caption, scale: interfaceScale))
            .padding(.horizontal, ParitySpace.s12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func sessionRailInfoInset() -> some View { modifier(SessionRailInfoInset()) }
}
