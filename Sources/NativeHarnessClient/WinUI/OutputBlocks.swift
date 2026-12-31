struct OutputBlocks {
    static let mostLines = 100
    static let mostBytes = 8_000

    struct Block: Equatable {
        let id: Int
        fileprivate(set) var text: String
        fileprivate(set) var lines: Int
        fileprivate(set) var lostStart: Bool
    }

    private typealias Line = ArraySlice<UInt8>
    private static let cutMark = Array(CodexLiveCommandOutput.truncationLine.utf8)[...]

    private(set) var blocks: [Block] = []
    private var lines: [Line] = []
    private var nextID = 0

    mutating func show(_ text: String, isCut: Bool) {
        let old = lines
        var new = Self.lines(of: text)
        var same = zip(old, new).prefix { $0 == $1 }.count
        let isOpen = same < old.count && old.last.map(Self.isOpen) == true, whole = old.count - (isOpen ? 1 : 0)
        if isCut, (1..<max(1, whole)).contains(same), Self.overlap(old[..<whole], new[...]) * 2 >= whole { same = 0 }
        var again = whole - (same < whole ? Self.overlap(old[same..<whole], new[same...]) : 0)
        let isCutHere = isCut && same == 0 || same > 0 && old[same - 1] == Self.cutMark
        if isCutHere, again > same, (whole - again) * 2 >= whole - same {
            let first = max(same, start(ofBlockWith: again))
            new.insert(contentsOf: old[first..<again], at: same)
            again = first
        }
        lines = new
        let taken = min(same, whole) + whole - again
        let grows = isOpen && taken < new.count && old.last.map { new[taken].starts(with: $0) } == true
        var start = 0, place = 0, kept: [Block] = []
        for var block in blocks {
            let end = start + block.lines
            let head = max(0, min(end, same) - start)
            let tail = max(0, min(end, whole) - max(start, again)) + (grows && end == old.count ? 1 : 0)
            block.lostStart = max(start, same) < min(end, again) && tail > head
            start = end
            guard head + tail > 0 else { continue }
            block.lines = head + tail
            block.text = Self.text(of: new[place..<place + block.lines])
            place += block.lines
            kept.append(block)
        }
        blocks = kept
        fill(with: new, from: place)
        for index in blocks.indices.dropLast() { blocks[index].text = Self.closed(blocks[index].text) }
    }

    private func start(ofBlockWith line: Int) -> Int {
        var start = 0
        for block in blocks {
            guard start + block.lines <= line else { break }
            start += block.lines
        }
        return start
    }

    private mutating func fill(with new: [Line], from place: Int) {
        var place = place
        if let last = blocks.indices.last {
            let start = place - blocks[last].lines, end = Self.end(of: new, from: start, atLeast: place)
            blocks[last].lines = end - start
            blocks[last].text = Self.text(of: new[start..<end])
            place = end
        }
        while place < new.count {
            let end = Self.end(of: new, from: place, atLeast: place + 1)
            blocks.append(Block(id: nextID, text: Self.text(of: new[place..<end]), lines: end - place, lostStart: false))
            nextID += 1
            place = end
        }
    }

    private static func end(of lines: [Line], from start: Int, atLeast least: Int) -> Int {
        var end = least, bytes = lines[start..<least].reduce(0) { $0 + $1.count }
        while end < lines.count, end - start < mostLines, bytes + lines[end].count <= mostBytes {
            bytes += lines[end].count
            end += 1
        }
        return end
    }

    private static func lines(of text: String) -> [Line] {
        let bytes = Array(text.utf8)
        var lines: [Line] = [], start = 0
        for index in bytes.indices {
            let byte = bytes[index], next = index + 1 < bytes.count ? bytes[index + 1] : nil
            guard byte == 10 || byte == 13 && next != 10 else { continue }
            lines.append(bytes[start...index])
            start = index + 1
        }
        if start < bytes.count { lines.append(bytes[start...]) }
        return lines
    }

    private static func isOpen(_ line: Line) -> Bool { line.last != 10 }

    private static func text(of lines: ArraySlice<Line>) -> String { String(decoding: lines.joined(), as: UTF8.self) }

    private static func closed(_ text: String) -> String {
        text.last?.isNewline == true ? String(text.dropLast()) : text
    }

    private static func overlap(_ old: ArraySlice<Line>, _ new: ArraySlice<Line>) -> Int {
        let start = Array(new.prefix(old.count))
        guard !start.isEmpty else { return 0 }
        var shorter = [0], length = 0
        for line in start.dropFirst() {
            while length > 0, start[length] != line { length = shorter[length - 1] }
            if start[length] == line { length += 1 }
            shorter.append(length)
        }
        length = 0
        for line in old {
            if length == start.count { length = shorter[length - 1] }
            while length > 0, start[length] != line { length = shorter[length - 1] }
            if start[length] == line { length += 1 }
        }
        return length
    }
}
