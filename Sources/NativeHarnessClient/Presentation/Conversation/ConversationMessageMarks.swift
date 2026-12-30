import Foundation

struct ConversationMark: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case person
        case scheduled
        case task
    }

    let id: String
    let rowID: String
    let kind: Kind
    let text: String
    var imageCount = 0
    var sender: TaskMessage? = nil

    var isPinnable: Bool { kind != .task }

    var title: String {
        if !text.isEmpty { return text }
        switch imageCount {
        case 0: return L10n.string("Message")
        case 1: return L10n.string("Image")
        default: return L10n.format("%lld images", Int64(imageCount))
        }
    }

    static func marks(in row: ConversationTurn) -> [ConversationMark] {
        var marks: [ConversationMark] = []
        for item in row.prompt { if let mark = mark(for: item, rowID: row.id) { marks.append(mark) } }
        for item in row.work { if let mark = mark(for: item, rowID: row.id) { marks.append(mark) } }
        return marks
    }

    static func mark(for item: ConversationItem, rowID: String) -> ConversationMark? {
        guard !item.isNotice, !item.isReadByQuestionCard else { return nil }
        switch item.kind {
        case let .userMessage(text, images):
            return ConversationMark(id: item.id, rowID: rowID, kind: item.taskMessage == nil ? .person : .task,
                                    text: line(of: text), imageCount: images.count, sender: item.taskMessage)
        case let .scheduledTaskMessage(message):
            let text = line(of: message.instructions)
            return ConversationMark(id: item.id, rowID: rowID, kind: .scheduled,
                                    text: text.isEmpty ? message.claudeSchedule?.label ?? "" : text)
        default:
            return nil
        }
    }

    static func line(of text: String, limit: Int = 240) -> String {
        let line = text.split(whereSeparator: \.isNewline).lazy
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .first { !$0.isEmpty } ?? ""
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}

struct ConversationMarkReading: Equatable, Sendable {
    var pinned: Int?
    var active: Int?
}

struct ConversationMarkIndex: Sendable {
    private(set) var marks: [ConversationMark] = []
    private var lastPinnable: [Int] = []
    private var rowIDs: [String] = []
    private var rowTurns: [ConversationTurn] = []
    private var rowMarks: [[ConversationMark]] = []

    init() {}

    init(rows: [ConversationTurn]) {
        update(rows: rows)
    }

    @discardableResult
    mutating func update(rows: [ConversationTurn]) -> Bool {
        if rows.sharesStorage(with: rowTurns) { return false }
        guard rows.count == rowTurns.count else { return rebuild(rows) }
        var changed = false
        let moved = rows.withUnsafeBufferPointer { new in
            rowTurns.withUnsafeBufferPointer { old in
                (0..<new.count).filter { !new[$0].sharesStorage(with: old[$0]) }
            }
        }
        for index in moved {
            let row = rows[index]
            guard row.id == rowIDs[index] else { return rebuild(rows) }
            guard !Self.holdsTheSameMessages(row, rowTurns[index]) else { continue }
            let found = ConversationMark.marks(in: row)
            if found != rowMarks[index] {
                rowMarks[index] = found
                changed = true
            }
        }
        rowTurns = rows
        if changed { flatten() }
        return changed
    }

    private mutating func rebuild(_ rows: [ConversationTurn]) -> Bool {
        var changed = rows.count != rowTurns.count
        var nextIDs: [String] = []
        var nextMarks: [[ConversationMark]] = []
        nextIDs.reserveCapacity(rows.count)
        nextMarks.reserveCapacity(rows.count)
        for (index, row) in rows.enumerated() {
            let kept = index < rowTurns.count && rowIDs[index] == row.id
            if kept, Self.holdsTheSameMessages(row, rowTurns[index]) {
                nextMarks.append(rowMarks[index])
            } else {
                let found = ConversationMark.marks(in: row)
                if !kept || found != rowMarks[index] { changed = true }
                nextMarks.append(found)
            }
            nextIDs.append(row.id)
        }
        rowIDs = nextIDs
        rowTurns = rows
        rowMarks = nextMarks
        if changed { flatten() }
        return changed
    }

    private mutating func flatten() {
        marks = rowMarks.flatMap(\.self)
        var last = -1
        lastPinnable = marks.indices.map { index in
            if marks[index].isPinnable { last = index }
            return last
        }
    }

    private static func holdsTheSameMessages(_ row: ConversationTurn, _ earlier: ConversationTurn) -> Bool {
        row.isUnchanged(from: earlier)
            || (row.prompt.sharesStorage(with: earlier.prompt) && row.work.sharesStorage(with: earlier.work))
    }

    func reading(in geometry: ConversationRowGeometry, top: CGFloat, bottom: CGFloat, atEnd: Bool,
                 span: (String) -> ClosedRange<CGFloat>?) -> ConversationMarkReading {
        guard !marks.isEmpty, !geometry.isEmpty, bottom > top else { return ConversationMarkReading() }
        return withoutActuallyEscaping(span) { span in
            reading(MarkPlace(index: self, geometry: geometry, span: span), top: top, bottom: bottom, atEnd: atEnd)
        }
    }

    private func reading(_ place: MarkPlace, top: CGFloat, bottom: CGFloat, atEnd: Bool) -> ConversationMarkReading {
        let geometry = place.geometry
        let shown = geometry.rows(from: top, to: bottom)
        let first = place.firstMark(atOrAfterRow: shown.lowerBound)
        let end = place.firstMark(atOrAfterRow: shown.upperBound)
        var pinned: Int?
        var seen = false
        for index in first..<end where marks[index].isPinnable {
            let extent = place.extent(of: index)
            if extent.lowerBound >= bottom { break }
            if extent.upperBound > top || (extent.lowerBound == extent.upperBound && extent.lowerBound >= top) {
                seen = true
                break
            }
            pinned = index
        }
        if seen {
            pinned = nil
        } else if pinned == nil, first > 0 {
            let above = lastPinnable[first - 1]
            pinned = above >= 0 ? above : nil
        }
        let line = atEnd ? bottom - 1 : top + (bottom - top) / 2
        let lineRow = min(geometry.rows(from: line, to: line + 1).lowerBound, geometry.count - 1)
        var active = place.firstMark(atOrAfterRow: lineRow + 1) - 1
        while active >= 0, place.row(of: active) == lineRow, place.extent(of: active).lowerBound > line {
            active -= 1
        }
        return ConversationMarkReading(pinned: pinned, active: max(0, active))
    }

    private struct MarkPlace {
        let index: ConversationMarkIndex
        let geometry: ConversationRowGeometry
        let span: (String) -> ClosedRange<CGFloat>?

        func row(of mark: Int) -> Int {
            geometry.index(of: index.marks[mark].rowID) ?? Int.max
        }

        func firstMark(atOrAfterRow row: Int) -> Int {
            var low = 0, high = index.marks.count
            while low < high {
                let middle = (low + high) / 2
                if self.row(of: middle) < row { low = middle + 1 } else { high = middle }
            }
            return low
        }

        func extent(of mark: Int) -> ClosedRange<CGFloat> {
            let row = self.row(of: mark)
            guard row < geometry.count else { return .greatestFiniteMagnitude ... .greatestFiniteMagnitude }
            let top = geometry.top(ofRow: row) + geometry.leads[row]
            guard let inside = span(index.marks[mark].id) else { return top...top }
            return (top + inside.lowerBound)...(top + max(inside.lowerBound, inside.upperBound))
        }
    }
}

enum ConversationMarkWindow {
    static let slot: CGFloat = 12

    static func capacity(height: CGFloat) -> Int {
        max(1, Int((max(0, height) / 2 / slot).rounded(.down)))
    }

    static func range(count: Int, active: Int?, capacity: Int) -> Range<Int> {
        guard capacity > 0 else { return 0..<0 }
        guard count > capacity else { return 0..<count }
        let center = min(max(0, active ?? count - 1), count - 1)
        let start = min(max(0, center - capacity / 2), count - capacity)
        return start..<(start + capacity)
    }
}

struct ConversationMarkKeyboard: Equatable, Sendable {
    enum Key: Equatable, Sendable {
        case space
        case enter
        case up
        case down
        case escape
    }

    enum Effect: Equatable, Sendable {
        case handled
        case ignored
        case jump(Int)
        case loadMore
    }

    enum Focus: Hashable, Sendable {
        case rail
        case railMore
        case list(Int)
    }

    static let more = -1

    var isOpen = false
    var choice: Int?

    mutating func open(choosing choice: Int?) {
        isOpen = true
        self.choice = choice
    }

    mutating func close() {
        isOpen = false
        choice = nil
    }

    mutating func focusMoved(to focus: Focus?, pointerInside: Bool) {
        switch focus {
        case nil:
            if !pointerInside { close() }
        case let .list(index):
            if isOpen { choice = index }
        case .rail, .railMore:
            break
        }
    }

    mutating func press(_ key: Key, count: Int, active: Int?, hasMore: Bool = false) -> Effect {
        switch key {
        case .escape:
            guard isOpen else { return .ignored }
            close()
        case .enter where isOpen && choice == Self.more && hasMore:
            return .loadMore
        case .enter where isOpen && choice != nil:
            let target = choice
            close()
            return target.map(Effect.jump) ?? .handled
        case .space, .enter:
            if isOpen { close() } else { open(choosing: active ?? (count > 0 ? count - 1 : nil)) }
        case .up, .down:
            let offset = key == .up ? -1 : 1
            if isOpen {
                let lowest = hasMore ? Self.more : 0
                guard count > 0 || hasMore else { return .handled }
                choice = min(max(lowest, (choice ?? active ?? count - 1) + offset), max(lowest, count - 1))
            } else {
                guard count > 0 else { return .handled }
                return .jump(min(max(0, (active ?? count - 1) + offset), count - 1))
            }
        }
        return .handled
    }
}
