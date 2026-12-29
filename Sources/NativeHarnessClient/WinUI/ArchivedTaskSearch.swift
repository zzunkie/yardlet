import Foundation

struct ArchivedTaskSearch {
    private var query = ""
    private var known: [String: Bool] = [:]
    private(set) var compared = 0

    mutating func matches(_ archived: [ArchivedSessionRecord], query: String,
                          projectName: (SessionRecord) -> String) -> [ArchivedSessionRecord] {
        guard !query.isEmpty else { return archived }
        look(for: query)
        return archived.filter { matches($0.session, projectName: projectName) }
    }

    mutating func isEmpty(in archived: [ArchivedSessionRecord], query: String, projectName: (SessionRecord) -> String) -> Bool {
        guard !query.isEmpty else { return archived.isEmpty }
        look(for: query)
        return !archived.contains { matches($0.session, projectName: projectName) }
    }

    private mutating func look(for query: String) {
        guard query != self.query else { return }
        self.query = query
        known = [:]
    }

    private mutating func matches(_ session: SessionRecord, projectName: (SessionRecord) -> String) -> Bool {
        if holds(projectName(session)) || holds(session.harness.displayName) || holds(session.title) { return true }
        for title in session.previousTitles where holds(title) { return true }
        return false
    }

    private mutating func holds(_ words: String) -> Bool {
        if let answer = known[words] { return answer }
        compared += 1
        let answer = words.localizedCaseInsensitiveContains(query)
        known[words] = answer
        return answer
    }
}

struct ArchivedProjectNames {
    private struct Place: Hashable {
        let projectID: UUID?
        let workspaceURL: URL
        let originWorkspacePath: String?
        let isMovedToChats: Bool

        init(_ session: SessionRecord) {
            projectID = session.projectID
            workspaceURL = session.workspaceURL
            originWorkspacePath = session.originWorkspacePath
            isMovedToChats = session.isMovedToChats
        }
    }

    private var projects: [Project] = []
    private var archived: [ArchivedSessionRecord] = []
    private var names: [UUID: String] = [:]
    private var known: [Place: String] = [:]

    mutating func names(of archived: [ArchivedSessionRecord], in projects: [Project],
                        name: (SessionRecord) -> String) -> [UUID: String] {
        if projects != self.projects {
            self.projects = projects
            known = [:]
        } else if archived.sharesStorage(with: self.archived) {
            return names
        }
        self.archived = archived
        names = Dictionary(archived.map { record in
            let place = Place(record.session)
            let shown = known[place] ?? name(record.session)
            known[place] = shown
            return (record.id, shown)
        }, uniquingKeysWith: { first, _ in first })
        return names
    }
}
