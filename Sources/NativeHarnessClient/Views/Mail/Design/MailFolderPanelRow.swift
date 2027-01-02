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
    var shortTitle: String?
    var level = 0
    var isOpen: Bool?
    var isChosen = false
    var star: Star?
    var fold: (() -> Void)?
    let action: () -> Void
    @State var isHovering = false
    @State private var shownHeight: CGFloat = 0
    @State private var fullHeight: CGFloat = 0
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
            if let isOpen {
                small(isOpen ? "chevron.down" : "chevron.right", L10n.string(isOpen ? "Collapse" : "Expand"), size: 8,
                      perform: fold ?? action)
            }
        }
        .padding(.trailing, isOpen == nil ? 10 : 4)
        .frame(minHeight: height)
        .background(isChosen ? ParityTheme.selectedFill : isHovering ? ParityTheme.hoverFill : .clear, in: SidebarMetrics.rowShape())
        .onHover { isHovering = $0 }
        .help(isCut ? title : "")
    }

    private var height: CGFloat { (tint == nil ? DesignMailMetrics.mailboxRow : SidebarMetrics.projectHeaderHeight) * scale }

    private var isCut: Bool { fullHeight > shownHeight + 1 }

    private var value: String {
        var words = [detail].compactMap { $0 }
        if let count, count > 0 { words.append(L10n.format("%lld unread", count)) }
        if fold == nil, let isOpen { words.append(L10n.string(isOpen ? "Expanded" : "Collapsed")) }
        return words.joined(separator: ", ")
    }

    private var face: some View {
        HStack(spacing: 8) {
            if let tint {
                Circle().fill(MailAccountTint.color(of: tint.id, in: tint.center, colorScheme)).frame(width: 8, height: 8)
            } else if let systemName {
                Image(systemName: systemName)
                    .font(.system(size: DesignMailMetrics.mailboxIcon * scale))
                    .foregroundStyle(ParityTheme.text)
                    .frame(width: 18 * scale)
            }
            if let shortTitle {
                ViewThatFits(in: .horizontal) {
                    words(title).fixedSize()
                    words(shortTitle)
                }
                .layoutPriority(1)
            } else {
                words(title)
                    .lineLimit(2)
                    .truncationMode(tint == nil ? .tail : .middle)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                    .background {
                        words(title).lineLimit(nil).fixedSize(horizontal: false, vertical: true).hidden()
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                    }
                    .layoutPriority(1)
            }
            if let detail {
                Text(detail).font(.parity(.caption, scale: scale)).foregroundStyle(ParityTheme.text2)
            }
            Spacer(minLength: 4)
        }
        .lineLimit(1)
        .padding(.leading, 10 + CGFloat(MailFolderIndent.steps(max(0, level - 1), upTo: MailFolderIndent.deepestInPanel)) * DesignMailMetrics.mailboxStep)
        .padding(.vertical, 4 * scale)
        .frame(minHeight: height)
        .contentShape(.rect)
    }

    private func words(_ text: String) -> some View {
        Text(text)
            .font(tint == nil ? .parity(.control, scale: scale)
                : .system(size: SidebarMetrics.projectHeaderFontSize * scale, weight: .medium))
            .foregroundStyle(tint == nil ? ParityTheme.text : ParityTheme.text2)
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
