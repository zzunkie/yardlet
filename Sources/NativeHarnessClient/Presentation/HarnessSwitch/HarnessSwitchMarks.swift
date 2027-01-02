import Foundation

struct HarnessSwitchMark: Equatable, Identifiable {
    let id: String
    let harness: HarnessKind
    let isReturn: Bool
    let startedAt: Date
    let handoff: String?

    var title: String {
        isReturn ? L10n.format("%@ again from here", harness.displayName) : L10n.format("%@ from here", harness.displayName)
    }

    var comparedStart: Date {
        harness == .codex ? Date(timeIntervalSince1970: startedAt.timeIntervalSince1970.rounded(.down)) : startedAt
    }

    var link: String {
        isReturn && handoff?.isEmpty != true ? L10n.string("Only what happened since") : L10n.string("View handoff")
    }

    static func marks(in chain: TaskSessionChain?) -> [HarnessSwitchMark] {
        guard let chain, chain.spansHarnesses || chain.pending != nil else { return [] }
        let unsent = chain.pending?.phase == .prepared ? chain.pending?.targetEntryID : nil
        let all = chain.entries.flatMap { entry in
            entry.ranges.enumerated().compactMap { index, range -> HarnessSwitchMark? in
                if entry.id == unsent, index == entry.ranges.count - 1 { return nil }
                return HarnessSwitchMark(id: "\(entry.id.uuidString)-\(index)", harness: entry.harness, isReturn: index > 0,
                                         startedAt: range.startedAt, handoff: range.handoff)
            }
        }.sorted { $0.startedAt < $1.startedAt }
        return Array(all.dropFirst())
    }

    private struct PlacementKey: Equatable {
        let marks: [HarnessSwitchMark]
        let turns: TurnTimes
    }

    @MainActor private static var placed = RecentResults<PlacementKey, [String: HarnessSwitchMark]>()

    @MainActor static func placements(_ marks: [HarnessSwitchMark], in turns: [ConversationTurn],
                                      codexTurnIDs: (() -> Set<String>)?) -> [String: HarnessSwitchMark] {
        guard !marks.isEmpty else { return [:] }
        let codex = codexTurnIDs?() ?? []
        let key = PlacementKey(marks: marks, turns: TurnTimes(turns, codex: codex))
        return placed.value(for: key) {
            placements(marks, turns: turns.map { ($0.id, $0.timing.startedAt, codex.contains($0.id)) })
        }
    }

    static func placements(_ marks: [HarnessSwitchMark],
                           turns: [(id: String, startedAt: Date?, isCodex: Bool)]) -> [String: HarnessSwitchMark] {
        guard !marks.isEmpty else { return [:] }
        var placed: [String: HarnessSwitchMark] = [:]
        var next = marks.startIndex
        for turn in turns {
            guard let started = turn.startedAt else { continue }
            var found: HarnessSwitchMark?
            while next < marks.endIndex, (turn.isCodex ? marks[next].comparedStart : marks[next].startedAt) <= started {
                found = marks[next]
                next += 1
            }
            if let found { placed[turn.id] = found }
            if next == marks.endIndex { break }
        }
        return placed
    }
}

struct HarnessSwitchChoice: Equatable, Identifiable {
    enum Blocker: Equatable {
        case signIn
        case limit
    }

    var id: HarnessKind { harness }
    let harness: HarnessKind
    let limits: [ModelPickerLayout.Limit]
    var blocker: Blocker?
    var isNow = false

    var note: String? {
        switch blocker {
        case .signIn?: L10n.string("Sign in needed")
        case .limit?: L10n.string("Limit reached")
        case nil: nil
        }
    }

    static func make(harness: HarnessKind, metrics: [AccountUsageMetric], needsLogin: Bool, isNow: Bool,
                     isCurrent: Bool) -> HarnessSwitchChoice {
        let limits = ModelPickerLayout.limits(metrics)
        var choice = HarnessSwitchChoice(harness: harness, limits: limits, isNow: isNow)
        guard !isCurrent, !isNow else { return choice }
        if needsLogin {
            choice.blocker = .signIn
        } else if limits.contains(where: { $0.remaining.percent == 0 && !$0.remaining.isUnderOnePercent }) {
            choice.blocker = .limit
        }
        return choice
    }
}

extension [HarnessSwitchChoice] {
    func blocks(_ harness: HarnessKind) -> Bool { first { $0.harness == harness }?.blocker != nil }
}

extension ChainedConversation {
    private struct MergeKey: Equatable {
        let others: TurnTimes
        let codex: TurnTimes
        let codexStarts: [Date]
    }

    private struct MergeOrder {
        let steps: [(isOther: Bool, index: Int)]
    }

    @MainActor private static var merges = RecentResults<MergeKey, MergeOrder>()

    @MainActor static func mergedTurns(_ others: [ConversationTurn], into codex: [ConversationTurn],
                                       codexStarts: [Date]) -> [ConversationTurn] {
        guard !others.isEmpty else { return codex }
        let key = MergeKey(others: TurnTimes(others), codex: TurnTimes(codex), codexStarts: codexStarts)
        let order = merges.value(for: key) {
            let all = others.indices.map { (isOther: true, index: $0, at: others[$0].timing.startedAt) }
                + codex.indices.map { index in
                    (isOther: false, index: index,
                     at: codex[index].timing.startedAt.map { codexTime($0, startingAt: codexStarts) })
                }
            return MergeOrder(steps: all.enumerated().sorted { lhs, rhs in
                let left = lhs.element.at ?? .distantFuture, right = rhs.element.at ?? .distantFuture
                return (left, lhs.offset) < (right, rhs.offset)
            }.map { (isOther: $0.element.isOther, index: $0.element.index) })
        }
        return order.steps.map { $0.isOther ? others[$0.index] : codex[$0.index] }
    }
}

struct ChainedConversationTurns {
    let turns: TranscriptTurns
    let harness: HarnessKind
    var codexStarts: [Date] = []

    private struct Key: Equatable {
        let entries: Int
        let times: Int
        let last: TranscriptEntry?
        let ranges: [TaskHandoffRange]
        let thread: String?
        let turns: Int
        let turnIDs: Int
    }

    private struct Found {
        let value: ChainedConversationTurns?
    }

    @MainActor private static var found = RecentResults<Key, Found>()

    @MainActor static func others(of transcript: TranscriptTurns, chain: TaskSessionChain?,
                                  codex: CodexTaskState?) -> ChainedConversationTurns? {
        guard let ranges = ChainedConversation.codexRanges(in: chain),
              let harness = ChainedConversation.otherHarness(in: chain) else { return nil }
        let entries = transcript.entries
        let thread = codex?.thread
        var times = Hasher(), turnIDs = Hasher()
        for entry in entries {
            times.combine(entry.id)
            times.combine(entry.createdAt)
        }
        for turn in thread?.turns ?? [] { turnIDs.combine(turn.id) }
        let key = Key(entries: entries.count, times: times.finalize(), last: entries.last, ranges: ranges,
                      thread: thread?.id, turns: thread?.turns.count ?? 0, turnIDs: turnIDs.finalize())
        return found.value(for: key) {
            let codexIDs = codex.map { Set(CodexTranscriptSnapshotProjection.entries(from: $0).map(\.id)) } ?? []
            let others = ChainedConversation.otherHarnessEntries(entries, codexRanges: ranges, codexIDs: codexIDs)
            return Found(value: others.isEmpty ? nil : ChainedConversationTurns(
                turns: TranscriptTurns(others), harness: harness, codexStarts: ranges.map(\.startedAt)))
        }.value
    }
}
