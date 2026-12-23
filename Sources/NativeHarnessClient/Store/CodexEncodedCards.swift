import Foundation

final class CodexEncodedCards: @unchecked Sendable {
    private struct Key: Hashable {
        let turnID: String
        let id: String
    }

    private struct Card {
        let item: CodexPersistedTimelineItem
        let data: Data
    }

    private struct SavedTask {
        let cards: [Key: Card]
        let savedAt: Date
    }

    private let lifetime: TimeInterval
    private let encode: @Sendable (CodexPersistedTimelineItem) throws -> Data
    private let lock = NSLock()
    private var tasks: [UUID: SavedTask] = [:]

    init(
        lifetime: TimeInterval = 60,
        encode: @escaping @Sendable (CodexPersistedTimelineItem) throws -> Data = { try JSONEncoder().encode($0) }
    ) {
        self.lifetime = lifetime
        self.encode = encode
    }

    var taskCount: Int { lock.withLock { tasks.count } }

    func file(of items: [CodexPersistedTimelineItem], for sessionID: UUID, at now: Date = Date()) throws -> Data {
        let last = lock.withLock { tasks[sessionID]?.cards ?? [:] }
        var cards: [Key: Card] = [:]
        cards.reserveCapacity(items.count)
        var pieces: [Data] = []
        pieces.reserveCapacity(items.count)
        for item in items {
            let key = Key(turnID: item.turnID, id: item.id)
            let data = if let card = last[key], card.item == item { card.data } else { try encode(item) }
            cards[key] = Card(item: item, data: data)
            pieces.append(data)
        }
        var file = Data()
        file.reserveCapacity(pieces.reduce(2) { $0 + $1.count + 1 })
        file.append(UInt8(ascii: "["))
        for (index, piece) in pieces.enumerated() {
            if index > 0 { file.append(UInt8(ascii: ",")) }
            file.append(piece)
        }
        file.append(UInt8(ascii: "]"))
        lock.withLock {
            tasks = tasks.filter { now.timeIntervalSince($0.value.savedAt) < lifetime }
            tasks[sessionID] = SavedTask(cards: cards, savedAt: now)
        }
        return file
    }

    func forget(_ sessionID: UUID) {
        lock.withLock { tasks[sessionID] = nil }
    }
}
