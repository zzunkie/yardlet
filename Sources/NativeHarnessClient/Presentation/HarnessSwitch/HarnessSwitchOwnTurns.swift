import Foundation

enum HarnessSwitchOwnTurns: Equatable {
    case all
    case none
    case since(Date)
    case codex(Set<String>)

    init(of session: SessionRecord, thread: CodexThreadState?) {
        guard let chain = session.sessionChain else {
            self = .all
            return
        }
        guard chain.pending == nil else {
            self = .none
            return
        }
        guard chain.spansHarnesses, let range = chain.entryInUse?.ranges.last else {
            self = .all
            return
        }
        guard HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline else {
            self = .since(range.startedAt)
            return
        }
        guard let thread, thread.id == session.providerSessionID else {
            self = .none
            return
        }
        self = .codex(Set(thread.turns.map(\.id)))
    }

    func contains(_ turn: ConversationTurn) -> Bool {
        switch self {
        case .all: true
        case .none: false
        case let .since(date): turn.timing.startedAt.map { $0 >= date } ?? false
        case let .codex(ids): ids.contains(turn.id)
        }
    }
}
