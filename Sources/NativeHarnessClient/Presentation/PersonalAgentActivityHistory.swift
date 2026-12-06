import Foundation

struct PersonalAgentActivityHistory: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case loading
        case loaded
        case missing
        case failed(PersonalAgentFailure)
    }

    static let initialTurnCount = 5
    static let itemPageSize = 100
    static let maximumPageBytes = 8 * 1024 * 1024

    let threadID: String
    var phase: Phase = .loading
    var state = CodexTaskState.empty
    var isLoadingEarlierTurns = false
    var earlierTurnsFailure: PersonalAgentFailure?
    var loadingItems: Set<String> = []
    var itemFailures: [String: PersonalAgentFailure] = [:]
    var unreadTurns: Set<String> = []
    private var turnCursors: Set<String> = []
    private var itemCursors: [String: Set<String>] = [:]

    init(threadID: String) { self.threadID = threadID }

    var turns: [CodexTurnState] { state.thread?.turns ?? [] }
    var hasEarlierTurns: Bool { state.thread?.turnsNextCursor != nil }
    var isEmpty: Bool { phase == .loaded && turns.isEmpty && !hasEarlierTurns }
    var isPartial: Bool { !itemFailures.isEmpty }
    var isComplete: Bool {
        phase == .loaded && !hasEarlierTurns && unreadTurns.isEmpty && itemFailures.isEmpty
            && turns.allSatisfy { $0.itemsNextCursor == nil }
    }

    mutating func begin(_ thread: CodexThreadState) {
        var thread = thread
        thread.turns = []
        thread.turnsNextCursor = nil
        state = CodexTaskState(thread: thread)
        phase = .loaded
        turnCursors = []
        itemCursors = [:]
        unreadTurns = []
        itemFailures = [:]
        loadingItems = []
        earlierTurnsFailure = nil
    }

    @discardableResult
    mutating func apply(turns page: CodexTurnPage, after cursor: String?) throws -> [String] {
        guard state.thread != nil else { throw PersonalAgentFailure.invalidResponse }
        if let next = page.nextCursor {
            if let cursor { turnCursors.insert(cursor) }
            guard next != cursor, !turnCursors.contains(next) else { throw PersonalAgentFailure.invalidResponse }
        }
        let known = Set(turns.map(\.id))
        let added = page.turns.filter { !known.contains($0.id) }
        if added.isEmpty, page.nextCursor != nil { throw PersonalAgentFailure.invalidResponse }
        CodexTaskReducer().mergeTurnPage(
            CodexTurnPage(turns: added, nextCursor: page.nextCursor, backwardsCursor: page.backwardsCursor),
            prepending: cursor != nil, into: &state
        )
        for id in added.map(\.id) { setItemsCursor(nil, of: id) }
        unreadTurns.formUnion(added.map(\.id))
        return added.map(\.id)
    }

    mutating func apply(items page: CodexItemPage, of turnID: String, after cursor: String?) throws {
        guard turns.contains(where: { $0.id == turnID }),
              page.entries.allSatisfy({ $0.turnID == turnID }) else { throw PersonalAgentFailure.invalidResponse }
        var seen = itemCursors[turnID] ?? []
        if let next = page.nextCursor {
            if let cursor { seen.insert(cursor) }
            guard next != cursor, !seen.contains(next), !page.entries.isEmpty else {
                throw PersonalAgentFailure.invalidResponse
            }
        }
        itemCursors[turnID] = seen
        CodexTaskReducer().mergeItemPage(
            CodexItemPage(entries: page.entries.map { .init(turnID: $0.turnID, item: Self.readOnly($0.item)) },
                          nextCursor: page.nextCursor, backwardsCursor: page.backwardsCursor),
            into: &state
        )
        setItemsCursor(page.nextCursor, of: turnID)
        unreadTurns.remove(turnID)
        itemFailures[turnID] = nil
    }

    private mutating func setItemsCursor(_ cursor: String?, of turnID: String) {
        guard let index = state.thread?.turns.firstIndex(where: { $0.id == turnID }) else { return }
        state.thread?.turns[index].itemsNextCursor = cursor
        state.thread?.turns[index].itemsView = cursor == nil ? .full : .summary
    }

    func itemsToRead(of turnID: String) -> (cursor: String?, more: Bool) {
        if unreadTurns.contains(turnID) { return (nil, true) }
        let cursor = turns.first { $0.id == turnID }?.itemsNextCursor
        return (cursor, cursor != nil)
    }

    static func thread(_ value: JSONValue, id: String) throws -> CodexThreadState {
        guard case var .object(fields)? = value["thread"], fields["id"]?.stringValue == id else {
            throw PersonalAgentFailure.invalidResponse
        }
        fields["turns"] = .array([])
        guard let thread = CodexTaskDecoder().thread(from: .object(fields)) else {
            throw PersonalAgentFailure.invalidResponse
        }
        return thread
    }

    static func turnPage(_ value: JSONValue) throws -> CodexTurnPage {
        guard case let .array(data)? = value["data"] else { throw PersonalAgentFailure.invalidResponse }
        var ids = Set<String>()
        let decoder = CodexTaskDecoder()
        let turns = try data.map { turn -> CodexTurnState in
            guard let id = turn["id"]?.stringValue, !id.isEmpty, ids.insert(id).inserted,
                  var decoded = decoder.turn(from: turn, fallbackID: id) else {
                throw PersonalAgentFailure.invalidResponse
            }
            decoded.items = []
            return decoded
        }
        return CodexTurnPage(turns: turns.reversed(), nextCursor: try cursor(value["nextCursor"]),
                             backwardsCursor: try cursor(value["backwardsCursor"]))
    }

    static func itemPage(_ value: JSONValue, turnID: String) throws -> CodexItemPage {
        guard case let .array(data)? = value["data"] else { throw PersonalAgentFailure.invalidResponse }
        let decoder = CodexTaskDecoder()
        let entries = try data.map { entry -> CodexItemPageEntry in
            let item: JSONValue
            if let wrapped = entry["item"] {
                guard entry["turnId"]?.stringValue == turnID else { throw PersonalAgentFailure.invalidResponse }
                item = wrapped
            } else {
                item = entry
            }
            guard let id = item["id"]?.stringValue, !id.isEmpty else { throw PersonalAgentFailure.invalidResponse }
            return .init(turnID: turnID, item: decoder.item(from: item, fallbackID: id, lifecycle: .historical))
        }
        return CodexItemPage(entries: entries, nextCursor: try cursor(value["nextCursor"]),
                             backwardsCursor: try cursor(value["backwardsCursor"]))
    }

    private static func cursor(_ value: JSONValue?) throws -> String? {
        switch value {
        case .null?: return nil
        case let .string(text)?: return text.isEmpty ? nil : text
        default: throw PersonalAgentFailure.invalidResponse
        }
    }

    static func opensLink(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    private static func namesAFile(_ part: JSONValue) -> Bool {
        switch part["type"]?.stringValue {
        case "localImage": return true
        case "image":
            let scheme = part["url"]?.stringValue.flatMap(URL.init(string:))?.scheme?.lowercased() ?? ""
            return !["http", "https", "data"].contains(scheme)
        default: return false
        }
    }

    static func readOnly(_ item: CodexItemState) -> CodexItemState {
        var item = item
        switch item.content {
        case .imageView:
            item.content = .unknown(type: "imageView", raw: item.raw)
        case let .imageGeneration(image) where image.savedPath != nil:
            item.content = image.result.isEmpty
                ? .unknown(type: "imageGeneration", raw: item.raw)
                : .imageGeneration(CodexImageGenerationItem(status: image.status, result: image.result,
                                                            revisedPrompt: image.revisedPrompt, savedPath: nil,
                                                            failure: image.failure))
        case let .userMessage(message) where message.content.contains(where: namesAFile):
            item.content = .unknown(type: "userMessage", raw: item.raw)
        default:
            break
        }
        return item
    }
}
