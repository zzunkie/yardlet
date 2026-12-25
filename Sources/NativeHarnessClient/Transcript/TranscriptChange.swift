import Foundation

struct TranscriptChange: Equatable, Sendable {
    var dropped: Int
    var kept: Int

    static let unknown = TranscriptChange(dropped: 0, kept: 0)

    static func none(_ count: Int) -> TranscriptChange { TranscriptChange(dropped: 0, kept: count) }

    func then(_ later: TranscriptChange) -> TranscriptChange {
        TranscriptChange(dropped: dropped + later.dropped, kept: min(later.kept, max(kept - later.dropped, 0)))
    }
}

struct TranscriptEntryList: RandomAccessCollection, MutableCollection, RangeReplaceableCollection, Sendable {
    private(set) var elements: [TranscriptEntry]
    private(set) var pendingPermissionIndices = IndexSet()
    private(set) var runningActivityIndices = IndexSet()
    private(set) var runningCompactionIndices = IndexSet()
    private(set) var hasUntakenChange: Bool
    private var activityPositions: [String: Int] = [:]
    private var droppedCount = 0
    private var change: TranscriptChange

    init() {
        elements = []
        hasUntakenChange = false
        change = .unknown
    }

    init(_ elements: [TranscriptEntry]) {
        self.elements = elements
        hasUntakenChange = !elements.isEmpty
        change = .unknown
        track(elements.indices)
    }

    var startIndex: Int { elements.startIndex }
    var endIndex: Int { elements.endIndex }

    subscript(position: Int) -> TranscriptEntry {
        get { elements[position] }
        set {
            let range = position..<(position + 1)
            let keepsActivity = elements[position].activityID == newValue.activityID
            let forgotten = keepsActivity ? [] : forgetActivities(in: range)
            untrack(range)
            elements[position] = newValue
            track(range)
            findActivities(forgotten, before: position)
            hasUntakenChange = true
            change.kept = Swift.min(change.kept, position)
        }
    }

    mutating func replaceSubrange<C: Collection>(_ subrange: Range<Int>, with newElements: C)
        where C.Element == TranscriptEntry {
        guard !subrange.isEmpty || !newElements.isEmpty else { return }
        hasUntakenChange = true
        if subrange.lowerBound == 0, newElements.isEmpty {
            dropFirst(subrange.count)
            change = change.then(TranscriptChange(dropped: subrange.count, kept: elements.count))
            return
        }
        let moved = subrange.lowerBound..<endIndex
        let forgotten = forgetActivities(in: moved)
        untrack(moved)
        elements.replaceSubrange(subrange, with: newElements)
        track(subrange.lowerBound..<endIndex)
        findActivities(forgotten, before: subrange.lowerBound)
        change.kept = Swift.min(change.kept, subrange.lowerBound)
    }

    mutating func removeAll(keepingCapacity keepCapacity: Bool = false) {
        replaceSubrange(startIndex..<endIndex, with: EmptyCollection())
    }

    func lastActivityIndex(of id: String) -> Int? {
        activityPositions[id].map { $0 - droppedCount }
    }

    mutating func takeChange() -> TranscriptChange {
        defer {
            change = .none(elements.count)
            hasUntakenChange = false
        }
        return change
    }

    private mutating func dropFirst(_ count: Int) {
        for index in 0..<count {
            if let id = elements[index].activityID, lastActivityIndex(of: id) == index { activityPositions[id] = nil }
        }
        elements.removeFirst(count)
        droppedCount += count
        Self.dropFirst(count, from: &pendingPermissionIndices)
        Self.dropFirst(count, from: &runningActivityIndices)
        Self.dropFirst(count, from: &runningCompactionIndices)
    }

    private static func dropFirst(_ count: Int, from indices: inout IndexSet) {
        guard !indices.isEmpty else { return }
        indices.remove(integersIn: 0..<count)
        indices.shift(startingAt: count, by: -count)
    }

    private mutating func track(_ range: Range<Int>) {
        for index in range {
            switch elements[index].content {
            case .permission(_, .pending):
                pendingPermissionIndices.insert(index)
            case let .compaction(compaction) where compaction.phase == .started:
                runningCompactionIndices.insert(index)
            case let .activity(activity, state):
                if state == .running { runningActivityIndices.insert(index) }
                activityPositions[activity.id] = Swift.max(activityPositions[activity.id] ?? 0, index + droppedCount)
            default:
                break
            }
        }
    }

    private mutating func untrack(_ range: Range<Int>) {
        guard !range.isEmpty else { return }
        if !pendingPermissionIndices.isEmpty { pendingPermissionIndices.remove(integersIn: range) }
        if !runningActivityIndices.isEmpty { runningActivityIndices.remove(integersIn: range) }
        if !runningCompactionIndices.isEmpty { runningCompactionIndices.remove(integersIn: range) }
    }

    private mutating func forgetActivities(in range: Range<Int>) -> [String] {
        var forgotten: [String] = []
        for index in range {
            guard let id = elements[index].activityID, lastActivityIndex(of: id) == index else { continue }
            activityPositions[id] = nil
            forgotten.append(id)
        }
        return forgotten
    }

    private mutating func findActivities(_ ids: [String], before end: Int) {
        for id in ids where activityPositions[id] == nil {
            activityPositions[id] = elements[..<end].lastIndex { $0.activityID == id }.map { $0 + droppedCount }
        }
    }
}
