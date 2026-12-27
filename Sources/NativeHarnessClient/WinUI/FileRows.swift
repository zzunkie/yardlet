import Foundation

struct FileRows: Sendable {
    static let longest = 2_000

    struct Piece: Equatable, Sendable {
        struct Row: Equatable, Sendable {
            let range: Range<Int>
            let start: Int
        }

        let range: Range<Int>
        let text: String
        let numbers: String
        fileprivate let rows: [Row]

        func place(_ wanted: Range<Int>) -> Range<Int>? {
            let low = max(wanted.lowerBound, range.lowerBound), high = min(wanted.upperBound, range.upperBound)
            guard low < high else { return nil }
            let from = place(low), to = place(high)
            return from < to ? from..<to : nil
        }

        private func place(_ offset: Int) -> Int {
            let row = rows[max(0, FileRows.first(in: rows.indices) { rows[$0].range.lowerBound > offset } - 1)]
            return row.start + min(offset, row.range.upperBound) - row.range.lowerBound
        }

        func tokens(from all: [TranscriptCodeSyntax.Token], most: Int) -> [TranscriptCodeSyntax.Token] {
            var tokens: [TranscriptCodeSyntax.Token] = []
            for token in all[FileRows.first(in: all.indices) { NSMaxRange(all[$0].range) > range.lowerBound }...] {
                guard token.range.location < range.upperBound else { break }
                guard tokens.count < most else { return [] }
                guard let place = place(token.range.location..<NSMaxRange(token.range)) else { continue }
                tokens.append(.init(range: NSRange(location: place.lowerBound, length: place.count), kind: token.kind))
            }
            return tokens
        }
    }

    enum Step {
        case left, right, up, down, rowStart, rowEnd
    }

    let text: String
    let length: Int
    let columns: Int
    private let lineStarts: [Int]
    private let starts: [Int]

    init(_ text: String, length: Int, lineStarts: [Int]) {
        self.text = text
        self.length = length
        self.lineStarts = lineStarts
        starts = Self.cut(text, length: length, lineStarts)
        columns = min(Self.widest(text), Self.longest * 2)
    }

    var count: Int { starts.count }
    var lineCount: Int { lineStarts.count }

    private static func cut(_ text: String, length: Int, _ lines: [Int]) -> [Int] {
        func end(_ line: Int) -> Int { line + 1 < lines.count ? lines[line + 1] : length }
        guard lines.indices.contains(where: { end($0) - lines[$0] > longest + 2 }) else { return lines }
        let units = text.utf16
        var starts: [Int] = []
        for line in lines.indices {
            var start = lines[line]
            starts.append(start)
            while end(line) - start > longest + 2 {
                start += longest
                if UTF16.isTrailSurrogate(units[units.index(units.startIndex, offsetBy: start)]) { start += 1 }
                starts.append(start)
            }
        }
        return starts
    }

    private static func widest(_ text: String) -> Int {
        var text = text
        return text.withUTF8 { bytes in
            var widest = 0, columns = 0
            for byte in bytes {
                switch byte {
                case 10:
                    widest = max(widest, columns)
                    columns = 0
                case 9: columns += 8
                case 0x80..<0xC0: break
                case 0xE0...: columns += 2
                default: columns += 1
                }
            }
            return max(widest, columns)
        }
    }

    static func first(in range: Range<Int>, where isPast: (Int) -> Bool) -> Int {
        var low = range.lowerBound, high = range.upperBound
        while low < high {
            let middle = (low + high) / 2
            if isPast(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    private func unit(_ offset: Int) -> UInt16 { text.utf16[text.utf16.index(text.startIndex, offsetBy: offset)] }

    func row(at offset: Int) -> Int { max(0, Self.first(in: starts.indices) { starts[$0] > offset } - 1) }

    func rows(ofLine line: Int) -> Range<Int> {
        let index = min(max(1, line), lineStarts.count) - 1
        let next = index + 1 < lineStarts.count ? row(at: lineStarts[index + 1]) : starts.count
        return row(at: lineStarts[index])..<next
    }

    func line(ofRow row: Int) -> Int { Self.first(in: lineStarts.indices) { lineStarts[$0] > starts[row] } }

    func range(ofRow row: Int) -> Range<Int> {
        let start = starts[row]
        guard row + 1 < starts.count else { return start..<length }
        var end = starts[row + 1]
        guard end > start, unit(end - 1) == 10 else { return start..<end }
        end -= 1
        if end > start, unit(end - 1) == 13 { end -= 1 }
        return start..<end
    }

    func text(in range: Range<Int>) -> String {
        let units = text.utf16
        let start = units.index(units.startIndex, offsetBy: range.lowerBound)
        return String(text[start..<units.index(start, offsetBy: range.count)])
    }

    func shown(row: Int) -> String { DiffLineRows.onOneLine(text(in: range(ofRow: row))) }

    func piece(_ rows: Range<Int>) -> Piece {
        var lines: [String] = [], numbers: [String] = [], places: [Piece.Row] = [], start = 0
        for row in rows {
            let range = range(ofRow: row), line = line(ofRow: row)
            places.append(.init(range: range, start: start))
            lines.append(DiffLineRows.onOneLine(text(in: range)))
            numbers.append(lineStarts[line - 1] == starts[row] ? String(line) : "")
            start += range.count + 1
        }
        let end = rows.upperBound < starts.count ? starts[rows.upperBound] : length
        return Piece(range: starts[rows.lowerBound]..<end, text: lines.joined(separator: "\n"),
                     numbers: numbers.joined(separator: "\n"), rows: places)
    }

    func word(at offset: Int) -> Range<Int> {
        let range = range(ofRow: row(at: offset)), characters = Array(text(in: range))
        var start = range.lowerBound, index = 0
        while index < characters.count, start + characters[index].utf16.count <= offset {
            start += characters[index].utf16.count
            index += 1
        }
        guard index < characters.count, Self.isWord(characters[index]) else { return offset..<offset }
        var end = start
        for character in characters[index...].prefix(while: Self.isWord) { end += character.utf16.count }
        for character in characters[..<index].reversed().prefix(while: Self.isWord) { start -= character.utf16.count }
        return start..<end
    }

    private static func isWord(_ character: Character) -> Bool {
        character == "_" || character.isLetter || character.isNumber
    }

    func line(at offset: Int) -> Range<Int> {
        let line = Self.first(in: lineStarts.indices) { lineStarts[$0] > offset }
        return lineStarts[line - 1]..<(line < lineStarts.count ? lineStarts[line] : length)
    }

    func moved(_ offset: Int, by step: Step) -> Int {
        let row = row(at: offset), range = range(ofRow: row)
        switch step {
        case .left:
            guard offset > 0 else { return offset }
            let before = offset > range.lowerBound ? offset - 1 : min(self.range(ofRow: row - 1).upperBound, offset - 1)
            return aligned(before, down: true)
        case .right:
            guard offset < range.upperBound else { return row + 1 < starts.count ? starts[row + 1] : offset }
            return aligned(offset + 1, down: false)
        case .up, .down:
            let next = row + (step == .up ? -1 : 1)
            guard starts.indices.contains(next) else { return step == .up ? 0 : length }
            let wanted = self.range(ofRow: next)
            return aligned(min(wanted.lowerBound + offset - range.lowerBound, wanted.upperBound), down: true)
        case .rowStart: return range.lowerBound
        case .rowEnd: return range.upperBound
        }
    }

    private func aligned(_ offset: Int, down: Bool) -> Int {
        var place = offset
        while place > 0, place < length,
              String.Index(text.utf16.index(text.startIndex, offsetBy: place), within: text) == nil {
            place += down ? -1 : 1
        }
        return place
    }
}

struct FileSelection: Equatable, Sendable {
    let anchor: Range<Int>
    private(set) var range: Range<Int>

    init(_ anchor: Range<Int>) {
        self.anchor = anchor
        range = anchor
    }

    var end: Int { range.lowerBound < anchor.lowerBound ? range.lowerBound : range.upperBound }

    mutating func extend(to place: Range<Int>) {
        range = min(anchor.lowerBound, place.lowerBound)..<max(anchor.upperBound, place.upperBound)
    }
}
