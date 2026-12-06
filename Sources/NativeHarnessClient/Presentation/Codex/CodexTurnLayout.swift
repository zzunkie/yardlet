import Foundation

struct CodexTurnLayout: Equatable, Sendable {
    enum Section: Equatable, Sendable {
        case prompt
        case notice
        case work
    }

    let userItems: [CodexItemState]
    let noticeItems: [CodexItemState]
    let workItems: [CodexItemState]
    let hasUserMessage: Bool
    let hasAgentOutput: Bool

    init(turn: CodexTurnState) {
        var user: [CodexItemState] = []
        var notices: [CodexItemState] = []
        var work: [CodexItemState] = []
        for item in turn.items {
            switch Self.section(for: item.content) {
            case .prompt: user.append(item)
            case .notice: notices.append(item)
            case .work: work.append(item)
            }
        }
        userItems = user
        noticeItems = notices
        workItems = work
        hasUserMessage = turn.userInputDraft != nil
        hasAgentOutput = turn.items.contains { item in
            switch item.content {
            case let .agentMessage(message):
                return !message.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            case let .plan(text):
                return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            default:
                return false
            }
        }
    }

    static func section(for content: CodexItemContent) -> Section {
        switch content {
        case .userMessage: .prompt
        case .notice: .notice
        default: .work
        }
    }

    static func showsHeader(_ turn: CodexTurnState, showsTurnLabel: Bool, hasUserMessage: Bool, hasWorkDetails: Bool) -> Bool {
        showsTurnLabel || hasUserMessage || hasWorkDetails || turn.durationMilliseconds != nil || turn.startedAt != nil
    }

    static func editableTurnID(in thread: CodexThreadState) -> String? {
        guard thread.turns.lastIndex(where: { !$0.status.isTerminal }) == nil else { return nil }
        return thread.turns.last(where: \.hasNativeUserMessage)?.id
    }

    static func offeredPlan(for turn: CodexTurnState, in thread: CodexThreadState) -> String? {
        guard thread.turns.last?.id == turn.id else { return nil }
        return CodexPlanImplementation.offeredPlan(in: turn)
    }
}
