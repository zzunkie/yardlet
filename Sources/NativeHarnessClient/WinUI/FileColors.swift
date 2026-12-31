import Foundation

struct FileColors: Equatable, Sendable {
    typealias Token = TranscriptCodeSyntax.Token

    struct Change: Equatable, Sendable {
        let range: NSRange
        let tokens: [Token]
    }

    private var tokens: [Token] = []
    private var count: Int
    private var head: Int
    private var tail: Int
    private var isColored = false
    private(set) var isRestored = false

    init(count: Int) {
        self.count = count
        head = count
        tail = count
    }

    var isPartlyColored: Bool { isColored && head < count }

    mutating func edited(from old: [UInt16], to new: [UInt16], caret: Int) {
        guard !isRestored else { return forget() }
        let shorter = min(old.count, new.count)
        var after = 0
        let most = min(shorter, max(0, new.count - caret))
        while after < most, old[old.count - 1 - after] == new[new.count - 1 - after] { after += 1 }
        var before = 0
        while before < shorter - after, old[before] == new[before] { before += 1 }
        head = min(head, before)
        tail = min(tail, after)
    }

    mutating func forget() {
        isRestored = false
        head = 0
        tail = 0
        tokens = []
    }

    mutating func restored(to known: Painted? = nil) {
        guard let known else { return isRestored = true }
        self = FileColors(count: known.count)
        tokens = known.tokens
        isColored = true
    }

    struct Painted: Equatable, Sendable {
        let tokens: [Token]
        let count: Int
    }

    mutating func change(to next: [Token], count total: Int, most: (Int) -> Int = { $0 }) -> Change? {
        guard !isRestored else {
            self = FileColors(count: total)
            tokens = next
            isColored = true
            return nil
        }
        guard isColored || !next.isEmpty else {
            self = FileColors(count: total)
            return nil
        }
        let shift = total - count, fewer = min(tokens.count, next.count)
        var first = 0
        while first < fewer, tokens[first] == next[first], NSMaxRange(next[first].range) <= head { first += 1 }
        var last = 0
        while last < fewer - first {
            let was = tokens[tokens.count - 1 - last], now = next[next.count - 1 - last]
            guard now.kind == was.kind, now.range.length == was.range.length, now.range.location == was.range.location + shift,
                  now.range.location >= total - tail else { break }
            last += 1
        }
        let isSame = isColored && head == count && shift == 0 && first + last == next.count && next.count == tokens.count
        let start = first > 0 ? NSMaxRange(next[first - 1].range) : 0
        let whole = last > 0 ? next[next.count - last].range.location : total
        let left = next.count - last - first, most = most(left), isPart = left > most
        let end = isPart ? NSMaxRange(next[first + most - 1].range) : whole
        self = FileColors(count: total)
        tokens = next
        isColored = true
        guard !isSame, start < end else { return nil }
        if isPart {
            head = end
            tail = total - whole
        }
        return Change(range: NSRange(location: start, length: end - start),
                      tokens: Array(next[first..<(isPart ? first + most : next.count - last)]))
    }

    static func shown(_ document: WorkspaceFileDocument) -> [Token] {
        guard document.text.utf8.contains(13) else { return document.tokens }
        return document.tokens.map { token in
            let start = token.range.location, end = NSMaxRange(token.range)
            let first = start - document.line(atUTF16Offset: start), last = end - document.line(atUTF16Offset: end)
            return Token(range: NSRange(location: first + 1, length: last - first), kind: token.kind)
        }
    }
}
