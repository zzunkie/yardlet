import Foundation

struct ConversationMessageClip: Equatable, Sendable {
    let lineCount: Int

    static let sentMessage = Self(lineCount: 20)
    static let scheduledTaskMessage = Self(lineCount: 2)

    static let charactersPerLine = 400

    var showsEllipsisLine: Bool { lineCount > 2 }

    var visibleLineCount: Int { showsEllipsisLine ? lineCount - 1 : lineCount }

    func prefix(of text: String) -> (text: String, isWhole: Bool) {
        let limit = lineCount * Self.charactersPerLine
        var lines = 1
        var count = 0
        var end = text.startIndex
        for index in text.indices {
            if count == limit { break }
            if text[index].isNewline {
                if lines == lineCount { break }
                lines += 1
            }
            count += 1
            end = text.index(after: index)
        }
        let isWhole = text[end...].allSatisfy(\.isWhitespace)
        return (isWhole ? text : String(text[..<end]), isWhole)
    }

    func clips(isWhole: Bool, height: CGFloat, heightAtLineCount: CGFloat) -> Bool {
        !isWhole || (heightAtLineCount > 0 && height > heightAtLineCount + 1)
    }
}
