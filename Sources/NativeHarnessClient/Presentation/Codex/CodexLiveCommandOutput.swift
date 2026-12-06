import Foundation

enum CodexLiveCommandOutput {
    static let headLimit = 8 * 1_024
    static let tailLimit = 56 * 1_024
    static var limit: Int { headLimit + tailLimit }
    static let truncationLine = "[output truncated]\n"

    static func append(_ delta: String, to command: inout CodexCommandItem) {
        let output = command.aggregatedOutput ?? ""
        let utf8 = output.utf8
        if let headBytes = command.liveOutputHeadByteCount,
           let headEnd = utf8.index(utf8.startIndex, offsetBy: headBytes, limitedBy: utf8.endIndex),
           let tailStart = utf8.index(
               headEnd, offsetBy: truncationLine.utf8.count, limitedBy: utf8.endIndex
           ) {
            let tail = String(output[tailStart...]) + delta
            command.aggregatedOutput = String(output[..<headEnd]) + truncationLine + keptTail(of: tail)
            return
        }
        let combined = output + delta
        guard combined.utf8.count > limit else {
            command.aggregatedOutput = combined
            command.liveOutputHeadByteCount = nil
            return
        }
        let headEnd = headEnd(of: combined)
        var head = String(combined[..<headEnd])
        if head.last?.isNewline == false { head += "\n" }
        command.aggregatedOutput = head + truncationLine + keptTail(of: String(combined[headEnd...]))
        command.liveOutputHeadByteCount = head.utf8.count
    }

    private static func headEnd(of text: String) -> String.Index {
        let utf8 = text.utf8
        let limit = utf8.index(utf8.startIndex, offsetBy: headLimit, limitedBy: utf8.endIndex) ?? utf8.endIndex
        let end = characterBoundary(atOrBefore: limit, in: text)
        if let newline = text[..<end].lastIndex(where: \.isNewline) {
            return text.index(after: newline)
        }
        return end
    }

    private static func keptTail(of text: String) -> String {
        let utf8 = text.utf8
        guard utf8.count > tailLimit else { return text }
        var start = utf8.index(utf8.endIndex, offsetBy: -tailLimit)
        if start.samePosition(in: text) == nil {
            start = text.index(after: characterBoundary(atOrBefore: start, in: text))
        }
        let nearby = characterBoundary(
            atOrBefore: utf8.index(start, offsetBy: tailLimit / 8, limitedBy: utf8.endIndex) ?? utf8.endIndex,
            in: text
        )
        if start < nearby, let newline = text[start..<nearby].firstIndex(where: \.isNewline) {
            start = text.index(after: newline)
        }
        return String(text[start...])
    }

    private static func characterBoundary(atOrBefore index: String.Index, in text: String) -> String.Index {
        var index = index
        while index > text.startIndex, index.samePosition(in: text) == nil {
            index = text.utf8.index(before: index)
        }
        return index
    }
}
