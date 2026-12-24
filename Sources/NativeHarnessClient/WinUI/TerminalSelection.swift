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

    enum Unit {
        case character, word, line
    }

    let unit: Unit
    private(set) var anchor: Range<Place>
    private(set) var range: Range<Place>

    init(_ anchor: Range<Place>, by unit: Unit = .character) {
        self.unit = unit
        self.anchor = anchor
        range = anchor
    }

    init(at place: Place) { self.init(place..<place) }

    var isEmpty: Bool { range.isEmpty }

    mutating func extend(to place: Place) { extend(over: place..<place) }

    mutating func extend(over more: Range<Place>) {
        range = min(anchor.lowerBound, more.lowerBound)..<max(anchor.upperBound, more.upperBound)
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
        else { return TerminalSelection(place..<place, by: .word) }
        var start = place.column, end = place.column + 1
        while start > 0, isWord(character(line[start - 1]), isTrailing: isTrailing(line, start - 1)) { start -= 1 }
        while end < line.count, isWord(character(line[end]), isTrailing: isTrailing(line, end)) { end += 1 }
        return TerminalSelection(Place(row: place.row, column: start)..<Place(row: place.row, column: end), by: .word)
    }

    static func line(_ row: Int, width: Int) -> TerminalSelection {
        TerminalSelection(Place(row: row, column: 0)..<Place(row: row, column: width), by: .line)
    }

    static func scrollStep(y: Double, height: Double, cell: Double, page: Int) -> Int {
        let past = y < 0 ? -y : y - height
        guard past > 0, cell > 0 else { return 0 }
        let lines = switch past / cell {
        case ..<2: 1
        case ..<6: 3
        case ..<10: 10
        default: max(page, 20)
        }
        return y < 0 ? -lines : lines
    }

    private static func isTrailing(_ line: BufferLine, _ column: Int) -> Bool {
        column > 0 && line[column - 1].width == 2
    }

    private static func isWord(_ character: Character, isTrailing: Bool) -> Bool {
        isTrailing || !(character == "\0" || character.isWhitespace || "\"'`()[]{}<>|,;│".contains(character))
    }
}
