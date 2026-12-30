import Foundation

struct CodexPersistedTimeline {
    static let limit = 500

    private struct SavedTurn {
        let interrupted: Bool
        let items: [CodexItemState]
        let sources: [CodexItemState]
        let cards: [CodexPersistedTimelineItem]
    }

    private var savedTurns: [String: SavedTurn] = [:]
    private var lastItems: [CodexPersistedTimelineItem] = []
    private var lastTurnIDs: [String] = []
    private var lastWindow: [String: ArraySlice<CodexPersistedTimelineItem>]? = [:]

    enum Change: Int, Comparable {
        case none
        case content
        case cards

        static func < (lhs: Change, rhs: Change) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private(set) var lastChange = Change.none

    func isLastWindow(_ items: [CodexPersistedTimelineItem]) -> Bool {
        Self.sameStorage(items, lastItems)
    }

    mutating func items(from state: CodexTaskState) -> [CodexPersistedTimelineItem] {
        guard let turns = state.thread?.turns else {
            lastChange = lastItems.isEmpty ? .none : .cards
            savedTurns.removeAll()
            lastItems = []
            lastTurnIDs = []
            lastWindow = [:]
            return []
        }
        var newestFirst: [ArraySlice<CodexPersistedTimelineItem>] = []
        var count = 0
        var visited: [String: SavedTurn] = [:]
        var turnIDs: [String] = []
        var window: [String: ArraySlice<CodexPersistedTimelineItem>]? = [:]
        var change = Change.none
        for turnIndex in turns.indices.reversed() {
            guard count < Self.limit else { break }
            let saved = savedTurn(turns[turnIndex])
            let turnID = turns[turnIndex].id
            if visited.updateValue(saved, forKey: turnID) != nil { window = nil }
            turnIDs.append(turnID)
            let cards = saved.cards.suffix(Self.limit - count)
            newestFirst.append(cards)
            count += cards.count
            if !cards.isEmpty { window?[turnID] = cards }
            change = max(change, Self.change(from: lastWindow?[turnID] ?? [], to: cards))
        }
        savedTurns = visited
        if window == nil || lastWindow == nil || turnIDs != lastTurnIDs { change = .cards }
        lastChange = change
        lastWindow = window
        guard change != .none else { return lastItems }
        var items: [CodexPersistedTimelineItem] = []
        items.reserveCapacity(count)
        for cards in newestFirst.reversed() { items.append(contentsOf: cards) }
        lastItems = items
        lastTurnIDs = turnIDs
        return items
    }

    private static func change(
        from before: ArraySlice<CodexPersistedTimelineItem>,
        to now: ArraySlice<CodexPersistedTimelineItem>
    ) -> Change {
        if before == now { return .none }
        guard before.count == now.count, zip(before, now).allSatisfy({
            $0.id == $1.id && $0.lifecycleRawValue == $1.lifecycleRawValue
        }) else { return .cards }
        return .content
    }

    private func savedTurn(_ turn: CodexTurnState) -> SavedTurn {
        let interrupted = turn.status == .interrupted || turn.status == .failed
        let previous = savedTurns[turn.id]
        if let previous, previous.interrupted == interrupted, previous.items == turn.items {
            return SavedTurn(interrupted: interrupted, items: turn.items, sources: previous.sources, cards: previous.cards)
        }
        var reusable: [String: Int] = [:]
        for index in (previous?.sources ?? []).indices.reversed() { reusable[previous!.sources[index].id] = index }
        var sources: [CodexItemState] = []
        var cards: [CodexPersistedTimelineItem] = []
        for index in turn.items.indices where Self.isKept(turn.items[index].content, interrupted: interrupted) {
            let item = turn.items[index]
            if let previous, let kept = reusable[item.id], previous.sources[kept] == item {
                cards.append(previous.cards[kept])
            } else {
                cards.append(CodexPersistedTimelineItem(turnID: turn.id, item: item))
            }
            sources.append(item)
        }
        return SavedTurn(interrupted: interrupted, items: turn.items, sources: sources, cards: cards)
    }

    private static func isKept(_ content: CodexItemContent, interrupted: Bool) -> Bool {
        if content.shouldPersistAcrossResume { return true }
        if interrupted, case let .agentMessage(message) = content, !message.text.isEmpty { return true }
        return false
    }

    mutating func supplementEntries(
        for state: CodexTaskState,
        saved: [CodexPersistedTimelineItem]
    ) -> [CodexItemPageEntry] {
        updateSupplements(for: state, saved: saved)
        guard let results = supplements?.results else { return [] }
        var next: [String: (card: Int, entries: ArraySlice<(card: Int, entry: CodexItemPageEntry)>)] = [:]
        var entries: [CodexItemPageEntry] = []
        for card in saved {
            guard let result = results[card.turnID] else { continue }
            var turn = next[card.turnID] ?? (result.dropped, result.entries)
            if let entry = turn.entries.first, entry.card == turn.card {
                entries.append(entry.entry)
                turn.entries.removeFirst()
            }
            turn.card += 1
            next[card.turnID] = turn
        }
        return entries
    }

    mutating func merge(_ saved: [CodexPersistedTimelineItem], into state: inout CodexTaskState) {
        updateSupplements(for: state, saved: saved)
        guard supplements != nil, state.thread != nil else { return }
        let reducer = CodexTaskReducer()
        for (turnID, result) in supplements!.results where !result.entries.isEmpty {
            guard let index = state.thread!.turns.indices.first(where: { state.thread!.turns[$0].id == turnID }) else {
                continue
            }
            if let merged = result.merged {
                state.thread!.turns[index].items = merged
                state.thread!.turns[index].itemsNextCursor = nil
            } else {
                reducer.mergeItemPage(
                    CodexItemPage(entries: result.entries.map(\.entry), nextCursor: nil, backwardsCursor: nil),
                    into: &state)
                supplements!.results[turnID]!.merged = state.thread!.turns[index].items
            }
        }
    }

    private mutating func updateSupplements(for state: CodexTaskState, saved: [CodexPersistedTimelineItem]) {
        guard !saved.isEmpty, let turns = state.thread?.turns, !turns.isEmpty else {
            supplements = nil
            return
        }
        if supplements.map({ !Self.sameStorage($0.saved, saved) }) ?? true {
            let window = isLastWindow(saved) ? lastWindow : nil
            supplements = Supplements(
                saved: saved, cardsByTurnID: window ?? Self.cardsByTurnID(saved), keeping: supplements)
        }
        var indicesByTurnID: [String: [Int]] = [:]
        for index in turns.indices where supplements!.cardsByTurnID[turns[index].id] != nil {
            indicesByTurnID[turns[index].id, default: []].append(index)
        }
        var results: [String: Supplements.TurnResult] = [:]
        for (turnID, indices) in indicesByTurnID {
            let itemsByIndex = indices.map { turns[$0].items }
            let firstStatus = turns[indices[0]].status
            let result: Supplements.TurnResult
            if var previous = supplements!.results[turnID],
               previous.firstStatus == firstStatus, previous.items == itemsByIndex {
                previous.items = itemsByIndex
                result = previous
            } else {
                result = Supplements.TurnResult(
                    items: itemsByIndex,
                    firstStatus: firstStatus,
                    entries: Self.supplement(
                        supplements!.cardsByTurnID[turnID] ?? [],
                        turns: indices.map { turns[$0] }
                    )[...]
                )
            }
            results[turnID] = result
        }
        supplements!.results = results
    }

    private var supplements: Supplements?

    private static func sameStorage<T>(_ first: [T], _ second: [T]) -> Bool {
        first.withUnsafeBufferPointer { first in second.withUnsafeBufferPointer { $0.baseAddress == first.baseAddress } }
            && first.count == second.count
    }

    private static func cardsByTurnID(
        _ saved: [CodexPersistedTimelineItem]
    ) -> [String: ArraySlice<CodexPersistedTimelineItem>] {
        var cards: [String: [CodexPersistedTimelineItem]] = [:]
        for card in saved { cards[card.turnID, default: []].append(card) }
        return cards.mapValues { $0[...] }
    }

    private struct Supplements {
        struct TurnResult {
            var items: [[CodexItemState]]
            let firstStatus: CodexTurnStatus
            var entries: ArraySlice<(card: Int, entry: CodexItemPageEntry)>
            var dropped = 0
            var merged: [CodexItemState]?

            mutating func dropOldest(_ count: Int) -> Bool {
                dropped += count
                let leaving = entries.prefix(while: { $0.card < dropped })
                let staying = entries.dropFirst(leaving.count)
                if merged != nil {
                    for (_, entry) in leaving {
                        let id = entry.item.id
                        guard !staying.contains(where: { $0.entry.item.id == id }),
                              let index = items[0].firstIndex(where: { $0.id == id }) else { return false }
                        merged![index] = items[0][index]
                    }
                }
                entries = staying
                return true
            }
        }

        let saved: [CodexPersistedTimelineItem]
        let cardsByTurnID: [String: ArraySlice<CodexPersistedTimelineItem>]
        var results: [String: TurnResult] = [:]

        init(
            saved: [CodexPersistedTimelineItem],
            cardsByTurnID: [String: ArraySlice<CodexPersistedTimelineItem>],
            keeping previous: Supplements? = nil
        ) {
            self.saved = saved
            self.cardsByTurnID = cardsByTurnID
            guard let previous else { return }
            for (turnID, result) in previous.results {
                guard let before = previous.cardsByTurnID[turnID], let now = cardsByTurnID[turnID],
                      now.count <= before.count, before.suffix(now.count) == now else { continue }
                var kept = result
                if kept.dropOldest(before.count - now.count) { results[turnID] = kept }
            }
        }
    }

    private static func supplement(
        _ cards: ArraySlice<CodexPersistedTimelineItem>,
        turns: [CodexTurnState]
    ) -> [(card: Int, entry: CodexItemPageEntry)] {
        var live: [String: CodexItemLifecycle] = [:]
        for turn in turns {
            for index in turn.items.indices {
                let id = turn.items[index].id
                let lifecycle = turn.items[index].lifecycle
                live[id] = max(live[id] ?? lifecycle, lifecycle)
            }
        }
        var entries: [(card: Int, entry: CodexItemPageEntry)] = []
        for (index, card) in cards.enumerated() {
            let itemID = card.raw["id"]?.stringValue ?? card.id
            let lifecycle = CodexItemLifecycle(rawValue: card.lifecycleRawValue) ?? .historical
            if let current = live[itemID], current >= lifecycle { continue }
            let entry = card.pageEntry
            if case .agentMessage = entry.item.content {
                guard turns[0].status == .interrupted,
                      !turns[0].items.contains(where: { $0.id == entry.item.id }) else { continue }
            }
            entries.append((index, entry))
        }
        return entries
    }
}
