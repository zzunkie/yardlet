import Foundation
import Observation

struct ProjectSnapshot: Codable, Equatable, Sendable {
    var version = 1
    var projects: [Project] = []
    var didImportFolderPreferences = false

    private enum CodingKeys: String, CodingKey {
        case version
        case projects
        case didImportFolderPreferences
    }

    init(
        version: Int = 1,
        projects: [Project] = [],
        didImportFolderPreferences: Bool = false
    ) {
        self.version = version
        self.projects = projects
        self.didImportFolderPreferences = didImportFolderPreferences
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 1
        projects = try container.decodeIfPresent([Project].self, forKey: .projects) ?? []
        didImportFolderPreferences = try container.decodeIfPresent(
            Bool.self,
            forKey: .didImportFolderPreferences
        ) ?? false
    }
}

@MainActor
protocol ProjectRepository {
    func load() throws -> ProjectSnapshot?
    func save(_ snapshot: ProjectSnapshot)
    func waitUntilReadable() async
}

extension ProjectRepository {
    func waitUntilReadable() async {}
}

@MainActor
final class InMemoryProjectRepository: ProjectRepository {
    var snapshot: ProjectSnapshot?

    init(snapshot: ProjectSnapshot? = nil) {
        self.snapshot = snapshot
    }

    func load() -> ProjectSnapshot? { snapshot }
    func save(_ snapshot: ProjectSnapshot) { self.snapshot = snapshot }
}

struct FileProjectRepository: ProjectRepository {
    let fileURL: URL

    static func live(
        homeURL: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> FileProjectRepository {
        FileProjectRepository(
            fileURL: homeURL
                .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
                .appending(path: "projects.json")
        )
    }

    func load() throws -> ProjectSnapshot? {
        struct Saved: Decodable {
            let version: Int?
            let projects: SavedEntries<Project>?
            let didImportFolderPreferences: Bool?
        }
        return try StateFile.readUnlessHeld(fileURL) { data in
            let saved = try JSONDecoder().decode(Saved.self, from: data)
            guard saved.version ?? 1 == 1 else { throw CocoaError(.coderReadCorrupt) }
            return ProjectSnapshot(projects: saved.projects.map { StateFile.entries($0, of: fileURL) } ?? [],
                                   didImportFolderPreferences: saved.didImportFolderPreferences ?? false)
        }
    }

    func save(_ snapshot: ProjectSnapshot) {
        StateFile.save(fileURL) { try JSONEncoder().encode(snapshot) }
    }

    func waitUntilReadable() async { await StateFile.waitUntilReadable(fileURL) }
}

struct LegacyProjectFolderPreferences: Equatable, Sendable {
    var pinnedPaths: Set<String> = []
    var aliasesByPath: [String: String] = [:]
    var hiddenPaths: Set<String> = []
    var registeredPaths: [String] = []

    var isEmpty: Bool {
        pinnedPaths.isEmpty && aliasesByPath.isEmpty && hiddenPaths.isEmpty && registeredPaths.isEmpty
    }

    private struct Stored: Decodable {
        var pinnedPaths: Set<String>?
        var aliasesByPath: [String: String]?
        var hiddenPaths: Set<String>?
        var registeredPaths: [String]?
    }

    init() {}

    init(
        pinnedPaths: Set<String>,
        aliasesByPath: [String: String],
        hiddenPaths: Set<String>,
        registeredPaths: [String]
    ) {
        self.pinnedPaths = pinnedPaths
        self.aliasesByPath = aliasesByPath
        self.hiddenPaths = hiddenPaths
        self.registeredPaths = registeredPaths
    }

    static func stored(
        in defaults: UserDefaults,
        storageKey: String = "yardlet.project-sidebar-preferences.v1"
    ) -> LegacyProjectFolderPreferences {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode(Stored.self, from: data) else {
            return LegacyProjectFolderPreferences()
        }
        func normalized(_ path: String) -> String {
            ProjectSidebarPresentation.normalizedPath(
                for: URL(filePath: path, directoryHint: .isDirectory)
            )
        }
        var result = LegacyProjectFolderPreferences()
        result.pinnedPaths = Set((decoded.pinnedPaths ?? []).map(normalized))
        result.hiddenPaths = Set((decoded.hiddenPaths ?? []).map(normalized))
        for key in (decoded.aliasesByPath ?? [:]).keys.sorted() {
            result.aliasesByPath[normalized(key)] = decoded.aliasesByPath?[key]
        }
        var seen = Set<String>()
        for path in decoded.registeredPaths ?? [] where seen.insert(normalized(path)).inserted {
            result.registeredPaths.append(normalized(path))
        }
        return result
    }
}

@MainActor
@Observable
final class ProjectStore {
    private(set) var projects: [Project]
    private(set) var didImportFolderPreferences: Bool

    @ObservationIgnored let chatWorkspaceHome: URL

    @ObservationIgnored private let repository: any ProjectRepository
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var isUnread = false

    init(repository: any ProjectRepository = InMemoryProjectRepository(),
         chatWorkspaceHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.repository = repository
        self.chatWorkspaceHome = chatWorkspaceHome
        let read = Result { try repository.load() ?? ProjectSnapshot() }
        let snapshot = (try? read.get()) ?? ProjectSnapshot()
        projects = snapshot.projects
        didImportFolderPreferences = snapshot.didImportFolderPreferences
        if case .failure = read {
            isUnread = true
            takeSavedLater()
        }
    }

    private func takeSavedLater() {
        let repository = repository
        Task { [weak self] in
            await repository.waitUntilReadable()
            self?.takeSaved()
        }
    }

    private func takeSaved() {
        guard isUnread else { return }
        guard let read = try? Result(catching: { try repository.load() ?? ProjectSnapshot() }).get() else {
            return takeSavedLater()
        }
        isUnread = false
        let added = projects.filter { project in
            !project.roots.contains { ProjectProjection.project(containingRoot: $0, in: read.projects) != nil }
        }
        projects = read.projects + added
        didImportFolderPreferences = read.didImportFolderPreferences
        if added.isEmpty { pendingSave?.cancel() } else { schedulePersist() }
    }

    func project(id: UUID?) -> Project? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    func project(containingRoot root: URL) -> Project? {
        ProjectProjection.project(containingRoot: root, in: projects)
    }

    func project(for session: SessionRecord) -> Project? {
        ProjectProjection.project(for: session, in: projects)
    }

    func displayName(for workspaceURL: URL) -> String {
        if let project = project(containingRoot: workspaceURL) { return project.name }
        if ChatWorkspaces.isChat(workspaceURL, home: chatWorkspaceHome) { return L10n.string("Chats") }
        return workspaceURL.lastPathComponent
    }

    func displayName(for session: SessionRecord) -> String {
        project(for: session)?.name ?? L10n.string("Chats")
    }

    func isChat(_ session: SessionRecord) -> Bool {
        ProjectProjection.isChat(session, in: projects)
    }

    func visibleGroups(sessions: [SessionRecord]) -> [WorkspaceGroup] {
        let projects = projects
        if let groups = groupsMemo.value(for: sessions, projects) { return groups }
        let groups = ProjectProjection.visibleGroups(sessions: sessions, projects: projects)
        groupsMemo.keep(groups, for: sessions, projects)
        return groups
    }

    func chats(sessions: [SessionRecord]) -> [SessionRecord] {
        let projects = projects
        if let chats = chatsMemo.value(for: sessions, projects) { return chats }
        let chats = ProjectProjection.chats(from: sessions, projects: projects)
        chatsMemo.keep(chats, for: sessions, projects)
        return chats
    }

    private struct Memo<Value> {
        private var entries: [(sessions: [SessionRecord], projects: [Project], value: Value)] = []

        func value(for sessions: [SessionRecord], _ projects: [Project]) -> Value? {
            let entry = entries.first { $0.sessions.isSameStorage(as: sessions) && $0.projects == projects }
                ?? entries.first { $0.sessions == sessions && $0.projects == projects }
            return entry?.value
        }

        mutating func keep(_ value: Value, for sessions: [SessionRecord], _ projects: [Project]) {
            entries = [(sessions, projects, value)] + entries.prefix(2)
        }
    }

    @ObservationIgnored private var groupsMemo = Memo<[WorkspaceGroup]>()
    @ObservationIgnored private var chatsMemo = Memo<[SessionRecord]>()

    func isChatFolder(_ folder: URL) -> Bool {
        ChatWorkspaces.isChat(folder, home: chatWorkspaceHome)
    }

    var chatRoot: URL { ChatWorkspaces.yardletRoot(home: chatWorkspaceHome) }

    func projectNames(for groups: [WorkspaceGroup]) -> [URL: String] {
        Dictionary(groups.map { ($0.workspaceURL, $0.displayName) }, uniquingKeysWith: { first, _ in first })
    }

    func importFolderPreferences(
        _ preferences: LegacyProjectFolderPreferences,
        sessionWorkspaceURLs: [URL] = [],
        now: Date = Date()
    ) {
        guard !isUnread, !didImportFolderPreferences else { return }
        var candidates: [String] = preferences.registeredPaths
        var tail = Set(preferences.aliasesByPath.keys)
        tail.formUnion(preferences.pinnedPaths)
        tail.formUnion(preferences.hiddenPaths)
        for url in sessionWorkspaceURLs where !isChatFolder(url) {
            tail.insert(ProjectSidebarPresentation.normalizedPath(for: url))
        }
        candidates.append(contentsOf: tail.sorted())

        var seen = Set<String>()
        for path in candidates {
            guard seen.insert(path).inserted else { continue }
            let url = URL(filePath: path, directoryHint: .isDirectory)
            guard project(containingRoot: url) == nil else { continue }
            projects.append(
                Project(
                    name: preferences.aliasesByPath[path] ?? url.lastPathComponent,
                    primaryRoot: url,
                    isPinned: preferences.pinnedPaths.contains(path),
                    isHidden: preferences.hiddenPaths.contains(path),
                    createdAt: now,
                    updatedAt: now
                )
            )
        }
        didImportFolderPreferences = true
        schedulePersist()
    }

    @discardableResult
    func ensureProject(forRoot root: URL, name: String? = nil) -> Project {
        if let existing = project(containingRoot: root) {
            if existing.isHidden {
                update(existing.id) { $0.isHidden = false }
                return project(id: existing.id) ?? existing
            }
            return existing
        }
        let project = Project(
            name: Project.normalizedName(name ?? "", fallback: root),
            primaryRoot: root
        )
        projects.append(project)
        schedulePersist()
        return project
    }

    @discardableResult
    func ensureProject(_ project: Project) -> Project {
        guard self.project(containingRoot: project.primaryRoot) == nil else {
            return ensureProject(forRoot: project.primaryRoot)
        }
        projects.append(project)
        schedulePersist()
        return project
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        update(id) { $0.name = trimmed }
    }

    @discardableResult
    func addRoot(_ url: URL, to id: UUID) -> Bool {
        var didChange = false
        update(id) { didChange = $0.addRoot(url) }
        return didChange
    }

    @discardableResult
    func removeRoot(_ url: URL, from id: UUID) -> Bool {
        var didChange = false
        update(id) { didChange = $0.removeRoot(url) }
        return didChange
    }

    func canMakePrimary(_ url: URL, of id: UUID) -> Bool {
        !projects.contains { $0.id != id && Project.isSamePath($0.primaryRoot, url) }
    }

    @discardableResult
    func setPrimaryRoot(_ url: URL, for id: UUID) -> Bool {
        guard canMakePrimary(url, of: id) else { return false }
        var didChange = false
        update(id) { didChange = $0.setPrimaryRoot(url) }
        return didChange
    }

    @discardableResult
    func replaceRoot(_ old: URL, with new: URL, in id: UUID) -> Bool {
        guard project(containingRoot: new) == nil else { return false }
        var didChange = false
        update(id) { didChange = $0.replaceRoot(old, with: new) }
        return didChange
    }

    func togglePinned(_ id: UUID) {
        update(id) { $0.isPinned.toggle() }
    }

    func hide(_ id: UUID) {
        update(id) { $0.isHidden = true }
    }

    func reveal(_ id: UUID) {
        update(id) { $0.isHidden = false }
    }

    func setAside(_ id: UUID, through latestActivity: Date) {
        update(id) { $0.setAsideThrough = latestActivity }
    }

    func persistChanges() {
        if pendingSave != nil { persistNow() }
    }

    func persistNow() {
        pendingSave?.cancel()
        pendingSave = nil
        guard !isUnread else { return }
        repository.save(
            ProjectSnapshot(
                projects: projects,
                didImportFolderPreferences: didImportFolderPreferences
            )
        )
    }

    private func update(_ id: UUID, _ body: (inout Project) -> Void) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        let before = projects[index]
        body(&projects[index])
        guard projects[index] != before else { return }
        projects[index].updatedAt = Date()
        schedulePersist()
    }

    private func schedulePersist() {
        pendingSave?.cancel()
        pendingSave = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            self?.persistNow()
        }
    }
}

private extension Array {
    func isSameStorage(as other: [Element]) -> Bool {
        count == other.count
            && withUnsafeBufferPointer { lhs in other.withUnsafeBufferPointer { $0.baseAddress == lhs.baseAddress } }
    }
}
