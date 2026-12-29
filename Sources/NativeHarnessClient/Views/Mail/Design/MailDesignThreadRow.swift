import SwiftUI

struct MailDesignThreadRow: View {
    let thread: MailThreadSummary
    let me: String?
    let account: MailAccount?
    var isSetAside = false
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let sender = MailText.senders(thread, me: me)
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 3 * scale) {
                HStack(spacing: 6 * scale) {
                    Text(sender)
                        .font(.parity(.control, weight: thread.isUnread ? .semibold : .regular, scale: scale))
                    if thread.isUnread {
                        Circle().fill(ParityTheme.accent).frame(width: 6 * scale, height: 6 * scale)
                    }
                    Spacer(minLength: 6)
                    if thread.hasAttachments {
                        Image(systemName: "paperclip")
                            .font(.parity(.caption, scale: scale))
                            .foregroundStyle(ParityTheme.text2)
                    }
                    Text(MailText.listTime(thread.date))
                        .font(.parity(.caption, scale: scale))
                        .foregroundStyle(ParityTheme.text2)
                        .monospacedDigit()
                        .fixedSize()
                }
                HStack(spacing: 4) {
                    if thread.hasDraft {
                        Text(L10n.string("Draft"))
                            .font(.parity(.control, weight: .semibold, scale: scale))
                    }
                    Text(MailText.subject(thread.subject))
                        .font(.parity(.control, weight: thread.isUnread ? .medium : .regular, scale: scale))
                }
                Text(account.map { "\($0.shortName) · \(thread.snippet)" } ?? thread.snippet)
                    .font(.parity(.caption, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
            }
            .lineLimit(1)
            .foregroundStyle(ParityTheme.text)
            .opacity(isSetAside ? 0.72 : 1)
            .padding(.horizontal, 11)
            .padding(.vertical, 9 * scale)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? ParityTheme.selectedFill : isHovering ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: ParityRadius.row + 2, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(sender)
        .accessibilityValue(MailThreadRow.accessibilityValue(thread, account: account))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { onSelect() }
    }
}
