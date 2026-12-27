import Foundation

struct CodeRuns: Equatable {
    struct Piece: Equatable {
        let text: String
        let kind: TranscriptCodeSyntax.Kind?
    }

    private(set) var pieces: [Piece] = []

    init(_ pieces: [Piece] = []) {
        self.pieces = pieces
    }

    init(_ code: String, _ tokens: [TranscriptCodeSyntax.Token]) {
        var cursor = code.startIndex
        for token in tokens {
            guard let range = Range(token.range, in: code), range.lowerBound >= cursor else { continue }
            append(code[cursor..<range.lowerBound], nil)
            append(code[range], token.kind)
            cursor = range.upperBound
        }
        append(code[cursor...], nil)
    }

    mutating func show(_ next: CodeRuns) -> (gone: Int, new: ArraySlice<Piece>) {
        let same = zip(pieces, next.pieces).prefix { $0 == $1 }.count
        let gone = pieces.count - same
        pieces = next.pieces
        return (gone, pieces[same...])
    }

    private mutating func append(_ words: Substring, _ kind: TranscriptCodeSyntax.Kind?) {
        if !words.isEmpty { pieces.append(Piece(text: String(words), kind: kind)) }
    }
}
