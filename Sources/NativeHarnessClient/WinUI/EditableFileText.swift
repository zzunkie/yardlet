import Foundation

struct EditableFileText: Equatable, Sendable {
    static let characterLimit = 1_000_000
    static let lineLimit = 10_000
    static let lineLengthLimit = 20_000
    private static let breaksOfTheBox: [Unicode.Scalar] = ["\u{0B}", "\u{0C}", "\u{2028}", "\u{2029}"]

    let shown: String
    let lineCount: Int
    private let lineEnd: String
    private let softBreaks: [Unicode.Scalar]

    init?(_ source: String) {
        var pairs = 0, single = 0, last: UInt8 = 0
        var bytes: [UInt8] = []
        bytes.reserveCapacity(source.utf8.count)
        for byte in source.utf8 {
            if byte == 10 {
                if last == 13 {
                    pairs += 1
                } else {
                    single += 1
                    bytes.append(13)
                }
            } else {
                guard last != 13 else { return nil }
                bytes.append(byte)
            }
            last = byte
        }
        guard last != 13, pairs == 0 || single == 0, pairs + single < Self.lineLimit, bytes.count <= Self.characterLimit,
              !Self.hasLongLine(source) else { return nil }
        shown = String(decoding: bytes, as: UTF8.self)
        lineCount = pairs + single + 1
        lineEnd = pairs > 0 ? "\r\n" : "\n"
        softBreaks = Self.breaksOfTheBox.filter { !source.unicodeScalars.contains($0) }
    }

    static func takes(_ text: String) -> Bool { text.utf8.count <= characterLimit && !hasLongLine(text) }

    func shown(in box: String) -> String {
        let words = box.hasSuffix("\r") ? box.dropLast() : box[...]
        guard words.utf8.contains(where: { $0 == 0x0B || $0 == 0x0C || $0 == 0xE2 }),
              words.unicodeScalars.contains(where: softBreaks.contains) else { return String(words) }
        return String(String.UnicodeScalarView(words.unicodeScalars.map { softBreaks.contains($0) ? "\r" : $0 }))
    }

    func source(from edited: String) -> String {
        var bytes: [UInt8] = [], last: UInt8 = 0
        bytes.reserveCapacity(edited.utf8.count)
        for byte in edited.utf8 {
            if byte == 13 || byte == 10 && last != 13 {
                bytes.append(contentsOf: lineEnd.utf8)
            } else if byte != 10 {
                bytes.append(byte)
            }
            last = byte
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func shown(_ source: String) -> String {
        String(decoding: source.utf8.filter { $0 != 13 }.map { $0 == 10 ? 13 : $0 }, as: UTF8.self)
    }

    static func place(line: Int, column: Int, in starts: [Int], length: Int) -> Int {
        let index = min(max(1, line), starts.count) - 1
        let end = index + 1 < starts.count ? starts[index + 1] - 1 : length
        return starts[index] + min(max(1, column) - 1, end - starts[index])
    }

    static func change(from old: String, to new: String) -> (range: Range<Int>, words: String) {
        let old = Array(old.utf16), new = Array(new.utf16), shorter = min(old.count, new.count)
        var before = 0, after = 0
        while before < shorter, old[before] == new[before] { before += 1 }
        if before > 0, UTF16.isLeadSurrogate(new[before - 1]) { before -= 1 }
        while after < shorter - before, old[old.count - 1 - after] == new[new.count - 1 - after] { after += 1 }
        if after > 0, UTF16.isTrailSurrogate(new[new.count - after]) { after -= 1 }
        return (before..<(old.count - after), String(decoding: new[before..<(new.count - after)], as: UTF16.self))
    }

    static func moved(_ selected: Range<Int>, from old: String, to new: String) -> Range<Int> {
        let (range, words) = change(from: old, to: new)
        func place(_ place: Int) -> Int {
            if place <= range.lowerBound { return place }
            return place < range.upperBound ? range.lowerBound : place - range.count + words.utf16.count
        }
        return place(selected.lowerBound)..<place(selected.upperBound)
    }

    static func joined(_ own: String, _ other: String, from base: String) -> String {
        guard own != other else { return own }
        let mine = change(from: base, to: own), theirs = change(from: base, to: other)
        let isLater = mine.range.lowerBound >= theirs.range.upperBound, isEarlier = mine.range.upperBound <= theirs.range.lowerBound
        var units = Array(base.utf16)
        if isLater || isEarlier {
            let (first, second) = isLater ? (theirs, mine) : (mine, theirs)
            units.replaceSubrange(second.range, with: second.words.utf16)
            units.replaceSubrange(first.range, with: first.words.utf16)
        } else {
            let start = min(mine.range.lowerBound, theirs.range.lowerBound), end = max(mine.range.upperBound, theirs.range.upperBound)
            units.replaceSubrange(start..<end, with: (theirs.words + mine.words).utf16)
        }
        return String(decoding: units, as: UTF16.self)
    }

    static func isTooLong(_ document: WorkspaceFileDocument) -> Bool {
        document.lineStarts.count > lineLimit || document.text.utf8.count > characterLimit || hasLongLine(document.text)
    }

    private static func hasLongLine(_ text: String) -> Bool {
        var length = 0
        for byte in text.utf8 {
            length = byte == 10 || byte == 13 ? 0 : length + 1
            if length > lineLengthLimit { return true }
        }
        return false
    }

    static func lineCount(of edited: String) -> Int {
        edited.utf8.reduce(1) { $1 == 13 ? $0 + 1 : $0 }
    }
}
