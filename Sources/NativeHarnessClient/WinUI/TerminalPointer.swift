import Foundation
@preconcurrency import SwiftTerm
import WinSDK
import WinUI

@MainActor
enum TerminalPointer {
    static var doubleClickTime: Swift.Duration { .milliseconds(Int(GetDoubleClickTime())) }

    static func showHand(_ isOver: Bool = true) {
        guard !QABackground.isOn else { return }
        _ = SetCursor(LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: isOver ? 32649 : 32512)))
    }
}

struct TerminalLinkSpan: Equatable {
    let row: Int
    let columns: Range<Int>

    static func spans(of link: String, at place: TerminalSelection.Place, columns: Int, line: (Int) -> BufferLine?,
                      character: (CharData) -> Character) -> [TerminalLinkSpan] {
        guard let target = line(place.row), place.column < min(columns, target.count) else { return [] }
        let isTrailing = place.column > 0 && target[place.column - 1].width == 2
        let start = isTrailing ? place.column - 1 : place.column
        if let mark = target[start].getPayload() as? String {
            return [TerminalLinkSpan(row: place.row, columns: run(around: start, in: target, columns: columns) {
                $0.getPayload() as? String == mark
            })]
        }
        let shown = written(link, at: .init(row: place.row, column: start), columns: columns, line: line, character: character)
        guard shown.isEmpty else { return shown }
        return [TerminalLinkSpan(row: place.row, columns: run(around: start, in: target, columns: columns) {
            let shown = character($0)
            return shown != "\0" && !shown.isWhitespace
        })]
    }

    private static func written(_ link: String, at place: TerminalSelection.Place, columns: Int, line: (Int) -> BufferLine?,
                                character: (CharData) -> Character) -> [TerminalLinkSpan] {
        let words = Array(link), reach = words.count / max(1, columns) + 1
        var first = place.row, last = place.row
        while place.row - first < reach, line(first)?.isWrapped == true, line(first - 1) != nil { first -= 1 }
        while last - place.row < reach, line(last + 1)?.isWrapped == true { last += 1 }
        var cells: [(row: Int, columns: Range<Int>, character: Character)] = []
        var target: Int?
        for row in first...last {
            guard let line = line(row) else { continue }
            var column = 0
            while column < min(line.count, columns) {
                let width = max(1, Int(line[column].width))
                if row == place.row, column == place.column { target = cells.count }
                cells.append((row, column..<(column + width), character(line[column])))
                column += width
            }
        }
        guard let target, !words.isEmpty else { return [] }
        let starts = max(0, target - words.count + 1)...target
        guard let start = starts.first(where: { start in
            start + words.count <= cells.count && words.indices.allSatisfy { cells[start + $0].character == words[$0] }
        }) else { return [] }
        return cells[start..<(start + words.count)].reduce(into: []) { spans, cell in
            if let span = spans.last, span.row == cell.row {
                spans[spans.count - 1] = TerminalLinkSpan(row: cell.row,
                                                          columns: span.columns.lowerBound..<cell.columns.upperBound)
            } else {
                spans.append(TerminalLinkSpan(row: cell.row, columns: cell.columns))
            }
        }
    }

    private static func run(around column: Int, in line: BufferLine, columns: Int,
                            _ belongs: (CharData) -> Bool) -> Range<Int> {
        func holds(_ column: Int) -> Bool {
            belongs(line[column]) || (column > 0 && line[column - 1].width == 2 && belongs(line[column - 1]))
        }
        var start = column, end = column + 1
        while start > 0, holds(start - 1) { start -= 1 }
        while end < min(line.count, columns), holds(end) { end += 1 }
        return start..<end
    }
}

@MainActor
final class TerminalLinkMarks {
    let view = Grid()
    private(set) var spans: [TerminalLinkSpan] = []

    func show(_ spans: [TerminalLinkSpan], top: Int, rows: Int, cell: (width: Double, height: Double)) {
        guard !spans.isEmpty || !self.spans.isEmpty else { return }
        self.spans = spans
        view.children.clear()
        for span in spans where (top..<(top + rows)).contains(span.row) {
            let line = Border()
            line.background = TerminalColors.text.brush
            line.horizontalAlignment = .left
            line.verticalAlignment = .top
            line.width = Double(span.columns.count) * cell.width
            line.height = 1
            line.margin = Thickness(left: Double(span.columns.lowerBound) * cell.width,
                                    top: Double(span.row - top + 1) * cell.height - 2, right: 0, bottom: 0)
            view.children.append(line)
        }
    }
}
