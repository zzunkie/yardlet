import Foundation

struct TranscriptTurns: Equatable {
    static var empty: TranscriptTurns { TranscriptTurns([]) }

    let entries: [TranscriptEntry]
    private let split: Split

    init(_ entries: [TranscriptEntry]) {
        self.entries = entries
        split = Split()
    }

    private init(entries: [TranscriptEntry], turns: [TranscriptTurn], starts: [Int]) {
        self.entries = entries
        split = Split(turns: turns, starts: starts)
    }

    var turns: [TranscriptTurn] { split.turns(of: entries).turns }

    func updated(to newEntries: [TranscriptEntry], change: TranscriptChange) -> TranscriptTurns {
        if newEntries.sharesStorage(with: entries) { return self }
        let (turns, starts) = split.turns(of: entries)
        let fits = change.dropped + change.kept <= entries.count
        let dropped = fits ? change.dropped : 0
        let known = fits ? min(change.kept, newEntries.count) : 0
        var kept: [TranscriptTurn] = []
        var keptStarts: [Int] = []
        var splitStart = 0
        var keeping = true
        var earlier: [UUID: (turn: TranscriptTurn, start: Int)] = [:]
        for (index, turn) in turns.enumerated() {
            let start = starts[index] - dropped
            let end = start + turn.entries.count
            guard end > 0 else { continue }
            if keeping, end <= known, end == newEntries.count || newEntries[end].opensTurn {
                kept.append(start >= 0 ? turn : TranscriptTurn(entries: Array(newEntries[0..<end])))
                keptStarts.append(max(start, 0))
                splitStart = end
            } else {
                keeping = false
                if start >= 0 { earlier[turn.id] = (turn, start) }
            }
        }
        var start = splitStart
        while start < newEntries.endIndex {
            let end = Split.end(ofTurnAt: start, in: newEntries)
            kept.append(Self.turn(newEntries[start..<end], reusing: earlier, known: known))
            keptStarts.append(start)
            start = end
        }
        return TranscriptTurns(entries: newEntries, turns: kept, starts: keptStarts)
    }

    private static func turn(_ entries: ArraySlice<TranscriptEntry>,
                             reusing earlier: [UUID: (turn: TranscriptTurn, start: Int)], known: Int) -> TranscriptTurn {
        if let first = entries.first, let match = earlier[first.id], match.turn.entries.count == entries.count {
            let compared = match.start == entries.startIndex ? min(max(known - entries.startIndex, 0), entries.count) : 0
            if match.turn.entries[compared...].elementsEqual(entries[(entries.startIndex + compared)...]) {
                return match.turn
            }
        }
        return TranscriptTurn(entries: Array(entries))
    }

    func keepingTurns(of earlier: TranscriptTurns) -> TranscriptTurns {
        split.made == nil ? earlier.updated(to: entries, change: .unknown) : self
    }

    static func == (lhs: TranscriptTurns, rhs: TranscriptTurns) -> Bool {
        if lhs.entries.sharesStorage(with: rhs.entries) { return true }
        guard lhs.entries.count == rhs.entries.count, let left = lhs.split.made, let right = rhs.split.made,
              left.count == right.count else { return false }
        return left.indices.reversed().allSatisfy { left[$0] === right[$0] }
    }

    var railEntries: [TranscriptEntry] {
        turns.flatMap(\.railEntries)
    }

    private final class Split {
        private(set) var made: [TranscriptTurn]?
        private var starts: [Int] = []

        init() {}

        init(turns: [TranscriptTurn], starts: [Int]) {
            made = turns
            self.starts = starts
        }

        func turns(of entries: [TranscriptEntry]) -> (turns: [TranscriptTurn], starts: [Int]) {
            if let made { return (made, starts) }
            var turns: [TranscriptTurn] = []
            var start = entries.startIndex
            while start < entries.endIndex {
                let end = Self.end(ofTurnAt: start, in: entries)
                turns.append(TranscriptTurn(entries: Array(entries[start..<end])))
                starts.append(start)
                start = end
            }
            made = turns
            return (turns, starts)
        }

        static func end(ofTurnAt start: Int, in entries: [TranscriptEntry]) -> Int {
            entries[(start + 1)...].firstIndex(where: \.opensTurn) ?? entries.endIndex
        }
    }
}

final class TranscriptTurn {
    let entries: [TranscriptEntry]
    let id: UUID

    init(entries: [TranscriptEntry]) {
        self.entries = entries
        id = entries[0].id
    }

    private(set) lazy var railEntries: [TranscriptEntry] = entries.filter(SessionRailContent.reads)

    private(set) lazy var pendingRequestIDs: Set<String> = Set(entries.compactMap { entry in
        guard case let .permission(request, .pending) = entry.content else { return nil }
        return request.id
    })

    private(set) lazy var allowedToolCallIDs: Set<String> = Set(entries.compactMap { entry in
        guard case let .permission(request, .allowed) = entry.content, request.structured == nil else { return nil }
        return request.toolCallID
    })

    private(set) lazy var activityIDs: Set<String> = Set(entries.compactMap { entry in
        guard case let .activity(activity, _) = entry.content else { return nil }
        return activity.id
    })

    private(set) lazy var toolCallIDs: Set<String> = Set(entries.compactMap { entry in
        switch entry.content {
        case let .activity(activity, _): activity.id
        case let .permission(request, _): request.toolCallID
        default: nil
        }
    })
}
