import Foundation

struct Project: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    var name: String
    private(set) var roots: [URL]
    private(set) var primaryRoot: URL
    var isPinned: Bool
    var isHidden: Bool
    let createdAt: Date
    var updatedAt: Date
    var setAsideThrough: Date?

    init(
        id: UUID = UUID(),
        name: String,
        primaryRoot: URL,
        additionalRoots: [URL] = [],
        isPinned: Bool = false,
        isHidden: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = Project.normalizedName(name, fallback: primaryRoot)
        let normalizedPrimary = Project.canonical(primaryRoot)
        self.primaryRoot = normalizedPrimary
        self.roots = Project.normalizedRoots([normalizedPrimary] + additionalRoots)
        self.isPinned = isPinned
        self.isHidden = isHidden
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case roots
        case primaryRoot
        case isPinned
        case isHidden
        case createdAt
        case updatedAt
        case setAsideThrough
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        let decodedRoots = try container.decodeIfPresent([URL].self, forKey: .roots) ?? []
        let decodedPrimary = try container.decodeIfPresent(URL.self, forKey: .primaryRoot)
        guard let primary = (decodedPrimary ?? decodedRoots.first).map(Project.canonical) else {
            throw DecodingError.dataCorruptedError(
                forKey: .primaryRoot,
                in: container,
                debugDescription: "A project needs at least one root folder"
            )
        }
        primaryRoot = primary
        roots = Project.normalizedRoots(
            decodedRoots.contains(where: { Project.isSamePath($0, primary) })
                ? decodedRoots
                : [primary] + decodedRoots
        )
        name = Project.normalizedName(
            try container.decodeIfPresent(String.self, forKey: .name) ?? "",
            fallback: primary
        )
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isHidden = try container.decodeIfPresent(Bool.self, forKey: .isHidden) ?? false
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try container.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
        setAsideThrough = try container.decodeIfPresent(Date.self, forKey: .setAsideThrough)
    }

    var additionalRoots: [URL] {
        roots.filter { !Project.isSamePath($0, primaryRoot) }
    }

    var hasMultipleRoots: Bool { roots.count > 1 }

    func contains(root: URL) -> Bool {
        let key = ProjectSidebarPresentation.folderKey(for: root)
        return roots.contains { ProjectSidebarPresentation.folderKey(for: $0) == key }
    }

    @discardableResult
    mutating func addRoot(_ url: URL) -> Bool {
        let normalized = Project.canonical(url)
        guard !contains(root: normalized) else { return false }
        roots.append(normalized)
        return true
    }

    @discardableResult
    mutating func removeRoot(_ url: URL) -> Bool {
        guard roots.count > 1, !Project.isSamePath(url, primaryRoot) else { return false }
        let before = roots.count
        roots.removeAll { Project.isSamePath($0, url) }
        return roots.count != before
    }

    @discardableResult
    mutating func setPrimaryRoot(_ url: URL) -> Bool {
        let normalized = Project.canonical(url)
        guard contains(root: normalized), !Project.isSamePath(normalized, primaryRoot) else {
            return false
        }
        primaryRoot = normalized
        return true
    }

    @discardableResult
    mutating func replaceRoot(_ old: URL, with new: URL) -> Bool {
        let normalized = Project.canonical(new)
        guard contains(root: old), !contains(root: normalized) else { return false }
        let wasPrimary = Project.isSamePath(old, primaryRoot)
        roots = roots.map { Project.isSamePath($0, old) ? normalized : $0 }
        if wasPrimary { primaryRoot = normalized }
        return true
    }

    static func canonical(_ url: URL) -> URL {
        URL(filePath: ProjectSidebarPresentation.normalizedPath(for: url))
    }

    static func isSamePath(_ lhs: URL, _ rhs: URL) -> Bool {
        ProjectSidebarPresentation.folderKey(for: lhs) == ProjectSidebarPresentation.folderKey(for: rhs)
    }

    static func normalizedName(_ value: String, fallback: URL) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let component = fallback.standardizedFileURL.lastPathComponent
        return component.isEmpty ? fallback.path(percentEncoded: false) : component
    }

    private static func normalizedRoots(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            let canonical = Project.canonical(url)
            guard seen.insert(ProjectSidebarPresentation.folderKey(for: canonical)).inserted else { continue }
            result.append(canonical)
        }
        return result
    }
}

enum ProjectProjection {
    static func project(for session: SessionRecord, in projects: [Project]) -> Project? {
        if let id = session.projectID, let match = projects.first(where: { $0.id == id }) {
            return match
        }
        if session.isMovedToChats { return nil }
        let index = RootIndex.of(projects)
        if let match = index.project(containing: session.workspaceURL) {
            return match
        }
        guard let origin = session.originWorkspaceURL else { return nil }
        return index.project(containing: origin)
    }

    static func project(containingRoot root: URL, in projects: [Project]) -> Project? {
        RootIndex.of(projects).project(containing: root)
    }

    private struct RootIndex: Sendable {
        let projects: [Project]
        let byPath: [String: Int]

        init(_ projects: [Project]) {
            self.projects = projects
            var byPath: [String: Int] = [:]
            for (offset, project) in projects.enumerated() {
                for root in project.roots {
                    let key = ProjectSidebarPresentation.folderKey(for: root)
                    if byPath[key] == nil { byPath[key] = offset }
                }
            }
            self.byPath = byPath
        }

        func project(containing url: URL) -> Project? {
            byPath[ProjectSidebarPresentation.folderKey(for: url)].map { projects[$0] }
        }

        private static let lock = NSLock()
        nonisolated(unsafe) private static var last: RootIndex?

        static func of(_ projects: [Project]) -> RootIndex {
            lock.lock()
            defer { lock.unlock() }
            if let last, last.projects == projects { return last }
            let index = RootIndex(projects)
            last = index
            return index
        }
    }

    static func isChat(_ session: SessionRecord, in projects: [Project]) -> Bool {
        project(for: session, in: projects) == nil
    }

    static func chats(from sessions: [SessionRecord], projects: [Project]) -> [SessionRecord] {
        sessions.filter { isChat($0, in: projects) }.sorted { lhs, rhs in
            if lhs.updatedAt == rhs.updatedAt { return lhs.id.uuidString < rhs.id.uuidString }
            return lhs.updatedAt > rhs.updatedAt
        }
    }

    static func workspaceGroups(from sessions: [SessionRecord], projects: [Project]) -> [WorkspaceGroup] {
        var projectsByID: [UUID: Project] = [:]
        var sessionsByID: [UUID: [SessionRecord]] = [:]

        for session in sessions {
            guard let project = project(for: session, in: projects) else { continue }
            projectsByID[project.id] = project
            sessionsByID[project.id, default: []].append(session)
        }

        return sessionsByID
            .compactMap { id, grouped -> WorkspaceGroup? in
                guard let project = projectsByID[id] else { return nil }
                return WorkspaceGroup(
                    workspaceURL: project.primaryRoot,
                    sessions: grouped.sorted { lhs, rhs in
                        if lhs.updatedAt == rhs.updatedAt { return lhs.id.uuidString < rhs.id.uuidString }
                        return lhs.updatedAt > rhs.updatedAt
                    },
                    project: project
                )
            }
            .sorted { lhs, rhs in
                let lhsLatest = lhs.sessions.map(\.updatedAt).max() ?? .distantPast
                let rhsLatest = rhs.sessions.map(\.updatedAt).max() ?? .distantPast
                if lhsLatest == rhsLatest { return lhs.id.path < rhs.id.path }
                return lhsLatest > rhsLatest
            }
    }

    static func visibleGroups(sessions: [SessionRecord], projects: [Project]) -> [WorkspaceGroup] {
        var groups = workspaceGroups(from: sessions, projects: projects)
        var represented = Set(groups.compactMap { $0.project?.id })
        for project in projects where represented.insert(project.id).inserted {
            groups.append(WorkspaceGroup(workspaceURL: project.primaryRoot, sessions: [], project: project))
        }
        return groups.enumerated()
            .filter { $0.element.project?.isHidden != true }
            .sorted { lhs, rhs in
                let lhsPinned = lhs.element.project?.isPinned ?? false
                let rhsPinned = rhs.element.project?.isPinned ?? false
                if lhsPinned != rhsPinned { return lhsPinned }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

enum ProjectSidebarPresentation {
    static func normalizedPath(for workspaceURL: URL) -> String {
        folder(workspaceURL).path
    }

    static func taskSummary(of sessions: [SessionRecord], shellBusy: Set<SessionRecord.ID>) -> String {
        let active = sessions.count {
            $0.status == .running || $0.status == .waitingForApproval || shellBusy.contains($0.id)
        }
        return L10n.format("%lld tasks · %lld active", sessions.count, active)
    }

    static func displayPath(for workspaceURL: URL, rules: PathRules = .current) -> String {
        rules.nativePath(normalizedPath(for: workspaceURL))
    }

    static func folderKey(for workspaceURL: URL) -> String {
        folder(workspaceURL).key
    }

    private static func folder(_ workspaceURL: URL) -> (path: String, key: String) {
        let spelling = workspaceURL.absoluteString
        if let known = normalizedPaths.value(for: spelling) { return known }
        let path = withoutTrailingSlash(workspaceURL.standardizedFileURL.path(percentEncoded: false))
        let folder = (path: path, key: PathRules.current.key(path))
        normalizedPaths.set(folder, for: spelling)
        return folder
    }

    private static let normalizedPaths = NormalizedPaths()

    private final class NormalizedPaths: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [String: (path: String, key: String)] = [:]
        private let limit = 8_192

        func value(for key: String) -> (path: String, key: String)? {
            lock.lock()
            defer { lock.unlock() }
            return values[key]
        }

        func set(_ value: (path: String, key: String), for key: String) {
            lock.lock()
            defer { lock.unlock() }
            if values.count >= limit { values.removeAll(keepingCapacity: true) }
            values[key] = value
        }
    }

    static func abbreviatedPath(
        for workspaceURL: URL,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        rules: PathRules = .current
    ) -> String {
        guard !rules.isWindows else { return displayPath(for: workspaceURL, rules: rules) }
        let path = normalizedPath(for: workspaceURL)
        let home = normalizedPath(for: homeDirectory)
        guard let relative = rules.relativePath(of: path, in: home) else { return path }
        return relative.isEmpty ? "~" : "~/" + relative
    }

    private static func withoutTrailingSlash(_ path: String) -> String {
        guard path.count > 1, path.hasSuffix("/") else { return path }
        return String(path.dropLast())
    }
}
