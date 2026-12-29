import Foundation
import WindowsFoundation
import WinUI

@MainActor
struct TextPositions {
    let length: Int
    private let start: TextPointer
    private let runs: [(run: Run, first: Int, length: Int, joints: WholeWords.Joints)]
    private let runsLeftward: Bool

    init?(_ block: TextBlock) {
        guard let start = block.contentStart, let inlines = block.inlines else { return nil }
        var runs: [(run: Run, first: Int, length: Int, joints: WholeWords.Joints)] = []
        var length = 0
        var runsLeftward = false
        func add(_ inline: Inline?) {
            if let run = inline as? Run {
                let text = run.text
                let joints = WholeWords.Joints(in: text.utf16)
                let count = joints.index(ofShown: text.utf16.count)
                guard count > 0 else { return }
                runs.append((run, length, count, joints))
                if !runsLeftward { runsLeftward = Self.runsLeftward(text) }
                length += count
            } else if let span = inline as? Span {
                for inside in span.inlines { add(inside) }
            }
        }
        for inline in inlines { add(inline) }
        self.start = start
        self.runs = runs
        self.runsLeftward = runsLeftward
        self.length = length
    }

    func index(of place: TextPointer?) -> Int? {
        guard let offset = place?.offset else { return nil }
        let count = Self.count(of: runs) { ($0.run.contentStart?.offset ?? 0) <= offset }
        guard count > 0, let begin = runs[count - 1].run.contentStart?.offset else { return 0 }
        let run = runs[count - 1]
        return run.first + min(run.joints.index(ofShown: Int(offset - begin)), run.length)
    }

    func select(_ range: NSRange, in block: TextBlock) {
        guard let start = place(range.location, .forward), let end = place(range.location + range.length, .backward) else { return }
        try? block.updateLayout()
        try? block.select(start, end)
    }

    nonisolated static func runsLeftward(_ text: String) -> Bool {
        text.utf16.contains { unit in
            switch unit {
            case 0x0590...0x08FF, 0x200F, 0x202B, 0x202E, 0x2067, 0xD802...0xD803, 0xD83A...0xD83B, 0xFB1D...0xFDFF, 0xFE70...0xFEFE:
                true
            default: false
            }
        }
    }

    nonisolated static func nearest(to x: Float, among carets: [(index: Int, x: Float)]) -> Int? {
        carets.min { abs($0.x - x) < abs($1.x - x) }?.index
    }

    func index(at point: WindowsFoundation.Point) -> Int {
        if runsLeftward { return indexOnLine(at: point) }
        let past = Self.count(of: 0..<length) { isPast($0, point) }
        guard past > 0, let under = edge(past - 1, .forward) else { return 0 }
        guard let next = edge(past, past < length ? .forward : .backward), next.height > 0, abs(next.y - under.y) < 1
        else { return past }
        return point.x > (under.x + next.x) / 2 ? past : past - 1
    }

    private func indexOnLine(at point: WindowsFoundation.Point) -> Int {
        let first = Self.count(of: 0..<length) { edge($0, .forward).map { $0.y + $0.height <= point.y } ?? false }
        let end = first + Self.count(of: first..<length) { edge($0, .forward).map { $0.y <= point.y } ?? false }
        guard first < end else { return first }
        let carets = (first..<end).flatMap { index in
            [(index, edge(index, .forward)), (index + 1, edge(index + 1, .backward))].compactMap { index, edge in
                edge.map { (index: index, x: $0.x) }
            }
        }
        return Self.nearest(to: point.x, among: carets) ?? first
    }

    private func isPast(_ index: Int, _ point: WindowsFoundation.Point) -> Bool {
        guard let edge = edge(index, .forward) else { return false }
        if edge.y + edge.height <= point.y { return true }
        return edge.y <= point.y && edge.x <= point.x
    }

    private func edge(_ index: Int, _ side: LogicalDirection) -> WindowsFoundation.Rect? {
        try? place(index, side)?.getCharacterRect(side)
    }

    private func place(_ index: Int, _ side: LogicalDirection) -> TextPointer? {
        let count = Self.count(of: runs) { $0.first <= index }
        guard count > 0, let begin = runs[count - 1].run.contentStart?.offset else { return nil }
        let run = runs[count - 1], inside = index - run.first
        let shown = side == .forward ? run.joints.shown(inside) : run.joints.shownEnd(inside)
        return try? start.getPositionAtOffset(begin - start.offset + Int32(shown), side)
    }

    private static func count<Items: RandomAccessCollection>(of items: Items, while isBefore: (Items.Element) -> Bool) -> Int
    where Items.Index == Int {
        var low = items.startIndex, high = items.endIndex
        while low < high {
            let middle = (low + high) / 2
            if isBefore(items[middle]) { low = middle + 1 } else { high = middle }
        }
        return low - items.startIndex
    }
}
