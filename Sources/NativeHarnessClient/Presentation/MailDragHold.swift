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

    func claim() -> Held? {
        defer { held = nil }
        return held
    }

    func end(_ id: UUID) {
        if held?.id == id { held = nil }
    }
}

struct MailCarriedThreads: Equatable, Sendable {
    let origins: MailOrigins
    let listing: Int
}
