import Foundation

struct TurnTimes: Equatable {
    let count: Int
    let digest: Int

    init(_ turns: [ConversationTurn], codex: Set<String> = []) {
        var hasher = Hasher()
        for turn in turns {
            hasher.combine(turn.id)
            hasher.combine(turn.timing.startedAt)
            hasher.combine(codex.contains(turn.id))
        }
        count = turns.count
        digest = hasher.finalize()
    }
}

struct RecentResults<Key: Equatable, Value> {
    static var capacity: Int { 8 }

    private var kept: [(key: Key, value: Value)] = []

    mutating func value(for key: Key, making make: () -> Value) -> Value {
        if let index = kept.firstIndex(where: { $0.key == key }) {
            let hit = kept.remove(at: index)
            kept.append(hit)
            return hit.value
        }
        let value = make()
        kept.append((key, value))
        if kept.count > Self.capacity { kept.removeFirst(kept.count - Self.capacity) }
        return value
    }
}
