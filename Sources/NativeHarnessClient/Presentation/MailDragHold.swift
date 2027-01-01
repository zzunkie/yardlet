import Foundation

@MainActor
final class MailDragHold<Item> {
    struct Held {
        let id: UUID
        let item: Item
    }

    private(set) var held: Held?

    func begin(_ item: Item) -> UUID {
        let id = UUID()
        held = Held(id: id, item: item)
        return id
    }

    func claim(_ id: UUID) -> Item? {
        guard let held, held.id == id else { return nil }
        self.held = nil
        return held.item
    }

    func end(_ id: UUID) {
        if held?.id == id { held = nil }
    }
}

struct MailCarriedThreads: Equatable, Sendable {
    let origins: MailOrigins
    let listing: Int
}

struct MailCarriedFavorite: Equatable, Sendable {
    let id: MailFavorite.ID
    let order: [MailFavorite.ID]

    @MainActor
    init(_ favorite: MailFavorite, in center: MailboxCenter) {
        id = favorite.id
        order = center.favorites.map(\.id)
    }

    @MainActor
    func fits(_ target: MailFavorite, in center: MailboxCenter) -> Bool {
        id != target.id && order.contains(target.id) && center.favorites.map(\.id) == order
    }
}
