import Foundation

struct TranscriptRequestIndex {
    private var turns: [TranscriptTurn] = []
    private var allowed: [String: Int] = [:]
    private var calls: [String: Int] = [:]
    private var waiting: [String: Int] = [:]
    private(set) var pendingRequestIDs: Set<String> = []

    init() {}

    func isApproved(_ toolCallID: String) -> Bool {
        (allowed[toolCallID] ?? 0) > 0 && (calls[toolCallID] ?? 0) > 0
    }

    func approvedToolCallIDs(in turn: TranscriptTurn) -> Set<String> {
        allowed.isEmpty ? [] : turn.toolCallIDs.filter(isApproved)
    }

    mutating func update(to newTurns: [TranscriptTurn]) -> Set<String> {
        var gone: [TranscriptTurn] = []
        var came: [TranscriptTurn] = []
        var next = turns.startIndex
        for turn in newTurns {
            if next < turns.endIndex, turns[next].sharesRequestIndex(with: turn) {
                next += 1
            } else if next + 1 < turns.endIndex, turns[next + 1].sharesRequestIndex(with: turn) {
                gone.append(turns[next])
                next += 2
            } else {
                came.append(turn)
            }
        }
        gone += turns[next...]
        turns = newTurns
        guard !gone.isEmpty || !came.isEmpty else { return [] }

        let changed = gone + came
        let touchedCalls = changed.reduce(into: Set<String>()) {
            $0.formUnion($1.allowedToolCallIDs)
            $0.formUnion($1.activityIDs)
        }
        let approvedBefore = touchedCalls.filter(isApproved)
        for (turns, step) in [(gone, -1), (came, 1)] {
            for turn in turns {
                for id in turn.allowedToolCallIDs { Self.count(id, step, in: &allowed) }
                for id in turn.activityIDs { Self.count(id, step, in: &calls) }
                for id in turn.pendingRequestIDs { Self.count(id, step, in: &waiting) }
            }
        }
        for turn in changed {
            for id in turn.pendingRequestIDs {
                if waiting[id] == nil { pendingRequestIDs.remove(id) } else { pendingRequestIDs.insert(id) }
            }
        }
        return approvedBefore.symmetricDifference(touchedCalls.filter(isApproved))
    }

    private static func count(_ id: String, _ step: Int, in counts: inout [String: Int]) {
        let count = (counts[id] ?? 0) + step
        counts[id] = count > 0 ? count : nil
    }
}
