import Foundation

enum ConversationWorkGrouping {
    enum Run: Identifiable {
        case single(ConversationItem)
        case group([ConversationItem])
        case suggestions([ConversationItem])

        var id: String {
            switch self {
            case let .single(item): item.id
            case let .group(items): "group-" + (items.first?.id ?? "")
            case let .suggestions(items): "suggestions-" + (items.first?.id ?? "")
            }
        }
    }

    static func joinsRun(_ item: ConversationItem) -> Bool {
        if case .reasoning = item.kind { return true }
        if case let .tool(tool) = item.kind, tool.drawsView { return false }
        return ConversationWorkSummary.category(of: item) != nil
    }

    static func showsThought(_ item: ConversationItem) -> Bool {
        guard case let .reasoning(_, _, isStreaming) = item.kind else { return false }
        return isStreaming || ConversationLiveWork.thoughtText(of: item) != nil
    }

    static func runs(_ items: [ConversationItem]) -> [Run] {
        var runs: [Run] = []
        var pending: [ConversationItem] = []
        func flush() {
            let calls = pending.filter { ConversationWorkSummary.category(of: $0) != nil }
            if calls.count > 1 {
                runs.append(.group(pending.filter { ConversationWorkSummary.category(of: $0) != nil || showsThought($0) }))
            } else {
                runs += pending.map(Run.single)
            }
            pending = []
        }
        for item in items {
            if joinsRun(item) {
                pending.append(item)
            } else if case .taskSuggestion = item.kind {
                flush()
                if case let .suggestions(previous)? = runs.last {
                    runs[runs.count - 1] = .suggestions(previous + [item])
                } else {
                    runs.append(.suggestions([item]))
                }
            } else {
                flush()
                runs.append(.single(item))
            }
        }
        flush()
        return runs
    }

    static func runBounds(_ items: [ConversationItem]) -> [Range<Int>] {
        var bounds: [Range<Int>] = []
        var pendingStart: Int?
        var pendingCalls = 0
        var lastIsSuggestions = false
        func flush(at end: Int) {
            guard let start = pendingStart else { return }
            if pendingCalls > 1 {
                bounds.append(start..<end)
            } else {
                bounds += (start..<end).map { $0..<($0 + 1) }
            }
            pendingStart = nil
            pendingCalls = 0
            lastIsSuggestions = false
        }
        for (index, item) in items.enumerated() {
            if joinsRun(item) {
                if pendingStart == nil { pendingStart = index }
                if ConversationWorkSummary.category(of: item) != nil { pendingCalls += 1 }
            } else if case .taskSuggestion = item.kind {
                flush(at: index)
                if lastIsSuggestions, let last = bounds.last {
                    bounds[bounds.count - 1] = last.lowerBound..<(index + 1)
                } else {
                    bounds.append(index..<(index + 1))
                }
                lastIsSuggestions = true
            } else {
                flush(at: index)
                bounds.append(index..<(index + 1))
                lastIsSuggestions = false
            }
        }
        flush(at: items.count)
        return bounds
    }

    static func stretchesWhenFolded(_ turn: ConversationTurn, in part: ConversationFoldedPart? = nil,
                                    live: ConversationLiveWork?) -> [ConversationWorkStretch] {
        let stretches = part.map(turn.workStretches(in:)) ?? turn.workStretches
        guard let first = live?.items.first, var last = stretches.last,
              let start = last.work.lastIndex(where: { $0.id == first.id }) else { return stretches }
        let liveIDs = Set(last.work[start...].map(\.id))
        last.work = last.work[..<start]
        last.kept.removeAll { liveIDs.contains($0.id) }
        return stretches.dropLast() + [last]
    }
}
