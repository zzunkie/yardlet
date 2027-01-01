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
    case interrupted
}

enum SessionEnvironmentScope: String, Codable, Sendable {
    case native
    case yardlet
}

enum SessionTitleOrigin: String, Codable, Sendable {
    case legacy
    case provisional
    case automatic
    case provider
    case manual
}

struct SessionRecord: Identifiable, Codable, Hashable, Sendable {
    let id: UUID
    private(set) var harness: HarnessKind
    private(set) var workspaceURL: URL
    var runtimeExecutableURL: URL
    var title: String
    var titleOrigin: SessionTitleOrigin
    private(set) var previousTitles: [String]
    var status: SessionStatus
    let createdAt: Date
    var updatedAt: Date
    var providerSessionID: String?
    var hasUnreadUpdate: Bool
    var isParentRead: Bool
    var completionState: SessionCompletionState
    var isPinned: Bool
    var providerOptions: [String: String]
    private(set) var environmentScope: SessionEnvironmentScope
    var inheritedContext: SideChatContext?
    var connection: ProviderConnection?
    private(set) var projectID: UUID?
    private(set) var additionalRoots: [String]
    var originWorkspacePath: String?
    var worktreeName: String?
    var branch: String?
    var parentTaskID: UUID?
    var isLineageDetached: Bool
    var placedStartedFromTaskID: UUID?
    private(set) var isMovedToChats: Bool
    private(set) var idleCompactions: [String]
    var sessionChain: TaskSessionChain?

    var startedFromTaskID: UUID? { isLineageDetached ? placedStartedFromTaskID : parentTaskID }

    var additionalRootURLs: [URL] {
        additionalRoots.map { URL(filePath: $0, directoryHint: .isDirectory).standardizedFileURL }
    }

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
        idleCompactions: [String] = [],
        sessionChain: TaskSessionChain? = nil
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
        self.sessionChain = sessionChain
    }

    static let idleCompactionLimit = 50

    mutating func replaceHarness(with harness: HarnessKind, scope: SessionEnvironmentScope) {
        self.harness = harness
        environmentScope = scope
    }

    mutating func keepSessionChainInStep(at date: Date = Date()) {
        guard let chain = sessionChain else { return }
        let reconciled = chain.reconciled(with: self, device: TaskSessionChain.thisDevice, at: date)
        if reconciled != chain { sessionChain = reconciled }
    }

    mutating func recordIdleCompaction(_ compactionID: String) {
        guard !idleCompactions.contains(compactionID) else { return }
        idleCompactions = Array((idleCompactions + [compactionID]).suffix(Self.idleCompactionLimit))
    }

    static let previousTitleLimit = 5

    mutating func renamed(to title: String) {
        guard title != self.title else { return }
        previousTitles = Array((previousTitles.filter { $0 != title && $0 != self.title } + [self.title])
            .suffix(Self.previousTitleLimit))
        self.title = title
    }

    mutating func assignProject(_ id: UUID?, additionalRoots roots: [String]) {
        projectID = id
        isMovedToChats = id == nil
        additionalRoots = SessionRecord.normalizedRoots(roots, excluding: workspaceURL)
    }

    mutating func relocateWorkspace(to folder: URL, origin: WorkspaceGitOrigin, project: Project?, isMovedToChats: Bool) {
        let left = workspaceURL
        workspaceURL = folder.standardizedFileURL
        originWorkspacePath = Self.normalizedOrigin(origin.originWorkspacePath, excluding: workspaceURL)
        worktreeName = origin.worktreeName
        branch = origin.branch
        projectID = project?.id
        self.isMovedToChats = isMovedToChats
        additionalRoots = TaskProjectMove.additionalRoots(for: self, in: project)
            .filter { !Project.isSamePath(URL(filePath: $0), left) }
    }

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
        case sessionChain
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
        sessionChain = try? container.decodeIfPresent(TaskSessionChain.self, forKey: .sessionChain)
    }
}

struct WorkspaceGroup: Identifiable, Hashable, Sendable {
    let workspaceURL: URL
    let sessions: [SessionRecord]
    var project: Project?

    var id: URL { workspaceURL }
    var displayName: String { project?.name ?? workspaceURL.lastPathComponent }
    var roots: [URL] { project?.roots ?? [workspaceURL] }
    var additionalRoots: [URL] { project?.additionalRoots ?? [] }
}
