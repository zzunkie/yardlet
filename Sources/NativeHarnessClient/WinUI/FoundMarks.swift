import Foundation

struct FoundMarks {
    static let most = 500

    private var drawn: [ConversationFindSegmentKey: Int] = [:]
    private(set) var count = 0

    mutating func forget(_ key: ConversationFindSegmentKey) {
        count -= drawn.removeValue(forKey: key) ?? 0
    }

    mutating func take(_ key: ConversationFindSegmentKey, active: Int?,
                       of find: (_ limit: Int) -> [NSRange]) -> (active: NSRange?, others: [NSRange]) {
        forget(key)
        let room = active == nil ? max(0, Self.most - count) : Self.most
        guard room > 0 else { return (nil, []) }
        let first = max(0, (active ?? 0) - room / 2)
        var others = Array(find(first + room).dropFirst(first))
        drawn[key] = others.count
        count += others.count
        let place = active.map { $0 - first }.flatMap { others.indices.contains($0) ? $0 : nil }
        return (place.map { others.remove(at: $0) }, others)
    }
}
