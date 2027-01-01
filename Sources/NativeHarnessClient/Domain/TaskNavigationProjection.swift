import Foundation
import Observation

enum TaskNavigationProjection {
    static func flattenedSessionIDs(in groups: [WorkspaceGroup]) -> [SessionRecord.ID] {
        pinnedSessions(in: groups).map(\.id)
            + unpinnedWorkspaceGroups(in: groups).flatMap { group in group.sessions.map(\.id) }
    }

    static func pinnedSessions(in groups: [WorkspaceGroup]) -> [SessionRecord] {
        groups
            .flatMap(\.sessions)
            .filter(\.isPinned)
            .sorted { lhs, rhs in
                if lhs.updatedAt == rhs.updatedAt { return lhs.id.uuidString < rhs.id.uuidString }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    static func unpinnedWorkspaceGroups(in groups: [WorkspaceGroup]) -> [WorkspaceGroup] {
        groups.map { group in
            WorkspaceGroup(
                workspaceURL: group.workspaceURL,
                sessions: group.sessions.filter { !$0.isPinned }
            )
        }
    }

    static func targetSessionID(
        in groups: [WorkspaceGroup],
        selectedID: SessionRecord.ID?,
        offset: Int
    ) -> SessionRecord.ID? {
        let ids = flattenedSessionIDs(in: groups)
        guard !ids.isEmpty, offset != 0 else { return nil }
        let startingIndex = selectedID.flatMap { ids.firstIndex(of: $0) }
            ?? (offset > 0 ? -1 : ids.count)
        let targetIndex = (startingIndex + offset).modulo(ids.count)
        return ids[targetIndex]
    }

    static func workspaceGroups(from sessions: [SessionRecord]) -> [WorkspaceGroup] {
        let grouped = Dictionary(grouping: sessions) { $0.workspaceURL.standardizedFileURL }
        return grouped
            .map { workspaceURL, sessions in
                WorkspaceGroup(
                    workspaceURL: workspaceURL,
                    sessions: sessions.sorted { lhs, rhs in
                        if lhs.updatedAt == rhs.updatedAt { return lhs.id.uuidString < rhs.id.uuidString }
                        return lhs.updatedAt > rhs.updatedAt
                    }
                )
            }
            .sorted { lhs, rhs in
                let lhsLatest = lhs.sessions.map(\.updatedAt).max() ?? .distantPast
                let rhsLatest = rhs.sessions.map(\.updatedAt).max() ?? .distantPast
                if lhsLatest == rhsLatest { return lhs.id.path < rhs.id.path }
                return lhsLatest > rhsLatest
            }
    }

    static func filteredGroups(
        from sessions: [SessionRecord],
        query: String,
        transcripts: [SessionRecord.ID: [TranscriptEntry]] = [:],
        codexPresentation: [SessionRecord.ID: CodexTaskState] = [:],
        projectNames: [URL: String] = [:]
    ) -> [WorkspaceGroup] {
        filteredGroups(
            in: workspaceGroups(from: sessions), query: query, transcripts: transcripts,
            codexPresentation: codexPresentation, projectNames: projectNames
        )
    }

    static func filteredGroups(
        in groups: [WorkspaceGroup],
        query: String,
        transcripts: [SessionRecord.ID: [TranscriptEntry]] = [:],
        codexPresentation: [SessionRecord.ID: CodexTaskState] = [:],
        projectNames: [URL: String] = [:]
    ) -> [WorkspaceGroup] {
        filteredGroups(in: groups, query: query, projectNames: projectNames,
                       conversationMatches: conversationMatches(transcripts: transcripts, codexPresentation: codexPresentation))
    }

    static func filteredGroups(
        in groups: [WorkspaceGroup],
        query: String,
        projectNames: [URL: String] = [:],
        conversationMatches: (SessionRecord.ID, String) -> Bool
    ) -> [WorkspaceGroup] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return groups }
        return groups.compactMap { group in
            if projectNames[group.workspaceURL]?.localizedCaseInsensitiveContains(trimmed) == true
                || group.workspaceURL.path(percentEncoded: false).localizedCaseInsensitiveContains(trimmed) {
                return group
            }
            let matches = filteredSessions(group.sessions, query: trimmed, conversationMatches: conversationMatches)
            guard !matches.isEmpty else { return nil }
            return WorkspaceGroup(workspaceURL: group.workspaceURL, sessions: matches, project: group.project)
        }
    }

    static func filteredSessions(
        _ sessions: [SessionRecord],
        query: String,
        transcripts: [SessionRecord.ID: [TranscriptEntry]] = [:],
        codexPresentation: [SessionRecord.ID: CodexTaskState] = [:]
    ) -> [SessionRecord] {
        filteredSessions(sessions, query: query,
                         conversationMatches: conversationMatches(transcripts: transcripts, codexPresentation: codexPresentation))
    }

    static func filteredSessions(
        _ sessions: [SessionRecord],
        query: String,
        conversationMatches: (SessionRecord.ID, String) -> Bool
    ) -> [SessionRecord] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return sessions }
        return sessions.filter { session in
            session.title.localizedCaseInsensitiveContains(trimmed)
                || session.previousTitles.contains(where: { $0.localizedCaseInsensitiveContains(trimmed) })
                || session.harness.displayName.localizedCaseInsensitiveContains(trimmed)
                || conversationMatches(session.id, trimmed)
        }
    }

    private static func conversationMatches(
        transcripts: [SessionRecord.ID: [TranscriptEntry]],
        codexPresentation: [SessionRecord.ID: CodexTaskState]
    ) -> (SessionRecord.ID, String) -> Bool {
        { id, query in
            transcripts[id]?.contains(where: { transcriptEntry($0, contains: query) }) == true
                || codexPresentation[id].map { CodexHistorySearchProjection.contains(in: $0, query: query) } == true
        }
    }

    fileprivate static func transcriptEntry(_ entry: TranscriptEntry, contains query: String) -> Bool {
        transcriptSearchText(for: entry).localizedCaseInsensitiveContains(query)
    }

    private static func transcriptSearchText(for entry: TranscriptEntry) -> String {
        switch entry.content {
        case let .user(text, images):
            ([ClaudeBashMessage.readableText(of: text) ?? SentContext.words(in: text)] + (images ?? []).compactMap(\.name)).joined(separator: "\n")
        case let .assistant(text, _), let .plan(text), let .reasoning(text, _):
            text
        case let .activity(activity, state):
            [
                activity.kind,
                activity.title,
                activity.detail ?? "",
                activity.input ?? "",
                activity.output ?? "",
                activity.diffs.map(\.path).joined(separator: " "),
                state.rawValue
            ].joined(separator: " ")
        case let .permission(request, state):
            [request.title, request.detail ?? "", request.command ?? "", state.rawValue]
                .joined(separator: " ")
        case let .error(message, recoverable, _):
            "\(message) \(recoverable ? "recoverable" : "terminal")"
        case let .usageLimit(limit):
            limit.message ?? ""
        case .compaction:
            ""
        }
    }
}

@MainActor
final class ConversationSearchMemo: Observable {
    struct Conversation: Sendable {
        var transcript: [TranscriptEntry]?
        var codex: CodexTaskState?

        init(transcript: [TranscriptEntry]? = nil, codex: CodexTaskState? = nil) {
            self.transcript = transcript
            self.codex = codex
        }
    }

    private struct Result: Sendable {
        var entries: [TranscriptEntry] = []
        var entryMatch: Int?
        var turns: [CodexTurnState] = []
        var turnMatch: Int?
        var matches: Bool { entryMatch != nil || turnMatch != nil }
    }

    private let registrar = ObservationRegistrar()
    private let read: (SessionRecord.ID) -> Conversation
    private var query = ""
    private var results: [SessionRecord.ID: Result] = [:]
    private struct Change: Sendable {
        var transcript: TranscriptChange?
        var codex = false
    }

    private var pending: [SessionRecord.ID: Change] = [:]
    private var worker: Task<Void, Never>?
    private var matchingIDs: Set<SessionRecord.ID> = []
    private var answers = 0

    init(read: @escaping (SessionRecord.ID) -> Conversation) {
        self.read = read
    }

    func matches(_ id: SessionRecord.ID, query: String) -> Bool {
        registrar.access(self, keyPath: \.answers)
        if query != self.query {
            clear()
            self.query = query
        }
        if results[id] == nil {
            results[id] = Result()
            pending[id] = Change(transcript: .unknown, codex: true)
            schedule()
        }
        return matchingIDs.contains(id)
    }

    func transcriptChanged(_ id: SessionRecord.ID, change: TranscriptChange) {
        guard results[id] != nil else { return }
        let earlier = pending[id]?.transcript
        pending[id, default: Change()].transcript = earlier?.then(change) ?? change
        schedule()
    }

    func codexStateChanged(_ id: SessionRecord.ID) {
        guard results[id] != nil else { return }
        pending[id, default: Change()].codex = true
        schedule()
    }

    func clear() {
        worker?.cancel()
        worker = nil
        query = ""
        results.removeAll()
        matchingIDs.removeAll()
        pending.removeAll()
    }

    private struct Work: Sendable {
        var id: SessionRecord.ID
        var conversation: Conversation
        var previous: Result
        var change: Change
    }

    private func schedule() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            while let self, !Task.isCancelled {
                let work = pending.compactMap { id, change in
                    results[id].map { Work(id: id, conversation: read(id), previous: $0, change: change) }
                }
                pending.removeAll(keepingCapacity: true)
                let scanned = await Self.scan(work, query: query)
                guard !Task.isCancelled else { return }
                var changed = false
                for (id, result) in scanned {
                    results[id] = result
                    if pending[id] == nil, result.matches != matchingIDs.contains(id) {
                        if result.matches { matchingIDs.insert(id) } else { matchingIDs.remove(id) }
                        changed = true
                    }
                }
                if changed {
                    registrar.withMutation(of: self, keyPath: \.answers) { answers &+= 1 }
                }
                if pending.isEmpty {
                    worker = nil
                    return
                }
            }
        }
    }

    @concurrent
    private static func scan(_ work: [Work], query: String) async -> [(SessionRecord.ID, Result)] {
        var scanned: [(SessionRecord.ID, Result)] = []
        for item in work {
            if Task.isCancelled { break }
            var result = item.previous
            if let change = item.change.transcript {
                (result.entries, result.entryMatch) = search(item.conversation.transcript ?? [],
                    after: (result.entries, result.entryMatch), change: change, query: query)
            }
            if item.change.codex {
                (result.turns, result.turnMatch) = search(item.conversation.codex?.thread?.turns ?? [],
                    after: (result.turns, result.turnMatch), query: query)
            }
            scanned.append((item.id, result))
        }
        return scanned
    }

    private nonisolated static func search(
        _ entries: [TranscriptEntry], after earlier: ([TranscriptEntry], Int?), change: TranscriptChange, query: String
    ) -> ([TranscriptEntry], Int?) {
        let (searched, match) = earlier
        if let match, match - change.dropped >= 0, match - change.dropped < change.kept {
            return (entries, match - change.dropped)
        }
        let start = max(0, min((match ?? searched.count) - change.dropped, change.kept, entries.count))
        let index = entries[start...].firstIndex {
            Task.isCancelled || TaskNavigationProjection.transcriptEntry($0, contains: query)
        }
        return (entries, index)
    }

    private nonisolated static func search(
        _ turns: [CodexTurnState], after earlier: ([CodexTurnState], Int?), query: String
    ) -> ([CodexTurnState], Int?) {
        let (searched, match) = earlier
        if let match, match < turns.count, turns[match] == searched[match] { return (turns, match) }
        let clean = min(match ?? searched.count, turns.count)
        var start = 0
        while start < clean, !Task.isCancelled, turns[start] == searched[start] { start += 1 }
        let index = turns[start...].firstIndex {
            Task.isCancelled || CodexHistorySearchProjection.contains(in: $0, trimmedQuery: query)
        }
        return (turns, index)
    }
}

private extension Int {
    func modulo(_ divisor: Int) -> Int {
        let remainder = self % divisor
        return remainder >= 0 ? remainder : remainder + divisor
    }
}
