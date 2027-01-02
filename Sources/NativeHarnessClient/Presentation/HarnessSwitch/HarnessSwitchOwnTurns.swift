import Foundation

enum HarnessSwitchOwnTurns: Equatable {
    case all
    case none
    case latest(TaskHandoffRange, inWholeSeconds: Bool, forksEarlier: Bool)

    init(chain: TaskSessionChain?, harness: HarnessKind, providerSessionID: String?, thread: CodexThreadState?) {
        guard let chain else {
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
        guard HarnessPresentationPolicy(harness: harness).usesCodexTimeline else {
            self = .latest(range, inWholeSeconds: false, forksEarlier: false)
            return
        }
        let showsThread = thread?.turns.isEmpty == false
        self = showsThread && thread?.id != providerSessionID
            ? .none : .latest(range, inWholeSeconds: true, forksEarlier: showsThread)
    }

    func allowsChange(of turn: ConversationTurn) -> Bool {
        switch self {
        case .all: true
        case .none: false
        case let .latest(range, inWholeSeconds, _): range.allowsChange(ofTurnAt: turn.timing.startedAt, inWholeSeconds: inWholeSeconds)
        }
    }

    func allowsFork(of turn: ConversationTurn) -> Bool {
        if case .latest(_, _, forksEarlier: true) = self { return true }
        return allowsChange(of: turn)
    }

    func limiting(_ turns: [ConversationTurn]) -> [ConversationTurn] {
        guard self != .all else { return turns }
        var limited = turns
        for (index, turn) in turns.enumerated() {
            if turn.actions.offersChange, !allowsChange(of: turn) { limited[index].actions.dropChanges() }
            if turn.actions.canFork, !allowsFork(of: turn) { limited[index].actions.canFork = false }
        }
        return limited
    }
}

private extension ConversationTurnActions {
    var offersChange: Bool { canEdit || canRetry || editLatest != nil || restoreFiles != nil }

    mutating func dropChanges() {
        canEdit = false
        canRetry = false
        editLatest = nil
        restoreFiles = nil
    }
}

extension ConversationPresentation {
    mutating func keepChanges(to own: HarnessSwitchOwnTurns, by cache: ConversationProjectionCache) {
        guard own != .all else { return }
        turns = cache.limiting(turns, to: own)
    }
}
