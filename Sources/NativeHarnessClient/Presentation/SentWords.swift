struct SentWords {
    private(set) var words: String?

    mutating func begin(_ words: String, in text: String) {
        self.words = Self.starts(text, with: words) ? words : nil
    }

    mutating func textChanged(to text: String) {
        if let words, !Self.starts(text, with: words) { self.words = nil }
    }

    mutating func rest(of text: String) -> String {
        guard let words else { return text }
        self.words = nil
        return String(text.drop(while: \.isWhitespace).dropFirst(words.count).drop(while: \.isWhitespace))
    }

    private static func starts(_ text: String, with words: String) -> Bool {
        text.drop(while: \.isWhitespace).hasPrefix(words)
    }
}
