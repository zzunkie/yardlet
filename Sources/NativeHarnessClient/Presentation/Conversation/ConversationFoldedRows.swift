import Foundation

struct ConversationFoldedPart: Equatable, Sendable {
    var answered: Int
    var isAnswered: Bool
    var opensWork: Bool

    init(whole turn: ConversationTurn) {
        answered = turn.finishedAnswerIndex
        isAnswered = answered >= 0
        opensWork = turn.opensFoldedWork
    }

    func inside(_ range: Range<Int>) -> Self {
        var part = self
        part.answered = min(max(answered - range.lowerBound, -1), range.count)
        return part
    }
}

extension ConversationTurnRows {
    static let messagesPerPart = 4
    static let messagesAbove = 12

    static func splitFolded(_ turn: ConversationTurn) -> Split? {
        guard turn.work.count > messagesAbove, turn.foldsWork else { return nil }
        let messages = turn.work.indices.filter { startsStretch(turn.work[$0]) }
        guard messages.count > messagesAbove else { return nil }
        let starts = [0] + stride(from: messagesPerPart, to: messages.count, by: messagesPerPart).map { messages[$0] }
        let ranges = zip(starts, starts.dropFirst() + [turn.work.count]).map { $0..<$1 }
        let whole = ConversationFoldedPart(whole: turn)
        var rows = split(turn, into: ranges.map { Array(turn.work[$0]) })
        rows.folded = ranges.map(whole.inside)
        return rows
    }

    private static func startsStretch(_ item: ConversationItem) -> Bool {
        !item.isReadByQuestionCard
            && (item.isPersonMessage || item.taskMessage != nil || ConversationTurnLayout.isAnswer(item))
    }
}
