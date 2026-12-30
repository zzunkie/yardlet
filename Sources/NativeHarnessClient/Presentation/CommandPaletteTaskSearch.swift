import Foundation

enum CommandPaletteTaskSearch {
    struct Found: Equatable {
        let session: SessionRecord
        let byMessage: Bool
    }

    static func found(groups: [WorkspaceGroup], chats: [SessionRecord], query: String, projectNames: [URL: String] = [:],
                      hostName: String? = nil,
                      conversationMatches: (SessionRecord.ID, String) -> Bool = { _, _ in false }) -> [Found] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        if hostName?.localizedCaseInsensitiveContains(query) == true {
            return newestFirst(groups.flatMap(\.sessions) + chats).map { Found(session: $0, byMessage: false) }
        }
        let byText = TaskNavigationProjection.filteredGroups(in: groups, query: query, projectNames: projectNames,
                                                             conversationMatches: { _, _ in false }).flatMap(\.sessions)
            + TaskNavigationProjection.filteredSessions(chats, query: query, conversationMatches: { _, _ in false })
        let named = Set(byText.map(\.id))
        let byMessage = (groups.flatMap(\.sessions) + chats).filter {
            !named.contains($0.id) && conversationMatches($0.id, query)
        }
        return newestFirst(byText).map { Found(session: $0, byMessage: false) }
            + newestFirst(byMessage).map { Found(session: $0, byMessage: true) }
    }

    private static func newestFirst(_ sessions: [SessionRecord]) -> [SessionRecord] {
        var seen: Set<SessionRecord.ID> = []
        return sessions.filter { seen.insert($0.id).inserted }.sorted { lhs, rhs in
            lhs.updatedAt == rhs.updatedAt ? lhs.id.uuidString < rhs.id.uuidString : lhs.updatedAt > rhs.updatedAt
        }
    }
}
