import Foundation

struct NoteSpans {
    enum Size: Equatable { case title, section, minor, body, code }

    struct Look: Hashable {
        var size = Size.body
        var isStrong = false
        var isPale = false
        var isStruck = false

        static let body = Look()
    }

    struct Piece: Equatable {
        var range: NSRange
        var look: Look
    }

    private struct State: Equatable {
        var isCode = false
        var hasTitle = false
    }

    private struct Line {
        var length: Int
        var entering: State
        var pieces: [Piece]
        var isPainted = false
    }

    private(set) var units: [UInt16] = []
    private var lines = [Line(length: 0, entering: State(), pieces: [Piece(range: NSRange(location: 0, length: 0), look: .body)])]
    private(set) var isFresh = true

    var isWaiting: Bool { lines.contains { !$0.isPainted } }
    var lineCount: Int { lines.count }

    mutating func put(_ text: String) {
        units = Array(text.utf16)
        lines = []
        var place = 0, state = State()
        repeat { lines.append(Self.line(in: units, at: &place, &state)) } while Self.goesOn(units, place)
        isFresh = true
    }

    mutating func forget() {
        for index in lines.indices { lines[index].isPainted = false }
        isFresh = false
    }

    mutating func take(_ text: String) {
        let next = Array(text.utf16), old = units
        guard next != old else { return }
        isFresh = isFresh && !lines.contains(where: \.isPainted)
        let shorter = min(old.count, next.count)
        var before = 0, after = 0
        while before < shorter, old[before] == next[before] { before += 1 }
        while after < shorter - before, old[old.count - 1 - after] == next[next.count - 1 - after] { after += 1 }
        var index = 0, start = 0
        while index < lines.count - 1, start + lines[index].length <= before {
            start += lines[index].length
            index += 1
        }
        let delta = next.count - old.count, changedEnd = next.count - after
        var place = start, state = lines[index].entering, made: [Line] = [], isJoined = false
        var reached = index, reachedPlace = start
        repeat {
            made.append(Self.line(in: next, at: &place, &state))
            guard place >= changedEnd else { continue }
            while reached < lines.count, reachedPlace + delta < place || reached == index {
                reachedPlace += lines[reached].length
                reached += 1
            }
            isJoined = Self.goesOn(next, place) && reached < lines.count && reachedPlace + delta == place
                && reachedPlace >= old.count - after && lines[reached].entering == state
        } while !isJoined && Self.goesOn(next, place)
        lines.replaceSubrange(index..<(isJoined ? reached : lines.count), with: made)
        units = next
    }

    mutating func next(_ count: Int) -> [Piece] {
        var pieces: [Piece] = [], place = 0, left = count
        for index in lines.indices {
            defer { place += lines[index].length }
            guard !lines[index].isPainted else { continue }
            guard left > 0 else { break }
            lines[index].isPainted = true
            let owed = lines[index].pieces.filter { !isFresh || $0.look != .body }
            guard !owed.isEmpty else { continue }
            left -= 1
            pieces += owed.map {
                Piece(range: NSRange(location: place + $0.range.location, length: $0.range.length), look: $0.look)
            }
        }
        return Self.joined(pieces.filter { $0.range.length > 0 })
    }

    func lookOfEmptyLine(at caret: Int) -> Look? {
        var place = 0
        for line in lines {
            let hasBreak = line.length > 0 && units[place + line.length - 1] == 10
            if caret < place + line.length || !hasBreak {
                return line.length - (hasBreak ? 1 : 0) == 0 ? line.pieces.first?.look : nil
            }
            place += line.length
        }
        return nil
    }

    private static func joined(_ pieces: [Piece]) -> [Piece] {
        pieces.reduce(into: []) { joined, piece in
            guard let last = joined.last, last.look == piece.look, NSMaxRange(last.range) == piece.range.location else {
                return joined.append(piece)
            }
            joined[joined.count - 1].range.length += piece.range.length
        }
    }

    private static func goesOn(_ units: [UInt16], _ place: Int) -> Bool {
        place < units.count || (place == units.count && units.last == 10)
    }

    private static func line(in units: [UInt16], at place: inout Int, _ state: inout State) -> Line {
        let start = place, entering = state
        var end = start
        while end < units.count, units[end] != 10 { end += 1 }
        place = min(units.count, end + 1)
        let length = place - start
        if start == units.count { place = units.count + 1 }
        var base = Look(), marker = 0, isInline = true
        if NoteBoxText.isFence(units, at: start) {
            base = Look(size: .code, isPale: true)
            state.isCode.toggle()
            state.hasTitle = true
            isInline = false
        } else if state.isCode {
            base = Look(size: .code)
            isInline = false
        } else {
            let (kind, markerLength) = kind(of: units, start, end)
            marker = markerLength
            let isTitle = !state.hasTitle && kind != .blank
            if isTitle { state.hasTitle = true }
            switch kind {
            case let .heading(level): base = Look(size: isTitle ? .title : level <= 2 ? .section : .minor, isStrong: true)
            case .text where isTitle: base = Look(size: .title, isStrong: true)
            case .task(isDone: true): base = Look(isPale: true, isStruck: true)
            case .quote, .image: base = Look(isPale: true)
            default: break
            }
        }
        var looks = [Look](repeating: base, count: length)
        for index in 0..<min(marker, length) {
            looks[index].isPale = true
            looks[index].isStruck = false
        }
        if isInline { styleInside(units[start..<end], from: marker, &looks) }
        return Line(length: length, entering: entering, pieces: pieces(of: looks, base: base))
    }

    private static func kind(of units: [UInt16], _ start: Int, _ end: Int) -> (NoteLine.Kind, Int) {
        guard let first = units[start..<end].first(where: { $0 != 32 && $0 != 9 }) else { return (.blank, 0) }
        let isMarker = [0x21, 0x23, 0x2A, 0x2B, 0x2D, 0x3E, 0xA0, 0x3000].contains(first) || (0x30...0x39).contains(first)
        guard isMarker || (0x2000...0x205F).contains(first) else { return (.text, 0) }
        return NoteMarkdown.classify(String(decoding: units[start..<end], as: UTF16.self))
    }

    private static func pieces(of looks: [Look], base: Look) -> [Piece] {
        guard let first = looks.first else { return [Piece(range: NSRange(location: 0, length: 0), look: base)] }
        var pieces = [Piece(range: NSRange(location: 0, length: 0), look: first)]
        for look in looks {
            if look != pieces[pieces.count - 1].look {
                let end = NSMaxRange(pieces[pieces.count - 1].range)
                pieces.append(Piece(range: NSRange(location: end, length: 0), look: look))
            }
            pieces[pieces.count - 1].range.length += 1
        }
        return pieces
    }

    private static func styleInside(_ words: ArraySlice<UInt16>, from first: Int, _ looks: inout [Look]) {
        let star: UInt16 = 0x2A, tick: UInt16 = 0x60, start = words.startIndex
        var place = first
        while place < words.count {
            let unit = words[start + place]
            if unit == tick, let end = words[(start + place + 1)...].firstIndex(of: tick), end > start + place + 1 {
                let last = end - start
                for index in place...last {
                    looks[index].size = looks[index].size == .body ? .code : looks[index].size
                    if index == place || index == last { looks[index].isPale = true }
                }
                place = last + 1
            } else if unit == star, place + 4 < words.count, words[start + place + 1] == star,
                      let end = words[(start + place + 2)...].firstIndex(of: star), end > start + place + 2,
                      end + 1 < words.endIndex, words[end + 1] == star {
                let last = end - start + 1
                for index in place...last {
                    looks[index].isStrong = true
                    if index < place + 2 || index > last - 2 { looks[index].isPale = true }
                }
                place = last + 1
            } else {
                place += 1
            }
        }
    }
}
