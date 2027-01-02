import Foundation

struct MailFavoritesAnswer: Equatable, Sendable {
    var kept: [MailFavorite]
    var applied: Bool
}

extension MailboxCenter {
    static let favoriteEditTries = 3

    var keepsFavoritesHere: Bool { defaults != nil || keepsFavorites != nil }

    func setFavorites(_ list: [MailFavorite], ifStill base: [MailFavorite]) -> MailFavoritesAnswer {
        guard MailFavorites.checked(base) == favorites else { return MailFavoritesAnswer(kept: favorites, applied: false) }
        let kept = MailFavoritesStore(defaults: defaults).saving(list)
        if kept != favorites { favorites = kept }
        return MailFavoritesAnswer(kept: kept, applied: true)
    }

    func addFavorite(_ favorite: MailFavorite) async throws {
        try await editFavorites { list in list.contains { $0.id == favorite.id } ? list : list + [favorite] }
    }

    func removeFavorite(_ favorite: MailFavorite) async throws {
        try await editFavorites { list in list.filter { $0.id != favorite.id } }
    }

    func moveFavorites(fromOffsets source: IndexSet, toOffset destination: Int) async throws {
        let moving = source.sorted().filter(favorites.indices.contains).map { favorites[$0].id }
        let before = favorites.indices.contains(destination) ? favorites[destination].id : nil
        try await editFavorites(tries: 1) { list in
            let moved = moving.compactMap { id in list.first { $0.id == id } }
            var rest = list.filter { !moving.contains($0.id) }
            let place = before.flatMap { id in rest.firstIndex { $0.id == id } } ?? rest.count
            rest.insert(contentsOf: moved, at: place)
            return rest
        }
    }

    func editFavorites(tries: Int = favoriteEditTries, _ edit: @MainActor ([MailFavorite]) -> [MailFavorite]) async throws {
        guard let keepsFavorites else {
            guard defaults != nil else { throw MailFailure.unsupported }
            _ = setFavorites(try Self.withinLimit(edit(favorites)), ifStill: favorites)
            return
        }
        for _ in 0..<tries {
            let base = favorites
            let answer = try await keepsFavorites(try Self.withinLimit(edit(base)), base)
            takeFavorites(answer.kept)
            if answer.applied { return }
        }
        throw MailFailure(kind: .unavailable, message: L10n.string("The favorites changed on another device. Try again."))
    }

    private static func withinLimit(_ list: [MailFavorite]) throws -> [MailFavorite] {
        let checked = MailFavorites.checked(list, keeping: .max)
        guard checked.count <= MailFavorites.limit else {
            throw MailFailure(kind: .unavailable, message: L10n.format("You can keep at most %d favorites.", MailFavorites.limit))
        }
        return checked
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
