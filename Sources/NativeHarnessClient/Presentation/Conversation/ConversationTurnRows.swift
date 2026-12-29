import Foundation

enum ConversationRowPart: Equatable, Sendable {
    case whole
    case head
    case middle
    case tail(stepsBefore: Int)

    var continuesTurn: Bool {
        switch self {
        case .middle, .tail: true
        case .whole, .head: false
        }
    }

    var drawsEnd: Bool {
        switch self {
        case .whole, .tail: true
        case .head, .middle: false
        }
    }
}

struct ConversationTurnRows {
    static let runsPerPart = 3
    static let partsAbove = 6

    let presentation: ConversationPresentation
    let turns: ConversationPresentation
    private let partOf: [String: (turnID: String, part: ConversationRowPart, folded: ConversationFoldedPart?)]

    init(turns: ConversationPresentation, split: (ConversationTurn) -> Split?) {
        self.turns = turns
        var rows: [ConversationTurn]?
        var partOf: [String: (turnID: String, part: ConversationRowPart, folded: ConversationFoldedPart?)] = [:]
        for (index, turn) in turns.turns.enumerated() {
            guard let split = split(turn) else {
                rows?.append(turn)
                continue
            }
            if rows == nil { rows = Array(turns.turns[..<index]) }
            for (index, part) in split.parts.enumerated() {
                let kind: ConversationRowPart = index == 0 ? .head
                    : index == split.parts.count - 1 ? .tail(stepsBefore: split.stepsBeforeTail) : .middle
                partOf[part.id] = (turn.id, kind, split.folded?[index])
                rows?.append(part)
            }
        }
        var presentation = turns
        if let rows { presentation.turns = rows }
        self.presentation = presentation
        self.partOf = partOf
    }

    struct Split {
        var parts: [ConversationTurn]
        let stepsBeforeTail: Int
        var folded: [ConversationFoldedPart]? = nil

        mutating func keepUnchangedParts(from previous: Self) {
            for index in 0..<min(parts.count, previous.parts.count) where parts[index] == previous.parts[index] {
                parts[index] = previous.parts[index]
            }
        }
    }

    func turnID(of rowID: String) -> String { partOf[rowID]?.turnID ?? rowID }

    func part(of rowID: String) -> ConversationRowPart { partOf[rowID]?.part ?? .whole }

    func foldedPart(of rowID: String) -> ConversationFoldedPart? { partOf[rowID]?.folded }

    func turns(drawnIn rows: [ConversationTurn]) -> [ConversationTurn] {
        let drawn = Set(rows.map { turnID(of: $0.id) })
        return turns.turns.filter { drawn.contains($0.id) }
    }

    func recentTurns(with rows: [ConversationTurn]) -> [ConversationTurn] {
        turns.turns.suffix(max(turns(drawnIn: rows).count, ConversationTurnWindow.initialTurnCount))
    }

    static func partID(turnID: String, index: Int) -> String { "\(turnID)#part\(index)" }

    static func turnID(ofPart rowID: String) -> String? {
        guard let mark = rowID.range(of: "#part", options: .backwards),
              !rowID[mark.upperBound...].isEmpty, rowID[mark.upperBound...].allSatisfy(\.isNumber) else { return nil }
        return String(rowID[..<mark.lowerBound])
    }

    static func split(_ turn: ConversationTurn) -> Split? {
        guard turn.work.count > partsAbove else { return nil }
        let bounds = ConversationWorkGrouping.runBounds(turn.work)
        guard bounds.count > partsAbove, !turn.foldsWork else { return nil }
        let chunks = stride(from: 0, to: bounds.count, by: runsPerPart).map { first in
            let last = min(first + runsPerPart, bounds.count) - 1
            return Array(turn.work[bounds[first].lowerBound..<bounds[last].upperBound])
        }
        return split(turn, into: chunks)
    }

    static func split(_ turn: ConversationTurn, into chunks: [[ConversationItem]]) -> Split {
        let parts = chunks.enumerated().map { index, work in
            if index == 0 { return head(of: turn, work: work) }
            let id = partID(turnID: turn.id, index: index)
            if index == chunks.count - 1 { return tail(of: turn, id: id, work: work) }
            return ConversationTurn(id: id, status: turn.status, timing: ConversationTurnTiming(), work: work)
        }
        let steps = chunks.dropLast().reduce(0) { total, work in
            total + work.count { ConversationWorkSummary.category(of: $0) != nil }
        }
        return Split(parts: parts, stepsBeforeTail: steps)
    }

    private static func head(of turn: ConversationTurn, work: [ConversationItem]) -> ConversationTurn {
        var head = turn
        head.work = work
        head.answers = []
        head.requests = []
        head.outcome = nil
        head.progress = .none
        head.hasMoreItems = false
        head.recordOrder = []
        if turn.status == .running { head.timing = ConversationTurnTiming() }
        head.actions.canFork = turn.answers.isEmpty && turn.actions.canFork
        head.actions.canRetry = false
        head.actions.planToImplement = nil
        head.actions.questionsToAnswer = []
        head.actions.answeredQuestions = nil
        return head
    }

    private static func tail(of turn: ConversationTurn, id: String, work: [ConversationItem]) -> ConversationTurn {
        ConversationTurn(
            id: id, status: turn.status, timing: turn.timing, work: work, answers: turn.answers,
            requests: turn.requests, outcome: turn.outcome, progress: turn.progress, hasMoreItems: turn.hasMoreItems,
            actions: turn.actions
        )
    }
}

@MainActor
final class ConversationTurnRowCache {
    private var splits: [String: (turn: ConversationTurn, split: ConversationTurnRows.Split?)] = [:]
    private var last: (presentation: ConversationPresentation, rows: ConversationTurnRows)?
    var splitsFolded: ((ConversationTurn) -> Bool)?
    var splitsOpened: ((ConversationTurn) -> Bool)?

    func forget(_ turnID: String) {
        splits[turnID] = nil
        last = nil
    }

    func rows(of presentation: ConversationPresentation) -> ConversationTurnRows {
        if let last, last.presentation.turns.sharesStorage(with: presentation.turns),
           last.presentation.harness == presentation.harness,
           last.presentation.earlier == presentation.earlier,
           last.presentation.pendingRequestIDs == presentation.pendingRequestIDs,
           last.presentation.tokenUsage == presentation.tokenUsage,
           last.presentation.limitCardEntryID == presentation.limitCardEntryID {
            return last.rows
        }
        var visited = 0
        let rows = ConversationTurnRows(turns: presentation) { turn in
            guard turn.work.count > ConversationTurnRows.partsAbove else { return nil }
            visited += 1
            if let cached = splits[turn.id], turn.isUnchanged(from: cached.turn) {
                return cached.split
            }
            var split = ConversationTurnRows.split(turn)
            if split == nil, splitsFolded?(turn) == true { split = ConversationTurnRows.splitFolded(turn) }
            if split == nil, splitsOpened?(turn) == true { split = ConversationTurnRows.splitOpened(turn) }
            if let previous = splits[turn.id]?.split { split?.keepUnchangedParts(from: previous) }
            splits[turn.id] = (turn, split)
            return split
        }
        if splits.count > visited {
            let activeIDs = Set(presentation.turns.compactMap {
                $0.work.count > ConversationTurnRows.partsAbove ? $0.id : nil
            })
            for id in splits.keys where !activeIDs.contains(id) { splits[id] = nil }
        }
        last = (presentation, rows)
        return rows
    }
}
