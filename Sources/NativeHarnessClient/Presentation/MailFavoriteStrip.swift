import Foundation

enum MailFavoriteStrip {
    @MainActor
    static func shown(in center: MailboxCenter) -> [MailFavorite] {
        guard center.keepsFavoritesHere else { return [] }
        return center.favorites.filter { favorite in
            guard let accountID = favorite.accountID else { return true }
            guard center.account(accountID) != nil else { return false }
            guard let folders = center.folders[accountID] else { return true }
            return folders.contains { $0.id == favorite.folderID }
        }
    }

    @MainActor
    static func name(of favorite: MailFavorite, in center: MailboxCenter) -> String {
        favorite.selection.flatMap(center.folder)?.name ?? favorite.name
    }

    @MainActor
    static func isChosen(_ favorite: MailFavorite, in window: MailWindowState) -> Bool {
        if favorite.kind == .person { return window.person?.id == favorite.id }
        return window.person == nil && window.searchResults == nil && favorite.selection == window.mailbox
    }

    @MainActor
    static func open(_ favorite: MailFavorite, in window: MailWindowState, center: MailboxCenter) {
        if let selection = favorite.selection { window.show(selection, in: center) } else { window.show(favorite, in: center) }
    }
}

extension MailboxCenter {
    func isFavorite(_ favorite: MailFavorite) -> Bool { favorites.contains { $0.id == favorite.id } }

    func toggleFavorite(_ favorite: MailFavorite) async throws {
        if isFavorite(favorite) { try await removeFavorite(favorite) } else { try await addFavorite(favorite) }
    }

    func placeFavorite(_ id: MailFavorite.ID, at target: MailFavorite.ID) async throws {
        guard id != target, let from = favorites.firstIndex(where: { $0.id == id }),
              let to = favorites.firstIndex(where: { $0.id == target }) else { return }
        try await moveFavorites(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
    }

    func mail(with address: String) async -> (threads: [MailThreadSummary], failures: [UUID: MailFailure]) {
        async let received = gather(nil) { try await $0.find(MailSearchQuery(from: address), pageToken: nil) }
        async let sent = gather(nil) { try await $0.find(MailSearchQuery(to: address), pageToken: nil) }
        let (from, to) = await (received, sent)
        let found = Dictionary((from.threads + to.threads).map { ($0.id, $0) }) { first, other in
            var thread = first
            if let places = first.folderIDs, let others = other.folderIDs { thread.folderIDs = Set(places + others).sorted() }
            return thread
        }
        return (found.values.sorted { ($0.date, $0.id.threadID) > ($1.date, $1.id.threadID) }, from.failures.merging(to.failures) { first, _ in first })
    }
}
