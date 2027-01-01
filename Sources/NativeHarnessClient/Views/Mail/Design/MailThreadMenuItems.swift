import SwiftUI

struct MailThreadMenuItems: View {
    let thread: MailThreadSummary
    let center: MailboxCenter
    let window: MailWindowState
    var isFull = false
    var openOriginal: (() -> Void)?
    @Environment(\.openWindowItemInNewTab) private var openInNewTab

    var body: some View {
        let threads = isFull ? window.targets(of: thread, in: center) : [thread]
        let keys = threads.map(\.id)
        let menu = MailThreadMenu(threads, role: window.role(in: center), in: center)
        let apply = { (change: MailThreadChange) in window.apply(change, to: keys, in: center) }
        if menu.notSpam { Button(L10n.string("Not spam")) { apply(.notSpam) } }
        if menu.untrashes { Button(L10n.string("Move out of the Trash")) { apply(.untrash) } }
        if isFull {
            if menu.archives { Button(L10n.string("Archive")) { apply(.archived) } }
            if menu.deletes { Button(L10n.string("Delete")) { apply(.trashed) } }
            if menu.moves { moveMenu(keys) }
            Divider()
        }
        if threads.count == 1, window.composition == nil {
            Button(L10n.string("Mail forward")) { forward() }
            Divider()
        }
        Button(L10n.string(menu.read ? "Mark as read" : "Mark as unread")) { apply(.read(menu.read)) }
        if let star = menu.star { Button(L10n.string(star ? "Star" : "Remove star")) { apply(.starred(star)) } }
        if threads.count == 1 { single }
        if menu.reportsSpam {
            Divider()
            Button(L10n.string("Report as spam")) { apply(.spam) }
        }
    }

    @ViewBuilder private var single: some View {
        if center.keepsFavoritesHere, let person = MailFavorite.person(of: thread, besides: center.account(thread.id.accountID)) {
            let isFavorite = center.isFavorite(person)
            Button(isFavorite ? L10n.format("Remove %@ from favorites", person.name) : L10n.format("Add %@ to favorites", person.name)) {
                MailFolderDialogs.attempt { try await center.toggleFavorite(person) }
            }
        }
        if openInNewTab != nil || openOriginal != nil { Divider() }
        if let openInNewTab {
            Button(L10n.string("Open in New Tab")) { openInNewTab.open(.mail(thread.id)) }
        }
        if let openOriginal {
            Button(L10n.string(center.account(thread.id.accountID)?.provider == .outlook ? "Open in Outlook" : "Open in Gmail"),
                   action: openOriginal)
        }
    }

    private func moveMenu(_ keys: [MailThreadKey]) -> some View {
        Menu(L10n.string("Move to…")) {
            ForEach(MailThreadMenu.destinations(of: keys, from: window.mailbox, in: center)) { place in
                Button((place.parents + [place.folder.name]).joined(separator: " › ")) {
                    window.move(keys, to: place.place, in: center)
                }
            }
        }
    }

    private func forward() {
        let key = thread.id
        window.select(key, in: center)
        Task {
            guard let account = center.account(key.accountID), let full = try? await center.open(key),
                  window.selection == key, let last = full.messages.last(where: { !$0.isDraft }) else { return }
            window.write(.forward, account: account, message: last, in: full, center: center)
        }
    }
}

extension MailFavorite {
    static func person(of thread: MailThreadSummary, besides me: MailAccount?) -> MailFavorite? {
        thread.senders.first { $0.address.caseInsensitiveCompare(me?.address ?? "") != .orderedSame }
            .flatMap { MailFavorite.person($0.address, named: $0.name).checked }
    }
}
