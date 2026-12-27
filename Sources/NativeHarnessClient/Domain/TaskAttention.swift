import Foundation
import YardletAgentTools

enum TaskPendingRequest: Equatable, Sendable {
    case approval
    case input
}

struct TaskAttentionDetail: Equatable, Sendable {
    var pendingRequest: TaskPendingRequest?
    var usageLimit: HarnessRateLimit?
    var errorMessage: String?
    var idleRequest: TaskPendingRequest?
    var isReconnecting = false
    var browserWait: BrowserPersonWait?

    static let none = TaskAttentionDetail()

    var leavesOnlyAResult: Bool {
        pendingRequest == nil && idleRequest == nil && usageLimit == nil && errorMessage == nil && !isReconnecting
            && browserWait == nil
    }

    static func reading(_ entries: [TranscriptEntry]) -> TaskAttentionDetail {
        var detail = TaskAttentionDetail()
        for entry in entries.reversed() {
            switch entry.content {
            case .user:
                if entry.joinsRunningTurn == true { continue }
                return detail
            case let .permission(request, state) where state == .pending:
                let kind: TaskPendingRequest = request.structured?.takesAnswer == true ? .input : .approval
                if detail.pendingRequest != .approval { detail.pendingRequest = kind }
            case let .usageLimit(limit):
                if detail.usageLimit == nil { detail.usageLimit = limit }
            case let .error(message, _, _):
                if detail.errorMessage == nil { detail.errorMessage = message }
            default:
                break
            }
        }
        return detail
    }

    static func reading(_ state: CodexTaskState) -> TaskAttentionDetail {
        var detail = TaskAttentionDetail()
        if let activeTurn = state.activeTurnID {
            func isOpen(_ turnID: String?) -> Bool { turnID == nil || turnID == activeTurn }
            let requests = state.serverRequestsByID.values.filter { $0.resolution == .pending && isOpen($0.turnID) }
            if requests.contains(where: \.kind.isApproval)
                || state.approvalsByID.values.contains(where: { $0.resolution == .pending && isOpen($0.turnID) }) {
                detail.pendingRequest = .approval
            } else if requests.contains(where: { $0.kind == .toolUserInput || $0.kind == .mcpElicitation }) {
                detail.pendingRequest = .input
            }
        }
        if let last = state.thread?.turns.last, last.status != .inProgress {
            switch CodexConversationProjection.outcome(last) {
            case let .usageLimit(limit, _)?: detail.usageLimit = limit
            case let .error(error)?: detail.errorMessage = CodexTurnErrorPresentation(last.error)?.text ?? error.message
            case nil: break
            }
        }
        return detail
    }

    static func answerLine(_ entries: [TranscriptEntry],
                           reading: (String, String) -> String? = { firstLine($1) }) -> String? {
        for entry in entries.reversed() {
            switch entry.content {
            case .user where entry.joinsRunningTurn != true: return nil
            case let .assistant(text, isStreaming: false):
                if let line = reading(entry.id.uuidString, text) { return line }
            default: break
            }
        }
        return nil
    }

    static func answerLine(_ state: CodexTaskState,
                           reading: (String, String) -> String? = { firstLine($1) }) -> String? {
        for item in state.thread?.turns.last?.items.reversed() ?? [] where item.lifecycle != .inProgress {
            if case let .agentMessage(message) = item.content, !message.isDeliveredAsync,
               let line = reading(item.id, message.text) { return line }
        }
        return nil
    }

    static func firstLine(_ text: String) -> String? {
        var rest = text[...]
        var found: String?
        while found == nil, !rest.isEmpty {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let line = rest[..<end].trimmingCharacters(in: .whitespaces)
            if !line.isEmpty, !line.hasPrefix("```") { found = line }
            rest = end < rest.endIndex ? rest[rest.index(after: end)...] : rest[rest.endIndex...]
        }
        guard let line = found else { return nil }
        let unmarked = blockMarks.stringByReplacingMatches(
            in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "")
        let inline = unmarked.contains(where: inlineMarks.contains) ? TranscriptInlineContent(line: unmarked).plainText : unmarked
        let words = inline.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !words.isEmpty else { return nil }
        return words.count > 240 ? String(words.prefix(240)) + "…" : words
    }

    private static let blockMarks = try! NSRegularExpression(
        pattern: #"^(#{1,6}\s+|>\s*|[-*+]\s+|\d+[.)]\s+)+"#)
    private static let inlineMarks: Set<Character> = ["*", "_", "`", "[", "]", "<", "\\", "&", "~"]

    func merged(over other: TaskAttentionDetail) -> TaskAttentionDetail {
        TaskAttentionDetail(
            pendingRequest: pendingRequest ?? other.pendingRequest,
            usageLimit: usageLimit ?? other.usageLimit,
            errorMessage: errorMessage ?? other.errorMessage,
            idleRequest: idleRequest ?? other.idleRequest,
            isReconnecting: isReconnecting || other.isReconnecting,
            browserWait: browserWait ?? other.browserWait
        )
    }
}

struct TaskLatestTurn: Equatable, Sendable {
    var startedAt: Date?
    var suggestions: [TaskAttentionSuggestion] = []

    static func reading(_ entries: [TranscriptEntry]) -> TaskLatestTurn {
        var turn = TaskLatestTurn()
        for entry in entries.reversed() {
            switch entry.content {
            case .user:
                if entry.joinsRunningTurn == true { continue }
                turn.startedAt = entry.recordedAt
                return turn
            case let .activity(activity, _) where activity.kind.hasSuffix(TaskSuggestionToolCatalog.spawnTask)
                || activity.title.hasSuffix(TaskSuggestionToolCatalog.spawnTask):
                if let suggestion = ConversationTaskSuggestionProjection.suggestion(from: activity) {
                    turn.suggestions.insert(TaskAttentionSuggestion(suggestion), at: 0)
                }
            default:
                break
            }
        }
        return turn
    }

    static func reading(_ state: CodexTaskState) -> TaskLatestTurn {
        var turn = TaskLatestTurn()
        guard let last = state.thread?.turns.last else { return turn }
        turn.startedAt = last.startedAt
        for item in last.items.reversed() where item.lifecycle != .inProgress {
            if case let .mcpToolCall(tool) = item.content,
               let suggestion = ConversationTaskSuggestionProjection.suggestion(from: tool) {
                turn.suggestions.insert(TaskAttentionSuggestion(suggestion), at: 0)
            }
        }
        return turn
    }

    func merged(over other: TaskLatestTurn) -> TaskLatestTurn {
        TaskLatestTurn(startedAt: startedAt ?? other.startedAt,
                       suggestions: suggestions.isEmpty ? other.suggestions : suggestions)
    }
}

struct TaskAttentionSuggestion: Equatable, Sendable {
    let id: String
    let title: String

    init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    init(_ suggestion: ConversationTaskSuggestion) {
        self.init(id: suggestion.id, title: suggestion.title ?? L10n.string("Untitled task"))
    }
}

enum TaskAttentionState: Int, Comparable, Sendable {
    case waiting = 0
    case unread = 1
    case active = 2
    case idle = 3

    var needsAttention: Bool { self == .waiting || self == .unread }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

struct TaskAttentionPlace: Equatable, Sendable {
    var state: TaskAttentionState
    var recency: Date
}

enum TaskAttentionProjection {
    static func state(
        of session: SessionRecord,
        detail: TaskAttentionDetail? = nil,
        isShellBusy: Bool = false
    ) -> TaskAttentionState {
        if waitingRequest(of: session, detail: detail) != nil || detail?.browserWait != nil { return .waiting }
        if session.status == .running || detail?.isReconnecting == true { return .active }
        if session.hasUnreadUpdate, !session.isParentRead { return .unread }
        if isShellBusy { return .active }
        return .idle
    }

    static func waitingRequest(of session: SessionRecord, detail: TaskAttentionDetail?) -> TaskPendingRequest? {
        switch session.status {
        case .waitingForApproval: detail?.pendingRequest ?? .approval
        case .running: detail?.pendingRequest
        case .ready, .completed, .failed: detail?.idleRequest
        }
    }

    static func endedWithResult(_ session: SessionRecord, detail: TaskAttentionDetail?) -> Bool {
        (session.status == .ready || session.status == .completed) && session.completionState == .completed
            && (detail ?? .none).leavesOnlyAResult
    }

    static func place(
        of session: SessionRecord,
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = []
    ) -> TaskAttentionPlace {
        TaskAttentionPlace(
            state: state(of: session, detail: details[session.id], isShellBusy: shellBusy.contains(session.id)),
            recency: session.updatedAt
        )
    }

    static func nextSession(
        in sessions: [SessionRecord],
        excluding current: UUID?,
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = []
    ) -> UUID? {
        ordered(sessions.filter { $0.id != current }, details: details, shellBusy: shellBusy)
            .first { $0.place.state.needsAttention }?
            .session.id
    }

    static func needsAttention(
        _ session: SessionRecord,
        detail: TaskAttentionDetail? = nil,
        isShellBusy: Bool = false
    ) -> Bool {
        state(of: session, detail: detail, isShellBusy: isShellBusy).needsAttention
    }

    static func count(
        in sessions: [SessionRecord],
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = []
    ) -> Int {
        sessions.reduce(0) { total, session in
            total + (needsAttention(session, detail: details[session.id],
                                    isShellBusy: shellBusy.contains(session.id)) ? 1 : 0)
        }
    }

    static func waitingCount(in sessions: [SessionRecord], details: [UUID: TaskAttentionDetail]) -> Int {
        sessions.count { state(of: $0, detail: details[$0.id]) == .waiting }
    }

    static func attentionList(
        in sessions: [SessionRecord],
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = []
    ) -> [SessionRecord] {
        ordered(sessions, details: details, shellBusy: shellBusy)
            .filter { $0.place.state.needsAttention }
            .map(\.session)
    }

    static func activityList(
        in sessions: [SessionRecord],
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = [],
        kept: [UUID: TaskAttentionPlace] = [:]
    ) -> [SessionRecord] {
        ordered(sessions, details: details, shellBusy: shellBusy, kept: kept)
            .filter { $0.place.state != .idle }
            .map(\.session)
    }

    static func places(
        of sessions: [SessionRecord],
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = [],
        kept: [UUID: TaskAttentionPlace] = [:]
    ) -> [UUID: TaskAttentionPlace] {
        var places = kept
        for entry in ordered(sessions, details: details, shellBusy: shellBusy, kept: kept)
        where entry.place.state != .idle {
            places[entry.session.id] = entry.place
        }
        return places
    }

    private static func ordered(
        _ sessions: [SessionRecord],
        details: [UUID: TaskAttentionDetail],
        shellBusy: Set<UUID>,
        kept: [UUID: TaskAttentionPlace] = [:]
    ) -> [(session: SessionRecord, place: TaskAttentionPlace)] {
        sessions
            .map { session in
                (session, kept[session.id] ?? place(of: session, details: details, shellBusy: shellBusy))
            }
            .sorted { lhs, rhs in
                if lhs.1.state != rhs.1.state { return lhs.1.state < rhs.1.state }
                if lhs.1.recency != rhs.1.recency { return lhs.1.recency > rhs.1.recency }
                return lhs.0.id.uuidString < rhs.0.id.uuidString
            }
            .map { (session: $0.0, place: $0.1) }
    }
}
