import SwiftTerm

extension Terminal {
    var unwrappedText: String {
        var text = ""
        var row = buffer.totalLinesTrimmed
        while let line = getScrollInvariantLine(row: row) {
            let continues = getScrollInvariantLine(row: row + 1)?.isWrapped == true
            text += line.translateToString(trimRight: !continues, skipNullCellsFollowingWide: true)
            if !continues { text += "\n" }
            row += 1
        }
        return text
    }
}
