import Foundation

struct CodexCommandOutputWindow: Equatable {
    let text: String
    let isTruncated: Bool

    init(_ source: String, lineLimit: Int = 12, characterLimit: Int = 2_400) {
        var end = source.endIndex
        if end > source.startIndex, source[source.index(before: end)].isNewline {
            end = source.index(before: end)
        }
        var start = end
        var lines = 1
        var characters = 0
        while start > source.startIndex, characters < characterLimit {
            let previous = source.index(before: start)
            if source[previous].isNewline {
                guard lines < lineLimit else { break }
                lines += 1
            }
            characters += 1
            start = previous
        }
        text = String(source[start..<end])
        isTruncated = start > source.startIndex
    }
}
