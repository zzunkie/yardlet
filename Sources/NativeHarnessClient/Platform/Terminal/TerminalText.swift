import Foundation
import SwiftTerm

extension Terminal {
    var unwrappedText: String {
        var text = ""
        var row = buffer.totalLinesTrimmed
        while let line = getScrollInvariantLine(row: row) {
            let continues = getScrollInvariantLine(row: row + 1)?.isWrapped == true
            text += line.translateToString(trimRight: !continues, skipNullCellsFollowingWide: true,
                                           characterProvider: getCharacter(for:))
            if !continues { text += "\n" }
            row += 1
        }
        return text
    }

    func commandText(markingTruncation: Bool = false, before endRow: Int = .max) -> String {
        let first = buffer.totalLinesTrimmed
        var lines: [String] = []
        var current = ""
        var row = first
        while row < endRow, let line = getScrollInvariantLine(row: row) {
            let continues = getScrollInvariantLine(row: row + 1)?.isWrapped == true
            current += line.translateToString(trimRight: !continues, skipNullCellsFollowingWide: true,
                                              characterProvider: getCharacter(for:))
            if !continues {
                lines.append(Self.droppingTrailingWhitespace(current.replacingOccurrences(of: "\u{0}", with: " ")))
                current = ""
            }
            row += 1
        }
        if !current.isEmpty { lines.append(current) }
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        let text = lines.joined(separator: "\n")
        if markingTruncation, first > 0, !text.hasPrefix(ClaudeBashMessage.truncationMarker) {
            return ClaudeBashMessage.truncationMarker + text
        }
        return text
    }

    private static func droppingTrailingWhitespace(_ line: String) -> String {
        var end = line.endIndex
        while end > line.startIndex, line[line.index(before: end)].isWhitespace { end = line.index(before: end) }
        return end == line.endIndex ? line : String(line[..<end])
    }
}
