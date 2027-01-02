import Foundation

protocol ConversationTurnInputs {
    associatedtype ID: Hashable
    associatedtype Shared: Equatable
    associatedtype Input

    var count: Int { get }
    var shared: Shared { get }
    func id(at index: Int) -> ID
    func input(at index: Int) -> Input
    func keeps(_ previous: Input, at index: Int) -> Bool
}

final class ConversationProjectionCache {
    struct Counts: Equatable, Sendable {
        var reused = 0
        var projected = 0
    }

    private(set) var counts = Counts()

    private struct Kept<ID: Hashable, Shared, Input> {
        var ids: [ID] = []
        var shared: Shared?
        var inputs: [Input] = []
        var turns: [ConversationTurn] = []
    }

    private final class KeptBox<ID: Hashable, Shared, Input> {
        var kept: Kept<ID, Shared, Input>

        init(_ kept: Kept<ID, Shared, Input>) {
            self.kept = kept
        }
    }

    private var kept: AnyObject?
    private var lastReadOnly: (turns: [ConversationTurn], readOnly: [ConversationTurn])?
    private var lastLimited: (turns: [ConversationTurn], own: HarnessSwitchOwnTurns, limited: [ConversationTurn])?
    let codexItems = CodexItemMemo()
    let transcriptItems = TranscriptItemMemo()
    var lastCodex: (state: CodexTaskState, workspaceURL: URL, historySelection: CodexHistorySearchSelection?,
                    connectorLabels: Int, presentation: ConversationPresentation)?
    var transcriptRequests = TranscriptRequestIndex()
    var lastTranscript: (transcript: TranscriptTurns, harness: HarnessKind, status: SessionStatus,
                         latestTurnIsComplete: Bool, latestTurnWasCutOff: Bool, connectorLabels: Int,
                         presentation: ConversationPresentation)?

    init() {}

    func keptWhole(_ presentation: ConversationPresentation) -> ConversationPresentation {
        counts.reused += presentation.turns.count
        return presentation
    }

    func readOnly(_ turns: [ConversationTurn]) -> [ConversationTurn] {
        if let lastReadOnly, lastReadOnly.turns.sharesStorage(with: turns) { return lastReadOnly.readOnly }
        let readOnly = ChainedConversation.readOnly(turns)
        lastReadOnly = (turns, readOnly)
        return readOnly
    }

    func limiting(_ turns: [ConversationTurn], to own: HarnessSwitchOwnTurns) -> [ConversationTurn] {
        if let lastLimited, lastLimited.own == own, lastLimited.turns.sharesStorage(with: turns) { return lastLimited.limited }
        let limited = own.limiting(turns)
        lastLimited = (turns, own, limited)
        return limited
    }

    func turns<Inputs: ConversationTurnInputs>(
        of source: Inputs,
        project: (Inputs.Input) -> ConversationTurn,
        forgotten: ([Inputs.ID]) -> Void = { _ in }
    ) -> [ConversationTurn] {
        var kept = Kept<Inputs.ID, Inputs.Shared, Inputs.Input>()
        if let box = self.kept as? KeptBox<Inputs.ID, Inputs.Shared, Inputs.Input> { swap(&kept, &box.kept) }
        let shared = source.shared
        let keepsAny = kept.shared == shared
        var reused = 0
        defer {
            counts.reused += reused
            counts.projected += source.count - reused
        }
        var index = 0
        while index < min(source.count, kept.ids.count), kept.ids[index] == source.id(at: index) {
            if keepsAny, source.keeps(kept.inputs[index], at: index) {
                reused += 1
            } else {
                kept.inputs[index] = source.input(at: index)
                kept.turns[index] = project(kept.inputs[index])
            }
            index += 1
        }
        if index < kept.ids.count || index < source.count {
            let rest = kept.ids.indices.suffix(from: index)
            var positions: [Inputs.ID: Int]?
            var offset = 0
            var matched = Array(repeating: false, count: rest.count)
            var ids: [Inputs.ID] = [], inputs: [Inputs.Input] = [], turns: [ConversationTurn] = []
            for current in index..<source.count {
                let id = source.id(at: current)
                var at = current + offset
                if !rest.contains(at) || kept.ids[at] != id {
                    positions = positions ?? Dictionary(rest.map { (kept.ids[$0], $0) }, uniquingKeysWith: { first, _ in first })
                    at = positions?[id] ?? -1
                    if at >= 0 { offset = at - current }
                }
                ids.append(id)
                if at >= 0 {
                    matched[at - index] = true
                    if keepsAny, source.keeps(kept.inputs[at], at: current) {
                        reused += 1
                        inputs.append(kept.inputs[at])
                        turns.append(kept.turns[at])
                        continue
                    }
                }
                let input = source.input(at: current)
                inputs.append(input)
                turns.append(project(input))
            }
            if matched.contains(false) {
                forgotten(rest.filter { !matched[$0 - index] }.map { kept.ids[$0] })
            }
            kept.ids.replaceSubrange(rest, with: ids)
            kept.inputs.replaceSubrange(rest, with: inputs)
            kept.turns.replaceSubrange(rest, with: turns)
        }
        kept.shared = shared
        if let box = self.kept as? KeptBox<Inputs.ID, Inputs.Shared, Inputs.Input> {
            box.kept = kept
        } else {
            self.kept = KeptBox(kept)
        }
        return kept.turns
    }
}
