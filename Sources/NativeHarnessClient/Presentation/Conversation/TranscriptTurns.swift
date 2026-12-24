import Foundation

struct TranscriptTurns: Equatable {
    static var empty: TranscriptTurns { TranscriptTurns([]) }

    let entries: [TranscriptEntry]
    private let split: Split

    init(_ entries: [TranscriptEntry]) {
        self.entries = entries
        split = Split(lineage: Lineage())
    }

    private init(entries: [TranscriptEntry], turns: [TranscriptTurn], starts: [Int], lineage: Lineage,
                 railEntries: [TranscriptEntry]? = nil) {
        self.entries = entries
        split = Split(turns: turns, starts: starts, lineage: lineage, railEntries: railEntries)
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
        var preservedRail: [TranscriptEntry]?
        if let earlierRail = split.cachedRailEntries, kept.count == turns.count {
            let unchangedRail = kept.indices.allSatisfy { index in
                let current = kept[index], previous = turns[index]
                return current === previous || current.sharesRailEntries(with: previous)
            }
            if unchangedRail { preservedRail = earlierRail }
        }
        return TranscriptTurns(entries: newEntries, turns: kept, starts: keptStarts, lineage: split.lineage,
                               railEntries: preservedRail)
    }

    private static func turn(_ entries: ArraySlice<TranscriptEntry>,
                             reusing earlier: [UUID: (turn: TranscriptTurn, start: Int)], known: Int) -> TranscriptTurn {
        if let first = entries.first, let match = earlier[first.id] {
            let unchanged = match.start == entries.startIndex
                ? min(max(known - entries.startIndex, 0), min(match.turn.entries.count, entries.count)) : 0
            if match.turn.entries.count == entries.count,
               match.turn.entries[unchanged...].elementsEqual(entries[(entries.startIndex + unchanged)...]) {
                return match.turn
            }
            if unchanged > 0 {
                return TranscriptTurn(entries: Array(entries), extending: match.turn, unchangedCount: unchanged)
            }
        }
        return TranscriptTurn(entries: Array(entries))
    }

    func keepingTurns(of earlier: TranscriptTurns) -> TranscriptTurns {
        if earlier.entries.isEmpty || split.lineage === earlier.split.lineage { return self }
        if entries.sharesStorage(with: earlier.entries) {
            split.adopt(from: earlier.split, entries: entries)
            return self
        }
        let reconciled = earlier.updated(to: entries, change: .unknown)
        split.adopt(from: reconciled.split, entries: entries)
        return self
    }

    static func == (lhs: TranscriptTurns, rhs: TranscriptTurns) -> Bool {
        if lhs.entries.sharesStorage(with: rhs.entries) { return true }
        guard lhs.entries.count == rhs.entries.count, let left = lhs.split.made, let right = rhs.split.made,
              left.count == right.count else { return false }
        return left.indices.reversed().allSatisfy { left[$0] === right[$0] }
    }

    var railEntries: [TranscriptEntry] {
        split.railEntries(of: entries)
    }

    private final class Lineage {}

    private final class Split {
        private(set) var lineage: Lineage
        private(set) var made: [TranscriptTurn]?
        private var starts: [Int] = []
        private(set) var cachedRailEntries: [TranscriptEntry]?

        init(lineage: Lineage) {
            self.lineage = lineage
        }

        init(turns: [TranscriptTurn], starts: [Int], lineage: Lineage, railEntries: [TranscriptEntry]? = nil) {
            self.lineage = lineage
            made = turns
            self.starts = starts
            cachedRailEntries = railEntries
        }

        func adopt(from earlier: Split, entries: [TranscriptEntry]) {
            let (turns, starts) = earlier.turns(of: entries)
            let existingRail = cachedRailEntries
            lineage = earlier.lineage
            made = turns
            self.starts = starts
            if let rail = earlier.cachedRailEntries {
                cachedRailEntries = rail
            } else if let existingRail {
                for turn in turns where !turn.hasRailEntries { _ = turn.railEntries }
                cachedRailEntries = existingRail
            } else {
                cachedRailEntries = nil
            }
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

        func railEntries(of entries: [TranscriptEntry]) -> [TranscriptEntry] {
            if let cachedRailEntries { return cachedRailEntries }
            let result = turns(of: entries).turns.flatMap(\.railEntries)
            cachedRailEntries = result
            return result
        }

        static func end(ofTurnAt start: Int, in entries: [TranscriptEntry]) -> Int {
            entries[(start + 1)...].firstIndex(where: \.opensTurn) ?? entries.endIndex
        }
    }
}

final class TranscriptTurn {
    private struct RailCache {
        let entries: [TranscriptEntry]
        let indices: [Int]
    }

    private final class RequestState {
        let pendingRequestIDs: Set<String>
        let allowedToolCallIDs: Set<String>
        let activityIDs: Set<String>
        let toolCallIDs: Set<String>

        init(entries: [TranscriptEntry]) {
            var pending: Set<String> = []
            var allowed: Set<String> = []
            var activities: Set<String> = []
            var toolCalls: Set<String> = []
            for entry in entries {
                switch entry.content {
                case let .activity(activity, _):
                    activities.insert(activity.id)
                    toolCalls.insert(activity.id)
                case let .permission(request, state):
                    if state == .pending { pending.insert(request.id) }
                    if let toolCallID = request.toolCallID {
                        toolCalls.insert(toolCallID)
                        if state == .allowed, request.structured == nil { allowed.insert(toolCallID) }
                    }
                default:
                    break
                }
            }
            pendingRequestIDs = pending
            allowedToolCallIDs = allowed
            activityIDs = activities
            toolCallIDs = toolCalls
        }
    }

    let entries: [TranscriptEntry]
    let id: UUID
    private var cachedRail: RailCache?
    private var cachedRequestState: RequestState?

    init(entries: [TranscriptEntry]) {
        self.entries = entries
        id = entries[0].id
    }

    init(entries: [TranscriptEntry], extending earlier: TranscriptTurn, unchangedCount: Int) {
        self.entries = entries
        id = entries[0].id
        if let earlierRail = earlier.cachedRail {
            var keptCount = earlierRail.indices.count
            while keptCount > 0, earlierRail.indices[keptCount - 1] >= unchangedCount { keptCount -= 1 }
            var addedEntries: [TranscriptEntry] = []
            var addedIndices: [Int] = []
            for index in unchangedCount..<entries.count where SessionRailContent.reads(entries[index]) {
                addedEntries.append(entries[index])
                addedIndices.append(index)
            }
            if keptCount == earlierRail.indices.count, addedEntries.isEmpty {
                cachedRail = earlierRail
            } else {
                var rail = Array(earlierRail.entries.prefix(keptCount))
                var indices = Array(earlierRail.indices.prefix(keptCount))
                rail.append(contentsOf: addedEntries)
                indices.append(contentsOf: addedIndices)
                cachedRail = RailCache(entries: rail, indices: indices)
            }
        }
        if let earlierRequests = earlier.cachedRequestState,
           !earlier.entries[unchangedCount...].contains(where: Self.affectsRequests),
           !entries[unchangedCount...].contains(where: Self.affectsRequests) {
            cachedRequestState = earlierRequests
        }
    }

    private static func affectsRequests(_ entry: TranscriptEntry) -> Bool {
        switch entry.content {
        case .activity, .permission: true
        default: false
        }
    }

    var railEntries: [TranscriptEntry] {
        if let cachedRail { return cachedRail.entries }
        var rail: [TranscriptEntry] = []
        var indices: [Int] = []
        for (index, entry) in entries.enumerated() where SessionRailContent.reads(entry) {
            rail.append(entry)
            indices.append(index)
        }
        cachedRail = RailCache(entries: rail, indices: indices)
        return rail
    }

    fileprivate var hasRailEntries: Bool { cachedRail != nil }

    fileprivate func sharesRailEntries(with earlier: TranscriptTurn) -> Bool {
        guard let mine = cachedRail, let other = earlier.cachedRail else { return false }
        return mine.entries.sharesStorage(with: other.entries)
    }

    func sharesRequestIndex(with other: TranscriptTurn) -> Bool {
        if self === other { return true }
        guard let mine = cachedRequestState, let theirs = other.cachedRequestState else { return false }
        return mine === theirs
    }

    private var requestState: RequestState {
        if let cachedRequestState { return cachedRequestState }
        let state = RequestState(entries: entries)
        cachedRequestState = state
        return state
    }

    var pendingRequestIDs: Set<String> { requestState.pendingRequestIDs }
    var allowedToolCallIDs: Set<String> { requestState.allowedToolCallIDs }
    var activityIDs: Set<String> { requestState.activityIDs }
    var toolCallIDs: Set<String> { requestState.toolCallIDs }
}
