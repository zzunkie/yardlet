import SwiftUI

struct MailThreadMenuItems: View {
    let threads: [MailThreadSummary]
    let center: MailboxCenter
    let window: MailWindowState
    @Environment(\.openWindowItemInNewTab) private var openInNewTab
    @Environment(\.openMailLink) private var openLink

    var body: some View {
        let items = MailThreadMenu.items(for: threads, in: window, center, opensTabs: openInNewTab != nil, offersReading: true)
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in row(item) }
    }

    @ViewBuilder private func row(_ item: MailThreadMenu.Item) -> some View {
        switch item {
        case .notSpam: button("Not spam", .notSpam)
        case .untrash: button("Move out of the Trash", .untrash)
        case .archive: button("Archive", .archived)
        case .delete: button("Delete", .trashed)
        case .move: moveMenu
        case .forward: Button(L10n.string("Mail forward")) { forward() }
        case let .read(read): button(read ? "Mark as read" : "Mark as unread", .read(read))
        case let .star(star): button(star ? "Star" : "Remove star", .starred(star))
        case let .favorite(person, isOn):
            Button(isOn ? L10n.format("Remove %@ from favorites", person.name) : L10n.format("Add %@ to favorites", person.name)) {
                MailFolderDialogs.attempt { try await center.toggleFavorite(person) }
            }
        case .openInNewTab:
            Button(L10n.string("Open in New Tab")) {
                if let thread = threads.first { openInNewTab?.open(.mail(thread.id)) }
            }
        case let .openOriginal(provider):
            Button(L10n.string(provider == .outlook ? "Open in Outlook" : "Open in Gmail")) { openOriginal() }
        case .spam: button("Report as spam", .spam)
        case .rule: Divider()
        case .print: Button(L10n.string("Print…")) { MailPrinting.print(window, center) }
        case .savePDF: Button(L10n.string("Save as PDF…")) { MailPrinting.savePDF(window, center) }
        case let .blockPictures(sender):
            Button(L10n.format("Block Images from %@", MailPictureBar.name(sender))) { window.blockPictures(from: sender, in: center) }
        }
    }

    private func button(_ title: String, _ change: MailThreadChange) -> some View {
        Button(L10n.string(title)) { window.apply(change, to: threads.map(\.id), in: center) }
    }

    private var moveMenu: some View {
        let origins = window.origins(of: threads, in: center)
        return Menu(L10n.string("Move to…")) {
            ForEach(MailThreadMenu.destinations(of: origins, in: center)) { place in
                Button((place.parents + [place.folder.name]).joined(separator: " › ")) {
                    window.move(origins, to: place.place, in: center)
                }
            }
        }
    }

    private func openOriginal() {
        guard let key = threads.first?.id else { return }
        let open = openLink?.open ?? { OutsideBrowser.open($0) }
        MailFolderDialogs.attempt { open(try await center.original(of: key)) }
    }

    private func forward() {
        guard let key = threads.first?.id else { return }
        window.forward(key, in: center)
    }
}
