import SwiftUI

struct MailMessagePaper: View {
    let message: MailMessage
    let loadsPictures: Bool
    let openLink: (URL) -> Void
    @State private var height: CGFloat = 40
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        if let html = message.html, !html.isEmpty {
            let paper = RoundedRectangle(cornerRadius: ParityRadius.row, style: .continuous)
            MailHTMLBody(html: html, fallbackText: message.text, allowsRemoteContent: loadsPictures,
                         openLink: openLink, height: $height, zoom: scale)
                .frame(height: height)
                .padding(colorScheme == .dark ? 14 : 0)
                .background(Color.white, in: paper)
                .clipShape(paper)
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

struct MailSenderName: View {
    let address: MailAddress
    let me: String
    @Environment(\.mailbox) private var mailbox
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        if let mailbox, mailbox.keepsFavoritesHere, address.address.caseInsensitiveCompare(me) != .orderedSame,
           let person = MailFavorite.person(address.address, named: address.name).checked {
            Menu {
                Button(L10n.string(mailbox.isFavorite(person) ? "Remove from favorites" : "Add to favorites")) {
                    MailFolderDialogs.attempt { try await mailbox.toggleFavorite(person) }
                }
            } label: { name }
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .buttonStyle(.plain)
                .parityPointer()
        } else {
            name
        }
    }

    private var name: some View {
        Text(MailText.name(address, me: me))
            .font(.parity(.control, weight: .semibold, scale: scale))
            .foregroundStyle(ParityTheme.text)
    }
}
