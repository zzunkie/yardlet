import Foundation
import WindowsFoundation
import WinUI

@MainActor
struct TextPositions {
    let length: Int
    private let start: TextPointer
    private let runs: [(run: Run, first: Int, length: Int)]

    init?(_ block: TextBlock) {
        guard let start = block.contentStart, let inlines = block.inlines else { return nil }
        var runs: [(run: Run, first: Int, length: Int)] = []
        var length = 0
        func add(_ inline: Inline?) {
            if let run = inline as? Run {
                let count = run.text.utf16.count
                guard count > 0 else { return }
                runs.append((run, length, count))
                length += count
            } else if let span = inline as? Span {
                for inside in span.inlines { add(inside) }
            }
        }
        for inline in inlines { add(inline) }
        self.start = start
        self.runs = runs
        self.length = length
    }

    func index(of place: TextPointer?) -> Int? {
        guard let offset = place?.offset else { return nil }
        let count = Self.count(of: runs) { ($0.run.contentStart?.offset ?? 0) <= offset }
        guard count > 0, let begin = runs[count - 1].run.contentStart?.offset else { return 0 }
        return runs[count - 1].first + min(Int(offset - begin), runs[count - 1].length)
    }

    func index(at point: WindowsFoundation.Point) -> Int {
        let past = Self.count(of: 0..<length) { isPast($0, point) }
        guard past > 0, let under = edge(past - 1, .forward) else { return 0 }
        guard let next = edge(past, past < length ? .forward : .backward), next.height > 0, abs(next.y - under.y) < 1
        else { return past }
        return point.x > (under.x + next.x) / 2 ? past : past - 1
    }

    private func isPast(_ index: Int, _ point: WindowsFoundation.Point) -> Bool {
        guard let edge = edge(index, .forward) else { return false }
        if edge.y + edge.height <= point.y { return true }
        return edge.y <= point.y && edge.x <= point.x
    }

    private func edge(_ index: Int, _ side: LogicalDirection) -> WindowsFoundation.Rect? {
        let count = Self.count(of: runs) { $0.first <= index }
        guard count > 0, let begin = runs[count - 1].run.contentStart?.offset else { return nil }
        let offset = begin - start.offset + Int32(index - runs[count - 1].first)
        return try? start.getPositionAtOffset(offset, side)?.getCharacterRect(side)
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
