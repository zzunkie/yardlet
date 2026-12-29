import Foundation

public struct RemoteConversationReach: Equatable, Sendable {
    public var limits: RemoteConversationWindow.Limits
    public var starts: Set<String>
    public var olderThan: String?

    public init(limits: RemoteConversationWindow.Limits = .init(), starts: Set<String> = [], olderThan: String? = nil) {
        self.limits = limits
        self.starts = starts
        self.olderThan = olderThan
    }

    public var turnIDs: Set<String> { olderThan.map { starts.union([$0]) } ?? starts }

    public func isHeld(by conversation: RemoteConversation, gone: Set<String> = []) -> Bool {
        guard conversation.leavesOutOlder else { return true }
        let turns = conversation.turns
        guard turnIDs.subtracting(gone).isSubset(of: Set(turns.map(\.id))),
              holdsPage(before: turns.endIndex, in: turns) else { return false }
        guard let olderThan, let end = turns.firstIndex(where: { $0.id == olderThan }) else { return true }
        return holdsPage(before: end, in: turns)
    }

    private func holdsPage(before end: Int, in turns: [RemoteTurn]) -> Bool {
        var fill = RemotePageFill(limits: limits)
        for turn in turns[..<end].reversed() where !fill.takes(turn) { return true }
        return !fill.hasRoom
    }
}

public struct RemotePageFill: Sendable {
    private let limits: RemoteConversationWindow.Limits
    private var turns = 0
    private var items = 0
    private var bytes = 0

    public init(limits: RemoteConversationWindow.Limits) {
        self.limits = limits
    }

    public var hasRoom: Bool { turns == 0 || turns < limits.maxTurns }

    public mutating func takes(_ turn: RemoteTurn) -> Bool {
        guard hasRoom else { return false }
        let fitted = RemoteConversationWindow.fitted(turn.items, maxBytes: limits.maxTurnBytes)
        let size = fitted.reduce(0) { $0 + RemoteConversationWindow.estimatedBytes($1) }
        if turns > 0, items + fitted.count > limits.maxItems || bytes + size > limits.maxBytes { return false }
        turns += 1
        items += fitted.count
        bytes += size
        return true
    }
}

public struct RemoteConversationWindow: Sendable {
    public struct Limits: Equatable, Sendable {
        public var maxTurns: Int
        public var maxItems: Int
        public var maxBytes: Int
        public var maxChanges: Int
        public var maxTurnBytes: Int

        public init(maxTurns: Int = 10, maxItems: Int = 120, maxBytes: Int = 384 * 1024, maxChanges: Int = 240,
                    maxTurnBytes: Int = 2 * 1024 * 1024) {
            self.maxTurns = maxTurns
            self.maxItems = maxItems
            self.maxBytes = maxBytes
            self.maxChanges = maxChanges
            self.maxTurnBytes = maxTurnBytes
        }
    }

    public struct Page: Equatable, Sendable {
        public var items: [RemoteItem]
        public var cursor: String?
        public var hasOlder: Bool
    }

    public enum Update: Equatable, Sendable {
        case unchanged
        case changes([RemoteChange])
        case reset(Page)
    }

    public enum OlderResult: Equatable, Sendable {
        case page(Page)
        case needsProvider
        case invalidCursor
    }

    public let limits: Limits
    public private(set) var startTurnID: String?
    public private(set) var sent: [RemoteItem] = []

    public init(limits: Limits = Limits()) {
        self.limits = limits
    }

    public static func cursor(for turnID: String) -> String { "t:" + turnID }

    public mutating func open(_ conversation: RemoteConversation) -> Page {
        let start = pageStart(in: conversation.turns, before: conversation.turns.endIndex)
        startTurnID = conversation.turns.indices.contains(start) ? conversation.turns[start].id : nil
        sent = items(of: conversation.turns[start...])
        return page(sent, start: start, conversation: conversation)
    }

    public mutating func older(_ cursor: String, in conversation: RemoteConversation) -> OlderResult {
        guard let startTurnID, cursor == Self.cursor(for: startTurnID),
              let current = conversation.turns.firstIndex(where: { $0.id == startTurnID }) else {
            return .invalidCursor
        }
        guard current > 0 else {
            if conversation.leavesOutOlder { return .invalidCursor }
            if conversation.hasEarlier { return .needsProvider }
            return .page(Page(items: [], cursor: nil, hasOlder: false))
        }
        let start = pageStart(in: conversation.turns, before: current)
        let items = items(of: conversation.turns[start..<current])
        self.startTurnID = conversation.turns[start].id
        sent = items + sent
        return .page(page(items, start: start, conversation: conversation))
    }

    public mutating func update(_ conversation: RemoteConversation) -> Update {
        guard let startTurnID, let start = conversation.turns.firstIndex(where: { $0.id == startTurnID }) else {
            if startTurnID == nil, conversation.turns.isEmpty, sent.isEmpty { return .unchanged }
            return .reset(open(conversation))
        }
        let items = items(of: conversation.turns[start...])
        guard let changes = Self.changes(from: sent, to: items) else { return .reset(open(conversation)) }
        guard changes.count <= limits.maxChanges else { return .reset(open(conversation)) }
        sent = items
        return changes.isEmpty ? .unchanged : .changes(changes)
    }

    private func page(_ items: [RemoteItem], start: Int, conversation: RemoteConversation) -> Page {
        let hasOlder = start > 0 || conversation.hasEarlier || conversation.leavesOutOlder
        let cursor = hasOlder && conversation.turns.indices.contains(start)
            ? Self.cursor(for: conversation.turns[start].id) : nil
        return Page(items: items, cursor: cursor, hasOlder: hasOlder && cursor != nil)
    }

    private func pageStart(in turns: [RemoteTurn], before end: Int) -> Int {
        var start = end
        var fill = RemotePageFill(limits: limits)
        while start > turns.startIndex, fill.takes(turns[start - 1]) { start -= 1 }
        return start
    }

    private func items(of turns: ArraySlice<RemoteTurn>) -> [RemoteItem] {
        turns.flatMap { Self.fitted($0.items, maxBytes: limits.maxTurnBytes) }
    }

    public static func fitted(_ items: [RemoteItem], maxBytes: Int) -> [RemoteItem] {
        var sizes = items.map(estimatedBytes)
        var total = sizes.reduce(0, +)
        guard total > maxBytes else { return items }
        var items = items
        for index in items.indices where total > maxBytes && items[index].inWork == true {
            let item = items[index].lightened
            let size = estimatedBytes(item)
            total -= sizes[index] - size
            sizes[index] = size
            items[index] = item
        }
        guard total > maxBytes else { return items }
        var kept = [Bool](repeating: true, count: items.count)
        for index in items.indices where total > maxBytes && items[index].inWork == true {
            kept[index] = false
            total -= sizes[index]
        }
        return items.indices.filter { kept[$0] }.map { items[$0] }
    }

    public static func estimatedBytes(_ item: RemoteItem) -> Int {
        let texts = [item.text, item.title, item.detail, item.command, item.message, item.explanation,
                     item.subagent?.input, item.subagent?.output, item.subagent?.copyText, item.providerNotice?.message,
                     item.providerNotice?.details]
        func questionBytes(_ questions: [RemoteNextQuestion]?) -> Int {
            (questions ?? []).reduce(0) { bytes, question in
                bytes + question.title.utf8.count + question.itemID.utf8.count
                    + question.options.reduce(0) { $0 + $1.utf8.count + 8 }
                    + (question.answerOptions?.reduce(0) { $0 + $1.utf8.count + 8 } ?? 0)
                    + (question.customAnswer?.utf8.count ?? 0) + 80
            }
        }
        return 160 + (item.body?.estimatedBytes ?? 0) + (item.planToImplement?.utf8.count ?? 0)
            + questionBytes(item.nextQuestions) + questionBytes(item.answeredQuestions)
            + texts.reduce(0) { $0 + ($1?.utf8.count ?? 0) }
            + (item.steps?.reduce(0) { $0 + $1.text.utf8.count + 40 } ?? 0)
            + (item.questions?.reduce(0) { $0 + $1.utf8.count } ?? 0)
            + (item.sender?.quotes?.reduce(0) { $0 + $1.text.utf8.count + 40 } ?? 0)
            + (item.images?.reduce(0) { $0 + $1.data.count * 4 / 3 + 80 } ?? 0)
    }

    public static func parts(of changes: [RemoteChange], maxBytes: Int) -> [[RemoteChange]] {
        var parts: [[RemoteChange]] = []
        var part: [RemoteChange] = []
        var bytes = 0
        for change in changes {
            let size = change.item.map(estimatedBytes) ?? 80
            if !part.isEmpty, bytes + size > maxBytes {
                parts.append(part)
                part = []
                bytes = 0
            }
            part.append(change)
            bytes += size
        }
        if !part.isEmpty { parts.append(part) }
        return parts
    }

    public static func changes(from old: [RemoteItem], to new: [RemoteItem]) -> [RemoteChange]? {
        var oldIndex: [String: Int] = [:]
        for (index, item) in old.enumerated() {
            guard oldIndex.updateValue(index, forKey: item.id) == nil else { return nil }
        }
        var newIDs = Set<String>()
        for item in new {
            guard newIDs.insert(item.id).inserted else { return nil }
        }
        let common = new.compactMap { oldIndex[$0.id] }
        let kept = Set(longestIncreasingRun(common).map { old[$0].id })

        var changes: [RemoteChange] = []
        for item in old where !kept.contains(item.id) {
            changes.append(.remove(item.id))
        }
        var previous: String?
        for item in new {
            defer { previous = item.id }
            if kept.contains(item.id), let index = oldIndex[item.id], old[index] == item { continue }
            changes.append(.upsert(item, after: previous))
        }
        return changes
    }

    static func longestIncreasingRun(_ values: [Int]) -> [Int] {
        guard !values.isEmpty else { return [] }
        var tails: [Int] = []
        var previous = [Int](repeating: -1, count: values.count)
        for (index, value) in values.enumerated() {
            var low = 0
            var high = tails.count
            while low < high {
                let middle = (low + high) / 2
                if values[tails[middle]] < value { low = middle + 1 } else { high = middle }
            }
            if low > 0 { previous[index] = tails[low - 1] }
            if low == tails.count { tails.append(index) } else { tails[low] = index }
        }
        var run: [Int] = []
        var cursor = tails.last ?? -1
        while cursor >= 0 {
            run.append(values[cursor])
            cursor = previous[cursor]
        }
        return run.reversed()
    }
}

extension RemoteItem {
    var lightened: RemoteItem {
        var item = self
        item.body = nil
        item.images = nil
        item.subagent?.input = nil
        item.subagent?.output = nil
        item.subagent?.copyText = nil
        var truncated = false
        func capped(_ text: String?, _ limit: Int) -> String? {
            guard let text, text.utf8.count > limit else { return text }
            let capped = RemoteText.capped(text, limit)
            truncated = truncated || capped.truncated
            return capped.text
        }
        item.text = capped(text, kind == .approval ? RemoteText.planTextLimit : RemoteText.assistantLimit)
        item.detail = capped(detail, RemoteText.requestDetailLimit)
        item.command = capped(command, RemoteText.commandLimit)
        item.message = capped(message, kind == .error ? RemoteText.errorLimit : RemoteText.requestDetailLimit)
        if truncated { item.truncated = true }
        return item
    }
}

extension Array where Element == RemoteItem {
    public func applying(_ changes: [RemoteChange]) -> [RemoteItem] {
        var items = self
        for change in changes {
            switch change.op {
            case .remove:
                items.removeAll { $0.id == change.id }
            case .upsert:
                guard let item = change.item else { continue }
                if let index = items.firstIndex(where: { $0.id == item.id }) {
                    items[index] = item
                } else if let after = change.after, let index = items.firstIndex(where: { $0.id == after }) {
                    items.insert(item, at: index + 1)
                } else {
                    items.insert(item, at: 0)
                }
            }
        }
        return items
    }
}
