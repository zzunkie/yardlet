import Foundation

@MainActor
final class TranscriptTurnsCache {
    static let limit = 32

    private var kept: [UUID: (turns: TranscriptTurns, change: TranscriptChange)] = [:]
    private var order: [UUID] = []
    private var publishing: (id: UUID, change: TranscriptChange, runningActivities: [TranscriptEntry]?)?
    private var runningActivities: [UUID: [TranscriptEntry]] = [:]
    let railChanges = TaskStateTable<Int>()
    private var railEnds: [UUID: Int] = [:]

    func willPublish(_ change: TranscriptChange, runningActivities: [TranscriptEntry]? = nil, for id: UUID) {
        publishing = (id, change, runningActivities)
    }

    @discardableResult
    func transcriptChanged(_ id: UUID, to entries: [TranscriptEntry]? = nil) -> TranscriptChange {
        let change = publishing?.id == id ? publishing?.change ?? .unknown : .unknown
        runningActivities[id] = publishing?.id == id ? publishing?.runningActivities : nil
        publishing = nil
        if let earlier = kept[id] { kept[id]?.change = earlier.change.then(change) }
        noteRailChange(change, to: entries, of: id)
        return change
    }

    private func noteRailChange(_ change: TranscriptChange, to entries: [TranscriptEntry]?, of id: UUID) {
        if let entries, let end = railEnds[id], change.dropped == 0, end <= change.kept, change.kept <= entries.count,
           !entries[change.kept...].contains(where: SessionRailContent.reads) { return }
        railEnds[id] = entries.map { ($0.lastIndex(where: SessionRailContent.reads) ?? -1) + 1 }
        railChanges[id] = (railChanges.unobservedValue(for: id) ?? 0) &+ 1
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
