import SwiftUI

@MainActor
struct MailAccountTintSource {
    let id: UUID
    let center: MailboxCenter
}

struct MailFolderPanelRow: View {
    struct Star {
        let isOn: Bool
        let toggle: () -> Void
    }

    var systemName: String?
    var tint: MailAccountTintSource?
    let title: String
    var detail: String?
    var count: Int?
    var level = 0
    var isTall = false
    var isOpen: Bool?
    var isChosen = false
    var star: Star?
    var fold: (() -> Void)?
    let action: () -> Void
    @State var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) { face }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityLabel(title)
                .accessibilityValue(value)
                .accessibilityAddTraits(isChosen ? .isSelected : [])
            if let star, isHovering {
                small(star.isOn ? "star.fill" : "star", L10n.string(star.isOn ? "Remove from favorites" : "Add to favorites"),
                      size: 12, perform: star.toggle)
            }
            if let count, count > 0 {
                Text("\(count)")
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                    .padding(.leading, 4)
                    .accessibilityHidden(true)
            }
            if isChosen {
                Image(systemName: "checkmark")
                    .font(.system(size: 10 * scale, weight: .bold))
                    .foregroundStyle(ParityTheme.text)
                    .padding(.leading, 8)
                    .accessibilityHidden(true)
            }
            if let isOpen {
                small(isOpen ? "chevron.down" : "chevron.right", L10n.string(isOpen ? "Collapse" : "Expand"), size: 8,
                      perform: fold ?? action)
            }
        }
        .padding(.trailing, isOpen == nil ? 10 : 4)
        .frame(height: (isTall ? DesignMailMetrics.panelAccountRow : DesignMailMetrics.panelRow) * scale)
        .background(isHovering ? ParityTheme.hoverFill : .clear, in: .rect(cornerRadius: 9, style: .continuous))
        .onHover { isHovering = $0 }
    }

    private var value: String {
        var words = [detail].compactMap { $0 }
        if let count, count > 0 { words.append(L10n.format("%lld unread", count)) }
        if fold == nil, let isOpen { words.append(L10n.string(isOpen ? "Expanded" : "Collapsed")) }
        return words.joined(separator: ", ")
    }

    private var face: some View {
        HStack(spacing: 8) {
            Group {
                if let tint {
                    Circle().fill(MailAccountTint.color(of: tint.id, in: tint.center, colorScheme)).frame(width: 8, height: 8)
                } else if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: (isTall ? 12 : 11) * scale, weight: .medium))
                        .foregroundStyle(ParityTheme.text2)
                }
            }
            .frame(width: 18 * scale)
            Text(title)
                .font(.parity(.control, weight: isTall ? (tint == nil ? .semibold : .medium) : .regular, scale: scale))
                .foregroundStyle(ParityTheme.text)
                .truncationMode(tint == nil ? .tail : .middle)
                .layoutPriority(1)
            if let detail {
                Text(detail).font(.parity(.caption, scale: scale)).foregroundStyle(ParityTheme.text2)
            }
            Spacer(minLength: 4)
        }
        .lineLimit(1)
        .padding(.leading, 10 + CGFloat(MailFolderIndent.steps(level)) * DesignMailMetrics.panelStep)
        .frame(maxHeight: .infinity)
        .contentShape(.rect)
    }

    private func small(_ systemName: String, _ help: String, size: CGFloat, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Image(systemName: systemName)
                .font(.system(size: size * scale, weight: size < 10 ? .bold : .medium))
                .foregroundStyle(size < 10 ? ParityTheme.text2 : ParityTheme.text)
                .frame(width: 22 * scale, height: 24 * scale)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .help(help)
        .accessibilityLabel("\(help), \(title)")
    }
}
