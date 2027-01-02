import SwiftUI

struct MailDesignMessage: View {
    let message: MailMessage
    let thread: MailThread
    let account: MailAccount
    let role: MailFolderRole?
    let center: MailboxCenter
    let reading: MailReadingState
    let actions: MailActions
    var fold: (() -> Void)?
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.mailAttachmentViewer) private var attachments

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 14) {
            header
            if MailReadingWords.offersUnsubscribe(message, me: me, role: role), let way = message.unsubscribe?.way {
                MailUnsubscribeBar(message: message, way: way, account: account, center: center, reading: reading,
                                   openLink: actions.openLink)
            }
            if !loadsPictures, let html = message.html, MailHTMLDocument.hasRemoteContent(html) {
                MailPictureBar(sender: message.from, once: { reading.picturesOnce.insert(message.id) },
                               always: center.keepsPictureSenders && MailReadingState.trustsSenders(in: role)
                                   ? { center.setLoadsPictures(true, from: message.from, in: account.id) } : nil)
            }
            MailMessagePaper(message: message, loadsPictures: loadsPictures, openLink: actions.openLink)
            if !message.attachments.isEmpty, let attachments {
                MailAttachmentList(message: message, viewer: attachments)
            }
            if message.isDraft {
                HStack(spacing: 8) {
                    Button(L10n.string("Send")) { actions.sendDraft(thread, message) }.designButton(.primary, height: DesignMetrics.small)
                    Button(L10n.string("Mail edit draft")) { actions.editDraft(thread, message) }
                        .designButton(.secondary, height: DesignMetrics.small)
                    Button(L10n.string("Mail discard draft"), role: .destructive) { actions.discardDraft(thread, message) }
                        .designButton(.quiet, height: DesignMetrics.small)
                }
            }
        }
        if message.isDraft {
            let shape = RoundedRectangle(cornerRadius: ParityRadius.surface, style: .continuous)
            content
                .padding(.vertical, 14)
                .padding(.leading, 18)
                .padding(.trailing, 14)
                .background(ParityTheme.card, in: shape)
                .overlay(alignment: .leading) {
                    Capsule().fill(ParityTheme.warningText).frame(width: DesignMailMetrics.draftBar)
                        .padding(.vertical, 10).padding(.leading, 6)
                }
        } else {
            content
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 11) {
            MailDesignSenderBadge(address: message.from)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    MailSenderName(address: message.from, me: me)
                    if message.from.name != nil {
                        Text(message.from.address)
                            .font(.parity(.caption, scale: scale))
                            .foregroundStyle(ParityTheme.text2)
                    }
                    Spacer(minLength: 8)
                    if message.isDraft {
                        Text(L10n.string("Draft"))
                            .font(.parity(.caption, weight: .semibold, scale: scale))
                            .foregroundStyle(ParityTheme.warningText)
                    }
                }
                .lineLimit(1)
                Text("\(MailText.recipients(of: message, me: me)) · \(MailText.messageTime(message.date))")
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                    .lineLimit(2)
            }
        }
        .contentShape(.rect)
        .onTapGesture { fold?() }
    }

    private var me: String { account.address }

    private var loadsPictures: Bool { reading.loadsPictures(in: message, of: account.id, role: role, center) }
}

struct MailDesignFoldedMessage: View {
    let message: MailMessage
    let me: String
    let open: () -> Void
    @State private var isHovering = false
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Button(action: open) {
            HStack(spacing: 11) {
                MailDesignSenderBadge(address: message.from, size: DesignMailMetrics.foldedFace)
                Text(MailText.name(message.from, me: me))
                    .font(.parity(.control, weight: .semibold, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .fixedSize()
                Text(message.snippet)
                    .font(.parity(.control, scale: scale))
                    .foregroundStyle(ParityTheme.text2)
                Spacer(minLength: 8)
                Text(MailText.listTime(message.date))
                    .font(.parity(.caption, scale: scale).monospacedDigit())
                    .foregroundStyle(ParityTheme.text2)
                    .fixedSize()
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 9)
            .background(isHovering ? ParityTheme.hoverFill : .clear,
                        in: RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous))
            .padding(.horizontal, -8)
            .padding(.vertical, 3)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .parityPointer()
        .onHover { isHovering = $0 }
        .accessibilityLabel(message.from.displayName)
        .accessibilityValue(message.snippet)
    }
}

struct MailDesignSenderBadge: View {
    let address: MailAddress
    var size: CGFloat = DesignMailMetrics.face
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        Text(MailSenderMark.letter(of: address))
            .font(.system(size: size * scale * 0.38, weight: .semibold))
            .foregroundStyle(ParityTheme.text)
            .frame(width: size * scale, height: size * scale)
            .background(ParityTheme.selectedFill, in: .circle)
            .accessibilityHidden(true)
    }
}

struct MailDesignAttachmentChip: View {
    let name: String
    let size: Int64?
    var onRemove: (() -> Void)?
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: MailDesignAttachmentChip.symbol(for: name))
                .font(.system(size: 14 * scale))
                .foregroundStyle(ParityTheme.text2)
                .frame(width: 30 * scale, height: 30 * scale)
                .background(ParityTheme.selectedFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(.parity(.caption, weight: .medium, scale: scale))
                    .foregroundStyle(ParityTheme.text)
                    .truncationMode(.middle)
                if let size {
                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                        .font(.parity(.caption, scale: scale).monospacedDigit())
                        .foregroundStyle(ParityTheme.text2)
                }
            }
            .lineLimit(1)
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark").font(.system(size: 9 * scale, weight: .bold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(ParityTheme.text2)
                .parityPointer()
                .accessibilityLabel(L10n.format("Remove %@", name))
                .padding(.leading, 2)
            }
        }
        .padding(6)
        .padding(.trailing, 6)
        .frame(maxWidth: 280, alignment: .leading)
        .background(ParityTheme.hoverFill, in: RoundedRectangle(cornerRadius: DesignMailMetrics.attachmentRadius, style: .continuous))
        .help(name)
    }

    static func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff": "photo"
        case "pdf": "doc.richtext"
        case "zip", "gz", "tar", "7z": "doc.zipper"
        default: "doc"
        }
    }
}
