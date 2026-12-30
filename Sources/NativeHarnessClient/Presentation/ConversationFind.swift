import Foundation
import Observation

enum ConversationFindSegmentKey: Hashable, Sendable {
    case text
    case block([Int])
    case cell([Int], row: Int?, column: Int)
}

struct ConversationFindSegment: Equatable, Sendable {
    let key: ConversationFindSegmentKey
    let text: String
}

struct ConversationFindLocation: Hashable, Sendable {
    let key: ConversationFindSegmentKey
    let occurrence: Int
}

struct ConversationFindMatch: Equatable, Identifiable, Sendable {
    struct ID: Hashable, Sendable {
        let unitID: String
        let location: ConversationFindLocation
    }

    let unitID: String
    let scrollID: String
    let revealID: String?
    let location: ConversationFindLocation

    var id: ID { ID(unitID: unitID, location: location) }
}

struct ConversationFindResult: Equatable, Sendable {
    let query: String
    let matches: [ConversationFindMatch]
    let isCapped: Bool
    var hasUnreadPart = false

    static func empty(_ query: String) -> Self { Self(query: query, matches: [], isCapped: false) }
}

struct ConversationFindUnit: Equatable, Sendable {
    enum Body: Equatable, Sendable {
        case plain(String)
        case markdown(String, dialect: TranscriptMarkdownDialect = .standard)
    }

    let id: String
    let scrollID: String
    let revealID: String?
    let body: Body
}

enum ConversationFindSource: Equatable, Sendable {
    case conversation(ConversationPresentation)

    var units: [ConversationFindUnit] {
        switch self {
        case let .conversation(presentation):
            Self.conversationUnits(presentation)
        }
    }

    var hasUnreadPart: Bool {
        switch self {
        case let .conversation(presentation):
            switch presentation.earlier {
            case .provider, .providerFile: true
            case .none, .local: false
            }
        }
    }

    private static func conversationUnits(_ presentation: ConversationPresentation) -> [ConversationFindUnit] {
        var units: [ConversationFindUnit] = []
        let dialect = TranscriptMarkdownDialect(messagesOf: presentation.harness)
        for turn in presentation.turns {
            for item in turn.prompt where !item.isReadByQuestionCard {
                if let text = item.sentText, !text.isEmpty {
                    units.append(.init(id: item.id, scrollID: turn.id, revealID: nil, body: .plain(text)))
                }
            }
            let kept = Set(turn.workKeptWhenFolded.map(\.id))
            for item in turn.work {
                let revealID = kept.contains(item.id) ? nil : turn.id
                switch item.kind {
                case let .commentary(text, _), let .answer(text, _):
                    units.append(.init(id: item.id, scrollID: turn.id, revealID: revealID,
                                       body: .markdown(text, dialect: dialect)))
                case .userMessage where item.isReadByQuestionCard:
                    break
                case .userMessage, .scheduledTaskMessage:
                    if let text = item.sentText, !text.isEmpty {
                        units.append(.init(id: item.id, scrollID: turn.id, revealID: revealID, body: .plain(text)))
                    }
                default:
                    break
                }
            }
            for item in turn.answers {
                if case let .answer(text, _) = item.kind {
                    units.append(.init(id: item.id, scrollID: turn.id, revealID: nil, body: .markdown(text, dialect: dialect)))
                }
            }
        }
        return units
    }
}

struct ConversationFindSegmentCache: Sendable {
    private struct Entry: Sendable {
        let body: ConversationFindUnit.Body
        let segments: [ConversationFindSegment]
    }

    private var entries: [String: Entry] = [:]

    var count: Int { entries.count }

    mutating func segments(for unit: ConversationFindUnit) -> [ConversationFindSegment] {
        if let entry = entries[unit.id], entry.body == unit.body { return entry.segments }
        let segments = ConversationFindEngine.segments(for: unit.body)
        entries[unit.id] = Entry(body: unit.body, segments: segments)
        return segments
    }

    mutating func retain(_ ids: Set<String>) {
        entries = entries.filter { ids.contains($0.key) }
    }
}

enum ConversationFindEngine {
    static let matchLimit = 1_000

    static func normalized(_ query: String) -> String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func occurrences(of query: String, in text: String, limit: Int = .max) -> [NSRange] {
        guard !query.isEmpty, limit > 0 else { return [] }
        let string = text as NSString
        var ranges: [NSRange] = []
        var location = 0
        while location < string.length, ranges.count < limit {
            let found = string.range(of: query, options: [.caseInsensitive],
                                     range: NSRange(location: location, length: string.length - location))
            guard found.location != NSNotFound, found.length > 0 else { break }
            ranges.append(found)
            location = NSMaxRange(found)
        }
        return ranges
    }

    static func position(of range: NSRange, in text: NSString, byLine: Bool = false) -> Double {
        guard text.length > 0 else { return 0.5 }
        guard byLine else { return (Double(range.location) + Double(range.length) / 2) / Double(text.length) }
        let before = text.substring(to: range.location)
        let line = before.reduce(0) { $1.isNewline ? $0 + 1 : $0 }
        let lines = (text as String).reduce(1) { $1.isNewline ? $0 + 1 : $0 }
        return (Double(line) + 0.5) / Double(lines)
    }

    static func segments(for body: ConversationFindUnit.Body) -> [ConversationFindSegment] {
        switch body {
        case let .plain(text): [ConversationFindSegment(key: .text, text: text)]
        case let .markdown(source, dialect): markdownSegments(source, dialect: dialect)
        }
    }

    static func markdownSegments(_ source: String, dialect: TranscriptMarkdownDialect = .standard) -> [ConversationFindSegment] {
        var segments: [ConversationFindSegment] = []
        func visit(_ blocks: [TranscriptMarkdownBlock], path: [Int]) {
            for (index, block) in blocks.enumerated() {
                let path = path + [index]
                switch block {
                case let .paragraph(text), let .heading(_, text):
                    segments.append(.init(key: .block(path), text: text.plainText))
                case let .unorderedList(items, _), let .orderedList(_, items, _):
                    for (offset, item) in items.enumerated() { visit(item.blocks, path: path + [offset]) }
                case let .blockQuote(quoted):
                    visit(quoted, path: path)
                case let .code(_, text), let .mermaid(text):
                    segments.append(.init(key: .block(path), text: PathRules.current.isWindows ? text : TranscriptCodeWindow(text).text))
                case let .table(headers, rows, _):
                    for (column, header) in headers.enumerated() {
                        segments.append(.init(key: .cell(path, row: nil, column: column), text: header.plainText))
                    }
                    for (row, cells) in rows.enumerated() {
                        for (column, cell) in cells.prefix(headers.count).enumerated() {
                            segments.append(.init(key: .cell(path, row: row, column: column), text: cell.plainText))
                        }
                    }
                case .divider:
                    break
                case let .details(summary, _, inside):
                    segments.append(.init(key: .block(path), text: summary))
                    visit(inside, path: path)
                case .suggestedTask, .reviewComments, .visualization, .pictures, .questions:
                    break
                }
            }
        }
        visit(TranscriptMarkdownDocument(source, dialect: dialect).blocks, path: [])
        return segments
    }

    static func search(_ query: String, units: [ConversationFindUnit], cache: inout ConversationFindSegmentCache,
                       limit: Int = matchLimit) -> ConversationFindResult {
        guard !query.isEmpty else { return .empty(query) }
        var matches: [ConversationFindMatch] = []
        var isCapped = false
        units: for (index, unit) in units.enumerated() {
            if index % 64 == 0, Task.isCancelled { break }
            for segment in cache.segments(for: unit) {
                let hits = occurrences(of: query, in: segment.text, limit: limit - matches.count + 1)
                for occurrence in hits.indices {
                    guard matches.count < limit else {
                        isCapped = true
                        break units
                    }
                    matches.append(ConversationFindMatch(
                        unitID: unit.id, scrollID: unit.scrollID, revealID: unit.revealID,
                        location: ConversationFindLocation(key: segment.key, occurrence: occurrence)
                    ))
                }
            }
        }
        return ConversationFindResult(query: query, matches: matches, isCapped: isCapped)
    }

    @concurrent
    static func search(_ query: String, in source: ConversationFindSource?, cache: ConversationFindSegmentCache,
                       limit: Int = matchLimit) async -> (result: ConversationFindResult, cache: ConversationFindSegmentCache) {
        var cache = cache
        let units = source?.units ?? []
        var result = search(query, units: units, cache: &cache, limit: limit)
        result.hasUnreadPart = source?.hasUnreadPart == true
        if !Task.isCancelled { cache.retain(Set(units.map(\.id))) }
        return (result, cache)
    }
}

@MainActor @Observable
final class ConversationFindSlot {
    enum Key: Hashable {
        case unit(String)
        case container(String)
    }

    fileprivate(set) var query: String?
    fileprivate(set) var active: ConversationFindLocation?
    fileprivate(set) var revealToken = 0
}

struct ConversationFindScrollRequest: Equatable {
    let token: Int
    let scrollID: String
}

@MainActor @Observable
final class ConversationFindModel {
    enum SearchReason: Equatable {
        case typing
        case submit
        case contentChanged
    }

    private(set) var isPresented = false
    var query = "" {
        didSet { if query != oldValue { queryDidChange() } }
    }
    private(set) var result: ConversationFindResult?
    private(set) var activeIndex: Int?
    private(set) var isSearching = false
    private(set) var focusRequest = 0
    private(set) var scrollRequest: ConversationFindScrollRequest?

    @ObservationIgnored var debounce: Duration = .milliseconds(150)
    @ObservationIgnored private var source: ConversationFindSource?
    @ObservationIgnored private var hasLetSourceGo = false
    @ObservationIgnored private var cache = ConversationFindSegmentCache()
    @ObservationIgnored private var slots: [ConversationFindSlot.Key: ConversationFindSlot] = [:]
    @ObservationIgnored private var markedUnits: Set<String> = []
    @ObservationIgnored private var activeUnit: String?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var contentChangedDuringSearch = false
    @ObservationIgnored private var scrollToken = 0
    @ObservationIgnored private var returnFocus: (@MainActor () -> Bool)?
    @ObservationIgnored private var centeredScrollToken: Int?

    var normalizedQuery: String { ConversationFindEngine.normalized(query) }

    var activeMatch: ConversationFindMatch? {
        guard let result, let activeIndex, result.matches.indices.contains(activeIndex) else { return nil }
        return result.matches[activeIndex]
    }

    var currentResult: ConversationFindResult? {
        guard let result, result.query == normalizedQuery else { return nil }
        return result
    }

    var hasMatches: Bool { !(result?.matches.isEmpty ?? true) }

    var statusText: String {
        guard let result = currentResult else { return "" }
        guard !result.matches.isEmpty else {
            return L10n.string(result.hasUnreadPart ? "0 results in the loaded messages" : "0 results")
        }
        let active = Int64((activeIndex ?? 0) + 1)
        let count = Int64(result.matches.count)
        return result.isCapped
            ? L10n.format("%lld / %lld+ results", active, count)
            : L10n.format(count == 1 ? "%lld / %lld result" : "%lld / %lld results", active, count)
    }

    func open(selection: String? = nil, returnFocus: (@MainActor () -> Bool)? = nil) {
        if !isPresented {
            isPresented = true
            self.returnFocus = returnFocus
        }
        if let selection = selection.map(ConversationFindEngine.normalized), !selection.isEmpty,
           !selection.contains(where: \.isNewline) {
            query = selection
        }
        if !normalizedQuery.isEmpty, currentResult == nil, searchTask == nil { scheduleSearch(.typing) }
        focusRequest += 1
    }

    @discardableResult
    func close() -> Bool {
        guard isPresented else { return false }
        isPresented = false
        query = ""
        cancelSearch()
        result = nil
        activeIndex = nil
        scrollRequest = nil
        source = nil
        hasLetSourceGo = false
        cache = ConversationFindSegmentCache()
        updateMarks()
        for slot in slots.values where slot.revealToken != 0 { slot.revealToken = 0 }
        let restore = returnFocus
        returnFocus = nil
        return restore?() ?? false
    }

    func next() { move(by: 1) }

    func previous() { move(by: -1) }

    func submit(backward: Bool = false) {
        guard isPresented, !normalizedQuery.isEmpty else { return }
        guard currentResult != nil else {
            scheduleSearch(.submit, delay: .zero)
            return
        }
        move(by: backward ? -1 : 1)
    }

    func updateSource(_ source: ConversationFindSource) {
        let isFirst = self.source == nil && !hasLetSourceGo
        hasLetSourceGo = false
        self.source = source
        guard isPresented, !normalizedQuery.isEmpty else { return }
        scheduleSearch(isFirst || currentResult == nil ? .typing : .contentChanged)
    }

    func letSourceGo() {
        guard source != nil else { return }
        cancelSearch()
        source = nil
        hasLetSourceGo = true
        cache = ConversationFindSegmentCache()
    }

    func claimCentering(_ token: Int) -> Bool {
        guard centeredScrollToken != token else { return false }
        centeredScrollToken = token
        return true
    }

    func slot(for key: ConversationFindSlot.Key) -> ConversationFindSlot {
        if let slot = slots[key] { return slot }
        let slot = ConversationFindSlot()
        slots[key] = slot
        return slot
    }

    func waitForSearch() async {
        while let task = searchTask { await task.value }
    }

    private func queryDidChange() {
        guard !normalizedQuery.isEmpty else {
            cancelSearch()
            result = nil
            activeIndex = nil
            updateMarks()
            return
        }
        guard isPresented else { return }
        isSearching = true
        scheduleSearch(.typing)
    }

    private func scheduleSearch(_ reason: SearchReason, delay: Duration? = nil) {
        if reason == .contentChanged, searchTask != nil {
            contentChangedDuringSearch = true
            return
        }
        searchTask?.cancel()
        generation += 1
        let generation = generation
        let delay = delay ?? debounce
        if reason != .contentChanged { isSearching = true }
        searchTask = Task { [weak self] in
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            await self?.runSearch(reason, generation: generation)
        }
    }

    private func runSearch(_ reason: SearchReason, generation: Int) async {
        guard generation == self.generation else { return }
        contentChangedDuringSearch = false
        let outcome = await ConversationFindEngine.search(normalizedQuery, in: source, cache: cache)
        guard !Task.isCancelled, generation == self.generation, isPresented else { return }
        cache = outcome.cache
        searchTask = nil
        isSearching = false
        apply(outcome.result, reason: reason)
        if contentChangedDuringSearch { scheduleSearch(.contentChanged) }
    }

    private func cancelSearch() {
        searchTask?.cancel()
        searchTask = nil
        generation += 1
        contentChangedDuringSearch = false
        isSearching = false
    }

    private func apply(_ result: ConversationFindResult, reason: SearchReason) {
        let previous = activeMatch
        let previousIndex = activeIndex
        self.result = result
        let count = result.matches.count
        if count == 0 {
            activeIndex = nil
        } else {
            switch reason {
            case .typing:
                activeIndex = previousIndex.flatMap { $0 < count ? $0 : nil } ?? 0
            case .submit:
                activeIndex = 0
            case .contentChanged:
                activeIndex = previous.flatMap { match in result.matches.firstIndex { $0.id == match.id } }
                    ?? previousIndex.map { min($0, count - 1) } ?? 0
            }
        }
        updateMarks()
        if reason != .contentChanged { requestScroll() }
    }

    private func move(by offset: Int) {
        guard isPresented, let result, !result.matches.isEmpty else { return }
        let count = result.matches.count
        let start = activeIndex ?? (offset > 0 ? -1 : 0)
        activeIndex = ((start + offset) % count + count) % count
        updateMarks()
        requestScroll()
    }

    private func requestScroll() {
        guard let match = activeMatch else { return }
        if let reveal = match.revealID { slot(for: .container(reveal)).revealToken += 1 }
        scrollToken += 1
        scrollRequest = ConversationFindScrollRequest(token: scrollToken, scrollID: match.scrollID)
    }

    private func updateMarks() {
        let marked = result?.query
        let units = Set(result?.matches.map(\.unitID) ?? [])
        for id in markedUnits.subtracting(units) {
            let slot = slot(for: .unit(id))
            if slot.query != nil { slot.query = nil }
        }
        for id in units {
            let slot = slot(for: .unit(id))
            if slot.query != marked { slot.query = marked }
        }
        markedUnits = units

        let active = activeMatch
        if let previous = activeUnit, previous != active?.unitID {
            let slot = slot(for: .unit(previous))
            if slot.active != nil { slot.active = nil }
        }
        if let active {
            let slot = slot(for: .unit(active.unitID))
            if slot.active != active.location { slot.active = active.location }
        }
        activeUnit = active?.unitID
    }
}
