import Foundation

enum TurnCompletionAnnouncement {
    static func answersPerson(_ turns: some BidirectionalCollection<ConversationTurn>) -> Bool {
        for turn in turns.reversed() {
            switch opener(of: turn) {
            case .person: return true
            case .other: return false
            case .backgroundNotice: continue
            }
        }
        return true
    }

    static func leavesBackgroundAgentRunning(_ transcript: [TranscriptEntry]) -> Bool {
        guard let start = transcript.lastIndex(where: \.opensTurn) else { return false }
        return BackgroundTasksProjection(entries: Array(transcript[start...]), includesTasks: false).isShown
    }

    private enum Opener {
        case person
        case other
        case backgroundNotice
    }

    private static func opener(of turn: ConversationTurn) -> Opener {
        if (turn.prompt + turn.work).contains(where: isPersonsMessage) { return .person }
        if turn.prompt.contains(where: { $0.backgroundTaskNotice != nil }) { return .backgroundNotice }
        return .other
    }

    private static func isPersonsMessage(_ item: ConversationItem) -> Bool {
        switch item.kind {
        case .userMessage: item.taskMessage == nil && item.backgroundTaskNotice == nil
        case .shellCommand: true
        default: false
        }
    }
}
