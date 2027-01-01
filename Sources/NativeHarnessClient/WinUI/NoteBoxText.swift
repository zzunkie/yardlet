import Foundation

enum NoteBoxText {
    static let pieceLetters = 100_000
    static let styledLetters = 60_000
    static let quickLetters = 64_000
    private static let breakMark: UInt16 = 10
    private static let linkEnds = CharacterSet(charactersIn: ".,;:!?*_~'\"。、，．！？」』）】")

    static func shown(_ text: String) -> String { text.replacingOccurrences(of: "\n", with: "\r") }

    static func source(_ box: String) -> String {
        var box = box
        return box.withUTF8 { bytes in
            let count = bytes.last == 13 ? bytes.count - 1 : bytes.count
            return String(unsafeUninitializedCapacity: count) { out in
                for index in 0..<count { out[index] = bytes[index] == 13 || bytes[index] == 11 ? 10 : bytes[index] }
                return count
            }
        }
    }

    static func pieces(of text: String, letters: Int = pieceLetters) -> [String] {
        let units = Array(text.utf16)
        var pieces: [String] = [], start = 0
        while start < units.count {
            var end = min(units.count, start + letters)
            if end < units.count, end > start + 1, UTF16.isLeadSurrogate(units[end - 1]) { end -= 1 }
            pieces.append(String(decoding: units[start..<end], as: UTF16.self))
            start = end
        }
        return pieces
    }

    static func clamped(_ range: NSRange, to count: Int) -> NSRange {
        let start = min(max(0, range.location), count)
        return NSRange(location: start, length: min(max(0, range.length), count - start))
    }

    static func line(at place: Int, in text: String) -> NoteLine? {
        let string = text as NSString
        guard place >= 0, place <= string.length else { return nil }
        var start = 0, end = 0
        string.getLineStart(&start, end: nil, contentsEnd: &end, for: NSRange(location: place, length: 0))
        let range = NSRange(location: start, length: end - start)
        let (kind, length) = NoteMarkdown.classify(string.substring(with: range))
        return NoteLine(range: range, kind: kind, marker: NSRange(location: start, length: length))
    }

    static func isCode(before place: Int, in text: String) -> Bool {
        let units = Array(text.utf16.prefix(place))
        var isCode = false, start = 0
        while start < units.count {
            if isFence(units, at: start) { isCode.toggle() }
            guard let next = units[start...].firstIndex(of: breakMark) else { break }
            start = next + 1
        }
        return isCode
    }

    static func isFence(_ units: [UInt16], at start: Int) -> Bool {
        var place = start
        while place < units.count, units[place] == 32 || units[place] == 9 { place += 1 }
        guard place + 2 < units.count, units[place] == 0x60 || units[place] == 0x7E else { return false }
        return units[place + 1] == units[place] && units[place + 2] == units[place]
    }

    static func continuation(of text: String, at selection: NSRange) -> (range: NSRange, replacement: String)? {
        guard selection.length == 0, let line = line(at: selection.location, in: text),
              selection.location >= NSMaxRange(line.marker),
              let next = NoteMarkdown.continuation(of: line, in: text, caret: selection),
              !isCode(before: line.range.location, in: text) else { return nil }
        return next
    }

    static func continuation(typedIn text: String, caret: Int) -> (range: NSRange, replacement: String)? {
        let string = text as NSString
        guard caret > 0, caret <= string.length, string.character(at: caret - 1) == breakMark else { return nil }
        let before = string.replacingCharacters(in: NSRange(location: caret - 1, length: 1), with: "")
        guard var next = continuation(of: before, at: NSRange(location: caret - 1, length: 0)) else { return nil }
        next.range.length += 1
        return next
    }

    static func task(at place: Int, in text: String) -> (box: NSRange, replacement: String)? {
        guard let line = line(at: place, in: text), case let .task(isDone) = line.kind, let box = line.box,
              !isCode(before: line.range.location, in: text) else { return nil }
        return (box, isDone ? "[ ]" : "[x]")
    }

    static func link(at place: Int, in text: String) -> URL? {
        guard let line = line(at: place, in: text) else { return nil }
        let words = (text as NSString).substring(with: line.range) as NSString, place = place - line.range.location
        func find(_ expression: NSRegularExpression?,
                  _ read: (NSTextCheckingResult) -> (range: NSRange, address: String)) -> URL? {
            for match in expression?.matches(in: words as String, range: NSRange(location: 0, length: words.length)) ?? [] {
                let (range, address) = read(match)
                if NSLocationInRange(place, range) { return URL(string: address).flatMap(ConversationLinkPolicy.externalURL) }
            }
            return nil
        }
        return find(named) { ($0.range, words.substring(with: $0.range(at: 1))) } ?? find(bare) { match in
            let address = trimmed(words.substring(with: match.range))
            return (NSRange(location: match.range.location, length: address.utf16.count), address)
        }
    }

    private static let named = try? NSRegularExpression(
        pattern: #"\[[^\]\n]*\]\(<?((?:[^()\s<>]|\([^()\s<>]*\))+)>?(?:\s+"[^"\n]*")?\)"#)
    private static let bare = try? NSRegularExpression(pattern: #"(?:https?://|mailto:)[^\s<>"`]+"#, options: .caseInsensitive)

    private static func trimmed(_ address: String) -> String {
        var address = address[...]
        while let last = address.last {
            let isLoose = (last == ")" && address.count { $0 == ")" } > address.count { $0 == "(" })
                || (last == "]" && address.count { $0 == "]" } > address.count { $0 == "[" })
            guard isLoose || last.unicodeScalars.allSatisfy(linkEnds.contains) else { break }
            address = address.dropLast()
        }
        return String(address)
    }

    static func column(width: Double) -> Double { max(NotesLook.side, (width - NotesLook.column) / 2) }

    static func formats(_ chord: WindowsKeyChord) -> Bool {
        switch (chord.control, chord.shift, chord.alt) {
        case (true, let shift, false):
            return shift ? [0x41, 0x4C, 0xBB, 0xBC, 0xBD, 0xBE].contains(chord.key)
                : [0x31, 0x32, 0x35, 0x45, 0x4A, 0x4C, 0x52, 0xBB, 0xBD].contains(chord.key)
        case (false, false, true): return [0x58, 0xBB].contains(chord.key)
        case (false, true, false): return chord.key == 0x72
        case (true, true, true): return chord.key == 0x7B
        default: return false
        }
    }
}

enum NotesLook {
    static let column: Double = 620
    static let side: Double = 34
    static let above: Double = 34
    static let below: Double = 30
    static let rowHeight: Double = 50
    static let barWidth: Double = 652
    static let barHeight: Double = 50
    static let barSide: Double = 14
    static let agentRoom: Double = 400
    static let cardShare = 0.45

    static func cardHeight(in height: Double) -> Double { max(120, (height * cardShare).rounded()) }
}
