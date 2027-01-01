import SwiftUI

struct MailDesignMessage: View {
    let message: MailMessage
    let thread: MailThread
    let me: String
    let actions: MailActions
    var fold: (() -> Void)?
    @Environment(\.yardletInterfaceScale) private var scale
    @Environment(\.mailAttachmentViewer) private var attachments
    @Environment(\.colorScheme) private var colorScheme
    @State private var htmlHeight: CGFloat = 40
    @State private var showsRemoteContent = false

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 14) {
            header
            messageBody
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
                    Text(MailText.name(message.from, me: me))
                        .font(.parity(.control, weight: .semibold, scale: scale))
                        .foregroundStyle(ParityTheme.text)
                    if message.from.name != nil {
                        Text(message.from.address)
                            .font(.parity(.caption, scale: scale))
                            .foregroundStyle(ParityTheme.text2)
                    }
                    MailSenderStar(address: message.from, me: me)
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

    @ViewBuilder private var messageBody: some View {
        if let html = message.html, !html.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if !showsRemoteContent, MailHTMLDocument.hasRemoteContent(html) {
                    HStack(alignment: .center, spacing: 8) {
                        Image(systemName: "photo").foregroundStyle(ParityTheme.text2).accessibilityHidden(true)
                        Text(L10n.string("Images in this message are not loaded, so its sender cannot tell it was read."))
                            .foregroundStyle(ParityTheme.text2)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 4)
                        Button(L10n.string("Show images")) { showsRemoteContent = true }
                            .designButton(.secondary, height: 24)
                    }
                    .font(.parity(.caption, scale: scale))
                }
                let paper = RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
                MailHTMLBody(html: html, fallbackText: message.text, allowsRemoteContent: showsRemoteContent,
                             openLink: actions.openLink, height: $htmlHeight)
                    .frame(height: htmlHeight)
                    .padding(colorScheme == .dark ? 14 : 0)
                    .background(Color.white, in: paper)
                    .clipShape(paper)
            }
        } else {
            Text(message.text)
                .font(.parity(.body, scale: scale))
                .lineSpacing(5)
                .foregroundStyle(ParityTheme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct MailSenderStar: View {
    let address: MailAddress
    let me: String
    @Environment(\.mailbox) private var mailbox

    var body: some View {
        if let mailbox, mailbox.keepsFavoritesHere, address.address.caseInsensitiveCompare(me) != .orderedSame,
           let person = MailFavorite.person(address.address, named: address.name).checked {
            let isOn = mailbox.isFavorite(person)
            DesignIconButton(systemName: isOn ? "star.fill" : "star",
                             help: L10n.string(isOn ? "Remove from favorites" : "Add to favorites"), size: 20) {
                MailFolderDialogs.attempt { try await mailbox.toggleFavorite(person) }
            }
        }
    }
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
