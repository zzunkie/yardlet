struct TranscriptRenderWindow: Equatable, Sendable {
    static let chunkCharacterLimit = 32_000
    static let chunkLineLimit = 80
    static let messageCharacterLimit = 5_000

    let text: String
    let first: Substring
    let hasMore: Bool
    let isWindowed: Bool

    init(text: String, characterLimit: Int, lineLimit: Int = Self.chunkLineLimit, showsAll: Bool = false) {
        let boundedLimit = max(1, characterLimit)
        var end = text.startIndex
        var characterCount = 0
        var lineCount = 1
        while end < text.endIndex, characterCount < boundedLimit {
            if text[end].isNewline {
                if lineCount == max(1, lineLimit) { break }
                lineCount += 1
            }
            characterCount += 1
            text.formIndex(after: &end)
        }
        isWindowed = end != text.endIndex
        hasMore = isWindowed && !showsAll
        first = text[..<end]
        self.text = hasMore
            ? String(first) + "\n\n…"
            : text
    }
}
