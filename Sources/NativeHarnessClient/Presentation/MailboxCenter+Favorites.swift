import Foundation

extension MailboxCenter {
    var keepsFavoritesHere: Bool { defaults != nil || keepsFavorites != nil }

    func setFavorites(_ list: [MailFavorite]) async throws {
        let checked = MailFavorites.checked(list)
        if let keepsFavorites {
            let kept = try await keepsFavorites(checked)
            if kept != favorites { favorites = kept }
            return
        }
        guard defaults != nil else { throw MailFailure.unsupported }
        let kept = MailFavoritesStore(defaults: defaults).saving(checked)
        if kept != favorites { favorites = kept }
    }

    func addFavorite(_ favorite: MailFavorite) async throws {
        guard !favorites.contains(where: { $0.id == favorite.id }) else { return }
        try await setFavorites(favorites + [favorite])
    }

    func removeFavorite(_ favorite: MailFavorite) async throws {
        try await setFavorites(favorites.filter { $0.id != favorite.id })
    }

    func moveFavorites(fromOffsets source: IndexSet, toOffset destination: Int) async throws {
        var list = favorites
        let moving = source.sorted().filter(list.indices.contains).map { list[$0] }
        let before = source.filter { $0 < destination }.count
        for index in source.sorted(by: >) where list.indices.contains(index) { list.remove(at: index) }
        list.insert(contentsOf: moving, at: min(max(0, destination - before), list.count))
        try await setFavorites(list)
    }

    func takeFavorites(_ list: [MailFavorite]) {
        let checked = MailFavorites.checked(list)
        if checked != favorites { favorites = checked }
    }

    func forgetFavorites(of accountID: UUID) {
        guard keepsFavorites == nil, favorites.contains(where: { $0.accountID == accountID }) else { return }
        favorites = MailFavoritesStore(defaults: defaults).saving(favorites.filter { $0.accountID != accountID })
    }
}
