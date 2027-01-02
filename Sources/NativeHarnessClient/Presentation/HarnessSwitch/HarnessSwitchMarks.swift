import Foundation

struct HarnessSwitchMark: Equatable, Identifiable {
    let id: String
    let harness: HarnessKind
    let isReturn: Bool
    let startedAt: Date
    let handoff: String?
    var isReadOnDemand = false
    var hasHandoff: Bool?

    var title: String {
        isReturn ? L10n.format("%@ again from here", harness.displayName) : L10n.format("%@ from here", harness.displayName)
    }

    var comparedStart: Date {
        harness == .codex ? Date(timeIntervalSince1970: startedAt.timeIntervalSince1970.rounded(.down)) : startedAt
    }

    var link: String {
        isReturn && (hasHandoff ?? (handoff?.isEmpty != true)) ? L10n.string("Only what happened since") : L10n.string("View handoff")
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
        case notOnHost(String)
        case fullAccess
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
        case let .notOnHost(host)?: L10n.format("Not on %@", host)
        case .fullAccess?: L10n.string("Full access needed")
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
    static func readOnly(_ turns: [ConversationTurn]) -> [ConversationTurn] {
        let none = ConversationTurnActions()
        guard turns.contains(where: { $0.actions != none }) else { return turns }
        return turns.map { turn in
            var turn = turn
            if turn.actions != none { turn.actions = none }
            return turn
        }
    }

    static func mergedTurns(_ others: [ConversationTurn], into codex: [ConversationTurn],
                            hasEarlier: Bool = false, codexStarts: [Date] = []) -> [ConversationTurn] {
        let others = readOnly(others)
        guard !others.isEmpty, !codex.isEmpty else { return codex.isEmpty ? others : codex }
        var codexTimes = codex.map { $0.timing.startedAt.map { codexTime($0, startingAt: codexStarts) } ?? .distantFuture }
        for index in codex.indices.dropLast().reversed() where codex[index].timing.startedAt == nil {
            codexTimes[index] = codexTimes[index + 1]
        }
        var merged: [ConversationTurn] = [], next = 0, time = Date.distantPast
        merged.reserveCapacity(others.count + codex.count)
        for turn in others {
            time = turn.timing.startedAt ?? time
            if hasEarlier, time < codexTimes[0] { continue }
            while next < codex.count, codexTimes[next] < time {
                merged.append(codex[next])
                next += 1
            }
            merged.append(turn)
        }
        return merged + codex[next...]
    }

    static func turns(of others: ChainedConversationTurns, beside codex: CodexConversationProjection.TurnInputs,
                      hasEarlier: Bool, reading: ([String]) -> Range<Int>) -> [ConversationTurn] {
        var requests = TranscriptRequestIndex()
        let said = TranscriptConversationProjection.turnInputs(others.turns, harness: others.harness, status: .ready,
                                                               latestTurnIsComplete: true, requests: &requests)
        func outline(_ id: String, _ startedAt: Date?) -> ConversationTurn {
            ConversationTurn(id: id, status: .unknown(nil), timing: ConversationTurnTiming(startedAt: startedAt))
        }
        let all = mergedTurns(said.turns.map { outline($0.id.uuidString, $0.entries.first?.recordedAt) },
                              into: codex.turns.map { outline($0.id, $0.startedAt) }, hasEarlier: hasEarlier,
                              codexStarts: others.codexStarts)
        let read = reading(all.map(\.id)).clamped(to: all.indices)
        let codexPlaces = Dictionary(codex.turns.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
        let saidPlaces = Dictionary(said.turns.enumerated().map { ($1.id.uuidString, $0) }, uniquingKeysWith: { first, _ in first })
        return all.enumerated().map { index, turn in
            guard read.contains(index) else { return turn }
            if let place = codexPlaces[turn.id] { return CodexConversationProjection.turn(codex.input(at: place)) }
            guard let place = saidPlaces[turn.id] else { return turn }
            return readOnly([TranscriptConversationProjection.turn(said.input(at: place))])[0]
        }
    }
}

extension ConversationPresentation {
    @MainActor mutating func join(_ others: ChainedConversationTurns?, by cache: ConversationProjectionCache) {
        guard let others else { return }
        let earlier = cache.transcript(others.turns, harness: others.harness, status: .ready, latestTurnIsComplete: true)
        let ownLast = turns.last?.id
        turns = ChainedConversation.mergedTurns(cache.readOnly(earlier.turns), into: turns, hasEarlier: self.earlier != .none,
                                                 codexStarts: others.codexStarts)
        if turns.last?.id != ownLast { limitCardEntryID = nil }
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
                                  codex: CodexTaskState? = nil) -> ChainedConversationTurns? {
        guard let ranges = ChainedConversation.codexRanges(in: chain, thread: codex?.thread?.id),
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

extension ConversationPresentation {
    func isDrawn(for harness: HarnessKind) -> Bool { self.harness == harness }
}
