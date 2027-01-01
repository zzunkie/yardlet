import Foundation

struct ConversationMarkFeed {
    struct Row: Equatable {
        var height: CGFloat
        var spans: [String: ClosedRange<CGFloat>] = [:]

        init(height: CGFloat, spans: [String: ClosedRange<CGFloat>] = [:]) {
            self.height = height
            self.spans = spans
        }

        init?(_ parts: [CGFloat], lead: CGFloat, spacing: CGFloat, height: CGFloat, messages: [(id: String, part: Int)]) {
            guard height > 0 else { return nil }
            self.init(height: height)
            var top = lead
            var tops: [CGFloat] = []
            for part in parts {
                tops.append(top)
                if part > 0 { top += part + spacing }
            }
            for message in messages {
                guard parts.indices.contains(message.part), parts[message.part] > 0 else { return nil }
                spans[message.id] = tops[message.part]...(tops[message.part] + parts[message.part])
            }
        }
    }

    static let estimate: CGFloat = 240

    private var index = ConversationMarkIndex()
    private var geometry = ConversationRowGeometry()
    private var placed: [String: Row] = [:]
    private var spans: [String: ClosedRange<CGFloat>] = [:]
    private var reading = ConversationMarkReading()

    var marks: [ConversationMark] { index.marks }
    var active: Int? { reading.active.flatMap { marks.indices.contains($0) ? $0 : nil } }
    var pinned: ConversationMark? { reading.pinned.flatMap { marks.indices.contains($0) ? marks[$0] : nil } }

    @discardableResult
    mutating func update(rows: [ConversationTurn]) -> Bool {
        let changed = index.update(rows: rows)
        let ids = rows.map(\.id)
        guard ids != geometry.ids else { return changed }
        let kept = Set(ids)
        placed = placed.filter { kept.contains($0.key) }
        spans = placed.values.reduce(into: [:]) { $0.merge($1.spans) { _, last in last } }
        geometry.setRows(ids, heights: ids.map { placed[$0]?.height ?? Self.estimate })
        if rows.isEmpty { reading = ConversationMarkReading() }
        return changed
    }

    mutating func place(_ row: Row, of id: String) {
        guard let place = geometry.index(of: id), placed[id] != row else { return }
        for message in placed[id]?.spans.keys ?? [:].keys { spans[message] = nil }
        placed[id] = row
        spans.merge(row.spans) { _, last in last }
        geometry.setHeight(row.height, ofRow: place)
    }

    mutating func read(below first: String, by offset: CGFloat, viewport: CGFloat, atEnd: Bool) {
        guard let row = geometry.index(of: first) else { return }
        let top = geometry.top(ofRow: row) + offset
        reading = index.reading(in: geometry, top: top, bottom: top + viewport, atEnd: atEnd) { [spans] in spans[$0] }
    }
}
