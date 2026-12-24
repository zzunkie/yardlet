import Foundation

@MainActor
final class TranscriptTurnsCache {
    static let limit = 32

    private var kept: [UUID: (turns: TranscriptTurns, change: TranscriptChange)] = [:]
    private var order: [UUID] = []
    private var publishing: (id: UUID, change: TranscriptChange)?

    func willPublish(_ change: TranscriptChange, for id: UUID) {
        publishing = (id, change)
    }

    @discardableResult
    func transcriptChanged(_ id: UUID) -> TranscriptChange {
        let change = publishing?.id == id ? publishing?.change ?? .unknown : .unknown
        publishing = nil
        if let earlier = kept[id] { kept[id]?.change = earlier.change.then(change) }
        return change
    }

    func turns(_ entries: [TranscriptEntry], of id: UUID) -> TranscriptTurns {
        let turns = kept[id].map { $0.turns.updated(to: entries, change: $0.change) } ?? TranscriptTurns(entries)
        if kept[id] == nil {
            order.append(id)
            if order.count > Self.limit { kept.removeValue(forKey: order.removeFirst()) }
        } else if order.last != id {
            order.removeAll { $0 == id }
            order.append(id)
        }
        kept[id] = (turns, .none(entries.count))
        return turns
    }
}
