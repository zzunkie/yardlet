import Foundation

enum TaskLineage {
    static func isAncestor(_ ancestor: UUID, of task: UUID, in sessions: [SessionRecord],
                           archivedParents: [UUID: UUID] = [:]) -> Bool {
        let parents = Dictionary(sessions.map { ($0.id, $0.parentTaskID) }, uniquingKeysWith: { first, _ in first })
        var current: UUID? = task
        var seen = Set<UUID>()
        while let id = current, seen.insert(id).inserted {
            if id == ancestor { return true }
            current = parents[id] ?? archivedParents[id]
        }
        return false
    }

    static func task(
        continuing providerSessionID: String?,
        harness: HarnessKind,
        among sessions: [SessionRecord],
        archived: [SessionRecord] = [],
        environmentScope: SessionEnvironmentScope? = nil,
        connection: ProviderConnection? = nil
    ) -> UUID? {
        guard let wanted = providerSessionID?.lowercased(), !wanted.isEmpty else { return nil }
        func matches(_ session: SessionRecord) -> Bool {
            guard session.harness == harness, session.providerSessionID?.lowercased() == wanted else { return false }
            guard let environmentScope else { return true }
            return session.environmentScope == environmentScope && session.connection == connection
        }
        return (sessions.first(where: matches) ?? archived.first(where: matches))?.id
    }

    static func links(
        parents: [String: String],
        harness: HarnessKind,
        sessions: [SessionRecord],
        archived: [SessionRecord] = []
    ) -> [UUID: UUID] {
        guard !parents.isEmpty else { return [:] }
        let byChild = Dictionary(parents.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        var links: [UUID: UUID] = [:]
        for session in sessions where session.harness == harness && session.parentTaskID == nil
            && !session.isLineageDetached {
            guard let child = session.providerSessionID?.lowercased(), let parentID = byChild[child],
                  let parent = task(continuing: parentID, harness: harness, among: sessions, archived: archived,
                                    environmentScope: harness == .codex ? session.environmentScope : nil,
                                    connection: session.connection),
                  parent != session.id else { continue }
            links[session.id] = parent
        }
        return links
    }

    static func codexParentThreadID(forkedFromID: String?, parentThreadID: String?) -> String? {
        [forkedFromID, parentThreadID].lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
    }
}
