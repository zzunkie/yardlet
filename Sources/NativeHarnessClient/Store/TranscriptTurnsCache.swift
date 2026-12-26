import Foundation

@MainActor
final class TranscriptTurnsCache {
    static let limit = 32

    private var kept: [UUID: (turns: TranscriptTurns, change: TranscriptChange)] = [:]
    private var order: [UUID] = []
    private var publishing: (id: UUID, change: TranscriptChange, runningActivities: [TranscriptEntry]?)?
    private var runningActivities: [UUID: [TranscriptEntry]] = [:]

    func willPublish(_ change: TranscriptChange, runningActivities: [TranscriptEntry]? = nil, for id: UUID) {
        publishing = (id, change, runningActivities)
    }

    @discardableResult
    func transcriptChanged(_ id: UUID) -> TranscriptChange {
        let change = publishing?.id == id ? publishing?.change ?? .unknown : .unknown
        runningActivities[id] = publishing?.id == id ? publishing?.runningActivities : nil
        publishing = nil
        if let earlier = kept[id] { kept[id]?.change = earlier.change.then(change) }
        return change
    }

    func runningActivities(in entries: [TranscriptEntry], of id: UUID) -> [TranscriptEntry] {
        if let known = runningActivities[id] { return known }
        let running = entries.filter { if case .activity(_, .running) = $0.content { true } else { false } }
        runningActivities[id] = running
        return running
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
