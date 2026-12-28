import Foundation

enum DiffLetters {
    case words, patch, file

    func text(_ data: Data) -> String {
        #if os(Windows)
        if self != .words { return OlderDiffLetters.text(data, isPatch: self == .patch) }
        #endif
        return String(decoding: data, as: UTF8.self)
    }
}

#if os(Windows)
struct OlderDiffLetters {
    private enum Kind { case plain, utf8, either, older }

    private struct Line {
        let bytes: ArraySlice<UInt8>
        let kind: Kind
        var words: String

        init(_ bytes: ArraySlice<UInt8>) {
            self.bytes = bytes
            words = String(decoding: bytes, as: UTF8.self)
            guard bytes.contains(where: { $0 >= 0x80 }) else {
                kind = .plain
                return
            }
            let isWhole = String(validating: bytes, as: UTF8.self) != nil
            let gaps = isWhole ? 0 : words.unicodeScalars.count { $0 == "\u{FFFD}" }
            let wide = words.unicodeScalars.count { $0.value >= 0x800 && (isWhole || $0 != "\u{FFFD}") }
            kind = wide > gaps ? .utf8 : isWhole ? .either : .older
        }

        var isPlace: Bool { bytes.starts(with: "@@".utf8) }
    }

    private let page: UInt32
    private var lines: [Line]

    static func text(_ data: Data, isPatch: Bool, onPCWith page: UInt32 = WindowsLetters.ofThisPC) -> String {
        if let text = String(validating: data, as: UTF8.self) { return text }
        var letters = OlderDiffLetters(page: page, lines: [UInt8](data).split(separator: 0x0A, omittingEmptySubsequences: false)
            .map(Line.init))
        if isPatch { letters.mendPatch() } else { letters.mend(Array(letters.lines.indices)) }
        return letters.lines.map(\.words).joined(separator: "\n")
    }

    private mutating func mendPatch() {
        let starts = lines.indices.filter { lines[$0].bytes.starts(with: "diff --".utf8) } + [lines.count]
        for (start, end) in zip(starts, starts.dropFirst()) {
            let changes = (start..<end).drop { !lines[$0].isPlace }
            mend(changes.filter { !lines[$0].isPlace })
            for index in changes where lines[index].isPlace && lines[index].kind == .older { mendAlone(index) }
        }
    }

    private mutating func mend(_ file: [Int]) {
        guard file.contains(where: { lines[$0].kind == .older }) else { return }
        let isMixed = file.contains { lines[$0].kind == .utf8 }
        let older = file.filter { lines[$0].kind == .older || (lines[$0].kind == .either && !isMixed) }
        let together = WindowsLetters.olderText(Data(older.map { lines[$0].bytes }.joined(separator: [0x0A])), onPCWith: page)
        guard let words = together?.linesAtLineFeeds, words.count == older.count else {
            return older.filter { lines[$0].kind == .older }.forEach { mendAlone($0) }
        }
        for (index, line) in zip(older, words) { lines[index].words = line }
    }

    private mutating func mendAlone(_ index: Int) {
        let bytes = Data(lines[index].bytes)
        let words = WindowsLetters.olderText(bytes, onPCWith: page) ?? WindowsLetters.olderText(bytes.dropLast(), onPCWith: page)
        if let words { lines[index].words = words }
    }
}
#endif
