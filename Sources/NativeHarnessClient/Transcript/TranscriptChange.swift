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
    private var change: TranscriptChange

    init() {
        elements = []
        change = .unknown
    }

    init(_ elements: [TranscriptEntry]) {
        self.elements = elements
        pendingPermissionIndices = IndexSet(elements.indices.filter { elements[$0].pendingPermission != nil })
        change = .unknown
    }

    var startIndex: Int { elements.startIndex }
    var endIndex: Int { elements.endIndex }

    subscript(position: Int) -> TranscriptEntry {
        get { elements[position] }
        set {
            if newValue.pendingPermission != nil {
                pendingPermissionIndices.insert(position)
            } else if elements[position].pendingPermission != nil {
                pendingPermissionIndices.remove(position)
            }
            elements[position] = newValue
            change.kept = Swift.min(change.kept, position)
        }
    }

    mutating func replaceSubrange<C: Collection>(_ subrange: Range<Int>, with newElements: C)
        where C.Element == TranscriptEntry {
        if !pendingPermissionIndices.isEmpty, subrange.lowerBound < endIndex {
            pendingPermissionIndices.remove(integersIn: subrange)
            pendingPermissionIndices.shift(startingAt: subrange.upperBound, by: newElements.count - subrange.count)
        }
        for (offset, entry) in newElements.enumerated() where entry.pendingPermission != nil {
            pendingPermissionIndices.insert(subrange.lowerBound + offset)
        }
        elements.replaceSubrange(subrange, with: newElements)
        if subrange.lowerBound == 0, newElements.isEmpty {
            change = change.then(TranscriptChange(dropped: subrange.count, kept: elements.count))
        } else {
            change.kept = Swift.min(change.kept, subrange.lowerBound)
        }
    }

    mutating func takeChange() -> TranscriptChange {
        defer { change = .none(elements.count) }
        return change
    }
}
