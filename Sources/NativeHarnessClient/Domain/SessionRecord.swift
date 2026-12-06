import Foundation

enum SessionStatus: String, Codable, Sendable {
    case ready
    case running
    case waitingForApproval
    case completed
    case failed

    var displayName: String {
        switch self {
        case .ready:
            L10n.string("Ready")
        case .running:
            L10n.string("Running")
        case .waitingForApproval:
            L10n.string("Needs approval")
        case .completed:
            L10n.string("Completed")
        case .failed:
            L10n.string("Failed")
        }
    }
}

enum SessionCompletionState: String, Codable, Sendable {
    case none
    case completed
    case failed
    /// The latest turn was still running when Yardlet's own run ended under it: a quit, an update or
    /// a crash, as the index read back at the next launch says (`SessionStore.restore`). It stands
    /// until a turn starts again.
    case interrupted
}

enum SessionEnvironmentScope: String, Codable, Sendable {
    /// New tasks use the harness's original home and provider session identity.
    case native
    /// Compatibility scope for existing Codex tasks stored under `~/.yardlet`.
    case yardlet
}

enum SessionTitleOrigin: String, Codable, Sendable {
    /// A record written before Yardlet persisted title provenance.
    case legacy
    /// The first user message shown while the provider is producing its title.
    case provisional
    /// A deterministic Yardlet fallback used when the provider exposes no title.
    case automatic
    /// A title supplied by the harness itself.
    case provider
    /// A title explicitly chosen by the user.
    case manual
}

struct SessionRecord: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    let harness: HarnessKind
    private(set) var workspaceURL: URL
    var runtimeExecutableURL: URL
    var title: String
    var titleOrigin: SessionTitleOrigin
    /// Names the person replaced, newest last, which the sidebar search still finds the task by
    /// (`renamed(to:)`).
    private(set) var previousTitles: [String]
    var status: SessionStatus
    let createdAt: Date
    var updatedAt: Date
    var providerSessionID: String?
    var hasUnreadUpdate: Bool
    /// The task's parent task already read its unread result: the parent read the finished turn
    /// (`read_task`, `wait_tasks`), or the turn's last call sent the parent a message it took
    /// (`AppModel.turnEndReachedParent`). Attention (`TaskAttentionProjection`) no longer counts the
    /// result, while the sidebar's unread mark stays until the person opens the task. Only with
    /// `hasUnreadUpdate`: the person's read clears both, and a result no parent read clears it.
    var isParentRead: Bool
    var completionState: SessionCompletionState
    var isPinned: Bool
    var providerOptions: [String: String]
    let environmentScope: SessionEnvironmentScope
    var inheritedContext: SideChatContext?
    var connection: ProviderConnection?
    /// The Yardlet project this task belongs to. Tasks written before projects existed keep this
    /// nil and are matched to a project by their cwd at display time. Moving the task to another
    /// project or to Chats (`assignProject`) is the one change after creation.
    private(set) var projectID: UUID?
    /// The project's other roots as they stood when the task was created or moved into it. These
    /// reach the harness through its own multi-root mechanism; the cwd stays `workspaceURL`.
    private(set) var additionalRoots: [String]
    /// The repository this task's folder was checked out from, recorded only when the cwd is a
    /// linked Git worktree. The cwd stays the worktree; this is what puts the task under the
    /// original project in the sidebar. A task in an ordinary checkout keeps it nil.
    var originWorkspacePath: String?
    /// The worktree folder's own name, recorded alongside the origin.
    var worktreeName: String?
    /// The branch the folder was on when the task was created, when HEAD pointed at one.
    var branch: String?
    /// The Yardlet task this one was started from, when that task is in Yardlet too: a fork, a
    /// subagent or original conversation opened from a task, or a conversation another app started
    /// from another (`TaskLineage`). The sidebar nests the task under that one. It is the same for
    /// every harness; nil is a top-level task.
    var parentTaskID: UUID?
    /// The person placed the task in the sidebar's families: detached it to the top level ("Detach
    /// to top level", as the Claude app's `lineageDetached`) or moved it under another task
    /// (`TaskNesting`). It stays where the person put it, links read later from a harness or another
    /// app are not recorded for it, and its parent is no longer the task it was started from
    /// (`startedFromTaskID`).
    var isLineageDetached: Bool
    /// Who started a task the person's move placed only as a task under the one it moved, to keep
    /// it within the levels the sidebar draws (`TaskNesting.flattening`): its parent is then the task
    /// it is drawn under, and this still names the task it was started from. Nil for a task the
    /// person moved itself, and for one no move placed.
    var placedStartedFromTaskID: UUID?
    /// The person moved the task to Chats ("Move to Chats", `TaskProjectMove`): the sidebar lists it
    /// there whatever its folder, even one a project holds, until it is moved to a project again.
    /// Its folder stays its cwd.
    private(set) var isMovedToChats: Bool
    /// The compactions Yardlet made of this Claude Code task while it was idle (`IdleCompaction`), by the ID
    /// Claude Code's saved conversation keeps them under, newest last: read back, they show as they did
    /// live, the marker with its note and no `/compact` (`ClaudeSubagentTranscriptReader.idleCompactions`).
    private(set) var idleCompactions: [String]

    /// The task this one was started from, as far as Yardlet knows: its parent, unless the person
    /// placed it (`isLineageDetached`), where only a task placed to keep the sidebar's levels still
    /// knows it (`placedStartedFromTaskID`). What follows from who started a task reads this rather
    /// than where the sidebar lists it: the sender a message names, the child tasks an agent's own
    /// archive takes along, the browser profile a new task starts from.
    var startedFromTaskID: UUID? { isLineageDetached ? placedStartedFromTaskID : parentTaskID }

    var additionalRootURLs: [URL] {
        additionalRoots.map { URL(filePath: $0, directoryHint: .isDirectory).standardizedFileURL }
    }

    /// The origin repository's folder, when this task runs in a worktree of it.
    var originWorkspaceURL: URL? {
        originWorkspacePath.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    init(
        id: UUID = UUID(),
        harness: HarnessKind,
        workspaceURL: URL,
        runtimeExecutableURL: URL,
        title: String,
        titleOrigin: SessionTitleOrigin = .legacy,
        previousTitles: [String] = [],
        status: SessionStatus = .ready,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        providerSessionID: String? = nil,
        hasUnreadUpdate: Bool = false,
        isParentRead: Bool = false,
        completionState: SessionCompletionState = .none,
        isPinned: Bool = false,
        providerOptions: [String: String] = [:],
        environmentScope: SessionEnvironmentScope = .native,
        inheritedContext: SideChatContext? = nil,
        connection: ProviderConnection? = nil,
        projectID: UUID? = nil,
        additionalRoots: [String] = [],
        originWorkspacePath: String? = nil,
        worktreeName: String? = nil,
        branch: String? = nil,
        parentTaskID: UUID? = nil,
        isLineageDetached: Bool = false,
        placedStartedFromTaskID: UUID? = nil,
        isMovedToChats: Bool = false,
        idleCompactions: [String] = []
    ) {
        self.id = id
        self.harness = harness
        self.workspaceURL = workspaceURL.standardizedFileURL
        self.runtimeExecutableURL = runtimeExecutableURL.standardizedFileURL
        self.title = title
        self.titleOrigin = titleOrigin
        self.previousTitles = previousTitles
        self.status = status
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.providerSessionID = providerSessionID
        self.hasUnreadUpdate = hasUnreadUpdate
        self.isParentRead = hasUnreadUpdate && isParentRead
        self.completionState = completionState
        self.isPinned = isPinned
        self.providerOptions = providerOptions
        self.environmentScope = environmentScope
        self.inheritedContext = inheritedContext
        self.connection = connection
        self.projectID = projectID
        self.additionalRoots = SessionRecord.normalizedRoots(additionalRoots, excluding: workspaceURL)
        self.originWorkspacePath = SessionRecord.normalizedOrigin(
            originWorkspacePath,
            excluding: workspaceURL
        )
        self.worktreeName = SessionRecord.normalizedLabel(worktreeName)
        self.branch = SessionRecord.normalizedLabel(branch)
        self.parentTaskID = parentTaskID == id ? nil : parentTaskID
        self.isLineageDetached = isLineageDetached
        self.placedStartedFromTaskID = placedStartedFromTaskID == id ? nil : placedStartedFromTaskID
        self.isMovedToChats = isMovedToChats
        self.idleCompactions = idleCompactions
    }

    /// How many idle compactions the task keeps; an earlier one reads back as the `/compact` it was sent as.
    static let idleCompactionLimit = 50

    mutating func recordIdleCompaction(_ compactionID: String) {
        guard !idleCompactions.contains(compactionID) else { return }
        idleCompactions = Array((idleCompactions + [compactionID]).suffix(Self.idleCompactionLimit))
    }

    /// How many replaced names the task keeps.
    static let previousTitleLimit = 5

    /// The person names the task `title`. The name it had stays findable, unless it is the new one.
    mutating func renamed(to title: String) {
        guard title != self.title else { return }
        previousTitles = Array((previousTitles.filter { $0 != title && $0 != self.title } + [self.title])
            .suffix(Self.previousTitleLimit))
        self.title = title
    }

    /// Puts the task in another project, or in Chats (nil), with the roots that come along
    /// (`TaskProjectMove`). The folder stays the cwd and is never among the roots.
    mutating func assignProject(_ id: UUID?, additionalRoots roots: [String]) {
        projectID = id
        isMovedToChats = id == nil
        additionalRoots = SessionRecord.normalizedRoots(roots, excluding: workspaceURL)
    }

    /// The destination's Git and project metadata replace the deleted folder's together.
    mutating func relocateWorkspace(to folder: URL, origin: WorkspaceGitOrigin, project: Project?, isMovedToChats: Bool) {
        workspaceURL = folder.standardizedFileURL
        originWorkspacePath = Self.normalizedOrigin(origin.originWorkspacePath, excluding: workspaceURL)
        worktreeName = origin.worktreeName
        branch = origin.branch
        projectID = project?.id
        self.isMovedToChats = isMovedToChats
        additionalRoots = TaskProjectMove.additionalRoots(for: self, in: project)
    }

    /// A folder is never its own origin, and a blank value is the same as no record at all.
    private static func normalizedOrigin(_ value: String?, excluding workspaceURL: URL) -> String? {
        guard let label = normalizedLabel(value) else { return nil }
        let origin = URL(filePath: label, directoryHint: .isDirectory)
        guard !Project.isSamePath(origin, workspaceURL) else { return nil }
        return ProjectSidebarPresentation.normalizedPath(for: origin)
    }

    private static func normalizedLabel(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func normalizedRoots(_ roots: [String], excluding workspaceURL: URL) -> [String] {
        var seen: Set<String> = [ProjectSidebarPresentation.folderKey(for: workspaceURL)]
        var result: [String] = []
        for root in roots {
            let url = URL(filePath: root, directoryHint: .isDirectory)
            guard seen.insert(ProjectSidebarPresentation.folderKey(for: url)).inserted else { continue }
            result.append(ProjectSidebarPresentation.normalizedPath(for: url))
        }
        return result
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case harness
        case workspaceURL
        case runtimeExecutableURL
        case title
        case titleOrigin
        case previousTitles
        case status
        case createdAt
        case updatedAt
        case providerSessionID
        case hasUnreadUpdate
        case isParentRead
        case completionState
        case isPinned
        case providerOptions
        case environmentScope
        case inheritedContext
        case connection
        case projectID
        case additionalRoots
        case originWorkspacePath
        case worktreeName
        case branch
        case parentTaskID
        case isLineageDetached
        case placedStartedFromTaskID
        case isMovedToChats
        case idleCompactions
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        connection = try container.decodeIfPresent(ProviderConnection.self, forKey: .connection)
        inheritedContext = try container.decodeIfPresent(SideChatContext.self, forKey: .inheritedContext)
        id = try container.decode(UUID.self, forKey: .id)
        harness = try container.decode(HarnessKind.self, forKey: .harness)
        workspaceURL = try container.decode(URL.self, forKey: .workspaceURL).standardizedFileURL
        runtimeExecutableURL = try container.decode(URL.self, forKey: .runtimeExecutableURL).standardizedFileURL
        title = try container.decode(String.self, forKey: .title)
        titleOrigin = try container.decodeIfPresent(
            SessionTitleOrigin.self,
            forKey: .titleOrigin
        ) ?? .legacy
        previousTitles = try container.decodeIfPresent([String].self, forKey: .previousTitles) ?? []
        status = try container.decode(SessionStatus.self, forKey: .status)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        providerSessionID = try container.decodeIfPresent(String.self, forKey: .providerSessionID)
        hasUnreadUpdate = try container.decodeIfPresent(Bool.self, forKey: .hasUnreadUpdate) ?? false
        let parentRead = try container.decodeIfPresent(Bool.self, forKey: .isParentRead) ?? false
        isParentRead = hasUnreadUpdate && parentRead
        completionState = try container.decodeIfPresent(SessionCompletionState.self, forKey: .completionState) ?? .none
        isPinned = try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        providerOptions = try container.decodeIfPresent(
            [String: String].self,
            forKey: .providerOptions
        ) ?? [:]
        environmentScope = try container.decodeIfPresent(
            SessionEnvironmentScope.self,
            forKey: .environmentScope
        ) ?? .native
        projectID = try container.decodeIfPresent(UUID.self, forKey: .projectID)
        additionalRoots = SessionRecord.normalizedRoots(
            try container.decodeIfPresent([String].self, forKey: .additionalRoots) ?? [],
            excluding: workspaceURL
        )
        originWorkspacePath = SessionRecord.normalizedOrigin(
            try container.decodeIfPresent(String.self, forKey: .originWorkspacePath),
            excluding: workspaceURL
        )
        worktreeName = SessionRecord.normalizedLabel(
            try container.decodeIfPresent(String.self, forKey: .worktreeName)
        )
        branch = SessionRecord.normalizedLabel(
            try container.decodeIfPresent(String.self, forKey: .branch)
        )
        let parent = try container.decodeIfPresent(UUID.self, forKey: .parentTaskID)
        parentTaskID = parent == id ? nil : parent
        isLineageDetached = try container.decodeIfPresent(Bool.self, forKey: .isLineageDetached) ?? false
        let starter = try container.decodeIfPresent(UUID.self, forKey: .placedStartedFromTaskID)
        placedStartedFromTaskID = starter == id ? nil : starter
        isMovedToChats = try container.decodeIfPresent(Bool.self, forKey: .isMovedToChats) ?? false
        idleCompactions = try container.decodeIfPresent([String].self, forKey: .idleCompactions) ?? []
    }
}

struct WorkspaceGroup: Identifiable, Hashable, Sendable {
    let workspaceURL: URL
    let sessions: [SessionRecord]
    /// The owning project, when the group's tasks belong to one. The sidebar's groups always have
    /// one; a group of a folder's tasks (`TaskNavigationProjection`) may not.
    var project: Project?

    var id: URL { workspaceURL }
    var displayName: String { project?.name ?? workspaceURL.lastPathComponent }
    /// Every folder the group covers, primary folder first.
    var roots: [URL] { project?.roots ?? [workspaceURL] }
    var additionalRoots: [URL] { project?.additionalRoots ?? [] }
}
