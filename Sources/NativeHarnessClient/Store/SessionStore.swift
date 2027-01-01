import Foundation
import Observation

@MainActor
@Observable
final class SessionStore {
    private(set) var sessions: [SessionRecord]
    private(set) var archivedSessions: [ArchivedSessionRecord]? {
        didSet { archivedOutline = archivedSessions.map { Self.outline($0.map(ArchivedSessionOutline.init)) } }
    }
    private(set) var archivedOutline: [UUID: ArchivedSessionOutline]? {
        didSet {
            let parents = (archivedOutline ?? [:]).compactMapValues(\.parentTaskID)
            guard parents != archivedParentIDs else { return }
            archivedParentIDs = parents
            archivedParentTaskIDs = Set(parents.values)
        }
    }
    private(set) var archivedParentIDs: [UUID: UUID] = [:]
    private(set) var archivedParentTaskIDs: Set<UUID> = []
    var selectedSessionID: SessionRecord.ID? {
        didSet {
            guard selectedSessionID != oldValue else { return }
            onSelectionChange?(selectedSessionID)
        }
    }
    @ObservationIgnored var onSelectionChange: ((SessionRecord.ID?) -> Void)?
    @ObservationIgnored var onStatusChange: ((SessionRecord.ID) -> Void)?
    @ObservationIgnored private var temporaryIDs: Set<UUID> = []
    @ObservationIgnored private var places: [UUID: Int] = [:]
    @ObservationIgnored private var writesInTurn: [UUID: [CheckedContinuation<Void, Never>]] = [:]
    @ObservationIgnored private var archiveReads = 0
    @ObservationIgnored private var changesDuringArchiveReads: [ArchiveChange] = []
    private let repository: any SessionRepository
    @ObservationIgnored private let resolveWorkspaceOrigin: @Sendable (URL) -> WorkspaceGitOrigin

    init(
        sessions: [SessionRecord] = [],
        repository: (any SessionRepository)? = nil,
        workspaceOrigin: @escaping @Sendable (URL) -> WorkspaceGitOrigin = {
            GitWorktreeOriginResolver.resolve(workspaceURL: $0)
        }
    ) {
        self.sessions = sessions
        self.repository = repository ?? InMemorySessionRepository(sessions: sessions)
        self.resolveWorkspaceOrigin = workspaceOrigin
        self.selectedSessionID = sessions.first?.id
    }

    func workspaceOrigin(for workspaceURL: URL) -> WorkspaceGitOrigin {
        DiskLook.isQuick(workspaceURL) ? resolveWorkspaceOrigin(workspaceURL) : .none
    }

    func resolvedWorkspaceOrigin(for workspaceURL: URL) async -> WorkspaceGitOrigin {
        let resolve = resolveWorkspaceOrigin
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: resolve(workspaceURL))
            }
        }
    }

    func restore(readsArchive: Bool = true) async throws {
        sessions = try await repository.loadSessions()
        for index in sessions.indices where sessions[index].sessionChain != nil { sessions[index].keepSessionChainInStep() }
        if readsArchive {
            try? await loadArchivedSessions()
        } else if let outline = try? await repository.loadArchivedOutline(), archivedSessions == nil {
            archivedOutline = Self.outline(outline)
        }
        var interrupted: [UUID] = []
        for index in sessions.indices where
            sessions[index].status == .running || sessions[index].status == .waitingForApproval {
            sessions[index].status = .ready
            sessions[index].completionState = .interrupted
            sessions[index].updatedAt = Date()
            interrupted.append(sessions[index].id)
        }
        for id in interrupted {
            try? await inTurn(id) {
                if let session = sessions.first(where: { $0.id == id }) { try await repository.upsert(session) }
            }
        }
        if let selectedSessionID,
           sessions.contains(where: { $0.id == selectedSessionID }) {
            return
        }
        selectedSessionID = sessions.first?.id
    }

    func loadContextUsage() async throws -> [UUID: TaskContextUsageSnapshot] {
        try await repository.loadContextUsage()
    }

    func saveContextUsage(_ snapshot: TaskContextUsageSnapshot, for id: UUID) async throws {
        guard sessions.contains(where: { $0.id == id }), !isTemporary(id) else { return }
        try await repository.saveContextUsage(snapshot, for: id)
    }

    var selectedSession: SessionRecord? {
        guard let selectedSessionID else { return nil }
        return sessions.first { $0.id == selectedSessionID }
    }

    var workspaceGroups: [WorkspaceGroup] {
        TaskNavigationProjection.workspaceGroups(from: sessions)
    }

    @discardableResult
    func createSession(
        id: UUID = UUID(),
        harness: HarnessKind,
        workspaceURL: URL,
        runtimeExecutableURL: URL,
        title: String,
        titleOrigin: SessionTitleOrigin = .manual,
        providerSessionID: String? = nil,
        environmentScope: SessionEnvironmentScope = .native,
        selectsSession: Bool = true,
        inheritedContext: SideChatContext? = nil,
        providerOptions: [String: String] = [:],
        connection: ProviderConnection? = nil,
        projectID: UUID? = nil,
        additionalRoots: [String] = [],
        isMovedToChats: Bool = false,
        workspaceOrigin knownOrigin: WorkspaceGitOrigin? = nil,
        lastActivityAt: Date? = nil,
        parentTaskID: UUID? = nil,
        isTemporary: Bool = false
    ) async throws -> SessionRecord {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = await resolvedWorkspaceOrigin(for: workspaceURL)
        var origin = resolved.isWorktree ? resolved : (knownOrigin ?? resolved)
        if !origin.isWorktree, let known = sessions.first(where: {
            $0.originWorkspacePath != nil && Project.isSamePath($0.workspaceURL, workspaceURL)
        }) {
            origin = WorkspaceGitOrigin(originWorkspacePath: known.originWorkspacePath, worktreeName: known.worktreeName,
                                        branch: origin.branch ?? known.branch)
        }
        let now = Date()
        let session = SessionRecord(
            id: id,
            harness: harness,
            workspaceURL: workspaceURL,
            runtimeExecutableURL: runtimeExecutableURL,
            title: trimmedTitle.isEmpty ? L10n.string("New task") : trimmedTitle,
            titleOrigin: titleOrigin,
            createdAt: now,
            updatedAt: lastActivityAt ?? now,
            providerSessionID: providerSessionID,
            providerOptions: providerOptions,
            environmentScope: environmentScope,
            inheritedContext: inheritedContext,
            connection: connection,
            projectID: projectID,
            additionalRoots: additionalRoots,
            originWorkspacePath: origin.originWorkspacePath,
            worktreeName: origin.worktreeName,
            branch: origin.branch,
            parentTaskID: parentTaskID,
            isMovedToChats: isMovedToChats
        )

        if isTemporary { temporaryIDs.insert(session.id) }
        try await save(session)
        sessions.append(session)
        if selectsSession { selectedSessionID = session.id }
        return session
    }

    func isTemporary(_ id: UUID) -> Bool { temporaryIDs.contains(id) }

    func session(_ id: UUID) -> SessionRecord? {
        let sessions = sessions
        if let place = places[id], sessions.indices.contains(place), sessions[place].id == id { return sessions[place] }
        places = Dictionary(sessions.indices.map { (sessions[$0].id, $0) }) { first, _ in first }
        return places[id].map { sessions[$0] }
    }

    var listedSessions: [SessionRecord] {
        temporaryIDs.isEmpty ? sessions : sessions.filter { !temporaryIDs.contains($0.id) }
    }

    private func save(_ session: SessionRecord) async throws {
        guard !temporaryIDs.contains(session.id) else { return }
        try await repository.upsert(session)
    }

    func relocateWorkspace(id: UUID, to folder: URL, origin: WorkspaceGitOrigin,
                           project: Project?, isMovedToChats: Bool, runtimeURL: URL) async throws -> SessionRecord? {
        try await modify(id) {
            $0.relocateWorkspace(to: folder, origin: origin, project: project, isMovedToChats: isMovedToChats)
            $0.runtimeExecutableURL = runtimeURL.standardizedFileURL
        }
    }

    @discardableResult
    func recordWorkspaceOriginIfMissing(id: UUID) async throws -> SessionRecord? {
        guard let index = sessions.firstIndex(where: { $0.id == id }),
              sessions[index].originWorkspacePath == nil else { return nil }
        let workspaceURL = sessions[index].workspaceURL
        let origin = await resolvedWorkspaceOrigin(for: workspaceURL)
        guard origin.isWorktree,
              let current = sessions.first(where: { $0.id == id }),
              current.originWorkspacePath == nil,
              current.workspaceURL == workspaceURL else { return nil }
        return try await modify(id) {
            $0.originWorkspacePath = origin.originWorkspacePath
            $0.worktreeName = origin.worktreeName
            $0.branch = origin.branch
        }
    }

    func updateSession(
        id: UUID,
        status: SessionStatus? = nil,
        providerSessionID: String? = nil,
        setProviderSessionID: Bool = false,
        hasUnreadUpdate: Bool? = nil,
        readByParent: Bool = false,
        completionState: SessionCompletionState? = nil,
        inheritedContextDelivered: Bool? = nil,
        inheritedContext: SideChatContext? = nil,
        setInheritedContext: Bool = false,
        updatesRecency: Bool = true
    ) async throws {
        let now = Date()
        var statusBefore: SessionStatus?
        try await modify(id) { updated in
            if statusBefore == nil { statusBefore = updated.status }
            if setInheritedContext { updated.inheritedContext = inheritedContext }
            if let inheritedContextDelivered { updated.inheritedContext?.isDelivered = inheritedContextDelivered }
            if let status {
                updated.status = status
            }
            if setProviderSessionID {
                updated.providerSessionID = providerSessionID
            }
            if let hasUnreadUpdate {
                updated.hasUnreadUpdate = hasUnreadUpdate
                updated.isParentRead = hasUnreadUpdate && readByParent
            }
            if let completionState {
                updated.completionState = completionState
            } else if let status {
                switch status {
                case .completed: updated.completionState = .completed
                case .failed: updated.completionState = .failed
                case .ready, .running, .waitingForApproval: break
                }
            }
            if updatesRecency { updated.updatedAt = now }
        }
        if let status, let statusBefore, status != statusBefore { onStatusChange?(id) }
    }

    func renameSession(
        id: UUID,
        title: String,
        titleOrigin: SessionTitleOrigin = .manual,
        updatesRecency: Bool = true
    ) async throws {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        guard sessions[index].title != title || sessions[index].titleOrigin != titleOrigin else { return }
        let now = Date()
        try await modify(id) {
            if titleOrigin == .manual { $0.renamed(to: title) } else { $0.title = title }
            $0.titleOrigin = titleOrigin
            if updatesRecency { $0.updatedAt = now }
        }
    }

    func recordIdleCompaction(id: UUID, compactionID: String) async throws {
        guard let current = sessions.first(where: { $0.id == id }), !current.idleCompactions.contains(compactionID)
        else { return }
        try await modify(id) { $0.recordIdleCompaction(compactionID) }
    }

    @discardableResult
    func moveLastActivity(id: UUID, forwardTo date: Date) async throws -> SessionRecord? {
        guard let current = sessions.first(where: { $0.id == id }), current.updatedAt < date else { return nil }
        return try await modify(id) { if $0.updatedAt < date { $0.updatedAt = date } }
    }

    func indexedProviderSessions() async throws -> Set<SessionListFollow.IndexedSession> {
        var indexed = try await repository.indexedProviderSessions()
        for session in sessions {
            if let id = session.providerSessionID {
                indexed.insert(SessionListFollow.IndexedSession(harness: session.harness, providerSessionID: id))
            }
        }
        return indexed
    }

    func togglePinned(id: UUID) async throws {
        guard let pinned = sessions.first(where: { $0.id == id })?.isPinned else { return }
        try await modify(id) { $0.isPinned = !pinned }
    }

    @discardableResult
    func moveSession(id: UUID, toProject projectID: UUID?, additionalRoots: [String]) async throws -> SessionRecord? {
        try await modify(id) { $0.assignProject(projectID, additionalRoots: additionalRoots) }
    }

    @discardableResult
    func linkParents(_ links: [UUID: UUID]) async throws -> [UUID] {
        var linked: [UUID] = []
        for (child, parent) in links.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard child != parent, let current = sessions.first(where: { $0.id == child }),
                  current.parentTaskID == nil, !current.isLineageDetached,
                  !TaskLineage.isAncestor(child, of: parent, in: sessions) else { continue }
            if try await modify(child, {
                if $0.parentTaskID == nil, !$0.isLineageDetached { $0.parentTaskID = parent }
            })?.parentTaskID == parent {
                linked.append(child)
            }
        }
        return linked
    }

    @discardableResult
    func detachFromParent(id: UUID) async throws -> SessionRecord? {
        try await nest(id: id, under: nil)
    }

    @discardableResult
    func nest(id: UUID, under parent: UUID?, flattening: [UUID: UUID] = [:]) async throws -> SessionRecord? {
        if let parent {
            guard sessions.contains(where: { $0.id == parent }),
                  !TaskLineage.isAncestor(id, of: parent, in: sessions, archivedParents: archivedParentIDs)
            else { return nil }
        }
        let moved = try await modify(id) {
            $0.parentTaskID = parent
            $0.isLineageDetached = true
            $0.placedStartedFromTaskID = nil
        }
        guard moved != nil else { return nil }
        let placed = flattening.filter { task, drawnUnder in
            task != id && TaskLineage.isAncestor(id, of: task, in: sessions, archivedParents: archivedParentIDs)
                && TaskLineage.isAncestor(drawnUnder, of: task, in: sessions, archivedParents: archivedParentIDs)
        }
        for (task, drawnUnder) in placed.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            try await modify(task) {
                let starter = $0.startedFromTaskID
                $0.parentTaskID = drawnUnder
                $0.isLineageDetached = true
                $0.placedStartedFromTaskID = starter
            }
        }
        return sessions.first { $0.id == id }
    }

    func updateProviderOption(id: UUID, optionID: String, value: String) async throws {
        try await modify(id) {
            $0.providerOptions[optionID] = value
        }
    }

    func removeProviderOption(id: UUID, optionID: String) async throws {
        try await modify(id) {
            $0.providerOptions.removeValue(forKey: optionID)
        }
    }

    @discardableResult
    func updateRuntimeExecutable(id: UUID, to url: URL) async throws -> SessionRecord? {
        guard let current = sessions.first(where: { $0.id == id }) else { return nil }
        let url = url.standardizedFileURL
        guard current.runtimeExecutableURL != url else { return current }
        return try await modify(id) { $0.runtimeExecutableURL = url }
    }

    @discardableResult
    func changeSessionChain(id: UUID, _ change: (inout SessionRecord) -> Void) async throws -> SessionRecord? {
        try await modify(id, change)
    }

    func updateConnection(id: UUID, connection: ProviderConnection?) async throws {
        guard let current = sessions.first(where: { $0.id == id }) else { throw ProviderConnectionError.invalidBinding }
        try connection?.validate(for: current.harness)
        try await modify(id) { $0.connection = connection }
    }

    func updateArchivedConnection(id: UUID, connection: ProviderConnection?) async throws {
        try await inTurn(id) {
            guard let archived = archivedSessions?.first(where: { $0.id == id }) else {
                throw ProviderConnectionError.invalidBinding
            }
            try connection?.validate(for: archived.session.harness)
            var updated = archived.session
            updated.connection = connection
            try await repository.upsert(updated)
            changeArchive(.replaced(ArchivedSessionRecord(session: updated, archivedAt: archived.archivedAt,
                                                          isProviderArchived: archived.isProviderArchived)))
        }
    }

    func archiveSession(id: UUID, providerArchived: Bool = false) async throws {
        guard !isTemporary(id) else { return try await discardSession(id: id) }
        try await inTurn(id) {
            let record = sessions.first { $0.id == id }
            try await repository.archive(id: id, providerArchived: providerArchived)
            removeFromIndex(id)
            if let record {
                changeArchive(.added(ArchivedSessionRecord(session: record, archivedAt: Date(),
                                                           isProviderArchived: providerArchived)))
            }
        }
    }

    func discardSession(id: UUID) async throws {
        try await inTurn(id) {
            if temporaryIDs.remove(id) == nil { try await repository.discard(id: id) }
            removeFromIndex(id)
        }
    }

    func loadArchivedSessions() async throws {
        let known = changesDuringArchiveReads.count
        archiveReads += 1
        defer {
            archiveReads -= 1
            if archiveReads == 0 { changesDuringArchiveReads = [] }
        }
        var archived = try await repository.loadArchivedSessions()
        for change in changesDuringArchiveReads[known...] { change.apply(to: &archived) }
        archivedSessions = archived
    }

    func loadArchivedSessionsIfNeeded() async {
        if archivedSessions == nil { try? await loadArchivedSessions() }
    }

    private func changeArchive(_ change: ArchiveChange) {
        if archiveReads > 0 { changesDuringArchiveReads.append(change) }
        if var archived = archivedSessions {
            change.apply(to: &archived)
            archivedSessions = archived
        } else {
            switch change {
            case let .added(record), let .replaced(record):
                archivedOutline?[record.id] = ArchivedSessionOutline(record)
            case let .removed(id):
                archivedOutline?[id] = nil
            }
        }
    }

    private static func outline(_ archived: [ArchivedSessionOutline]) -> [UUID: ArchivedSessionOutline] {
        Dictionary(archived.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    @discardableResult
    func unarchiveSession(id: UUID) async throws -> SessionRecord? {
        try await inTurn(id) {
            guard var restored = try await repository.unarchive(id: id) else {
                changeArchive(.removed(id))
                return nil
            }
            if restored.status == .running || restored.status == .waitingForApproval {
                restored.status = .ready
                try await repository.upsert(restored)
            }
            changeArchive(.removed(id))
            sessions.removeAll { $0.id == id }
            let index = sessions.firstIndex { $0.updatedAt < restored.updatedAt } ?? sessions.endIndex
            sessions.insert(restored, at: index)
            return restored
        }
    }

    private func removeFromIndex(_ id: UUID) {
        sessions.removeAll { $0.id == id }
        if selectedSessionID == id {
            selectedSessionID = nil
        }
    }

    func markRead(id: UUID) async {
        guard sessions.first(where: { $0.id == id })?.hasUnreadUpdate == true else { return }
        func read(_ session: inout SessionRecord) {
            session.hasUnreadUpdate = false
            session.isParentRead = false
        }
        do {
            try await modify(id, read)
        } catch {
            if let current = sessions.firstIndex(where: { $0.id == id }) { read(&sessions[current]) }
        }
    }

    func markParentRead(id: UUID) async {
        guard let session = sessions.first(where: { $0.id == id }), session.hasUnreadUpdate, !session.isParentRead
        else { return }
        _ = try? await modify(id) { $0.isParentRead = $0.hasUnreadUpdate }
    }

    func markRead(ids: [UUID]) async {
        for id in ids { await markRead(id: id) }
    }

    func markUnread(id: UUID) async {
        guard sessions.first(where: { $0.id == id })?.hasUnreadUpdate == false else { return }
        do {
            try await modify(id) { $0.hasUnreadUpdate = true }
        } catch {
            if let current = sessions.firstIndex(where: { $0.id == id }) { sessions[current].hasUnreadUpdate = true }
        }
    }

    @discardableResult
    private func modify(_ id: UUID, _ change: (inout SessionRecord) -> Void) async throws -> SessionRecord? {
        guard let before = sessions.first(where: { $0.id == id }) else { return nil }
        return try await inTurn(id) {
            var updated = sessions.first { $0.id == id } ?? archivedSessions?.first { $0.id == id }?.session ?? before
            change(&updated)
            updated.keepSessionChainInStep()
            try await save(updated)
            guard let index = sessions.firstIndex(where: { $0.id == id }) else { return nil }
            var current = sessions[index]
            change(&current)
            current.keepSessionChainInStep()
            sessions[index] = current
            if current != updated { try await save(current) }
            return current
        }
    }

    private func inTurn<Value>(_ id: UUID, _ write: @MainActor () async throws -> Value) async throws -> Value {
        if writesInTurn[id] == nil {
            writesInTurn[id] = []
        } else {
            await withCheckedContinuation { writesInTurn[id]?.append($0) }
        }
        defer {
            if writesInTurn[id]?.isEmpty == false {
                writesInTurn[id]?.removeFirst().resume()
            } else {
                writesInTurn[id] = nil
            }
        }
        return try await write()
    }
}

private enum ArchiveChange {
    case added(ArchivedSessionRecord)
    case replaced(ArchivedSessionRecord)
    case removed(UUID)

    func apply(to archived: inout [ArchivedSessionRecord]) {
        switch self {
        case let .added(record):
            archived.removeAll { $0.id == record.id }
            archived.insert(record, at: 0)
        case let .replaced(record):
            if let index = archived.firstIndex(where: { $0.id == record.id }) { archived[index] = record }
        case let .removed(id):
            archived.removeAll { $0.id == id }
        }
    }
}
