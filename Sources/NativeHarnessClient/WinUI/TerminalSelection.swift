import Foundation
@preconcurrency import SwiftTerm

struct TerminalSelection: Equatable {
    struct Place: Comparable {
        var row: Int
        var column: Int

        static func < (lhs: Place, rhs: Place) -> Bool {
            lhs.row == rhs.row ? lhs.column < rhs.column : lhs.row < rhs.row
        }
    }

    private(set) var anchor: Range<Place>
    private(set) var range: Range<Place>

    init(_ anchor: Range<Place>) {
        self.anchor = anchor
        range = anchor
    }

    init(at place: Place) { self.init(place..<place) }

    var isEmpty: Bool { range.isEmpty }

    mutating func extend(to place: Place) {
        range = min(anchor.lowerBound, place)..<max(anchor.upperBound, place)
    }

    func columns(in row: Int, width: Int) -> Range<Int>? {
        guard !isEmpty, (range.lowerBound.row...range.upperBound.row).contains(row) else { return nil }
        let start = row == range.lowerBound.row ? min(range.lowerBound.column, width) : 0
        let end = row == range.upperBound.row ? min(range.upperBound.column, width) : width
        return start < end ? start..<end : nil
    }

    func text(line: (Int) -> BufferLine?) -> String {
        guard !isEmpty else { return "" }
        var text = ""
        for row in range.lowerBound.row...range.upperBound.row {
            guard let content = line(row) else { continue }
            let isLast = row == range.upperBound.row
            let continues = !isLast && line(row + 1)?.isWrapped == true
            let start = row == range.lowerBound.row ? range.lowerBound.column : 0
            let end = isLast ? min(range.upperBound.column, content.count) : content.count
            if start < end {
                text += content.translateToString(trimRight: !continues, startCol: start, endCol: end,
                                                  skipNullCellsFollowingWide: true)
                    .replacingOccurrences(of: "\0", with: " ")
            }
            if !continues, !isLast { text += "\r\n" }
        }
        return text
    }

    static func word(at place: Place, in line: BufferLine?, character: (CharData) -> Character) -> TerminalSelection {
        guard let line, place.column < line.count, isWord(character(line[place.column]), isTrailing: isTrailing(line, place.column))
        else { return TerminalSelection(at: place) }
        var start = place.column, end = place.column + 1
        while start > 0, isWord(character(line[start - 1]), isTrailing: isTrailing(line, start - 1)) { start -= 1 }
        while end < line.count, isWord(character(line[end]), isTrailing: isTrailing(line, end)) { end += 1 }
        return TerminalSelection(Place(row: place.row, column: start)..<Place(row: place.row, column: end))
    }

    private static func isTrailing(_ line: BufferLine, _ column: Int) -> Bool {
        column > 0 && line[column - 1].width == 2
    }

    private static func isWord(_ character: Character, isTrailing: Bool) -> Bool {
        isTrailing || !(character == "\0" || character.isWhitespace || "\"'`()[]{}<>|,;│".contains(character))
    }
}
