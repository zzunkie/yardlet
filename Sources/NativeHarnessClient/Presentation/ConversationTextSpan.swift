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

    static func whole(_ index: Int, in text: String) -> Int {
        let text = text as NSString
        guard index > 0, index < text.length else { return min(max(index, 0), text.length) }
        return text.rangeOfComposedCharacterSequence(at: index).location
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
