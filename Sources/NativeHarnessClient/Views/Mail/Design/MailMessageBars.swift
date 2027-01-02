import SwiftUI

struct MailMessageBar<Actions: View>: View {
    let systemName: String
    let words: String
    var isBad = false
    @ViewBuilder let actions: Actions
    @Environment(\.yardletInterfaceScale) private var scale

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                label.lineLimit(1).fixedSize()
                Spacer(minLength: 12)
                buttons
            }
            VStack(alignment: .leading, spacing: 8) {
                label.fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    buttons
                    VStack(alignment: .leading, spacing: 6) { actions }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: DesignMailMetrics.messageBar * scale)
        .background(ParityTheme.card, in: RoundedRectangle(cornerRadius: DesignMailMetrics.messageBarRadius, style: .continuous))
    }

    private var buttons: some View { HStack(spacing: 6) { actions } }

    private var label: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: systemName).foregroundStyle(ParityTheme.text2).accessibilityHidden(true)
            Text(words).foregroundStyle(isBad ? ParityTheme.statusBad : ParityTheme.text)
        }
        .font(.parity(.control, scale: scale))
    }
}

struct MailPictureBar: View {
    let sender: MailAddress
    var once: (() -> Void)?
    var always: (() -> Void)?

    static let longestName = 28

    static func name(_ sender: MailAddress) -> String {
        let name = sender.displayName
        return name.count > longestName ? name.prefix(longestName).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    var body: some View {
        MailMessageBar(systemName: "photo", words: L10n.string("Images are blocked")) {
            if let once {
                Button(L10n.string("Load Images Once"), action: once).designButton(.secondary, height: DesignMetrics.small)
            }
            if let always {
                Button(L10n.format("Always Load from %@", Self.name(sender)), action: always)
                    .designButton(.secondary, height: DesignMetrics.small)
                    .help(sender.address)
            }
        }
    }
}

struct MailUnsubscribeBar: View {
    let message: MailMessage
    let way: MailUnsubscribe.Way
    let account: MailAccount
    let center: MailboxCenter
    let reading: MailReadingState
    let openLink: (URL) -> Void

    static func isShown(for message: MailMessage, me: String, role: MailFolderRole?) -> Bool {
        !message.isDraft && MailReadingState.trustsSenders(in: role) && message.from.address.caseInsensitiveCompare(me) != .orderedSame
    }

    var body: some View {
        switch reading.unsubscribing[message.id] {
        case .sending?:
            MailMessageBar(systemName: "megaphone", words: L10n.string("Unsubscribing…")) {
                DesignSpinner(size: 14, label: L10n.string("Unsubscribing…"))
            }
        case .done?:
            MailMessageBar(systemName: "checkmark", words: L10n.string("Unsubscribed")) { EmptyView() }
        case let .failed(reason)?:
            MailMessageBar(systemName: "megaphone", words: reason, isBad: true) {
                button
                if case let .oneClick(url) = way {
                    Button(L10n.string("Open Page")) { openLink(url) }.designButton(.secondary, height: DesignMetrics.small)
                }
            }
        case nil:
            MailMessageBar(systemName: "megaphone", words: L10n.string("Looks like a promotion or newsletter")) { button }
        }
    }

    private var button: some View {
        Button(L10n.string("Unsubscribe"), action: ask).designButton(.secondary, height: DesignMetrics.small)
    }

    private func ask() {
        if case let .page(url) = way { return openLink(url) }
        MailFolderDialogs.confirm(title: L10n.format("Unsubscribe from %@?", MailPictureBar.name(message.from)),
                                  words: Self.words(way, from: account.address) ?? "", action: L10n.string("Unsubscribe"),
                                  isDestructive: false) {
            Task { await reading.unsubscribe(message, by: way, in: account.id, center) }
        }
    }

    static func words(_ way: MailUnsubscribe.Way, from address: String) -> String? {
        switch way {
        case let .oneClick(url): L10n.format("A request to unsubscribe goes to %@.", url.host() ?? "")
        case let .mail(letter): L10n.format("An email with the subject “%2$@” goes to %1$@ from %3$@.", letter.to, letter.subject, address)
        case .page: nil
        }
    }
}
