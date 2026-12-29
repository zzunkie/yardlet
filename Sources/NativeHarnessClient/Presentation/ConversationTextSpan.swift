import Foundation

struct ConversationTextPoint: Comparable, Sendable {
    let piece: Int
    let index: Int

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.piece, lhs.index) < (rhs.piece, rhs.index)
    }
}

struct ConversationTextPart: Equatable, Sendable {
    let message: Int
    let key: ConversationFindSegmentKey
    let text: String
    var marker = ""
    let range: NSRange

    fileprivate func words(marked: Bool) -> String {
        let text = text as NSString
        let words = text.substring(with: NSIntersectionRange(range, NSRange(location: 0, length: text.length)))
        return marked && range.location == 0 && !words.isEmpty ? marker + words : words
    }

    fileprivate func sharesBlock(with other: Self) -> Bool {
        guard message == other.message, case let .block(path) = key, case let .block(otherPath) = other.key else { return false }
        return path.first == otherPath.first
    }
}

enum ConversationTextSpan {
    static func ranges(from anchor: ConversationTextPoint, to focus: ConversationTextPoint,
                       length: (Int) -> Int) -> [(piece: Int, range: NSRange)] {
        let start = min(anchor, focus), end = max(anchor, focus)
        return (start.piece...end.piece).compactMap { piece in
            let whole = length(piece)
            let from = piece == start.piece ? min(start.index, whole) : 0
            let to = piece == end.piece ? min(end.index, whole) : whole
            return to > from ? (piece, NSRange(location: from, length: to - from)) : nil
        }
    }

    static func joined(_ parts: [ConversationTextPart]) -> String {
        var joined = ""
        var previous: ConversationTextPart?
        for part in parts {
            let words = part.words(marked: parts.count > 1)
            guard !words.isEmpty else { continue }
            if let previous { joined += part.sharesBlock(with: previous) ? "\n" : "\n\n" }
            joined += words
            previous = part
        }
        return joined
    }

    static func ends(_ anchor: (piece: Int, range: NSRange), _ focus: (piece: Int, range: NSRange))
        -> (start: ConversationTextPoint, end: ConversationTextPoint) {
        (min(ConversationTextPoint(piece: anchor.piece, index: anchor.range.location),
             ConversationTextPoint(piece: focus.piece, index: focus.range.location)),
         max(ConversationTextPoint(piece: anchor.piece, index: NSMaxRange(anchor.range)),
             ConversationTextPoint(piece: focus.piece, index: NSMaxRange(focus.range))))
    }

    static func moved(_ range: NSRange, from old: String, to new: String) -> NSRange {
        let before = Array(old.utf16), after = Array(new.utf16), end = min(NSMaxRange(range), before.count)
        let same = zip(before, after).prefix { $0 == $1 }.count
        guard end > same, range.location < end else { return range }
        var place = same, start = min(range.location, same)
        for index in same..<end {
            if index == range.location { start = place }
            if place < after.count, before[index] == after[place] { place += 1 }
        }
        if place > start { return NSRange(location: start, length: place - start) }
        let words = String(decoding: before[range.location..<end], as: UTF16.self), text = new as NSString
        let near = min(max(0, same - words.utf16.count), text.length)
        let found = text.range(of: words, options: .literal, range: NSRange(location: near, length: text.length - near))
        return found.location == NSNotFound ? NSRange(location: min(start, text.length), length: 0) : found
    }

    static func whole(_ index: Int, in text: String) -> Int {
        let text = text as NSString
        guard index > 0, index < text.length else { return min(max(index, 0), text.length) }
        return text.rangeOfComposedCharacterSequence(at: index).location
    }
}

enum ConversationTextUnit: Equatable, Sendable {
    case character, word, paragraph

    init(clicks: Int) {
        self = clicks >= 3 ? .paragraph : clicks == 2 ? .word : .character
    }

    private enum Script { case han, hiragana, katakana, other }

    func range(at index: Int, in text: String) -> NSRange {
        let place = text.utf16.index(text.startIndex, offsetBy: min(max(0, index), text.utf16.count))
        let caret = NSRange(place..<place, in: text)
        switch self {
        case .character:
            return caret
        case .word:
            guard !text.isEmpty else { return caret }
            var start = place == text.endIndex ? text.index(before: place)
                : text.rangeOfComposedCharacterSequence(at: place).lowerBound
            if start > text.startIndex, Self.script(of: text[start]) == nil {
                let before = text.index(before: start)
                if Self.script(of: text[before]) != nil { start = before }
            }
            var end = text.index(after: start)
            guard let script = Self.script(of: text[start]) else { return NSRange(start..<end, in: text) }
            while start > text.startIndex, Self.goes(text, before: start, in: script) { start = text.index(before: start) }
            while end < text.endIndex, Self.goes(text, after: end, in: script) { end = text.index(after: end) }
            return NSRange(start..<end, in: text)
        case .paragraph:
            var start = place, end = place
            while start > text.startIndex, !text[text.index(before: start)].isNewline { start = text.index(before: start) }
            while end < text.endIndex, !text[end].isNewline { end = text.index(after: end) }
            return NSRange(start..<end, in: text)
        }
    }

    private static func goes(_ text: String, before place: String.Index, in script: Script) -> Bool {
        let before = text.index(before: place)
        if self.script(of: text[before]) == script { return true }
        return isApostrophe(text[before]) && before > text.startIndex && place < text.endIndex
            && self.script(of: text[place]) == script && self.script(of: text[text.index(before: before)]) == script
    }

    private static func goes(_ text: String, after place: String.Index, in script: Script) -> Bool {
        if self.script(of: text[place]) == script { return true }
        let next = text.index(after: place)
        return isApostrophe(text[place]) && next < text.endIndex && place > text.startIndex
            && self.script(of: text[text.index(before: place)]) == script && self.script(of: text[next]) == script
    }

    private static func isApostrophe(_ character: Character) -> Bool { character == "'" || character == "\u{2019}" }

    private static func script(of character: Character) -> Script? {
        guard let scalar = character.unicodeScalars.first else { return nil }
        switch scalar.value {
        case 0x3041...0x309F: return .hiragana
        case 0x30A1...0x30FA, 0x30FC...0x30FF, 0x31F0...0x31FF: return .katakana
        case 0x3005, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x3FFFF: return .han
        default: return character.isLetter || character.isNumber || character == "_" ? .other : nil
        }
    }
}

extension ConversationFindSegmentKey {
    var order: [Int] {
        switch self {
        case .text: []
        case let .block(path): path
        case let .cell(path, row, column): path + [row.map { $0 + 1 } ?? 0, column]
        }
    }

    func isInside(_ path: [Int], from index: Int) -> Bool {
        let order = order
        return order.count > path.count && order.starts(with: path) && order[path.count] >= index
    }
}
