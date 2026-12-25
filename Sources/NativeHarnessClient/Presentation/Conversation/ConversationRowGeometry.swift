import Foundation

struct ConversationRowGeometry: Equatable, Sendable {
    enum Anchor: Equatable, Sendable {
        case end
        case row(id: String, into: CGFloat, height: CGFloat)
    }

    private(set) var ids: [String] = []
    private(set) var heights: [CGFloat] = []
    private(set) var leads: [CGFloat] = []
    private var sums: [CGFloat] = [0]
    private var indexByID: [String: Int] = [:]

    init() {}

    init(ids: [String], heights: [CGFloat], leads: [CGFloat]? = nil) {
        setRows(ids, heights: heights, leads: leads)
    }

    var count: Int { ids.count }
    var isEmpty: Bool { ids.isEmpty }
    var contentHeight: CGFloat { top(ofRow: count) }

    func index(of id: String) -> Int? { indexByID[id] }

    func top(ofRow index: Int) -> CGFloat {
        var cursor = index
        var sum: CGFloat = 0
        while cursor > 0 {
            sum += sums[cursor]
            cursor -= cursor & -cursor
        }
        return sum
    }

    func bottom(ofRow index: Int) -> CGFloat { top(ofRow: index + 1) }

    mutating func setRows(_ ids: [String], heights: [CGFloat], leads: [CGFloat]? = nil) {
        precondition(ids.count == heights.count, "a height for each row")
        precondition(leads.map { $0.count == ids.count } ?? true, "a lead for each row")
        self.leads = leads ?? [CGFloat](repeating: 0, count: ids.count)
        if ids != self.ids {
            self.ids = ids
            indexByID = Dictionary(ids.enumerated().map { ($1, $0) }) { first, _ in first }
        }
        self.heights = heights
        sums = [0] + heights
        for index in heights.indices {
            let node = index + 1
            let parent = node + (node & -node)
            if parent < sums.count { sums[parent] += sums[node] }
        }
    }

    mutating func setHeight(_ height: CGFloat, ofRow index: Int) {
        let delta = height - heights[index]
        guard delta != 0 else { return }
        heights[index] = height
        var node = index + 1
        while node < sums.count {
            sums[node] += delta
            node += node & -node
        }
    }

    func rows(from minY: CGFloat, to maxY: CGFloat) -> Range<Int> {
        guard !ids.isEmpty, maxY > minY else { return 0..<0 }
        let first = countEnding { $0 <= minY }
        let end = min(count, countEnding { $0 < maxY } + (maxY > 0 ? 1 : 0))
        return first..<max(first, end)
    }

    func nearestFirst(_ rows: IndexSet, to stretch: Range<CGFloat>, fromEnd: Bool) -> [Int] {
        let distances = rows.map { row in
            (row: row, away: max(0, top(ofRow: row) - stretch.upperBound, stretch.lowerBound - bottom(ofRow: row)))
        }
        return distances.sorted {
            $0.away == $1.away ? (fromEnd ? $0.row > $1.row : $0.row < $1.row) : $0.away < $1.away
        }.map(\.row)
    }

    private func countEnding(where includes: (CGFloat) -> Bool) -> Int {
        guard count > 0 else { return 0 }
        var step = 1 << (Int.bitWidth - 1 - count.leadingZeroBitCount)
        var row = 0
        var height: CGFloat = 0
        while step > 0 {
            let next = row + step
            if next <= count, includes(height + sums[next]) {
                row = next
                height += sums[next]
            }
            step >>= 1
        }
        return row
    }

    func maximumOffset(viewportHeight: CGFloat) -> CGFloat {
        max(0, contentHeight - viewportHeight)
    }

    func distanceFromEnd(offset: CGFloat, viewportHeight: CGFloat) -> CGFloat {
        max(0, contentHeight - offset - viewportHeight)
    }

    func anchor(offset: CGFloat, following: Bool) -> Anchor {
        guard !following, !ids.isEmpty else { return .end }
        let row = min(countEnding { $0 <= offset }, ids.count - 1)
        return .row(id: ids[row], into: offset - top(ofRow: row) - leads[row], height: heights[row] - leads[row])
    }

    func offset(for anchor: Anchor, viewportHeight: CGFloat, scales: Bool = false, fallback: CGFloat) -> CGFloat {
        let maximum = maximumOffset(viewportHeight: viewportHeight)
        switch anchor {
        case .end:
            return maximum
        case let .row(id, into, height):
            guard let row = indexByID[id] else { return min(max(0, fallback), maximum) }
            let now = heights[row] - leads[row]
            let point = scales && height > 0 && now != height && into > 0 ? into * now / height : min(into, now)
            return min(max(0, top(ofRow: row) + leads[row] + point), maximum)
        }
    }
}
