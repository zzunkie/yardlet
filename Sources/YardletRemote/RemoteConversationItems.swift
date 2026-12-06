import Foundation

public struct RemoteConversationItems {
    public final class Run {
        public let turnID: String
        public internal(set) var items: [RemoteItem]
        public var version = 0

        init(turnID: String, items: [RemoteItem]) {
            self.turnID = turnID
            self.items = items
        }
    }

    public private(set) var runs: [Run] = []
    private var runOf: [String: Run] = [:]

    public var isEmpty: Bool { runs.isEmpty }

    public func run(containing itemID: String) -> Run? { runOf[itemID] }
    public var count: Int { runs.reduce(0) { $0 + $1.items.count } }
    public var items: [RemoteItem] { runs.flatMap(\.items) }

    public init(_ items: [RemoteItem] = []) {
        replace(with: items)
    }

    public mutating func replace(with items: [RemoteItem]) {
        runs = Self.runs(of: items)
        runOf = [:]
        for run in runs { for item in run.items { runOf[item.id] = run } }
    }

    public func latest(within limits: RemoteConversationWindow.Limits) -> (items: [RemoteItem], isWhole: Bool) {
        var start = runs.endIndex
        var items = 0
        var bytes = 0
        while start > runs.startIndex {
            let run = runs[start - 1]
            let runBytes = run.items.reduce(0) { $0 + RemoteConversationWindow.estimatedBytes($1) }
            let taken = runs.endIndex - start
            if taken > 0, taken >= limits.maxTurns || items + run.items.count > limits.maxItems
                || bytes + runBytes > limits.maxBytes {
                break
            }
            start -= 1
            items += run.items.count
            bytes += runBytes
        }
        return (runs[start...].flatMap(\.items), start == runs.startIndex)
    }

    public mutating func prepend(_ items: [RemoteItem]) {
        var added = Self.runs(of: items)
        guard !added.isEmpty else { return }
        for run in added { for item in run.items { runOf[item.id] = run } }
        if let last = added.last, let first = runs.first, last.turnID == first.turnID {
            first.items.insert(contentsOf: last.items, at: 0)
            first.version += 1
            for item in last.items { runOf[item.id] = first }
            added.removeLast()
        }
        runs.insert(contentsOf: added, at: 0)
    }

    public mutating func apply(_ changes: [RemoteChange]) -> Bool {
        var reshaped = false
        for change in changes {
            switch change.op {
            case .remove:
                guard let id = change.id, let run = runOf.removeValue(forKey: id),
                      let index = run.items.firstIndex(where: { $0.id == id }) else { continue }
                run.items.remove(at: index)
                run.version += 1
                if run.items.isEmpty {
                    runs.removeAll { $0 === run }
                }
                reshaped = true
            case .upsert:
                guard let item = change.item else { continue }
                if let run = runOf[item.id], let index = run.items.firstIndex(where: { $0.id == item.id }) {
                    if run.turnID == item.turnId {
                        run.items[index] = item
                        run.version += 1
                        continue
                    }
                    let before = index > 0 ? run.items[index - 1].id : previousID(before: run)
                    run.items.remove(at: index)
                    run.version += 1
                    runOf[item.id] = nil
                    if run.items.isEmpty {
                        runs.removeAll { $0 === run }
                    }
                    reshaped = true
                    guard insert(item, after: before) else { return false }
                } else {
                    guard insert(item, after: change.after) else { return false }
                }
            }
        }
        if reshaped { mergeNeighbors() }
        return true
    }

    private func previousID(before run: Run) -> String? {
        guard let index = runs.firstIndex(where: { $0 === run }), index > 0 else { return nil }
        return runs[index - 1].items.last?.id
    }

    private mutating func insert(_ item: RemoteItem, after: String?) -> Bool {
        guard let after else {
            if let first = runs.first, first.turnID == item.turnId {
                first.items.insert(item, at: 0)
                first.version += 1
                runOf[item.id] = first
                return true
            }
            let run = Run(turnID: item.turnId, items: [item])
            runs.insert(run, at: 0)
            runOf[item.id] = run
            return true
        }
        guard let run = runOf[after], let position = run.items.firstIndex(where: { $0.id == after }) else { return false }
        if run.turnID == item.turnId {
            run.items.insert(item, at: position + 1)
            run.version += 1
            runOf[item.id] = run
            return true
        }
        guard let runIndex = runs.firstIndex(where: { $0 === run }) else { return false }
        if position == run.items.count - 1 {
            if runIndex + 1 < runs.count, runs[runIndex + 1].turnID == item.turnId {
                let next = runs[runIndex + 1]
                next.items.insert(item, at: 0)
                next.version += 1
                runOf[item.id] = next
                return true
            }
            let added = Run(turnID: item.turnId, items: [item])
            runs.insert(added, at: runIndex + 1)
            runOf[item.id] = added
            return true
        }
        let tail = Run(turnID: run.turnID, items: Array(run.items[(position + 1)...]))
        run.items.removeSubrange((position + 1)...)
        run.version += 1
        for moved in tail.items { runOf[moved.id] = tail }
        let added = Run(turnID: item.turnId, items: [item])
        runs.insert(contentsOf: [added, tail], at: runIndex + 1)
        runOf[item.id] = added
        return true
    }

    private mutating func mergeNeighbors() {
        var index = 1
        while index < runs.count {
            let previous = runs[index - 1], run = runs[index]
            guard previous.turnID == run.turnID else {
                index += 1
                continue
            }
            previous.items += run.items
            previous.version += 1
            for item in run.items { runOf[item.id] = previous }
            runs.remove(at: index)
        }
    }

    private static func runs(of items: [RemoteItem]) -> [Run] {
        var runs: [Run] = []
        for item in items {
            if let last = runs.last, last.turnID == item.turnId {
                last.items.append(item)
            } else {
                runs.append(Run(turnID: item.turnId, items: [item]))
            }
        }
        return runs
    }
}
