import SwiftUI

struct MailEnclosedMessageView: View {
    let enclosed: MailEnclosedMessage
    let openLink: (URL) -> Void
    @Environment(\.mailAttachmentViewer) private var attachments
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        let message = enclosed.message
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(MailText.subject(message.subject))
                    .font(.parity(.section, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityAddTraits(.isHeader)
                sender(message)
                if let html = message.html, MailHTMLDocument.hasRemoteContent(html) { MailPictureBar(sender: message.from) }
                MailMessagePaper(message: message, loadsPictures: false, openLink: openLink)
                if !message.attachments.isEmpty, let attachments {
                    MailAttachmentList(message: message, viewer: attachments)
                }
            }
            .frame(maxWidth: DesignMailMetrics.column, alignment: .leading)
            .padding(.horizontal, DesignMailMetrics.side)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity)
        }
    }

    private func sender(_ message: MailMessage) -> some View {
        HStack(alignment: .center, spacing: 11) {
            MailDesignSenderBadge(address: message.from)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(message.from.displayName)
                        .font(.parity(.control, weight: .semibold, scale: scale))
                        .foregroundStyle(ParityTheme.text)
                    if message.from.name != nil {
                        Text(message.from.address).font(.parity(.caption, scale: scale)).foregroundStyle(ParityTheme.text2)
                    }
                }
                .lineLimit(1)
                Text([MailText.recipients(of: message, me: nil), message.date == .distantPast ? nil : MailText.messageTime(message.date)]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(2)
            }
        }
    }
}
