import Foundation
import Observation

struct ConnectorAccountWatch {
    var isObserving = false
    var accountIDs: Set<UUID>?
}

@MainActor
@Observable
final class AppModel {
    let store: SessionStore
    let runtimeSelections: RuntimeSelectionStore
    let connections: ProviderConnectionStore
    let modelCatalogs: HarnessModelCatalogStore
    let composerDrafts: ComposerDrafts
    let taskWorkspaces: TaskWorkspaceStore
    let splitWindows: SplitWindows
    var splits: SplitStore { splitWindows.front }
    let projects: ProjectStore
    let codexEnvironmentManager: CodexEnvironmentManager?
    let worktrees: TaskWorktreeService
    let resourceMonitor = TaskResourceMonitor(table: LiveProcessTable())
    let pullRequests = TaskPullRequestMonitor()
    let pullRequestDetails: PullRequestDetailCenter
    let sessionRailPreferences: SessionRailPreferenceStore
    let scheduledTasks: ScheduledTaskCenter

    var transcriptBySessionID: TaskStateReader<[TranscriptEntry]> { transcripts.reader }
    let transcripts = TaskStateTable<[TranscriptEntry]>()
    private let transcriptTurns = TranscriptTurnsCache()
    @ObservationIgnored private var conversationSearches: [WeakConversationSearch] = []
    private struct WeakConversationSearch {
        weak var search: ConversationSearchMemo?
    }
    var errorBySessionID: [UUID: String] = [:]
    var codexPresentationBySessionID: TaskStateReader<CodexTaskState> { codexPresentations.reader }
    let codexPresentations = TaskStateTable<CodexTaskState>()
    var codexRailStateBySessionID: TaskStateReader<CodexTaskState> { codexRailStates.reader }
    private let codexRailStates = TaskStateTable<CodexTaskState>()
    private let codexRailReads = CodexRailStates()
    var generatedFilesBySessionID: TaskStateReader<[SessionRailContent.Output]> { generatedFiles.reader }
    private let generatedFiles = TaskStateTable<[SessionRailContent.Output]>()
    private let savedConversationReads = TaskStateTable<Int>()
    @ObservationIgnored private var savedConversationReadTasks: [String: Task<Void, Never>] = [:]
    private(set) var taskAttentionDetails: [UUID: TaskAttentionDetail] = [:]
    var browserHandoffWaits: [UUID: [BrowserHandoffWait]] = [:]
    var answerLineBySessionID: TaskStateReader<String> { answerLines.reader }
    private let answerLines = TaskStateTable<String>()
    @ObservationIgnored private var answerLineReads: [UUID: [AnswerLineSource: String?]] = [:]
    private struct AnswerLineSource: Hashable {
        let messageID: String
        let length: Int
        let hash: Int
    }
    var latestTurnBySessionID: TaskStateReader<TaskLatestTurn> { latestTurns.reader }
    private let latestTurns = TaskStateTable<TaskLatestTurn>()
    var claudeTranscriptTailBySessionID: TaskStateReader<ClaudeTranscriptTail> { claudeTranscriptTails.reader }
    private let claudeTranscriptTails = TaskStateTable<ClaudeTranscriptTail>()
    private(set) var codexHistorySelectionBySessionID: [UUID: CodexHistorySearchSelection] = [:]
    var conversationPlaceRequests: [UUID: ConversationPlaceRequest] = [:]
    let followUps: FollowUpQueueStore
    @ObservationIgnored var visualFixtureCodexHistory: [CodexThreadSummary] = []
    private(set) var shellRunsByEntryID: [UUID: ClaudeShellCommandRun] = [:]
    private(set) var runningShellCommandBySessionID: [UUID: UUID] = [:]
    @ObservationIgnored private(set) var pendingShellDeliveries: [UUID: [ClaudeShellDelivery]] = [:]
    @ObservationIgnored private var shellProcesses: [UUID: any ShellCommandRunning] = [:]
    @ObservationIgnored private var shellDeliveryTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored let taskShells = TaskShells(launch: .userLoginShell()) {
        TaskShellProcess(workingDirectory: $0, launch: $1)
    }
    var shellCommandLaunch: ShellLaunchEnvironment {
        get { taskShells.launch }
        set { taskShells.launch = newValue }
    }
    let codexCapabilitiesBySessionID = TaskStateTable<CodexCapabilityState>()
    private(set) var codexStatusBySessionID: [UUID: CodexStatusReading] = [:]
    let providerCapabilitiesBySessionID = TaskStateTable<ProviderCapabilityState>()
    private(set) var harnessSwitchesBySessionID: [UUID: HarnessSwitchState] = [:]
    let providerUsageBySessionID = TaskStateTable<HarnessProtocolUsage>()
    private(set) var restoredCodexTokenUsageBySessionID: [UUID: CodexThreadTokenUsage] = [:]
    @ObservationIgnored private var savedContextUsage: [UUID: TaskContextUsageSnapshot] = [:]
    @ObservationIgnored private var contextUsageSaves: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var liveContextUsageSessionIDs = Set<UUID>()
    private(set) var providerRetryBySessionID: [UUID: HarnessProviderRetry] = [:]
    private(set) var rateLimitWarningBySessionID: [UUID: HarnessRateLimit] = [:]
    let continuations = TaskContinuationCoordinator()
    private(set) var sessionJobsBySessionID: [UUID: [ClaudeSessionJob]] = [:]
    @ObservationIgnored private var runtimeStartedAt: [UUID: Date] = [:]
    @ObservationIgnored private var lastOnScreen: [UUID: Date] = [:]
    @ObservationIgnored private var memorySaverOnScreen = Set<UUID>()
    @ObservationIgnored private var memorySaverState = HarnessMemorySaver.State()
    @ObservationIgnored private var startsAskingForSuggestions = Set<UUID>()
    @ObservationIgnored private var runtimesWithoutSuggestions = Set<UUID>()
    @ObservationIgnored private var suggestionRestarts = Set<UUID>()
    @ObservationIgnored private var harnessMemorySaverTask: Task<Void, Never>?
    @ObservationIgnored private var memoryPressureSource: AnyObject?
    @ObservationIgnored private var runtimeClosings: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored let coordinationLog = TaskCoordinationLog()
    @ObservationIgnored private var runtimeStarts: [UUID: Task<Void, Error>] = [:]
    @ObservationIgnored var harnessMemorySaverTiming = HarnessMemorySaver.Timing()
    @ObservationIgnored var remoteWatchedTaskIDs = Set<UUID>()
    @ObservationIgnored private var sessionJobReads: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored let taskWaits = TaskWaits()
    @ObservationIgnored var taskWaitTiming = TaskWaitTiming()
    @ObservationIgnored private var movingAccounts = Set<String>()
    private(set) var instructionSourcesBySessionID: [UUID: [String]] = [:]
    private(set) var openingSideChats = Set<UUID>()
    private var forkingSessions = Set<UUID>()
    private var restartingSessions = Set<UUID>()
    @ObservationIgnored private var linkingCodexParents = Set<UUID>()
    private var branchMethodsByRuntime: [HarnessRegistry.Key: HarnessSessionBranchMethod?] = [:]
    @ObservationIgnored private var resolvingBranchMethods = Set<HarnessRegistry.Key>()
    private(set) var sessionMutations = Set<UUID>()
    private var reviewedFileRewinds: [UUID: FileRewindPreview] = [:]
    var pendingCodexReview: CodexReviewRequest?
    private(set) var switchingAccounts = AccountSwitchesUnderway()
    @ObservationIgnored var firstReadingWait: Duration = .seconds(3)
    @ObservationIgnored var accountMoveLook: (at: Date, task: Task<Void, Never>)?
    @ObservationIgnored var isLookingForAccountMoves = false
    @ObservationIgnored var looksForAccountMovesAgain = false
    @ObservationIgnored var claudeAccountsWithRoom: Set<String>?
    @ObservationIgnored var accountMovePreferenceObserver: (any NSObjectProtocol)?
    @ObservationIgnored var followedAccountMovePreference: Bool?
    var claudeDefaultContextLimit: UInt64?
    @ObservationIgnored var claudeContextLimitObserver: (any NSObjectProtocol)?
    private(set) var sideChatErrors: [UUID: String] = [:]
    private(set) var bootstrapError: String?
    var storageFailure: String?
    private(set) var unarchivingSessionIDs = Set<UUID>()
    let presses = TaskPresses()
    var renamingFromConversationIDs: Set<UUID> { presses.renaming }
    private(set) var archivedTaskError: String?
    private(set) var worktreeNotice: String?
    private(set) var missingTaskFolders: [UUID: TaskFolderMissing] = [:]
    private(set) var recoveringTaskFolders = Set<UUID>()
    private(set) var isRestoringIndex: Bool
    let initialTaskSurface: String?
    let initialCodexCapabilitySection: String?
    let initialCodexHistoryQuery: String?
    let initialSettingsSection: String?

    @ObservationIgnored private(set) var publicationCounts = AppModelPublicationCounts()
    @ObservationIgnored private(set) var eventsBySessionID: [UUID: [HarnessEventEnvelope]] = [:]
    @ObservationIgnored private(set) var providerActivityBySessionID: [UUID: Date] = [:]
    @ObservationIgnored private let transcriptBuilders = TranscriptBuilderTable()
    @ObservationIgnored private var pendingTranscriptDeltas: [UUID: [PendingTranscriptDelta]] = [:]
    @ObservationIgnored private var transcriptPublicationTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var codexSnapshotCheckpointTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var savedCodexRequests: [UUID: [CodexPendingServerRequest]] = [:]
    @ObservationIgnored private var modelRestoreErrors: [UUID: String] = [:]
    @ObservationIgnored private var savedCodexItems: [UUID: [CodexPersistedTimelineItem]] = [:]
    @ObservationIgnored private var codexPersistedTimelines: [UUID: CodexPersistedTimeline] = [:]
    @ObservationIgnored private var codexSettledTurns: [UUID: CodexSettledTurns] = [:]
    @ObservationIgnored private var codexItemSaveTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var implementingCodexPlans = Set<UUID>()
    @ObservationIgnored private var preparingCodexCommands = Set<UUID>()
    @ObservationIgnored var submissionStartedAt: [UUID: Date] = [:]
    @ObservationIgnored var idleCompactionTimers: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var idleCompactionRuns: [UUID: IdleCompactionRun] = [:]
    @ObservationIgnored private var codexPresentationTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var sessionTitleResolutionTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var sessionTitleRefreshes: [UUID: UUID] = [:]
    @ObservationIgnored private var followUpDrainTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var stoppingAfterTurnSessionIDs = Set<UUID>()
    @ObservationIgnored private var pendingStopAndSendItemBySessionID: [UUID: UUID] = [:]
    @ObservationIgnored private var codexTurnPageLoads = Set<UUID>()
    @ObservationIgnored private var claudeEarlierHistoryReads = Set<UUID>()
    @ObservationIgnored private var codexThreadReads = Set<UUID>()
    @ObservationIgnored private var codexRolloutPathBySessionID: [UUID: String] = [:]
    @ObservationIgnored var detachedFollowInterval: Duration = .seconds(2)
    @ObservationIgnored var claudeDesktopSessionsRoot = ClaudeDesktopSessionCatalog.defaultRoot()
    @ObservationIgnored var sessionListFollowSchedule = SessionListFollow.Schedule()
    @ObservationIgnored var sessionListFollowIsReady = false
    private(set) var isFollowingSessionLists = false
    @ObservationIgnored var sessionListFollowSkipsFolder: (URL) -> Bool = SessionListFollow.isTemporaryFolder
    @ObservationIgnored var antigravityConversationStore = AntigravityConversationStore.live
    @ObservationIgnored private var antigravityHistoryReads = Set<UUID>()
    @ObservationIgnored private var antigravityHistoryShown: [UUID: AntigravityHistoryShown] = [:]
    @ObservationIgnored var acpSessionHistory = ACPSessionHistory.live
    @ObservationIgnored private var acpConversationsReplayed: [UUID: String] = [:]
    @ObservationIgnored private var codexItemPageLoads = Set<String>()
    let isVisualFixture: Bool
    private static let fixtureRunsProviders = ["--ui-fixture=lifecycle", "--ui-fixture=perf"]
        .contains(where: CommandLine.arguments.contains)
    var usesVisualFixture: Bool { isVisualFixture }
    let registry: HarnessRegistry
    let preferences: UserDefaults
    private let codexPendingRequestRepository: CachedCodexPendingServerRequestRepository
    private let codexTimelineItemRepository: CachedCodexTimelineItemRepository
    let fileTaskIndex: FileTaskIndex?
    private let codexHistorySelectionRepository: any CodexHistorySelectionRepository
    private let transcriptRepository: any TranscriptRepository
    let transcriptSnapshots: TranscriptSnapshotWriter
    private let sessionTitleResolver: @Sendable (SessionRecord) -> String?
    private let sessionTitleRetryCount: Int
    private let sessionTitleRetryInterval: Duration
    let systemNotificationCenter: any SystemNotificationCenter
    @ObservationIgnored let applicationAttention: (any ApplicationAttention)?
    @ObservationIgnored let dockAttention: DockAttention?
    @ObservationIgnored var pendingNotificationResponses: [SystemNotificationResponse] = []
    @ObservationIgnored var pendingExternalLinks: [(urls: [URL], elsewhere: @MainActor (URL) -> Void)] = []
    @ObservationIgnored var approvalNotificationIDs: [UUID: [String: String]] = [:]
    @ObservationIgnored weak var browserWaitSource: BrowserHostClient?
    @ObservationIgnored var browserWaits: [UUID: BrowserTaskWait] = [:]
    @ObservationIgnored let agentDownloadChecks = AgentDownloadChecks()
#if DEBUG
    @ObservationIgnored var browserWaitAnnouncements: [String] = []
#endif
    var archivedTasksRevealRequest = 0
    var isSettingsRequested = false
    var taskSurfaceRevealRequest = 0
    var personalAgentReveal: PersonalAgentReveal?
    var mailReveal: MailThreadKey?
    @ObservationIgnored let personalAgentWatch = PersonalAgentWatch()
    @ObservationIgnored var personalAgentReadings = PersonalAgentReadings()
    @ObservationIgnored var personalAgentPreferenceObserver: (any NSObjectProtocol)?
    @ObservationIgnored var personalAgentPreferenceState: [String?] = []
    @ObservationIgnored let mailbox = MailboxCenter()
    @ObservationIgnored var tokenUsage = TokenUsageCenter(directory: TokenUsageCenter.defaultDirectory)
    @ObservationIgnored var tokenUsagePreferenceObserver: (any NSObjectProtocol)?
    @ObservationIgnored var mailboxPreferenceObserver: (any NSObjectProtocol)?
    @ObservationIgnored var mailboxAccountWatch = ConnectorAccountWatch()
    @ObservationIgnored let calendar = CalendarCenter()
    @ObservationIgnored var calendarPreferenceObserver: (any NSObjectProtocol)?
    @ObservationIgnored var calendarAccountWatch = ConnectorAccountWatch()
    private(set) var taskWindowIDs = Set<UUID>()
    private let restoresIndexOnLaunch: Bool
    @ObservationIgnored private let legacyFolderPreferences: LegacyProjectFolderPreferences
    private var notifiedBackgroundStates = Set<String>()
    private(set) var adaptersBySessionID: [UUID: any HarnessAdapter] = [:]
    let handlesBySessionID = TaskStateTable<HarnessSessionHandle>()
    private var eventTasksBySessionID: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored var agentTools: (any AgentToolLaunchProviding)?
    var connectorCenter: ConnectorCenter?
    private(set) var connectorScopeBySessionID: [UUID: ConnectorTaskScope] = [:]
    @ObservationIgnored var connectorViewHosts: [UUID: ConnectorViewHost] = [:]
    var remoteControl: RemoteControlService?
    var remoteHosts: RemoteHostDirectory?
    @ObservationIgnored var openRemoteTask: ((String, String) -> Void)?
    @ObservationIgnored var allowRemoteOnce: ((String, String, String) async -> Bool)?
    @ObservationIgnored var remoteNotificationGenerations: [String: UInt64] = [:]
    @ObservationIgnored var remoteNotificationWithdrawn = Set<String>()
    @ObservationIgnored var remoteNotificationTasks: [String: Task<Void, Never>] = [:]
    @ObservationIgnored var keepsScreenAwake = false
    @ObservationIgnored var screenAwakePausedForBattery = false
    @ObservationIgnored var keepsAwakeWithLidClosed = false
    @ObservationIgnored var lidAwakePause: LidAwakePause?
    var lidSleepHelper: LidSleepHelper?
    var launchAtLogin: LaunchAtLogin?
    @ObservationIgnored var settingsVault: VaultCenter?
    @ObservationIgnored var settingsUpdateChecks: YardletSettingSwitch?
    var cliUpdates: CLIUpdateCenter?
    var yardletInstructions: YardletInstructionsStore?
    var routingEvaluation: RoutingEvaluationStore?
    @ObservationIgnored var routingEvaluationLoop: Task<Void, Never>?
    @ObservationIgnored var routingEvaluationIsRunning = false
    let taskSuggestions: TaskSuggestionStore
    var sessionTools = SessionToolCenter() { didSet { watchSessionTools() } }
    var accountAssignments = AccountAssignmentLog()
    var simulators = SimulatorCenter() { didSet { wireSimulators() } }
    @ObservationIgnored var simulatorPreferenceObserver: (any NSObjectProtocol)?
    @ObservationIgnored var followedSimulatorPreference: Bool?
    @ObservationIgnored var endSimulatorScreens: @MainActor () -> Void = {}
    @ObservationIgnored lazy var simulatorTools: SimulatorAgentTools = makeSimulatorTools()
    var simulatorInstalls = SimulatorInstalls()
    @ObservationIgnored var askToRemoveSimulatorInstalls: @MainActor ([SimulatorInstalledItem]) async -> Bool = { _ in false }
    @ObservationIgnored var reportSimulatorRemovalFailures: @MainActor ([(SimulatorInstalledItem, String)]) -> Void = { _ in }

    init(
        store: SessionStore,
        runtimeSelections: RuntimeSelectionStore,
        registry: HarnessRegistry? = nil,
        connections: ProviderConnectionStore? = nil,
        modelCatalogs: HarnessModelCatalogStore? = nil,
        codexEnvironmentManager: CodexEnvironmentManager? = nil,
        bootstrapError: String? = nil,
        initialTranscripts: [UUID: [TranscriptEntry]] = [:],
        initialErrors: [UUID: String] = [:],
        initialCodexPresentation: [UUID: CodexTaskState] = [:],
        initialCodexQueues: [UUID: [QueuedFollowUp]] = [:],
        initialCodexCapabilities: [UUID: CodexCapabilityState] = [:],
        initialProviderCapabilities: [UUID: ProviderCapabilityState] = [:],
        initialProviderUsage: [UUID: HarnessProtocolUsage] = [:],
        codexQueueRepository: any CodexQueueRepository = UserDefaultsCodexQueueRepository(),
        preferences: UserDefaults = .yardlet,
        codexPendingRequestRepository: any CodexPendingServerRequestRepository = UserDefaultsCodexPendingServerRequestRepository(),
        codexTimelineItemRepository: any CodexTimelineItemRepository = UserDefaultsCodexTimelineItemRepository(),
        fileTaskIndex: FileTaskIndex? = nil,
        codexHistorySelectionRepository: any CodexHistorySelectionRepository = UserDefaultsCodexHistorySelectionRepository(),
        transcriptRepository: any TranscriptRepository = UserDefaultsTranscriptRepository(),
        conversationArchiveStore: (any ConversationArchiveStore)? = nil,
        composerDraftRepository: any ComposerDraftRepository = InMemoryComposerDraftRepository(),
        taskWorkspaceRepository: any TaskWorkspaceRepository = InMemoryTaskWorkspaceRepository(),
        taskSuggestionRepository: any TaskSuggestionRepository = InMemoryTaskSuggestionRepository(),
        splitRepository: any SplitRepository = InMemorySplitRepository(),
        projectRepository: any ProjectRepository = InMemoryProjectRepository(),
        scheduleRepository: any ScheduledTaskRepository = InMemoryScheduledTaskRepository(),
        chatWorkspaceHome: URL? = nil,
        worktrees: TaskWorktreeService = TaskWorktreeService(),
        legacyProjectFolderPreferences: LegacyProjectFolderPreferences? = nil,
        sessionTitleResolver: @escaping @Sendable (SessionRecord) -> String? = {
            ProviderSessionTitleResolver.title(for: $0)
        },
        sessionTitleRetryCount: Int = 40,
        sessionTitleRetryInterval: Duration = .milliseconds(250),
        systemNotificationCenter: any SystemNotificationCenter = LocalSystemNotificationCenter(),
        applicationAttention: (any ApplicationAttention)? = nil,
        restoresIndexOnLaunch: Bool = true,
        isVisualFixture: Bool = false,
        initialTaskSurface: String? = nil,
        initialCodexCapabilitySection: String? = nil,
        initialCodexHistoryQuery: String? = nil,
        initialSettingsSection: String? = nil,
        browserClient: @escaping @MainActor () -> BrowserHostClient? = { nil }
    ) {
        self.store = store
        self.runtimeSelections = runtimeSelections
        self.connections = connections ?? ProviderConnectionStore()
        self.modelCatalogs = modelCatalogs ?? HarnessModelCatalogStore()
        self.composerDrafts = ComposerDrafts(repository: composerDraftRepository)
        self.taskWorkspaces = TaskWorkspaceStore(repository: taskWorkspaceRepository, browserClient: browserClient)
        self.taskSuggestions = TaskSuggestionStore(repository: taskSuggestionRepository)
        let splitWindows = SplitWindows(repository: splitRepository)
        self.splitWindows = splitWindows
        browserClient()?.currentTasks = { [weak store, weak splitWindows, weak taskWorkspaces, weak mailbox] in
            var current = Set((splitWindows?.onScreenSessionIDs ?? []) + [store?.selectedSessionID].compactMap(\.self))
            if splitWindows?.showsHomeAnywhere == true { current.insert(TaskWorkspaceStore.draftID) }
            if mailbox?.isShown == true { current.insert(TaskWorkspaceStore.mailID) }
            return current.union(taskWorkspaces?.poppedOutBrowserIDs ?? [])
        }
        self.projects = ProjectStore(
            repository: projectRepository,
            chatWorkspaceHome: chatWorkspaceHome ?? (isVisualFixture
                ? FileManager.default.temporaryDirectory.appending(path: "yardlet-fixture-home", directoryHint: .isDirectory)
                : FileManager.default.homeDirectoryForCurrentUser))
        self.worktrees = worktrees
        self.codexEnvironmentManager = codexEnvironmentManager
        self.registry = registry ?? HarnessRegistry(
            codexEnvironmentManager: codexEnvironmentManager
        )
        self.followUps = FollowUpQueueStore(repository: codexQueueRepository)
        self.preferences = preferences
        self.claudeDefaultContextLimit = ClaudeContextLimitPreference.tokens(in: preferences)
        AccountHarnessScope.SubagentUse.prune(in: preferences)
        self.sessionRailPreferences = SessionRailPreferenceStore(defaults: preferences)
        self.pullRequestDetails = PullRequestDetailCenter(autoFix: PullRequestAutoFixStore(defaults: preferences))
        self.scheduledTasks = ScheduledTaskCenter(repository: scheduleRepository)
        self.codexPendingRequestRepository = CachedCodexPendingServerRequestRepository(codexPendingRequestRepository)
        self.codexTimelineItemRepository = CachedCodexTimelineItemRepository(codexTimelineItemRepository)
        self.fileTaskIndex = fileTaskIndex
        self.codexHistorySelectionRepository = codexHistorySelectionRepository
        self.transcriptRepository = transcriptRepository
        self.transcriptSnapshots = TranscriptSnapshotWriter(
            repository: transcriptRepository,
            conversationArchiveStore: conversationArchiveStore
        )
        self.sessionTitleResolver = sessionTitleResolver
        self.sessionTitleRetryCount = max(0, sessionTitleRetryCount)
        self.sessionTitleRetryInterval = sessionTitleRetryInterval
        self.systemNotificationCenter = systemNotificationCenter
        self.applicationAttention = applicationAttention
        self.dockAttention = applicationAttention.map(DockAttention.init(application:))
        self.restoresIndexOnLaunch = restoresIndexOnLaunch
        self.legacyFolderPreferences = legacyProjectFolderPreferences ?? LegacyProjectFolderPreferences()
        self.isRestoringIndex = restoresIndexOnLaunch
        self.isVisualFixture = isVisualFixture
        self.initialTaskSurface = initialTaskSurface
        self.initialCodexCapabilitySection = initialCodexCapabilitySection
        self.initialCodexHistoryQuery = initialCodexHistoryQuery
        self.initialSettingsSection = initialSettingsSection
        self.bootstrapError = bootstrapError
        self.modelCatalogs.codexModelsChanged = { [weak self] scope, models in
            guard let self, !models.isEmpty else { return }
            for session in self.store.sessions where session.harness == .codex
                && HarnessModelCatalogStore.scope(for: session.connection) == scope
                && self.codexCapabilitiesBySessionID[session.id] != nil
                && self.codexCapabilitiesBySessionID[session.id]?.modelCatalog.models != models {
                self.codexCapabilitiesBySessionID[session.id]?.modelCatalog.models = models
            }
        }
        continuations.model = self
        transcripts.didSet = { [weak self] id in
            guard let self else { return }
            let change = self.transcriptTurns.transcriptChanged(id, to: self.transcripts.unobservedValue(for: id))
            for entry in self.conversationSearches { entry.search?.transcriptChanged(id, change: change) }
            self.refreshAttentionDetail(for: id)
            if self.taskWaits.isWaiting(on: id), !self.isRunning(id) { self.taskMayHaveSettled(id, urgent: false) }
        }
        codexPresentations.didSet = { [weak self] id in
            guard let self else { return }
            self.transcriptSnapshots.sourceChanged(for: id)
            for entry in self.conversationSearches { entry.search?.codexStateChanged(id) }
            self.refreshCodexRailState(for: id)
            self.refreshAttentionDetail(for: id)
            self.linkCodexParentIfNeeded(for: id)
            self.keepCodexTokenUsage(for: id)
            if self.taskWaits.isWaiting(on: id), !self.isRunning(id) { self.taskMayHaveSettled(id, urgent: false) }
        }
        for (id, entries) in initialTranscripts { transcripts[id] = entries }
        for (id, entries) in initialTranscripts { transcriptBuilders[id] = TranscriptBuilder(entries: entries) }
        transcriptBuilders.readNow = { [weak self] id in
            guard let self else { return }
            self.showPersistedTranscript(self.transcriptSnapshots.restoreNow(id, self.transcriptRestoring([id])), for: id)
        }
        transcripts.willRead = { [weak transcriptBuilders = self.transcriptBuilders] id in transcriptBuilders?.readIfUnread(id) }
        errorBySessionID = initialErrors
        for (id, state) in initialCodexPresentation { codexPresentations[id] = state }
        followUps.seed(initialCodexQueues)
        followUps.queueDidEmpty = { [weak self] sessionID in self?.scheduleShellDelivery(for: sessionID) }
        followUps.queueDidChange = { [weak self] sessionID in self?.taskMayHaveSettled(sessionID, urgent: false) }
        followUps.claimDidEnd = { [weak self] sessionID in self?.startPlannedHarnessSwitchSoon(sessionID) }
        followUps.pauseDidEnd = { [weak self] sessionID in
            guard let self, !self.isRunning(sessionID) else { return }
            self.scheduleFollowUpDrain(for: sessionID)
            self.scheduleShellDelivery(for: sessionID)
        }
        for (id, state) in initialCodexCapabilities { codexCapabilitiesBySessionID[id] = state }
        for (id, state) in initialProviderCapabilities { providerCapabilitiesBySessionID[id] = state }
        for (id, usage) in initialProviderUsage { providerUsageBySessionID[id] = usage }
        if self.connections.codexEnvironmentManager == nil {
            self.connections.codexEnvironmentManager = codexEnvironmentManager
        }
        self.connections.selection = composerDrafts.home.connectionSelection
        self.connections.onSelectionChange = { [weak composerDrafts] selection in
            composerDrafts?.home.connectionSelection = selection
        }
        self.connections.onRemove = { [weak self] connection in
            guard let self else { return }
            self.closeIdleAgentRuns { $0.connection?.id == connection.id }
            guard connection.harness == .codex else { return }
            let home = connection.homePath ?? self.codexEnvironmentManager?.paths.nativeHomeURL.path()
                ?? CodexEnvironmentPaths.live().nativeHomeURL.path()
            self.personalAgentReadings.forget(source: connection.id + "|" + home)
        }
        if !restoresIndexOnLaunch {
            taskWorkspaces.restoreSelection(in: store)
            importFolderPreferencesIfNeeded(legacyProjectFolderPreferences)
        }
        splitWindows.adopt(
            selection: store.selectedSessionID,
            knownSessionIDs: Set(store.sessions.map(\.id)),
            isFinal: !restoresIndexOnLaunch
        )
        splitWindows.onFocusedSessionChange = { [weak store, weak self] id, isInFront in
            guard !isInFront else {
                store?.selectedSessionID = id
                return
            }
            if let id, let self, !self.isRestoringIndex { self.noteConversationOpened(id) }
            self?.continuations.taskOpened(id)
            self?.noteMemorySaverScreen()
        }
        store.onSelectionChange = { [weak splitWindows, weak self] id in
            splitWindows?.front.focusSession(id)
            if let id, let self, !self.isRestoringIndex { self.noteConversationOpened(id) }
            self?.continuations.taskOpened(id)
            self?.noteMemorySaverScreen()
        }
        watchSessionTools()
        wireSimulators()
        store.onStatusChange = { [weak self] id in
            if self?.isRunning(id) == false { self?.presses.turnEnded(id) }
            self?.continuations.restartRecordMayHaveChanged()
            self?.taskMayHaveSettled(id)
            self?.simulators.taskStatusChanged(id)
        }
        taskWorkspaces.onSideChatClose = { [weak self] id in self?.endSideChat(of: id) }
        self.connections.onSignedIn = { [weak self] harness, connection, isFirstReading in
            Task { await self?.continuations.continueTasks(afterSignInOf: harness, connection: connection, isFirstReading: isFirstReading) }
        }
        self.connections.onSubscriptionPaid = { [weak self] harness, connection in
            Task { await self?.continuations.clearPaymentErrors(of: harness, connection: connection) }
        }
        resourceMonitor.request = { [weak self] in self?.taskResourceRequest() ?? TaskResourceRequest() }
        resourceMonitor.describe = { [weak self] in self?.taskResourceDescription($0) }
        ScheduleNameDirectory.shared.describeTask = { [weak self] id in await self?.scheduleCardTask(id) }
        systemNotificationCenter.setResponseHandler { [weak self] response in
            Task { await self?.handleNotificationResponse(response) }
        }
        trackAttentionBadge()
        wireScheduledTasks()
    }

    private func importFolderPreferencesIfNeeded(_ preferences: LegacyProjectFolderPreferences? = nil) {
        projects.importFolderPreferences(
            preferences ?? legacyFolderPreferences,
            sessionWorkspaceURLs: store.sessions
                .filter { projects.project(for: $0) == nil && !$0.isMovedToChats }
                .map(\.workspaceURL)
        )
    }

    func project(for session: SessionRecord) -> Project? {
        projects.project(for: session)
    }

    func startNestedDraft(under session: SessionRecord) {
        let isChat = projects.isChat(session)
            && (session.isMovedToChats || projects.isChatFolder(session.workspaceURL))
        composerDrafts.home.startNested(under: session, project: project(for: session), isChat: isChat)
    }

    func instructionSources(for session: SessionRecord) -> TaskInstructionSources {
        InstructionSourceProjection.sources(
            providerReported: instructionSourcesBySessionID[session.id],
            cwd: session.workspaceURL,
            additionalRoots: session.additionalRootURLs
        )
    }

    func readInstructionSources(for session: SessionRecord) async -> TaskInstructionSources {
        let reported = instructionSourcesBySessionID[session.id]
        let folder = session.workspaceURL, roots = session.additionalRootURLs
        return await DiskLook.wait(at: folder) {
            InstructionSourceProjection.sources(providerReported: reported, cwd: folder, additionalRoots: roots)
        }
    }

    private(set) var hasRestoredIndex = false

    func restoreIndex(again: Bool = false, waitsForTitles: Bool = true, showsTasksUnread: Bool = false,
                      onListed: () -> Void = {}) async {
        guard restoresIndexOnLaunch, !hasRestoredIndex else { return }
        isRestoringIndex = true
        do {
            try await store.restore(readsArchive: false)
            prepareSessionChainsAtLaunch()
            if again { bootstrapError = nil }
            importFolderPreferencesIfNeeded(legacyFolderPreferences)
            taskWorkspaces.restoreSelection(in: store)
            splitWindows.restore(
                knownSessionIDs: Set(store.sessions.map(\.id)),
                fallbackSessionID: store.selectedSessionID
            )
            if let archived = store.archivedOutline {
                composerDrafts.retainSessions(Set(store.sessions.map(\.id)).union(archived.keys))
            }
            let listed = store.sessions.map(\.id)
            transcriptBuilders.expect(listed, readsWhenAsked: showsTasksUnread)
            let shown = Set(splitWindows.onScreenSessionIDs + [store.selectedSessionID].compactMap(\.self))
            await loadPersistedTranscripts(showsTasksUnread ? listed.filter(shown.contains) : listed)
            await loadSavedContextUsage()
            loadPersistedFollowUps()
            restoreQueuedSessionToolStarts()
            loadPersistedCodexHistorySelections()
            isRestoringIndex = false
            handlePendingNotificationResponses()
            handlePendingExternalLinks()
            onListed()
            let archive = Task { await store.loadArchivedSessionsIfNeeded() }
            await loadPersistedTranscripts(listed)
            await loadPersistedGrokSessionMetadata()
            await archive.value
            admitQueuedSessionToolStarts()
            sessionListFollowIsReady = true
            hasRestoredIndex = true
            Task { await resolvePendingHarnessSwitches() }
        } catch {
            bootstrapError = L10n.format(
                "Could not restore tasks: %@",
                error.localizedDescription
            )
        }
        isRestoringIndex = false
        if !again { Task { await withdrawQuestionsOfLastRun() } }
        handlePendingNotificationResponses()
        handlePendingExternalLinks()
        guard hasRestoredIndex else { return }
        let titles = Task { await reconcilePersistedProviderTitles() }
        if waitsForTitles { await titles.value }
    }

    func projectForNewTask(workspaceURL: URL, projectID: UUID?, registersProject: Bool = false) async -> Project? {
        if let chosen = projects.project(id: projectID) {
            return chosen.isHidden ? nil : chosen
        }
        if let owner = projects.project(containingRoot: workspaceURL) {
            return owner.isHidden ? nil : owner
        }
        let originRoot = await store.resolvedWorkspaceOrigin(for: workspaceURL).originWorkspaceURL
        if let chosen = projects.project(id: projectID) {
            return chosen.isHidden ? nil : chosen
        }
        if let owner = projects.project(containingRoot: workspaceURL)
            ?? originRoot.flatMap({ projects.project(containingRoot: $0) }) {
            return owner.isHidden ? nil : owner
        }
        guard registersProject, !projects.isChatFolder(workspaceURL) else { return nil }
        let root = originRoot ?? workspaceURL
        guard !projects.isChatFolder(root) else { return nil }
        return projects.ensureProject(forRoot: root)
    }

    private func folderProject(of folder: URL) async -> Project? {
        if let owner = projects.project(containingRoot: folder) { return owner }
        return await store.resolvedWorkspaceOrigin(for: folder).originWorkspaceURL
            .flatMap { projects.project(containingRoot: $0) }
    }

    func startsInChats(in folder: URL) async -> Bool {
        await folderProject(of: folder)?.isHidden == true
    }

    func createTask(_ submission: NewTaskDraft.Submission) async throws -> SessionRecord? {
        if submission.connection != nil {
            await connections.inspectRegistrations(for: submission.harness, runtimeSelections: runtimeSelections, useRecent: true)
        }
        let connection = connections.startConnection(submission.connection)
        await waitForFirstReading(of: submission.harness, connection: connection)
        if connections.snapshot(for: submission.harness, connection: connection)?.state == .paymentRequired {
            throw ProviderConnectionError.paymentRequired
        }
        if await isSignedOut(submission.harness, connection: connection) { throw HarnessSignInRequired() }
        let model = Self.modelOption(submission.providerOptions, harness: submission.harness)
        if let limit = PlanLimit(accountChoice(harness: submission.harness, connection: connection), model: model),
           !submission.sentByPerson || submission.approvedLimit != limit { throw limit }
        var checked = submission
        if !isVisualFixture, AttachmentCheck.holdsFiles(submission.attachments) {
            checked.attachments = try await AttachmentCheck.ready(submission.attachments,
                                                                  for: HarnessComposerInputPolicy(harness: submission.harness))
        }
        guard !checked.isCalledOff() else { return nil }
        let created = try await createSession(for: checked)
        if let created, let assignment = submission.accountAssignment {
            accountAssignments.record(assignment, for: created.id)
        }
        if let created, let origin = submission.suggestion {
            await recordSuggestedTaskStart(origin, startedTask: created)
        }
        return created
    }

    private func createSession(for submission: NewTaskDraft.Submission) async throws -> SessionRecord? {
        guard let folder = submission.workspaceURL else {
            try submission.connection?.validate(for: submission.harness)
            let chatFolder = try ChatWorkspaces.makeFolder(in: projects.chatRoot)
            let created = await createSession(
                id: submission.taskID, harness: submission.harness, workspaceURL: chatFolder,
                runtimeExecutableURL: submission.runtimeURL, title: submission.title,
                titleOrigin: submission.titleOrigin,
                initialPrompt: submission.prompt, initialAttachments: submission.attachments,
                connection: submission.connection, providerOptions: submission.providerOptions,
                selectsSession: submission.selectsTask, isStillShown: submission.isStillShown,
                windowID: submission.windowID, parentTaskID: submission.parentTaskID,
                takesDraftWorkspace: submission.takesDraftWorkspace, sentByPerson: submission.sentByPerson,
                keepsFirstMessage: submission.keepsFirstMessage, approvedLimit: submission.approvedLimit
            )
            if created == nil, !store.sessions.contains(where: { Project.isSamePath($0.workspaceURL, chatFolder) }),
               (try? FileManager.default.contentsOfDirectory(atPath: chatFolder.path(percentEncoded: false)))?
                   .isEmpty == true {
                try? FileManager.default.removeItem(at: chatFolder)
            }
            return created
        }
        guard submission.startsInNewWorktree, !isVisualFixture else {
            return await createSession(
                id: submission.taskID, harness: submission.harness, workspaceURL: folder,
                runtimeExecutableURL: submission.runtimeURL, title: submission.title,
                titleOrigin: submission.titleOrigin,
                initialPrompt: submission.prompt, initialAttachments: submission.attachments,
                connection: submission.connection, projectID: submission.projectID,
                providerOptions: submission.providerOptions,
                selectsSession: submission.selectsTask, isStillShown: submission.isStillShown,
                windowID: submission.windowID, parentTaskID: submission.parentTaskID,
                takesDraftWorkspace: submission.takesDraftWorkspace, sentByPerson: submission.sentByPerson,
                keepsFirstMessage: submission.keepsFirstMessage, approvedLimit: submission.approvedLimit,
                registersProject: submission.registersProject
            )
        }
        try submission.connection?.validate(for: submission.harness)
        let worktree = try await worktrees.create(from: folder, prompt: submission.prompt)
        let created = submission.isCalledOff() ? nil : await createSession(
            id: submission.taskID, harness: submission.harness, workspaceURL: worktree.workspaceURL,
            runtimeExecutableURL: submission.runtimeURL, title: submission.title,
            titleOrigin: submission.titleOrigin,
            initialPrompt: submission.prompt, initialAttachments: submission.attachments,
            connection: submission.connection, projectID: submission.projectID,
            sourceFolder: folder, workspaceOrigin: worktree.origin, providerOptions: submission.providerOptions,
            selectsSession: submission.selectsTask, isStillShown: submission.isStillShown,
            windowID: submission.windowID, parentTaskID: submission.parentTaskID,
            takesDraftWorkspace: submission.takesDraftWorkspace, sentByPerson: submission.sentByPerson,
            keepsFirstMessage: submission.keepsFirstMessage, approvedLimit: submission.approvedLimit,
            registersProject: submission.registersProject
        )
        if created == nil,
           !store.sessions.contains(where: { Project.isSamePath($0.workspaceURL, worktree.workspaceURL) }) {
            await worktrees.discard(worktree)
        } else if let created, worktree.largeFilesLeftAsPointers > 0 {
            addWorktreeNotice(HostWords.largeFilesLeftAsPointers(worktree.largeFilesLeftAsPointers, in: created.title))
        }
        return created
    }

    @discardableResult
    func createSession(
        id: UUID = UUID(),
        harness: HarnessKind,
        workspaceURL: URL,
        runtimeExecutableURL: URL,
        title: String,
        titleOrigin: SessionTitleOrigin? = nil,
        initialPrompt: String? = nil,
        initialPromptSender: (id: UUID, title: String, quotes: [TaskMessage.Quote])? = nil,
        initialAttachments: [CodexUserInput] = [],
        connection: ProviderConnection? = nil,
        projectID: UUID? = nil,
        sourceFolder: URL? = nil,
        workspaceOrigin: WorkspaceGitOrigin? = nil,
        providerOptions: [String: String] = [:],
        selectsSession: Bool = true,
        isStillShown: @MainActor () -> Bool = { true },
        windowID: UUID? = nil,
        parentTaskID: UUID? = nil,
        takesDraftWorkspace: Bool = false,
        holdsInitialPrompt: Bool = false,
        isMovedToChats: Bool = false,
        sentByPerson: Bool = false,
        keepsFirstMessage: Bool = false,
        approvedLimit: PlanLimit? = nil,
        registersProject: Bool = false
    ) async -> SessionRecord? {
        let primaryFolder = sourceFolder ?? workspaceURL
        var createdSessionID: UUID?
        let keepsMessage = keepsFirstMessage || !sentByPerson
        let firstMessage = initialPrompt.map { prompt in
            initialPromptSender.map {
                TaskMessage(senderID: $0.id.uuidString, senderName: $0.title, body: prompt,
                            relation: .parent, quotes: $0.quotes).text(in: .yardlet)
            } ?? prompt
        }
        if connection != nil { await connections.inspectRegistrations(for: harness, runtimeSelections: runtimeSelections, useRecent: true) }
        let connection = connections.startConnection(connection)
        do {
            try connection?.validate(for: harness)
            let project = isMovedToChats
                ? nil
                : await projectForNewTask(workspaceURL: primaryFolder, projectID: projectID, registersProject: registersProject)
            let staysInChats = if isMovedToChats { true } else if project == nil { await startsInChats(in: primaryFolder) } else { false }
            let matchedRoot: URL = if let project, project.contains(root: primaryFolder) {
                primaryFolder
            } else {
                await store.resolvedWorkspaceOrigin(for: primaryFolder).originWorkspaceURL ?? primaryFolder
            }
            let additionalRoots = project.map { project in
                project.contains(root: matchedRoot)
                    ? project.roots
                        .filter { !Project.isSamePath($0, matchedRoot) }
                        .map { ProjectSidebarPresentation.normalizedPath(for: $0) }
                    : []
            } ?? []
            let session = try await store.createSession(
                id: id,
                harness: harness,
                workspaceURL: workspaceURL,
                runtimeExecutableURL: runtimeExecutableURL,
                title: title,
                titleOrigin: titleOrigin ?? (initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? .provisional
                    : .manual),
                selectsSession: false,
                providerOptions: providerOptions,
                connection: connection,
                projectID: project?.id,
                additionalRoots: additionalRoots,
                isMovedToChats: staysInChats,
                workspaceOrigin: workspaceOrigin,
                parentTaskID: parentTaskID
            )
            createdSessionID = session.id
            noteConversationStarted(session)
            if selectsSession, isStillShown(), !splitWindows.takes(session.id, startedIn: windowID) {
                store.selectedSessionID = session.id
            }
            let marked = sentByPerson && startsAskingForSuggestions.insert(session.id).inserted
            defer { if marked { startsAskingForSuggestions.remove(session.id) } }
            if takesDraftWorkspace { handOffDraftWorkspace(to: session.id) }
            if holdsInitialPrompt { return store.sessions.first(where: { $0.id == session.id }) ?? session }
            try await startCreatedSession(session, initialPrompt: initialPrompt, text: firstMessage,
                                          initialAttachments: initialAttachments, keepsMessage: keepsMessage,
                                          allowing: sentByPerson ? approvedLimit : nil,
                                          returning: sentByPerson ? .queue : .conversation)
            return store.sessions.first(where: { $0.id == session.id }) ?? session
        } catch {
            if let id = createdSessionID {
                guard let created = store.sessions.first(where: { $0.id == id }) else { return nil }
                if followUps.isStopping {
                    guard sentByPerson else { return nil }
                    if !followUps.isSending(in: id), let firstMessage, !firstMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        followUps.startSending(QueuedFollowUp(draft: CodexComposerDraft(
                            inputs: [.text(firstMessage)] + initialAttachments)), in: id)
                    }
                    return created
                }
                let reason = await reasonNotStarted(error, harness: harness)
                await turnEnded(id, as: .failed, cause: .notStarted, notificationDetail: reason)
                errorBySessionID[id] = reason
                recordUnstartedMessage(firstMessage, attachments: initialAttachments, error: reason, for: id)
            } else {
                bootstrapError = error.localizedDescription
            }
            return nil
        }
    }

    @discardableResult
    func startHeldTask(_ session: SessionRecord, text: String) async -> Bool {
        do {
            try await startCreatedSession(session, initialPrompt: text, text: text, initialAttachments: [], keepsMessage: true)
            return true
        } catch {
            guard !followUps.isStopping, store.sessions.contains(where: { $0.id == session.id }) else { return false }
            let reason = await reasonNotStarted(error, harness: session.harness)
            await turnEnded(session.id, as: .failed, cause: .notStarted, notificationDetail: reason)
            errorBySessionID[session.id] = reason
            recordUnstartedMessage(text, attachments: [], error: reason, for: session.id)
            return false
        }
    }

    private func reasonNotStarted(_ error: any Error, harness: HarnessKind) async -> String {
        let message = error.localizedDescription
        guard ProviderSignIn.asksToSignIn(message), await !continuations.canReach(harness) else { return message }
        return ProviderSignIn.offline(harness)
    }

    private func recordUnstartedMessage(_ text: String?, attachments: [CodexUserInput], error: String,
                                        for sessionID: UUID) {
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            keepUnstartedMessage(text, attachments: attachments, error: error, for: sessionID)
        }
        recordLocalError(error, for: sessionID)
    }

    func keepUnstartedMessage(_ text: String, attachments: [CodexUserInput], error: String, for sessionID: UUID) {
        let draft = CodexComposerDraft(inputs: [.text(text)] + attachments)
        let input = HarnessUserInput.projecting(draft).input
        var entryID: UUID?
        mutateTranscript(for: sessionID, publishImmediately: true) { builder in
            entryID = builder.appendUser(input.promptText, images: input.transcriptImages)
        }
        followUps.append(QueuedFollowUp(draft: draft, state: .failed, failureMessage: error, unstartedEntryID: entryID),
                         to: sessionID)
    }

    private func startCreatedSession(_ session: SessionRecord, initialPrompt: String?, text: String?,
                                     initialAttachments: [CodexUserInput], keepsMessage: Bool,
                                     allowing approval: PlanLimit? = nil,
                                     returning place: UnsentMessagePlace = .conversation) async throws {
        let sends = initialPrompt?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        if sends { try checkPlanLimit(session, allowing: approval) }
        let startsTurn = sends && followUps.beginTurnStart(session.id)
        defer { if startsTurn { turnStartEnded(for: session) } }
        var kept: QueuedFollowUp?
        if sends, keepsMessage, let text = text ?? initialPrompt {
            let message = QueuedFollowUp(draft: CodexComposerDraft(inputs: [.text(text)] + initialAttachments))
            followUps.startSending(message, in: session.id)
            kept = message
        }
        if startsTurn { await markSubmissionStarted(for: session.id) }
        do {
            try await attach(session, resumesExistingSession: false)
        } catch {
            if let kept, !followUps.isStopping { followUps.doneSending(kept.id, in: session.id) }
            if startsTurn { fileRewindTurnDidNotStart(session.id) }
            throw error
        }
        if let kept {
            guard !followUps.isStopping else { return }
            followUps.doneSending(kept.id, in: session.id)
        }
        guard sends, let initialPrompt else { return }
        try checkPlanLimit(session, allowing: approval)
        if initialAttachments.isEmpty {
            await send(HarnessUserInput(text: text ?? initialPrompt), to: session, allowing: approval, continuingStart: startsTurn,
                       returning: place)
        } else {
            let draft = CodexComposerDraft(inputs: [.text(initialPrompt)] + initialAttachments)
            if session.harness == .codex {
                await submitCodex(draft, action: .automatic, to: session, allowing: approval, continuingStart: startsTurn,
                                  returning: place)
            } else {
                await send(HarnessUserInput.projecting(draft).input, to: session, allowing: approval, continuingStart: startsTurn,
                           returning: place)
            }
        }
    }

    @discardableResult
    func branch(
        _ session: SessionRecord,
        at point: BranchPoint = .latest,
        placement: BranchPlacement = .sidebar,
        askedIn windowID: UUID? = nil
    ) async -> SessionRecord? {
        let asked = splitWindows.place(in: windowID)
        let child: SessionRecord?
        switch (placement, point) {
        case (.sidePanel, .latest):
            return await prepareSideChat(for: session)
        case (.sidePanel, _):
            return nil
        case (.sidebar, .start), (.sidebarInBackground, .start):
            child = await presses.during(session.id) { await startNewChat(from: session) }
        case (.sidebar, .latest), (.sidebarInBackground, .latest):
            child = await presses.during(session.id) { await forkTask(session, throughTurnID: nil) }
        case let (.sidebar, .turn(turnID)), let (.sidebarInBackground, .turn(turnID)):
            child = await presses.during(session.id) { await forkTask(session, throughTurnID: turnID) }
        }
        if placement == .sidebar, let child { select(child.id, askedIn: asked) }
        return child
    }

    private func select(_ id: UUID, askedIn place: SplitWindows.AskedPlace) {
        if !splitWindows.takes(id, askedIn: place) { store.selectedSessionID = id }
    }

    func canBranch(_ session: SessionRecord) -> Bool {
        guard !harnessSwitchIsPending(session) else { return false }
        let method: HarnessSessionBranchMethod?
        if let adapter = adaptersBySessionID[session.id] {
            method = (adapter as? any HarnessSessionBranching)?.sessionBranchMethod
        } else {
            let key = branchKey(of: session)
            guard let known = branchMethodsByRuntime[key] else {
                if resolvingBranchMethods.insert(key).inserted {
                    Task { _ = await branchMethod(for: session) }
                }
                return false
            }
            method = known
        }
        if method == .agentSession { return session.providerSessionID != nil }
        return method != nil
    }

    private func branchMethod(for session: SessionRecord) async -> HarnessSessionBranchMethod? {
        let key = branchKey(of: session)
        let adapter: any HarnessAdapter
        if let attached = adaptersBySessionID[session.id] {
            adapter = attached
        } else {
            adapter = await registryAdapter(for: session)
        }
        defer { resolvingBranchMethods.remove(key) }
        let branching = adapter as? any HarnessSessionBranching
        let method = branching?.sessionBranchMethod
        guard branching?.knowsSessionBranchMethod != false else {
            if branchMethodsByRuntime[key] == nil { branchMethodsByRuntime[key] = .some(nil) }
            return branchMethodsByRuntime[key] ?? nil
        }
        if branchMethodsByRuntime[key] != .some(method) { branchMethodsByRuntime[key] = .some(method) }
        return method
    }

    private func forkTask(_ session: SessionRecord, throughTurnID: String?) async -> SessionRecord? {
        guard !harnessSwitchIsPending(session) else { return nil }
        if throughTurnID != nil, harnessSwitchOwnTurns(of: session) == .none { return nil }
        switch await branchMethod(for: session) {
        case .savedConversation? where throughTurnID == nil:
            return await forkSavedConversation(session, selectsSession: true)
        case .attachedSession?:
            return await forkAttachedSession(session, selectsSession: true, throughTurnID: throughTurnID)
        case .agentSession? where throughTurnID == nil:
            return await forkAgentSession(session, selectsSession: true)
        case .savedConversation?, .agentSession?, nil:
            return nil
        }
    }

    private func prepareSideChat(for parent: SessionRecord) async -> SessionRecord? {
        guard store.sessions.contains(where: { $0.id == parent.id }) else { return nil }
        let workspace = taskWorkspaces.state(for: parent.id)
        if let id = workspace.sideChatSessionID, id != parent.id,
           let existing = store.sessions.first(where: { $0.id == id }) { return existing }
        guard openingSideChats.insert(parent.id).inserted else { return nil }
        defer { openingSideChats.remove(parent.id); taskMayHaveSettled(parent.id) }
        sideChatErrors.removeValue(forKey: parent.id)
        let method = await branchMethod(for: parent)
        guard store.sessions.contains(where: { $0.id == parent.id }) else { return nil }
        if method == .savedConversation, !isVisualFixture {
            guard let child = await forkSavedConversation(parent, selectsSession: false) else { return nil }
            guard matchingSession(parent) != nil else { return nil }
            workspace.sideChatSessionID = child.id
            taskWorkspaces.persistNow()
            return child
        }
        if method == .attachedSession, parent.providerSessionID != nil,
           !isVisualFixture || Self.fixtureRunsProviders {
            guard let child = await forkAttachedSession(parent, selectsSession: false) else { return nil }
            workspace.sideChatSessionID = child.id
            taskWorkspaces.persistNow()
            return child
        }
        if method == .agentSession, parent.providerSessionID != nil,
           !isVisualFixture || Self.fixtureRunsProviders {
            guard let child = await forkAgentSession(parent, selectsSession: false) else { return nil }
            workspace.sideChatSessionID = child.id
            taskWorkspaces.persistNow()
            return child
        }
        flushTranscriptDeltas(for: parent.id)
        let entries = transcriptBuilders[parent.id]?.entries ?? transcriptBySessionID[parent.id] ?? []
        let context = SideChatContext(source: parent, entries: entries)
        do {
            let child = try await store.createSession(
                harness: parent.harness,
                workspaceURL: parent.workspaceURL,
                runtimeExecutableURL: parent.runtimeExecutableURL,
                title: L10n.string("Side chat"), titleOrigin: .automatic,
                environmentScope: parent.environmentScope, selectsSession: false,
                inheritedContext: context.messages.isEmpty ? nil : context,
                providerOptions: Self.inheritedOptions(parent.providerOptions, harness: parent.harness, chosen: [:]),
                connection: parent.connection, isTemporary: true
            )
            guard store.sessions.contains(where: { $0.id == parent.id }) else {
                try? await discardSession(id: child.id)
                return nil
            }
            workspace.sideChatSessionID = child.id
            if !context.messages.isEmpty {
                transcriptBuilders[child.id] = TranscriptBuilder(entries: context.readingEntries)
                publishTranscript(for: child.id)
            }
            taskWorkspaces.persistNow()
            return child
        } catch {
            if store.sessions.contains(where: { $0.id == parent.id }) {
                sideChatErrors[parent.id] = error.localizedDescription
            }
            return nil
        }
    }

    func endSideChat(of parentID: UUID) {
        guard let workspace = taskWorkspaces.loadedState(for: parentID), let id = workspace.sideChatSessionID else { return }
        workspace.sideChatSessionID = nil
        sideChatErrors.removeValue(forKey: parentID)
        guard store.isTemporary(id), let child = store.sessions.first(where: { $0.id == id }) else { return }
        Task { await removeSessionState(for: child, removal: .discard) }
    }

    private func endSideChatsForQuit() async {
        for parent in store.sessions {
            guard let workspace = taskWorkspaces.loadedState(for: parent.id),
                  let id = workspace.sideChatSessionID, store.isTemporary(id) else { continue }
            workspace.sideChatSessionID = nil
            workspace.setPanels(TaskSurfaceNavigationProjection.closingTrailingTab("sideChat", in: workspace.panels))
        }
        for session in store.sessions where store.isTemporary(session.id) {
            await removeSessionState(for: session, removal: .discard)
        }
    }

    func setShowsTasks(_ shows: Bool, inWindow windowID: UUID) {
        guard taskWindowIDs.contains(windowID) != shows else { return }
        if shows {
            taskWindowIDs.insert(windowID)
            reviewRemotePresence()
        } else {
            taskWindowIDs.remove(windowID)
        }
    }

    func isSessionVisible(_ id: UUID) -> Bool {
        splitWindows.shown(in: taskWindowIDs).contains { window in
            guard let selected = window === splits ? store.selectedSessionID : window.focusedSessionID else { return false }
            return (selected == id || taskWorkspaces.state(for: selected).showsBeside(id)) && splitWindows.isSeen(window.id)
        } || splitWindows.stores.contains {
            splitWindows.isShowingHome($0.id) && taskWorkspaces.state(for: TaskWorkspaceStore.draftID).showsBeside(id)
                && splitWindows.isSeen($0.id)
        }
    }

    func isSessionDrawn(_ id: UUID) -> Bool {
        isSessionVisible(id) || splitWindows.shown(in: taskWindowIDs).contains {
            $0.maximizedPane == nil && splitWindows.isSeen($0.id)
                && $0.activeSplit?.sessionIDs.contains { $0 == id || taskWorkspaces.state(for: $0).showsBeside(id) } == true
        }
    }

    private func contextualDraft(_ draft: CodexComposerDraft, for sessionID: UUID) throws -> CodexComposerDraft {
        let shaped = try sideChatContextualDraft(draft, for: sessionID)
        guard let handoff = harnessSwitchContext(for: sessionID) else { return shaped }
        let images = harnessSwitchImages(for: sessionID).map { CodexUserInput.localImage($0) }
            .filter { !shaped.inputs.contains($0) }
        return CodexComposerDraft(inputs: [.text(handoff)] + images + shaped.inputs)
    }

    func forgetModelRestoreError(of sessionID: UUID) {
        modelRestoreErrors.removeValue(forKey: sessionID)
    }

    private func sideChatContextualDraft(_ draft: CodexComposerDraft, for sessionID: UUID) throws -> CodexComposerDraft {
        guard let context = store.sessions.first(where: { $0.id == sessionID })?.inheritedContext,
              context.nativeForkSource == nil, context.nativeConversationOrigin == nil,
              !context.isDelivered else { return draft }
        return CodexComposerDraft(inputs: [.text(try context.prefix())] + draft.inputs)
    }

    private func contextWasDelivered(to sessionID: UUID) async throws {
        guard let context = store.sessions.first(where: { $0.id == sessionID })?.inheritedContext,
              !context.isDelivered else { return }
        try await store.updateSession(id: sessionID, inheritedContextDelivered: true)
    }

    func resume(_ session: SessionRecord) async {
        guard !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse),
              let session = store.sessions.first(where: { $0.id == session.id }) else { return }
        noteConversationOpened(session.id)
        if let refusal = sendRefusal(for: session) {
            composerDrafts.tasks.draft(for: session.id).notice = refusal.message
            return
        }
        do {
            await refreshNativeClaudeConversation(for: session)
            await refreshNativeAntigravityConversation(for: session)
            await replayACPConversation(for: session)
            guard matchingSession(session) != nil else { return }
            try await attach(session, resumesExistingSession: session.providerSessionID != nil)
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            await turnEnded(session.id, as: .failed, cause: .notStarted, notificationDetail: error.localizedDescription)
            errorBySessionID[session.id] = error.localizedDescription
        }
    }

    func send(_ prompt: String, to session: SessionRecord) async {
        let draft = composerDrafts.tasks.draft(for: session.id)
        if draft.editState != nil {
            await submitConversationEdit(.init(inputs: [.text(prompt)] + draft.attachments), to: session)
            return
        }
        let marked = await preparePendingTurnReportForPersonMessage(action: .automatic, in: session)
        defer { if marked, !isRunning(session.id) { sessionTools.activePersonTurnSessionIDs.remove(session.id) } }
        await send(HarnessUserInput(text: prompt), to: session)
    }

    private func personMessageSteersRunningTurn(action: CodexComposerAction, in session: SessionRecord) -> Bool {
        guard Self.isWorking(session) else { return false }
        switch action {
        case .queue:
            return false
        case .steer:
            return FollowUpPolicy(harness: session.harness)?.steers == true
        case .automatic:
            return FollowUpMode.current(in: preferences) == .steer
                && FollowUpPolicy(harness: session.harness)?.steers == true
                && continuations.accountSwitchesAfterTurn[session.id] == nil
        }
    }

    @discardableResult
    private func preparePendingTurnReportForPersonMessage(action: CodexComposerAction, in session: SessionRecord) async -> Bool {
        if action != .queue, !Self.isWorking(session) {
            await settlePendingTurnReportBeforePersonTurn(for: session.id)
            sessionTools.activePersonTurnSessionIDs.insert(session.id)
            return true
        }
        if personMessageSteersRunningTurn(action: action, in: session),
           sessionTools.pendingTurnReport(for: session.id)?.awaitsNewTurn != true {
            sessionTools.clearPendingTurnReport(for: session.id)
        }
        return false
    }

    @discardableResult
    func sendDraft(of session: SessionRecord, action: CodexComposerAction = .automatic,
                   allowing approval: PlanLimit? = nil, taken: @escaping @MainActor () -> Void = {}) -> Task<Void, Never>? {
        if action != .queue, let limit = planLimit(for: session, action: action), limit != approval {
            composerDrafts.tasks.draft(for: session.id).blockedAction = action
            return nil
        }
        let wiring = ComposerSessionOptionsProjection.wiring(for: session.harness)
        let options = AppModelRemoteBridge.composerOptions(of: session, in: self)
        let draft = composerDrafts.tasks.draft(for: session.id), settings = followUps.settingChange(of: session.id)
        let take = {
            draft.takeMessage(options: options, action: action, submitsCodexDraft: wiring.submission == .codexDraft,
                              submitsFollowUp: wiring.followUpQueue != nil)
        }
        guard !isVisualFixture, draft.attaching.isUnderWay || AttachmentCheck.holdsFiles(draft.submission.inputs) else {
            guard let message = take() else { return nil }
            taken()
            return Task { await deliver(message, to: session, allowing: approval, after: settings) }
        }
        guard !draft.isCheckingFiles else { return nil }
        draft.notice = nil
        let taking = draft.takeWhenReady(for: options.input) { [weak self] in
            guard let self, !isHeld(session, by: TaskBlocker.holdingOffActions) else { return nil }
            return take()
        }
        return Task {
            guard let message = await taking?.value else { return }
            taken()
            await deliver(message, to: session, allowing: approval, after: settings)
        }
    }

    private func deliver(_ message: ComposerSend, to session: SessionRecord, allowing approval: PlanLimit?,
                         after settings: WorkUnderWay.Stretch?) async {
        let hasFailed = settings?.hasFailed == true
        switch message {
        case let .codexDraft(draft, _) where hasFailed: giveBackUnsettled(draft, to: .composer, in: session.id)
        case let .input(input, _) where hasFailed: giveBackUnsettled(Self.codexDraft(from: input), to: .composer, in: session.id)
        case let .codexDraft(draft, action): await sendPersonsCodexDraft(draft, action: action, to: session, allowing: approval)
        case let .input(input, action): await sendPersonsMessage(input, action: action, to: session, allowing: approval)
        }
    }

    func sendPersonsMessage(_ input: HarnessUserInput, action requested: CodexComposerAction = .automatic,
                            to session: SessionRecord, allowing approval: PlanLimit? = nil, fromRemote: Bool = false) async {
        guard await switchLets(Self.codexDraft(from: input), go: fromRemote ? .queue : .composer, in: session.id),
              await settingsLet(Self.codexDraft(from: input), go: fromRemote ? .queue : .composer, in: session.id) else { return }
        let (action, waits) = sendingWhileWaiting(requested, text: input.text, in: session)
        noteConversationOpened(session.id)
        if action != .queue || fromRemote, let limit = planLimit(for: session, action: action), limit != approval {
            if fromRemote {
                reportTaskError(limit.message, in: session.id)
            } else {
                keepAtLimit(Self.codexDraft(from: input), limit, action: action, place: .composer, in: session.id)
            }
            return
        }
        let marked = startsAskingForSuggestions.insert(session.id).inserted
        defer { if marked { startsAskingForSuggestions.remove(session.id) } }
        let queued = Set(followUps.queue(for: session.id).map(\.id))
        let markedPerson = await preparePendingTurnReportForPersonMessage(action: action, in: session)
        defer { if markedPerson { personMessageLeft(session.id) } }
        let place: UnsentMessagePlace = fromRemote ? .queue : .composer
        let isTaken = if action == .automatic {
            await send(input, to: session, allowing: approval, returning: place)
        } else {
            await submitFollowUp(input, action: action, to: session, allowing: approval, returning: place)
        }
        if isTaken, let waits, await answerWaits(waits, forPersonsMessageIn: session.id) {
            await stopTurnForDeclinedWait(of: session, after: queued)
        }
    }

    private func sendingWhileWaiting(_ action: CodexComposerAction, text: String, in session: SessionRecord)
        -> (CodexComposerAction, [NotificationApprovalProjection.PendingRequest]?) {
        guard action != .queue, let waits = waitsForPersonsMessage(text, in: session.id) else {
            return (action, nil)
        }
        guard action == .automatic else { return (action, waits) }
        guard continuations.accountSwitchesAfterTurn[session.id] == nil else { return (action, nil) }
        let steers = FollowUpPolicy(harness: session.harness)?.steers ?? false
        return (steers ? .steer : .queue, waits)
    }

    private func stopTurnForDeclinedWait(of session: SessionRecord, after queued: Set<UUID>) async {
        guard FollowUpPolicy(harness: session.harness) == .afterTurn,
              let message = followUps.queue(for: session.id).last(where: {
                  !queued.contains($0.id) && !$0.isNotFromPerson && $0.state == .pending
              }) else { return }
        await stopAndSendQueued(message.id, for: session)
    }

    func sendPersonsCodexDraft(_ draft: CodexComposerDraft, action requested: CodexComposerAction, to session: SessionRecord,
                               allowing approval: PlanLimit? = nil, returning place: UnsentMessagePlace = .composer) async {
        guard await switchLets(draft, go: place, in: session.id), await settingsLet(draft, go: place, in: session.id) else { return }
        noteConversationOpened(session.id)
        let (action, waits) = draft.isEmpty ? (requested, nil) : sendingWhileWaiting(requested, text: draft.text, in: session)
        if action != .queue, let limit = planLimit(for: session, action: action), limit != approval {
            keepAtLimit(draft, limit, action: action, place: place, in: session.id)
            return
        }
        let markedPerson = await preparePendingTurnReportForPersonMessage(action: action, in: session)
        defer { if markedPerson { personMessageLeft(session.id) } }
        let isTaken = await submitCodex(draft, action: action, to: session, allowing: approval, returning: place)
        if isTaken, let waits { await answerWaits(waits, forPersonsMessageIn: session.id) }
    }

    private func personMessageLeft(_ id: UUID) {
        guard !isRunning(id), !followUps.isTurnStarting(id) else { return }
        sessionTools.activePersonTurnSessionIDs.remove(id)
    }

    private func holdForTurnStart(_ draft: CodexComposerDraft, action: CodexComposerAction, for session: SessionRecord) {
        let steers = action == .steer || (action == .automatic && followUpMode == .steer
            && continuations.accountSwitchesAfterTurn[session.id] == nil)
        followUps.append(QueuedFollowUp(draft: draft, steered: steers && FollowUpPolicy(harness: session.harness)?.steers == true
            ? true : nil), to: session.id)
    }

    private func turnStartEnded(for session: SessionRecord) {
        followUps.endTurnStart(session.id)
        Task {
            if let target = await runningFollowUpTarget(for: session) {
                guard followUps.takeHeldByStart(session.id), !followUps.isPaused(session.id),
                      !continuations.stoppedByPerson.contains(session.id) else { return }
                await steerInOrder(into: target, in: session.id)
            } else if !isRunning(session.id), followUps.takeHeldByStart(session.id) {
                scheduleFollowUpDrain(for: session.id)
            }
        }
    }

    @discardableResult
    func giveBack(_ message: CodexComposerDraft, to place: UnsentMessagePlace, in id: UUID, reason: String?,
                          takenOut entryID: UUID? = nil) -> Bool {
        if place == .composer, composerDrafts.tasks.draft(for: id).takeBack(message) {
            composerDrafts.persistNow()
            return true
        }
        followUps.append(QueuedFollowUp(draft: message, state: .failed, failureMessage: reason, unstartedEntryID: entryID),
                         to: id)
        return false
    }

    private func switchLets(_ message: CodexComposerDraft, go place: UnsentMessagePlace, in id: UUID) async -> Bool {
        try? await retakeHarnessSwitchSend(id)
        guard let draft = composerDrafts.tasks.existingDraft(for: id), draft.plannedSwitchFailed, !message.isEmpty else {
            return true
        }
        keepUnsent(message, for: id, place: place, reason: draft.notice ?? HarnessSwitchError.planned.localizedDescription)
        return false
    }

    private func settingsLet(_ message: CodexComposerDraft, go place: UnsentMessagePlace, in id: UUID) async -> Bool {
        guard followUps.isChangingSettings(of: id) else { return true }
        let draft = composerDrafts.tasks.draft(for: id), edit = place == .composer ? draft.editState?.id : nil
        let kept = place.isPersons && edit == nil && !message.isEmpty ? QueuedFollowUp(draft: message) : nil
        if let kept { followUps.startSending(kept, in: id) }
        let telling = place == .composer ? tellWait(in: draft) : nil
        let isSettled = await followUps.settingsAreSettled(for: id)
        telling?.cancel()
        if draft.notice == Self.waitsForSettings { draft.notice = nil }
        if kept != nil, followUps.isStopping { return false }
        defer { if let kept { followUps.doneSending(kept.id, in: id) } }
        guard place != .composer || draft.editState?.id == edit else {
            if edit == nil { _ = waitForEdit(message, from: .queue, in: id) }
            return false
        }
        if !isSettled { giveBackUnsettled(message, to: place, in: id) }
        return isSettled
    }

    private static var waitsForSettings: String { L10n.string("Your message will be sent once the settings are changed.") }

    private func tellWait(in draft: TaskComposerDraft) -> Task<Void, Never> {
        Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled, draft.notice == nil { draft.notice = Self.waitsForSettings }
        }
    }

    private func giveBackUnsettled(_ message: CodexComposerDraft, to place: UnsentMessagePlace, in id: UUID) {
        guard place.isPersons, !message.isEmpty, store.sessions.contains(where: { $0.id == id }) else { return }
        let draft = composerDrafts.tasks.draft(for: id), told = draft.notice
        let reason = L10n.string("The settings could not be changed, so the message was not sent.")
        if giveBack(message, to: place, in: id, reason: reason) { draft.notice = told ?? reason }
    }

    private func keepAtLimit(_ message: CodexComposerDraft, _ limit: PlanLimit, action: CodexComposerAction,
                             place: UnsentMessagePlace, in id: UUID) {
        guard place.isPersons, !message.isEmpty, store.sessions.contains(where: { $0.id == id }) else {
            return reportTaskError(limit.message, in: id)
        }
        returnUnsent(message, action: action, to: place, in: id, because: limit)
    }

    private func returnUnsent(_ message: CodexComposerDraft, action: CodexComposerAction, to place: UnsentMessagePlace,
                              in id: UUID, because error: any Error, takenOut entryID: UUID? = nil) {
        let reason = error.localizedDescription, draft = composerDrafts.tasks.draft(for: id)
        if giveBack(message, to: place, in: id, reason: reason, takenOut: entryID), error is PlanLimit {
            draft.blockedAction = action
        } else if !(error is TurnStartStopped), !isToldOnACard(error, in: id) {
            draft.notice = TranscriptRecoveryProjection.errorSummary(reason)
        }
    }

    private func isToldOnACard(_ error: any Error, in id: UUID) -> Bool {
        guard !(error is PlanLimit), let session = store.sessions.first(where: { $0.id == id }) else { return false }
        return TaskErrorNotice.offersAWayOn(error.localizedDescription, harness: session.harness)
    }

    private func noteRefusedSignIn(_ error: any Error, in session: SessionRecord) {
        let message = error.localizedDescription
        guard ProviderSignIn.asksToSignIn(message), !ProviderSignIn.needsSubscriptionPayment(message, harness: session.harness),
              connections.choice(for: session.harness, connection: session.connection).snapshot?.state != .signedOut else { return }
        continuations.noteSignInRefused(message, for: session.id)
    }

    private func endUnstartedTurn(_ id: UUID, because error: any Error, isMessageUnsent: Bool = false) async {
        let wasStopped = error is TurnStartStopped
        if wasStopped {
            continuations.stoppedByPerson.insert(id)
            continuations.unstartedByStop.insert(id)
        }
        await turnEnded(id, as: wasStopped ? .ready : .failed, cause: .notStarted,
                        notificationDetail: wasStopped ? nil : error.localizedDescription, isMessageUnsent: isMessageUnsent)
    }

    private func stopIfAskedMeanwhile(_ id: UUID) async {
        guard continuations.stoppedByPerson.contains(id), isRunning(id), let adapter = adaptersBySessionID[id],
              let handle = handlesBySessionID[id] else { return }
        try? await adapter.interrupt(handle)
    }

    private func turnNeverRan(_ id: UUID, before: SessionRecord?, error: any Error) async {
        let wasStopped = error is TurnStartStopped
        if !wasStopped { continuations.takeBackUsageLimitAutoContinue(for: id) }
        guard let before, !Self.isWorking(before), !ProviderSignIn.asksToSignIn(error.localizedDescription),
              followUps.queue(for: id).allSatisfy({ $0.state == .failed }),
              store.sessions.first(where: { $0.id == id })?.status == (wasStopped ? .ready : .failed) else { return }
        try? await store.updateSession(id: id, status: before.status, completionState: before.completionState,
                                       updatesRecency: false)
    }

    private func giveBackHeld(_ message: CodexComposerDraft, to place: UnsentMessagePlace, in id: UUID) {
        guard place != .sender, store.sessions.contains(where: { $0.id == id }) else { return }
        guard place != .conversation, !message.isEmpty else {
            composerDrafts.tasks.draft(for: id).keepDiffComments(sentIn: message.text, images: message.imageURLs)
            return
        }
        giveBack(message, to: place, in: id, reason: nil)
    }

    private func waitForEdit(_ message: CodexComposerDraft, from place: UnsentMessagePlace, in id: UUID) -> Bool {
        switch place {
        case .queue:
            guard !message.isEmpty, store.sessions.contains(where: { $0.id == id }) else { return false }
            followUps.append(QueuedFollowUp(draft: message, unstartedEntryID: UUID()), to: id)
            return true
        case .conversation:
            giveBackHeld(message, to: place, in: id)
            composerDrafts.tasks.draft(for: id).notice = L10n.string("A message is being edited in this task.")
            return false
        case .composer, .sender:
            return false
        }
    }

    @discardableResult
    func send(_ input: HarnessUserInput, to session: SessionRecord, allowing approval: PlanLimit? = nil,
              continuingStart: Bool = false, returning place: UnsentMessagePlace = .conversation) async -> Bool {
        if let limit = planLimit(for: session, action: .automatic), limit != approval {
            keepAtLimit(Self.codexDraft(from: input), limit, action: .automatic, place: place, in: session.id)
            return false
        }
        if composerDrafts.tasks.draft(for: session.id).editState != nil {
            guard place == .composer else { return waitForEdit(Self.codexDraft(from: input), from: place, in: session.id) }
            await submitConversationEdit(CodexComposerDraft(inputs: [.text(input.text)]
                + input.images.map { $0.composerInput(detail: .auto) }
                + input.mentions.compactMap(CodexUserInput.localMention(for:))
                + input.media.compactMap(\.composerInput)), to: session, allowing: approval)
            return false
        }
        guard !isHeld(session, by: TaskBlocker.holdingOffConversationUse) else {
            giveBackHeld(Self.codexDraft(from: input), to: place, in: session.id)
            return false
        }
        continuations.handOverUsageLimitAutoContinue(for: session.id)
        if place != .sender { continuations.personActed(on: session.id) }
        if continuations.usageLimitSwitchErrorBySessionID[session.id] != nil {
            continuations.usageLimitSwitchErrorBySessionID.removeValue(forKey: session.id)
        }
        var input = input
        input.text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty,
              !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse),
              let saved = store.sessions.first(where: { $0.id == session.id }) else {
            giveBackHeld(Self.codexDraft(from: input), to: place, in: session.id)
            return false
        }
        var session = saved
        if session.harness == .claudeCode, ClaudeComposerCommands.isResetCandidate(input.text) {
            let sourceDraft = composerDrafts.tasks.draft(for: session.id)
            let submittedDraft = sourceDraft.snapshot
            let commandName = input.text.split(whereSeparator: \.isWhitespace).first
            if commandName != "/clear", providerCapabilitiesBySessionID[session.id] == nil {
                session = await sessionWithCurrentRuntime(session)
                await loadProviderCapabilities(for: session)
                if let state = providerCapabilitiesBySessionID[session.id], !state.errors.isEmpty {
                    sourceDraft.notice = state.errors.joined(separator: "\n")
                    return false
                }
            }
            guard let resetSource = matchingSession(session, allowingInitialAttachment: true) else { return false }
            let commands = providerCapabilitiesBySessionID[session.id]?.composerCommands ?? []
            if ClaudeComposerCommands.isSessionReset(input.text, commands: commands) {
                guard input.images.isEmpty, input.media.isEmpty, input.mentions.isEmpty,
                      input.text.split(whereSeparator: \.isWhitespace).count == 1 else {
                    sourceDraft.notice = L10n.string("Start a new conversation without arguments or attachments.")
                    return false
                }
                guard await restartClaudeConversation(resetSource) != nil else { return false }
                if sourceDraft.snapshot == submittedDraft,
                   submittedDraft.text.trimmingCharacters(in: .whitespacesAndNewlines) == input.text,
                   submittedDraft.attachments.isEmpty { sourceDraft.clear() }
                return true
            }
            if sourceDraft.snapshot == submittedDraft,
               submittedDraft.text.trimmingCharacters(in: .whitespacesAndNewlines) == input.text {
                sourceDraft.clear()
            }
        }
        if session.harness == .codex {
            return await submitCodex(Self.codexDraft(from: input), action: .automatic, to: session, allowing: approval,
                                     continuingStart: continuingStart, returning: place)
        }
        if let refusal = sendRefusal(for: session) {
            keepUnsent(Self.codexDraft(from: input), for: session.id, place: place, reason: refusal.message)
            return false
        }
        guard continuingStart || followUps.beginTurnStart(session.id) else {
            holdForTurnStart(CodexComposerDraft(input), action: .automatic, for: session)
            return true
        }
        var endsStart = !continuingStart
        defer { if endsStart { turnStartEnded(for: session) } }
        if await runningFollowUpTarget(for: session) != nil {
            if endsStart { turnStartEnded(for: session) }
            endsStart = false
            return await submitFollowUp(input, action: .automatic, to: session, allowing: approval, returning: place)
        }
        if continuations.accountSwitchesAfterTurn[session.id] != nil,
           !continuations.callOffAutomaticAccountMove(for: session.id) {
            followUps.append(QueuedFollowUp(draft: CodexComposerDraft(input)), to: session.id)
            return true
        }
        if endsStart, let first = followUps.queue(for: session.id).first, first.waitsToBeSteered {
            followUps.append(QueuedFollowUp(draft: CodexComposerDraft(input), steered: true), to: session.id)
            endsStart = false
            followUps.endTurnStart(session.id)
            await startQueuedTurn(with: first.id, in: session, attaching: true)
            return true
        }
        var entryID: UUID?
        mutateTranscript(for: session.id, publishImmediately: true) { builder in
            entryID = builder.appendUser(input.promptText, images: input.transcriptImages)
        }
        var reachedAgent = false
        var journaled = false
        let before = store.sessions.first { $0.id == session.id }
        let message = QueuedFollowUp(draft: CodexComposerDraft(input), unstartedEntryID: entryID)
        followUps.startSending(message, in: session.id)
        await markSubmissionStarted(for: session.id)
        do {
            if handlesBySessionID[session.id] == nil {
                try await attach(session, resumesExistingSession: session.providerSessionID != nil)
            }
            guard let adapter = adaptersBySessionID[session.id],
                  let handle = handlesBySessionID[session.id] else {
                throw HarnessAdapterError.invalidProviderEvent(
                    L10n.string("Task did not attach to its harness")
                )
            }
            if let message = modelRestoreErrors[session.id] {
                throw HarnessAdapterError.capabilityUnavailable(message)
            }
            await markSubmissionStarted(for: session.id)
            errorBySessionID.removeValue(forKey: session.id)
            let calls = unreadCalls(for: session.id, before: input.text)
            var outgoing = input
            try await applyChosenHarnessSwitchMode(session.id)
            outgoing.text = try contextualDraft(CodexComposerDraft(calls?.envelope.attached(to: input.text) ?? input.text),
                                                for: session.id).text
            if harnessSwitchContext(for: session.id) != nil {
                outgoing.images += harnessSwitchImages(for: session.id).compactMap(HarnessUserInput.ImageAttachment.init(url:))
                    .filter { !outgoing.images.contains($0) }
            }
            try checkPlanLimit(session, allowing: approval)
            if followUps.isTurnStartStopped(session.id) { throw TurnStartStopped() }
            guard await followUps.handOver(message, in: session.id) else {
                fileRewindTurnDidNotStart(session.id)
                return true
            }
            outgoing.clientMessageID = try await harnessSwitchWillSend(session.id, sending: outgoing.promptText,
                                                                       person: Self.codexDraft(from: input), entryID: entryID,
                                                                       returning: place)
            journaled = outgoing.clientMessageID != nil
            try await adapter.send(outgoing, to: handle)
            reachedAgent = true
            callsWereRead(calls)
            followUps.doneSending(message.id, in: session.id)
            await stopIfAskedMeanwhile(session.id)
            try await contextWasDelivered(to: session.id)
            return true
        } catch {
            guard !followUps.isStopping else { return true }
            followUps.doneSending(message.id, in: session.id)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return false }
            noteRefusedSignIn(error, in: session)
            if journaled, !reachedAgent { reachedAgent = await !harnessSwitchSendWasReturned(session.id) }
            let isGivenBack = !reachedAgent && place.isPersons
            if isGivenBack {
                returnUnsent(Self.codexDraft(from: input), action: .automatic, to: place, in: session.id, because: error)
            } else if !reachedAgent {
                composerDrafts.tasks.draft(for: session.id).keepDiffComments(sentIn: input.text, images: input.images.map(\.url))
            }
            if !reachedAgent, let entryID {
                mutateTranscript(for: session.id, publishImmediately: true) { builder in
                    if isGivenBack { builder.removeUnstartedMessage(entryID) } else { builder.markUnsent(entryID) }
                }
            }
            await endUnstartedTurn(session.id, because: error, isMessageUnsent: isGivenBack)
            let wasStopped = error is TurnStartStopped
            if !wasStopped, !isGivenBack || isToldOnACard(error, in: session.id) {
                errorBySessionID[session.id] = error.localizedDescription
            }
            if isGivenBack {
                await turnNeverRan(session.id, before: before, error: error)
            } else if !wasStopped {
                recordLocalError(error.localizedDescription, for: session.id)
            }
            return false
        }
    }

    var followUpMode: FollowUpMode { FollowUpMode.current(in: preferences) }

    @discardableResult
    func submitFollowUp(_ input: HarnessUserInput, action: CodexComposerAction, to source: SessionRecord,
                        allowing approval: PlanLimit? = nil, returning place: UnsentMessagePlace = .conversation) async -> Bool {
        if place != .sender { continuations.personActed(on: source.id) }
        switch FollowUpPolicy(harness: source.harness) {
        case .codex?:
            var input = input
            input.text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
            return await submitCodex(Self.codexDraft(from: input), action: action, to: source, allowing: approval,
                                     returning: place)
        case let policy?:
            return await submitHeldFollowUp(input, action: policy.steers ? action : .queue, to: source, allowing: approval,
                                            returning: place)
        case nil:
            return false
        }
    }

    private static func codexDraft(from input: HarnessUserInput) -> CodexComposerDraft {
        var inputs: [CodexUserInput] = input.text.isEmpty ? [] : [.text(input.text)]
        inputs += input.mentions.compactMap(CodexUserInput.localMention(for:))
        inputs += input.media.compactMap(\.composerInput)
        inputs += input.images.map { $0.composerInput(detail: .auto) }
        return CodexComposerDraft(inputs: inputs)
    }

    @discardableResult
    func submitCodex(
        _ draft: CodexComposerDraft,
        action: CodexComposerAction,
        to session: SessionRecord,
        allowing approval: PlanLimit? = nil,
        continuingStart: Bool = false,
        returning place: UnsentMessagePlace = .conversation
    ) async -> Bool {
        if action != .queue, let limit = planLimit(for: session, action: action), limit != approval {
            keepAtLimit(draft, limit, action: action, place: place, in: session.id)
            return false
        }
        if place != .sender { continuations.personActed(on: session.id) }
        if session.harness == .codex, CodexComposerCommands.isBuiltin(draft.text) {
            return await submitCodexCommand(draft, action: action, to: session, allowing: approval)
        }
        if composerDrafts.tasks.draft(for: session.id).editState != nil {
            guard place == .composer else { return waitForEdit(draft, from: place, in: session.id) }
            guard action == .automatic else {
                composerDrafts.tasks.draft(for: session.id).notice = L10n.string("Edited messages cannot be queued or steered.")
                return false
            }
            await submitConversationEdit(draft, to: session, allowing: approval)
            return false
        }
        guard !isHeld(session, by: TaskBlocker.holdingOffConversationUse) else {
            giveBackHeld(draft, to: place, in: session.id)
            return false
        }
        guard session.harness == .codex,
              !draft.isEmpty,
              store.sessions.contains(where: { $0.id == session.id }) else { return false }
        if let refusal = sendRefusal(for: session, queueing: action == .queue) {
            keepUnsent(draft, for: session.id, place: place, reason: refusal.message)
            return false
        }
        if action == .automatic, continuations.accountSwitchesAfterTurn[session.id] != nil {
            queueCodexDraft(draft, for: session)
            return true
        }
        let entryID = appendCodexDraftToTranscript(draft, for: session.id)

        if action == .queue {
            queueCodexDraft(draft, for: session)
            return true
        }
        let followUpMode = FollowUpMode.current(in: preferences)

        if isVisualFixture && !Self.fixtureRunsProviders {
            if action == .automatic, followUpMode == .queue,
               codexPresentationBySessionID[session.id]?.activeTurnID != nil {
                queueCodexDraft(draft, for: session)
                return true
            }
            let message = L10n.string("Codex steer is unavailable for this runtime")
            queueCodexDraft(draft, for: session, failureMessage: message)
            errorBySessionID[session.id] = message
            recordLocalError(message, for: session.id)
            return false
        }

        guard continuingStart || !followUps.waitsForTurnStart(session.id) else {
            holdForTurnStart(draft, action: action, for: session)
            return true
        }
        let endsStart = action == .automatic && !continuingStart && followUps.beginTurnStart(session.id)
        defer { if endsStart { turnStartEnded(for: session) } }
        let followsRunningTurn = isRunning(session.id)
        var before = store.sessions.first { $0.id == session.id }
        let message = QueuedFollowUp(draft: draft, unstartedEntryID: entryID)
        followUps.startSending(message, in: session.id)
        if action == .automatic, !followsRunningTurn {
            await markSubmissionStarted(for: session.id)
        }
        var startedTurn = false
        var steersRunningTurn = false
        var reachedAgent = false
        var journaled = false
        var turnRuns: Bool?
        do {
            if !followsRunningTurn, await isSignedOut(session.harness, connection: session.connection) {
                throw HarnessSignInRequired()
            }
            if handlesBySessionID[session.id] == nil {
                try await attach(session, resumesExistingSession: session.providerSessionID != nil)
            }
            guard let delivery = followUpDelivery(for: session) else {
                throw HarnessAdapterError.invalidProviderEvent(
                    L10n.string("Task did not attach to its harness")
                )
            }
            if let message = modelRestoreErrors[session.id] {
                throw HarnessAdapterError.capabilityUnavailable(message)
            }
            let runningTurn = await delivery.runningTurn(reportedRunning: followsRunningTurn)
            turnRuns = runningTurn != nil
            if waitsForPlannedSwitch(session.id) { throw HarnessSwitchError.planned }
            try checkPlanLimit(session, allowing: approval)
            let calls = unreadCalls(for: session.id, before: draft.text)
            switch action {
            case .automatic:
                if let runningTurn {
                    guard followUpMode == .steer else {
                        followUps.doneSending(message.id, in: session.id)
                        if !followsRunningTurn { fileRewindTurnDidNotStart(session.id) }
                        queueCodexDraft(draft, for: session)
                        return true
                    }
                    steersRunningTurn = true
                    guard await followUps.handOver(message, joinsRunningTurn: true, in: session.id) else { return true }
                    if waitsForPlannedSwitch(session.id) { throw HarnessSwitchError.planned }
                    try await delivery.steer(message.withCalls(calls), into: runningTurn, priority: .next)
                } else {
                    startedTurn = true
                    if followsRunningTurn { before = store.sessions.first { $0.id == session.id } }
                    await markSubmissionStarted(for: session.id)
                    try checkPlanLimit(session, allowing: approval)
                    if followUps.isTurnStartStopped(session.id) { throw TurnStartStopped() }
                    guard await followUps.handOver(message, in: session.id) else {
                        fileRewindTurnDidNotStart(session.id)
                        return true
                    }
                    if waitsForPlannedSwitch(session.id) { throw HarnessSwitchError.planned }
                    try await applyChosenHarnessSwitchMode(session.id)
                    if waitsForPlannedSwitch(session.id) { throw HarnessSwitchError.planned }
                    let shaped = try contextualDraft(calls?.attached(to: draft) ?? draft, for: session.id)
                    let sent = try await harnessSwitchWillSend(session.id, sending: shaped.text, person: draft,
                                                               entryID: message.unstartedEntryID, returning: place)
                    if waitsForPlannedSwitch(session.id) {
                        await takeBackHarnessSwitchSend(session.id, sent: sent)
                        throw HarnessSwitchError.planned
                    }
                    journaled = sent != nil
                    try await delivery.start(draft) { _ in shaped }
                }
            case .steer:
                guard let runningTurn else {
                    throw HarnessAdapterError.capabilityUnavailable(
                        L10n.string("Codex steer requires an active turn")
                    )
                }
                guard await followUps.handOver(message, joinsRunningTurn: true, in: session.id) else {
                    followUps.doneSending(message.id, in: session.id)
                    queueCodexDraft(draft, for: session)
                    return true
                }
                if waitsForPlannedSwitch(session.id) { throw HarnessSwitchError.planned }
                try await delivery.steer(message.withCalls(calls), into: runningTurn, priority: .next)
            case .queue:
                break
            }
            reachedAgent = true
            callsWereRead(calls)
            followUps.doneSending(message.id, in: session.id)
            if startedTurn {
                await stopIfAskedMeanwhile(session.id)
                try await contextWasDelivered(to: session.id)
            }
            guard store.sessions.contains(where: { $0.id == session.id }) else { return true }
            errorBySessionID.removeValue(forKey: session.id)
            return true
        } catch HarnessSwitchError.planned {
            followUps.doneSending(message.id, in: session.id)
            queueCodexDraft(draft, for: session)
            let markedRunning = startedTurn || (action == .automatic && !followsRunningTurn)
            if markedRunning { fileRewindTurnDidNotStart(session.id) }
            if startedTurn || (turnRuns == false && (markedRunning || followsRunningTurn)) {
                await turnEnded(session.id, as: .ready, cause: .notStarted)
            }
            return true
        } catch {
            guard !followUps.isStopping else { return true }
            followUps.doneSending(message.id, in: session.id)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return false }
            noteRefusedSignIn(error, in: session)
            if journaled, !reachedAgent { reachedAgent = await !harnessSwitchSendWasReturned(session.id) }
            let isGivenBack = !reachedAgent && place.isPersons
            if isGivenBack {
                returnUnsent(draft, action: action, to: place, in: session.id, because: error, takenOut: entryID)
            } else if !reachedAgent, place != .sender {
                giveBack(draft, to: .queue, in: session.id, reason: error.localizedDescription, takenOut: entryID)
            }
            if !reachedAgent, let entryID {
                mutateTranscript(for: session.id, publishImmediately: true) { builder in
                    if place == .sender { builder.markUnsent(entryID) } else { builder.removeUnstartedMessage(entryID) }
                }
            }
            let joinsRunningTurn = steersRunningTurn
                || (followsRunningTurn && !startedTurn && handlesBySessionID[session.id] != nil)
            let endsTurn = action == .automatic && !joinsRunningTurn
            if endsTurn { await endUnstartedTurn(session.id, because: error, isMessageUnsent: isGivenBack) }
            let wasStopped = error is TurnStartStopped
            if !wasStopped, !isGivenBack || isToldOnACard(error, in: session.id) {
                errorBySessionID[session.id] = error.localizedDescription
            }
            if isGivenBack {
                if endsTurn { await turnNeverRan(session.id, before: before, error: error) }
            } else if !wasStopped {
                recordLocalError(error.localizedDescription, for: session.id)
            }
            return false
        }
    }

    private func queueCodexDraft(_ draft: CodexComposerDraft, for session: SessionRecord, failureMessage: String? = nil) {
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        followUps.append(QueuedFollowUp(draft: draft, state: failureMessage == nil ? .pending : .failed,
                                        failureMessage: failureMessage), to: session.id)
    }

    private func submitHeldFollowUp(
        _ input: HarnessUserInput,
        action: CodexComposerAction,
        to source: SessionRecord,
        allowing approval: PlanLimit?,
        returning place: UnsentMessagePlace
    ) async -> Bool {
        guard let session = store.sessions.first(where: { $0.id == source.id }),
              !isHeld(session, by: TaskBlocker.holdingOffActions) else {
            giveBackHeld(Self.codexDraft(from: input), to: place, in: source.id)
            return false
        }
        var input = input
        input.text = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return false }
        if let refusal = sendRefusal(for: session, queueing: action == .queue) {
            keepUnsent(Self.codexDraft(from: input), for: session.id, place: place, reason: refusal.message)
            return false
        }
        if action != .automatic, composerDrafts.tasks.draft(for: session.id).editState != nil {
            guard place == .composer else { return waitForEdit(Self.codexDraft(from: input), from: place, in: session.id) }
            composerDrafts.tasks.draft(for: session.id).notice = L10n.string("Edited messages cannot be queued or steered.")
            return false
        }
        continuations.handOverUsageLimitAutoContinue(for: session.id)
        if action != .queue, followUps.waitsForTurnStart(session.id) {
            holdForTurnStart(CodexComposerDraft(input), action: action, for: session)
            return true
        }
        let target = await runningFollowUpTarget(for: session)
        let mode: FollowUpMode = switch action {
        case .automatic: continuations.accountSwitchesAfterTurn[session.id] == nil ? FollowUpMode.current(in: preferences) : .queue
        case .queue: .queue
        case .steer: .steer
        }
        guard mode == .steer else {
            let item = QueuedFollowUp(draft: CodexComposerDraft(input))
            followUps.append(item, to: session.id)
            if item.isNotFromPerson { _ = followUps.waitsForTurnStart(session.id) }
            if target == nil { scheduleFollowUpDrain(for: session.id) }
            return true
        }
        guard let target else {
            return await send(input, to: session, allowing: approval, returning: place)
        }
        let item = QueuedFollowUp(draft: CodexComposerDraft(input), steered: true)
        followUps.append(item, to: session.id)
        await steerInOrder(into: target, in: session.id, approvedItem: item.id, allowing: approval)
        guard followUps.item(item.id, in: session.id)?.state == .failed else {
            return store.sessions.contains { $0.id == session.id }
        }
        if place == .sender { followUps.remove(item.id, from: session.id) }
        return false
    }

    private func steerInOrder(into target: FollowUpTarget, in sessionID: UUID,
                              approvedItem: UUID? = nil, allowing approval: PlanLimit? = nil) async {
        guard target.delivery.policy.steers else { return }
        while !waitsForPlannedSwitch(sessionID), let next = followUps.queue(for: sessionID).first(where: \.waitsToBeSteered) {
            guard followUps.claim(next.id) else { return }
            await steerFollowUp(next.id, priority: .next, into: target, in: sessionID,
                                allowing: next.id == approvedItem ? approval : nil)
            followUps.finish(next.id, in: sessionID)
            guard followUps.item(next.id, in: sessionID)?.waitsToBeSteered != true,
                  followUps.item(next.id, in: sessionID)?.state != .failed else { return }
        }
    }

    func sendQueuedNow(_ itemID: UUID, for source: SessionRecord) async {
        guard let session = matchingSession(source, allowingInitialAttachment: true),
              let item = followUps.item(itemID, in: session.id), !waitsForPlannedSwitch(session.id),
              !isHeld(session, by: TaskBlocker.holdingOffActions), sendRefusal(for: session) == nil else { return }
        if followUps.waitsForTurnStart(session.id) {
            if FollowUpPolicy(harness: session.harness)?.steers == true { followUps.steerNext(itemID, in: session.id) }
            return
        }
        let target = await runningFollowUpTarget(for: session)
        guard !waitsForPlannedSwitch(session.id) else { return }
        guard let target else {
            await startQueuedTurn(with: itemID, in: session, attaching: true)
            return
        }
        guard target.delivery.policy.steers, item.state == .pending, followUps.claim(itemID) else { return }
        defer { followUps.finish(itemID, in: session.id) }
        await steerFollowUp(itemID, priority: .next, into: target, in: session.id)
    }

    func stopAndSendQueued(_ itemID: UUID, for source: SessionRecord) async {
        guard let session = matchingSession(source, allowingInitialAttachment: true),
              followUps.item(itemID, in: session.id) != nil, !waitsForPlannedSwitch(session.id),
              !stoppingAfterTurnSessionIDs.contains(session.id),
              !isHeld(session, by: TaskBlocker.holdingOffActions), sendRefusal(for: session) == nil else { return }
        let target = await runningFollowUpTarget(for: session)
        guard !waitsForPlannedSwitch(session.id) else { return }
        guard let target else {
            await startQueuedTurn(with: itemID, in: session, attaching: true)
            return
        }
        guard target.delivery.policy.stopAndSendLabel != nil else { return }
        await sendFollowUpNow(itemID, into: target, in: session)
    }

    private func sendFollowUpNow(_ itemID: UUID, into target: FollowUpTarget, in session: SessionRecord) async {
        guard let item = followUps.item(itemID, in: session.id) else { return }
        if target.delivery.policy.stopsTurnToSendNow {
            await withdrawSentFollowUps(in: session)
            guard followUps.item(itemID, in: session.id)?.state != .sent, !waitsForPlannedSwitch(session.id) else { return }
            await stopAndSendAfterTurn(itemID, in: session, policy: target.delivery.policy)
            return
        }
        guard followUps.claim(itemID) else { return }
        defer { followUps.finish(itemID, in: session.id) }
        if let message = modelRestoreErrors[session.id] {
            markFollowUpFailed(itemID, message: message, in: session.id)
            return
        }
        if !item.isNotFromPerson, await target.delivery.canSendHeldNow() {
            guard !waitsForPlannedSwitch(session.id) else { return }
            if item.state != .sent {
                await steerFollowUp(itemID, priority: .next, into: target, in: session.id)
            }
            guard let sent = followUps.item(itemID, in: session.id), sent.state == .sent,
                  !waitsForPlannedSwitch(session.id) else { return }
            do {
                try checkPlanLimit(session)
                try await target.delivery.sendHeldNow(sent)
            } catch {
                if store.sessions.contains(where: { $0.id == session.id }) {
                    composerDrafts.tasks.draft(for: session.id).notice = error.localizedDescription
                }
            }
            return
        }
        guard !waitsForPlannedSwitch(session.id) else { return }
        if item.state == .sent {
            guard await withdrawFollowUp(item, in: session) else { return }
            followUps.hold(itemID, in: session.id)
            guard !waitsForPlannedSwitch(session.id) else { return }
            await steerFollowUp(itemID, priority: .now, into: target, in: session.id)
        } else {
            await steerFollowUp(itemID, priority: .next, into: target, in: session.id)
        }
    }

    private func stopAndSendAfterTurn(_ itemID: UUID, in session: SessionRecord, policy: FollowUpPolicy) async {
        guard let item = followUps.item(itemID, in: session.id), item.state == .pending,
              !followUps.isClaimed(itemID),
              stoppingAfterTurnSessionIDs.insert(session.id).inserted else { return }
        defer { stoppingAfterTurnSessionIDs.remove(session.id) }
        if let message = modelRestoreErrors[session.id] {
            markFollowUpFailed(itemID, message: message, in: session.id)
            return
        }
        followUps.move(itemID, in: session.id, to: 0, policy: policy)
        _ = followUps.resume(session.id)
        pendingStopAndSendItemBySessionID[session.id] = itemID
        guard followUps.claim(itemID) else {
            if pendingStopAndSendItemBySessionID[session.id] == itemID {
                pendingStopAndSendItemBySessionID.removeValue(forKey: session.id)
            }
            return
        }
        var interruptFailed = false
        do {
            if isRunning(session.id), handlesBySessionID[session.id] != nil {
                continuations.stoppedByPerson.insert(session.id)
            }
            await stopSessionToolWork(for: session.id, stopping: false)
            guard store.sessions.contains(where: { $0.id == session.id }),
                  let adapter = adaptersBySessionID[session.id],
                  let handle = handlesBySessionID[session.id] else {
                if pendingStopAndSendItemBySessionID[session.id] == itemID {
                    pendingStopAndSendItemBySessionID.removeValue(forKey: session.id)
                }
                followUps.finish(itemID, in: session.id)
                return
            }
            if isRunning(session.id) {
                continuations.personActed(on: session.id)
                continuations.stoppedByPerson.insert(session.id)
                try await adapter.interrupt(handle)
            }
        } catch {
            interruptFailed = true
            if isRunning(session.id) { liftStop(of: session.id) }
            if pendingStopAndSendItemBySessionID[session.id] == itemID, isRunning(session.id) {
                pendingStopAndSendItemBySessionID.removeValue(forKey: session.id)
            }
            if store.sessions.contains(where: { $0.id == session.id }) {
                composerDrafts.tasks.draft(for: session.id).notice = error.localizedDescription
            }
        }
        followUps.finish(itemID, in: session.id)
        if store.sessions.contains(where: { $0.id == session.id }),
           handlesBySessionID[session.id] != nil || pendingStopAndSendItemBySessionID[session.id] == itemID,
           !interruptFailed || !isRunning(session.id) {
            scheduleFollowUpDrain(for: session.id)
        }
    }

    func removeQueued(_ itemID: UUID, for source: SessionRecord) async {
        guard let session = matchingSession(source, allowingInitialAttachment: true),
              let item = followUps.item(itemID, in: session.id), followUps.claim(itemID) else { return }
        defer { followUps.finish(itemID, in: session.id) }
        if item.state == .sent {
            guard await withdrawFollowUp(item, in: session) else { return }
        }
        takeOutOfQueue(itemID, from: session.id)
    }

    private func takeOutOfQueue(_ itemID: UUID, from sessionID: UUID) {
        if pendingStopAndSendItemBySessionID[sessionID] == itemID {
            pendingStopAndSendItemBySessionID.removeValue(forKey: sessionID)
        }
        if let entryID = followUps.remove(itemID, from: sessionID)?.unstartedEntryID {
            mutateTranscript(for: sessionID, publishImmediately: true) { $0.removeUnstartedMessage(entryID) }
        }
    }

    @discardableResult
    func editQueued(_ itemID: UUID, for session: SessionRecord) -> CodexComposerDraft? {
        guard store.sessions.contains(where: { $0.id == session.id }),
              let item = followUps.item(itemID, in: session.id),
              !followUps.isClaimed(itemID) else { return nil }
        let composer = composerDrafts.tasks.draft(for: session.id)
        guard composer.editState == nil, composer.isMessageEmpty else {
            composer.notice = L10n.string("Send or clear the current draft before editing a queued message.")
            return nil
        }
        guard item.state != .sent else {
            Task { await editHeldFollowUp(itemID, for: session) }
            return nil
        }
        takeOutOfQueue(itemID, from: session.id)
        composer.restoreUnsent(item.draft)
        composerDrafts.persistNow()
        return item.draft
    }

    func moveQueued(_ itemID: UUID, in session: SessionRecord, to index: Int) {
        guard let policy = FollowUpPolicy(harness: session.harness) else { return }
        followUps.move(itemID, in: session.id, to: index, policy: policy)
    }

    func retryQueued(_ itemID: UUID, for session: SessionRecord) {
        guard followUps.retry(itemID, in: session.id) else { return }
        liftStop(of: session.id)
        scheduleFollowUpDrain(for: session.id)
    }

    func resumeQueue(for session: SessionRecord) {
        guard followUps.resume(session.id) else { return }
        liftStop(of: session.id)
        scheduleFollowUpDrain(for: session.id)
        scheduleShellDelivery(for: session.id)
    }

    private func followUpDelivery(for session: SessionRecord) -> (any FollowUpDelivery)? {
        guard let policy = FollowUpPolicy(harness: session.harness),
              let adapter = adaptersBySessionID[session.id],
              let handle = handlesBySessionID[session.id] else { return nil }
        return policy.delivery(adapter: adapter, handle: handle)
    }

    private func runningFollowUpTarget(for session: SessionRecord) async -> FollowUpTarget? {
        guard let delivery = followUpDelivery(for: session),
              let turn = await delivery.runningTurn(reportedRunning: isRunning(session.id)) else { return nil }
        return FollowUpTarget(delivery: delivery, turn: turn)
    }

    private struct FollowUpTarget {
        let delivery: any FollowUpDelivery
        let turn: FollowUpTurn
    }

    func isRunning(_ sessionID: UUID) -> Bool {
        let status = store.session(sessionID)?.status
        return status == .running || status == .waitingForApproval
    }

    func isInTurn(_ sessionID: UUID) -> Bool {
        isRunning(sessionID)
    }

    private func steerFollowUp(
        _ itemID: UUID,
        priority: HarnessFollowUpPriority,
        into target: FollowUpTarget,
        in sessionID: UUID,
        allowing approval: PlanLimit? = nil
    ) async {
        guard let task = store.sessions.first(where: { $0.id == sessionID }), sendRefusal(for: task) == nil,
              !waitsForPlannedSwitch(sessionID) else { return }
        if let limit = planLimit(for: task), limit != approval {
            markFollowUpFailed(itemID, message: limit.message, in: sessionID)
            return
        }
        guard let queued = followUps.item(itemID, in: sessionID) else { return }
        let ready: CodexComposerDraft
        do {
            ready = try await withReadyFiles(queued.draft, for: task.harness)
        } catch {
            markFollowUpFailed(itemID, message: error.localizedDescription, in: sessionID)
            return
        }
        guard !waitsForPlannedSwitch(sessionID) else { return }
        let holds = target.delivery.policy.holdsSentMessages
        let place = followUps.queue(for: sessionID).firstIndex { $0.id == itemID }
        if holds {
            followUps.markSent(itemID, messageID: UUID().uuidString.lowercased(), first: priority == .now, in: sessionID)
        }
        guard var item = followUps.item(itemID, in: sessionID) else { return }
        item.draft = ready
        do {
            if !holds {
                guard await followUps.handOver(item, joinsRunningTurn: true, in: sessionID) else { return }
                guard !waitsForPlannedSwitch(sessionID) else {
                    followUps.doneSending(itemID, in: sessionID)
                    return
                }
            }
            let calls = unreadCalls(for: sessionID, before: item.draft.text)
            try await target.delivery.steer(item.withCalls(calls), into: target.turn, priority: priority)
            callsWereRead(calls)
            followUps.doneSending(itemID, in: sessionID)
            guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
            if !item.isNotFromPerson {
                if sessionTools.pendingTurnReport(for: sessionID)?.awaitsNewTurn != true {
                    sessionTools.clearPendingTurnReport(for: sessionID)
                }
                sessionTools.activePersonTurnSessionIDs.insert(sessionID)
            }
            guard !holds else { return }
            followUps.remove(itemID, from: sessionID)
            returnToTranscript(item, in: sessionID)
        } catch is HarnessFollowUpNotNow {
            followUps.doneSending(itemID, in: sessionID)
            guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
            followUps.hold(itemID, in: sessionID, at: place)
        } catch {
            guard !followUps.isStopping else { return }
            followUps.doneSending(itemID, in: sessionID)
            guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
            markFollowUpFailed(itemID, message: error.localizedDescription, in: sessionID)
        }
    }

    private func withReadyFiles(_ draft: CodexComposerDraft, for harness: HarnessKind) async throws -> CodexComposerDraft {
        guard !isVisualFixture, AttachmentCheck.holdsFiles(draft.inputs) else { return draft }
        return CodexComposerDraft(inputs: try await AttachmentCheck.ready(draft.inputs, for: HarnessComposerInputPolicy(harness: harness)))
    }

    private func startQueuedTurn(with itemID: UUID, in session: SessionRecord, attaching: Bool) async {
        guard let initial = followUps.item(itemID, in: session.id), initial.state != .sent, !waitsForPlannedSwitch(session.id),
              firstBlocker(of: session, among: TaskBlocker.holdingOffSends) == nil, sendRefusal(for: session) == nil,
              attaching || handlesBySessionID[session.id] != nil,
              !Task.isCancelled, followUps.beginTurnStart(session.id) else { return }
        defer { turnStartEnded(for: session) }
        if !initial.isNotFromPerson {
            await settlePendingTurnReportBeforePersonTurn(for: session.id)
        }
        guard var item = followUps.item(itemID, in: session.id), item.state != .sent, !waitsForPlannedSwitch(session.id),
              let session = store.session(session.id),
              firstBlocker(of: session, among: TaskBlocker.holdingOffSends) == nil, sendRefusal(for: session) == nil,
              attaching || handlesBySessionID[session.id] != nil,
              !Task.isCancelled, followUps.claim(itemID) else { return }
        defer { followUps.finish(itemID, in: session.id) }
        if let limit = planLimit(for: session) {
            if pendingStopAndSendItemBySessionID[session.id] == itemID {
                pendingStopAndSendItemBySessionID.removeValue(forKey: session.id)
            }
            markFollowUpFailed(itemID, message: limit.message, in: session.id)
            return
        }
        do {
            item.draft = try await withReadyFiles(item.draft, for: session.harness)
        } catch {
            if pendingStopAndSendItemBySessionID[session.id] == itemID {
                pendingStopAndSendItemBySessionID.removeValue(forKey: session.id)
            }
            markFollowUpFailed(itemID, message: error.localizedDescription, in: session.id)
            return
        }
        guard !waitsForPlannedSwitch(session.id) else { return }
        var journaled = false
        var handedToProvider = false
        do {
            if handlesBySessionID[session.id] == nil {
                try await attach(session, resumesExistingSession: session.providerSessionID != nil)
                guard !waitsForPlannedSwitch(session.id) else { return }
            }
            guard let delivery = followUpDelivery(for: session) else {
                throw HarnessAdapterError.invalidProviderEvent(L10n.string("Task did not attach to its harness"))
            }
            if let message = modelRestoreErrors[session.id] {
                throw HarnessAdapterError.capabilityUnavailable(message)
            }
            let isPersonTurn = !item.isNotFromPerson
            if !isPersonTurn {
                sessionTools.activePersonTurnSessionIDs.remove(session.id)
            }
            let priorTurnID = !isPersonTurn ? latestTurnID(of: session) : nil
            followUps.startSending(item, in: session.id)
            await markSubmissionStarted(for: session.id, isPersonTurn: isPersonTurn, priorTurnID: priorTurnID)
            try checkPlanLimit(session)
            if followUps.isTurnStartStopped(session.id) { throw TurnStartStopped() }
            guard await followUps.handOver(item, in: session.id) else {
                fileRewindTurnDidNotStart(session.id)
                return
            }
            if waitsForPlannedSwitch(session.id) { throw HarnessSwitchError.planned }
            let calls = unreadCalls(for: session.id, before: item.draft.text)
            try await applyChosenHarnessSwitchMode(session.id)
            if waitsForPlannedSwitch(session.id) { throw HarnessSwitchError.planned }
            let shape = { (draft: CodexComposerDraft) in try self.contextualDraft(calls?.attached(to: draft) ?? draft, for: session.id) }
            let shaped: CodexComposerDraft
            let sending: String
            if delivery is CodexFollowUpDelivery {
                shaped = try shape(item.draft)
                sending = shaped.text
            } else {
                shaped = try shape(CodexComposerDraft(HarnessUserInput.projecting(item.draft).input.text))
                sending = TurnByTurnFollowUpDelivery.outgoing(item.draft, clientMessageID: nil) { _ in shaped }.promptText
            }
            let clientMessageID = try await harnessSwitchWillSend(session.id, sending: sending, person: item.draft,
                                                                  entryID: item.unstartedEntryID)
            journaled = clientMessageID != nil
            if waitsForPlannedSwitch(session.id) {
                await takeBackHarnessSwitchSend(session.id, sent: clientMessageID)
                throw HarnessSwitchError.planned
            }
            handedToProvider = true
            try await delivery.start(item.draft, clientMessageID: clientMessageID) { _ in shaped }
            journaled = false
            callsWereRead(calls)
            followUps.doneSending(itemID, in: session.id)
            await stopIfAskedMeanwhile(session.id)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            if pendingStopAndSendItemBySessionID[session.id] == itemID {
                pendingStopAndSendItemBySessionID.removeValue(forKey: session.id)
            }
            followUps.remove(itemID, from: session.id)
            if !delivery.policy.recordsMessagesWhenQueued {
                let input = HarnessUserInput.projecting(item.draft).input
                mutateTranscript(for: session.id, publishImmediately: true) { builder in
                    if let entryID = item.unstartedEntryID { builder.removeUnstartedMessage(entryID) }
                    builder.appendUser(input.promptText, images: input.transcriptImages)
                }
            } else {
                returnToTranscript(item, in: session.id)
            }
            try await contextWasDelivered(to: session.id)
            if let target = await runningFollowUpTarget(for: session) {
                await steerInOrder(into: target, in: session.id)
            }
        } catch HarnessSwitchError.planned {
            followUps.doneSending(itemID, in: session.id)
            await turnEnded(session.id, as: .ready, cause: .notStarted)
        } catch {
            guard !followUps.isStopping else { return }
            followUps.doneSending(itemID, in: session.id)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            if pendingStopAndSendItemBySessionID[session.id] == itemID {
                pendingStopAndSendItemBySessionID.removeValue(forKey: session.id)
            }
            if journaled, handedToProvider, await !harnessSwitchSendWasReturned(session.id) {
                followUps.remove(itemID, from: session.id)
                await endUnstartedTurn(session.id, because: error)
                return
            }
            await endUnstartedTurn(session.id, because: error)
            guard !(error is TurnStartStopped) else { return }
            markFollowUpFailed(itemID, message: error.localizedDescription, in: session.id)
            noteRefusedSignIn(error, in: session)
        }
    }

    func scheduleFollowUpDrain(for sessionID: UUID) {
        guard followUpDrainTasks[sessionID] == nil, !followUps.queue(for: sessionID).isEmpty else { return }
        followUpDrainTasks[sessionID] = Task { [weak self] in
            defer { self?.followUpDrainTasks[sessionID] = nil }
            try? await self?.retakeHarnessSwitchSend(sessionID)
            _ = await self?.followUps.settingsAreSettled(for: sessionID)
            await self?.drainFollowUps(for: sessionID)
        }
    }

    private func drainFollowUps(for sessionID: UUID) async {
        guard let session = store.sessions.first(where: { $0.id == sessionID }), sendsQueueNext(sessionID),
              firstBlocker(of: session, among: TaskBlocker.holdingOffSends) == nil, sendRefusal(for: session) == nil,
              let next = nextFollowUpToDrain(in: sessionID) else { return }
        if planLimit(for: session) != nil, moveExhaustedTaskIfPossible(session) { return }
        guard handlesBySessionID[sessionID] != nil else {
            guard !isRunning(sessionID), !store.isTemporary(sessionID), sendRefusal(for: session) == nil else { return }
            await startQueuedTurn(with: next.id, in: session, attaching: true)
            return
        }
        guard let delivery = followUpDelivery(for: session),
              await delivery.runningTurn(reportedRunning: isRunning(sessionID)) == nil else { return }
        await startQueuedTurn(with: next.id, in: session, attaching: false)
    }

    func sendsQueueNext(_ id: UUID) -> Bool {
        guard let next = nextFollowUpToDrain(in: id), next.state == .pending else { return false }
        if next.isNotFromPerson, continuations.stoppedByPerson.contains(id),
           pendingStopAndSendItemBySessionID[id] != next.id { return false }
        return !followUps.isPaused(id) && continuations.accountSwitchesAfterTurn[id] == nil
            && continuations.usageLimitHold(of: id) == nil
            && !waitsForPlannedSwitch(id)
    }

    private func nextFollowUpToDrain(in sessionID: UUID) -> QueuedFollowUp? {
        let queue = followUps.queue(for: sessionID)
        if let pinnedID = pendingStopAndSendItemBySessionID[sessionID] {
            if let pinned = queue.first(where: { $0.id == pinnedID }) { return pinned }
            pendingStopAndSendItemBySessionID.removeValue(forKey: sessionID)
        }
        return queue.first
    }

    private func editHeldFollowUp(_ itemID: UUID, for session: SessionRecord) async {
        guard let item = followUps.item(itemID, in: session.id), item.state == .sent,
              followUps.claim(itemID) else { return }
        defer { followUps.finish(itemID, in: session.id) }
        guard await withdrawFollowUp(item, in: session) else { return }
        let composer = composerDrafts.tasks.draft(for: session.id)
        guard composer.editState == nil, composer.isMessageEmpty else {
            followUps.hold(itemID, in: session.id)
            composer.notice = L10n.string("Send or clear the current draft before editing a queued message.")
            return
        }
        takeOutOfQueue(itemID, from: session.id)
        composer.restoreUnsent(item.draft)
        composerDrafts.persistNow()
    }

    private func withdrawFollowUp(_ item: QueuedFollowUp, in session: SessionRecord) async -> Bool {
        guard item.providerMessageID != nil, let delivery = followUpDelivery(for: session) else { return true }
        do {
            return try await delivery.withdraw(item)
        } catch {
            if store.sessions.contains(where: { $0.id == session.id }) {
                composerDrafts.tasks.draft(for: session.id).notice = error.localizedDescription
            }
            return false
        }
    }

    private func withdrawBeforeStop(in session: SessionRecord) async {
        guard followUps.queue(for: session.id).contains(where: { $0.state == .sent }) else { return }
        let (waiting, settled) = AsyncStream.makeStream(of: Void.self)
        Task {
            await withdrawSentFollowUps(in: session)
            settled.finish()
        }
        let limit = Task {
            try? await Task.sleep(for: .seconds(10))
            settled.finish()
        }
        for await _ in waiting {}
        limit.cancel()
    }

    private func withdrawSentFollowUps(in session: SessionRecord) async {
        for item in followUps.queue(for: session.id) where item.state == .sent {
            guard followUps.claim(item.id) else { continue }
            defer { followUps.finish(item.id, in: session.id) }
            if await withdrawFollowUp(item, in: session) {
                followUps.hold(item.id, in: session.id)
            }
        }
    }

    private func acceptNextMessageSuggestion(_ text: String, for sessionID: UUID) {
        guard let session = store.sessions.first(where: { $0.id == sessionID }),
              session.status != .running, session.status != .waitingForApproval,
              let suggestion = NextMessageSuggestionText.normalized(text) else { return }
        composerDrafts.tasks.draft(for: sessionID).nextMessageSuggestion = suggestion
    }

    private func acceptFollowUpDelivery(_ delivery: HarnessFollowUpDelivery, for sessionID: UUID) {
        guard let policy = store.sessions.first(where: { $0.id == sessionID }).flatMap({ FollowUpPolicy(harness: $0.harness) }),
              let item = followUps.sentItem(messageID: delivery.messageID, in: sessionID) else { return }
        switch delivery.state {
        case .read:
            followUps.remove(item.id, from: sessionID)
            Task { await followUps.settle() }
            let input = HarnessUserInput.projecting(item.draft).input
            let images = input.transcriptImages
            mutateTranscript(for: sessionID, publishImmediately: true) { builder in
                if let entryID = item.unstartedEntryID { builder.removeUnstartedMessage(entryID) }
                builder.appendUser(input.promptText.isEmpty && images.isEmpty
                    ? L10n.string("Attached context") : input.promptText, images: images,
                    joinsRunningTurn: delivery.joinsRunningTurn == true)
            }
        case .dropped:
            markFollowUpFailed(item.id, message: policy.droppedMessage, in: sessionID)
        case .returned:
            followUps.holdAgain(item.id, in: sessionID)
        }
    }

    private func openProviderTurn(_ messageID: String?, for sessionID: UUID) {
        guard let session = store.sessions.first(where: { $0.id == sessionID }), session.harness == .claudeCode
        else { return }
        var entryID: UUID?
        mutateTranscript(for: sessionID, publishImmediately: true) { builder in
            entryID = builder.appendUser("", origin: .provider)
        }
        guard let entryID, let providerID = session.providerSessionID else { return }
        let reader = claudeSessionReader(for: session)
        Task { [weak self] in
            for delay in Self.providerTurnRequestReadDelays {
                try? await Task.sleep(for: delay)
                let request = try? await Task.detached(priority: .utility) {
                    if let messageID { return try reader.request(savedUnder: messageID, sessionID: providerID) }
                    return try reader.newestRequestClaudeSent(sessionID: providerID)
                }.value
                guard let request else { continue }
                if let request = request.first {
                    self?.mutateTranscript(for: sessionID, publishImmediately: true) { builder in
                        builder.settleRequest(of: entryID, as: request)
                    }
                }
                return
            }
        }
    }

    static let providerTurnRequestReadDelays: [Duration] = [.milliseconds(150), .milliseconds(300),
        .milliseconds(600), .milliseconds(1_200), .milliseconds(2_400), .milliseconds(4_800)]

    private func markFollowUpFailed(_ itemID: UUID, message: String, in sessionID: UUID) {
        let wasNonPerson = followUps.item(itemID, in: sessionID)?.isNotFromPerson == true
        guard followUps.markFailed(itemID, message: message, in: sessionID) else { return }
        if wasNonPerson {
            let currentTurnID = store.sessions.first(where: { $0.id == sessionID }).flatMap(latestTurnID(of:))
            sessionTools.noteQueuedFollowUpFailed(in: sessionID, currentTurnID: currentTurnID)
        }
        reportTaskError(message, in: sessionID)
    }

    func reportTaskError(_ message: String, in sessionID: UUID) {
        errorBySessionID[sessionID] = message
        recordLocalError(message, for: sessionID)
    }

    func shellCommandRun(entryID: UUID) -> ClaudeShellCommandRun? {
        shellRunsByEntryID[entryID]
    }

    func isShellCommandRunning(in session: SessionRecord) -> Bool {
        runningShellCommandBySessionID[session.id] != nil
    }

    var shellBusySessionIDs: Set<UUID> {
        Set(runningShellCommandBySessionID.keys).union(sessionTools.hostsOfUnfinishedRuns)
    }

    private func linkCodexParentIfNeeded(for id: UUID) {
        guard let thread = codexPresentations[id]?.thread,
              let parentThread = TaskLineage.codexParentThreadID(forkedFromID: thread.forkedFromID,
                                                                 parentThreadID: thread.parentThreadID),
              let session = store.session(id), session.parentTaskID == nil,
              !session.isLineageDetached,
              let parent = TaskLineage.task(continuing: parentThread, harness: session.harness, among: store.sessions,
                                           environmentScope: session.environmentScope, connection: session.connection),
              parent != id, linkingCodexParents.insert(id).inserted else { return }
        Task {
            defer { linkingCodexParents.remove(id) }
            guard matchingSession(session) != nil else { return }
            _ = try? await store.linkParents([id: parent])
        }
    }

    func refreshAttentionDetail(for id: UUID, sessionToolWaits: Bool? = nil) {
        let known = answerLineReads[id] ?? [:]
        var read: [AnswerLineSource: String?] = [:]
        func line(_ messageID: String, _ text: String) -> String? {
            let source = AnswerLineSource(messageID: messageID, length: text.utf8.count, hash: text.hashValue)
            let line = known[source] ?? TaskAttentionDetail.firstLine(text)
            read[source] = line
            return line
        }
        let answerLine = codexPresentations[id].flatMap { TaskAttentionDetail.answerLine($0, reading: line) }
            ?? transcripts[id].flatMap { TaskAttentionDetail.answerLine($0, reading: line) }
        answerLineReads[id] = read.isEmpty ? nil : read
        if answerLines[id] != answerLine { answerLines[id] = answerLine }
        let transcriptTurn = transcripts[id].map(TaskLatestTurn.reading)
        let latestTurn = codexPresentations[id].map { TaskLatestTurn.reading($0).merged(over: transcriptTurn ?? .init()) }
            ?? transcriptTurn
        if latestTurns[id] != latestTurn { latestTurns[id] = latestTurn }
        let transcript = transcripts[id].map(TaskAttentionDetail.reading) ?? .none
        var detail = codexPresentations[id].map { TaskAttentionDetail.reading($0).merged(over: transcript) } ?? transcript
        if sessionToolWaits ?? sessionToolWaitsForPerson(in: id) {
            detail.pendingRequest = .approval
            detail.idleRequest = .approval
        }
        if continuations.asksRestartQuestion(in: id) { detail.idleRequest = .input }
        if continuations.connectionResumes[id]?.isWaiting == true { detail.isReconnecting = true }
        if let wait = browserWaits[id] { detail.browserWait = wait.wait }
        if taskAttentionDetails[id]?.pendingRequest != detail.pendingRequest { continuations.restartRecordMayHaveChanged() }
        let previousDetail = taskAttentionDetails[id]
        if detail == .none {
            if taskAttentionDetails[id] != nil { taskAttentionDetails.removeValue(forKey: id) }
        } else if taskAttentionDetails[id] != detail {
            taskAttentionDetails[id] = detail
        }
        if previousDetail != taskAttentionDetails[id], taskWaits.isWaiting(on: id), !isRunning(id) {
            taskMayHaveSettled(id, urgent: false)
        }
    }

    var hasRunningWork: Bool {
        !runningShellCommandBySessionID.isEmpty || store.sessions.contains { $0.status == .running }
            || sessionTools.runs.values.contains { $0.state == .starting || $0.state == .running }
    }

    var keepsMacAwake: Bool {
        let remote = remoteControl
        return Self.keepsMacAwake(
            hasRunningWork: hasRunningWork,
            phoneCanAnswer: remote?.isEnabled == true && remote?.devices.isEmpty == false,
            sessions: store.sessions, subagents: sessionTools.runs.values.map(\.state))
    }

    nonisolated static func keepsMacAwake(hasRunningWork: Bool, phoneCanAnswer: Bool, sessions: [SessionRecord],
                                          subagents: [AgentRun.State] = []) -> Bool {
        hasRunningWork || (phoneCanAnswer
            && (sessions.contains { $0.status == .waitingForApproval } || subagents.contains(.waitingForApproval)))
    }

    func runShellCommand(_ command: String, in source: SessionRecord) {
        guard let session = store.sessions.first(where: { $0.id == source.id }), session.harness == .claudeCode,
              !isHeld(session, by: TaskBlocker.holdingOffActions) else { return }
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return }
        if let refusal = sendRefusal(for: session) {
            composerDrafts.tasks.draft(for: session.id).notice = refusal.message
            return
        }
        guard runningShellCommandBySessionID[session.id] == nil else {
            composerDrafts.tasks.draft(for: session.id).notice = L10n.string("A shell command is already running")
            return
        }
        continuations.cancelUsageLimitAutoContinue(for: session.id)
        continuations.personActed(on: session.id)
        var entryID = UUID()
        mutateTranscript(for: session.id, publishImmediately: true) { builder in
            entryID = builder.appendUser(ClaudeBashMessage.inputText(command: command))
        }
        let run = ClaudeShellCommandRun(id: entryID, sessionID: session.id, command: command)
        shellRunsByEntryID[entryID] = run
        runningShellCommandBySessionID[session.id] = entryID
        let process = taskShells.command(command, for: session.id, in: session.workspaceURL)
        process.onOutput = { [weak run] output in run?.output = output }
        process.onFinish = { [weak self] result in self?.finishShellCommand(entryID, with: result) }
        shellProcesses[entryID] = process
        process.start()
    }

    func stopShellCommand(in source: SessionRecord) {
        guard let entryID = runningShellCommandBySessionID[source.id] else { return }
        shellProcesses[entryID]?.stop()
    }

    private func finishShellCommand(_ entryID: UUID, with result: ShellCommandResult) {
        shellProcesses.removeValue(forKey: entryID)
        guard let run = shellRunsByEntryID[entryID] else { return }
        let sessionID = run.sessionID
        if runningShellCommandBySessionID[sessionID] == entryID {
            runningShellCommandBySessionID.removeValue(forKey: sessionID)
            taskMayHaveSettled(sessionID)
        }
        run.output = result.output
        run.exitCode = result.exitCode
        let text: String
        if let error = result.launchError {
            run.state = .failed(error)
            text = ClaudeBashMessage.text(command: run.command, stdout: "", stderr: error)
        } else {
            run.state = result.wasStopped ? .stopped : .finished
            text = ClaudeBashMessage.text(command: run.command, stdout: result.output)
        }
        guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
        mutateTranscript(for: sessionID, publishImmediately: true) { $0.replaceUserText(of: entryID, with: text) }
        guard !result.wasStopped else { return }
        pendingShellDeliveries[sessionID, default: []].append(
            ClaudeShellDelivery(entryID: entryID, text: text, finishedAt: Date()))
        persistShellDeliveries(for: sessionID)
        scheduleShellDelivery(for: sessionID)
    }

    private func persistShellDeliveries(for sessionID: UUID) {
        followUps.saveShellDeliveries(pendingShellDeliveries[sessionID] ?? [], for: sessionID)
    }

    func scheduleShellDelivery(for sessionID: UUID) {
        guard shellDeliveryTasks[sessionID] == nil, pendingShellDeliveries[sessionID]?.isEmpty == false else { return }
        shellDeliveryTasks[sessionID] = Task { [weak self] in
            defer { self?.shellDeliveryTasks[sessionID] = nil }
            await self?.deliverShellCommand(for: sessionID)
        }
    }

    func deliverShellOutputLeftByLastRun(now: Date) async {
        guard RestartResumePreference.isOn(in: preferences) else { return }
        for session in store.sessions.sorted(by: { $0.updatedAt > $1.updatedAt }) {
            guard pendingShellDeliveries[session.id]?.first?.isDue(afterRestartAt: now) == true,
                  continuations.usageLimitHold(of: session.id) == nil,
                  planLimit(for: session) == nil, sendRefusal(for: session) == nil else { continue }
            scheduleShellDelivery(for: session.id)
            await shellDeliveryTasks[session.id]?.value
        }
    }

    private func takeShellDelivery(_ delivery: ClaudeShellDelivery, for sessionID: UUID) {
        pendingShellDeliveries[sessionID]?.removeAll { $0.entryID == delivery.entryID }
        if pendingShellDeliveries[sessionID]?.isEmpty == true { pendingShellDeliveries.removeValue(forKey: sessionID) }
        persistShellDeliveries(for: sessionID)
    }

    private func deliverShellCommand(for sessionID: UUID) async {
        guard let session = store.sessions.first(where: { $0.id == sessionID }), session.harness == .claudeCode,
              !Self.isWorking(session), firstBlocker(of: session, among: TaskBlocker.holdingOffSends) == nil,
              sendRefusal(for: session) == nil, continuations.accountSwitchesAfterTurn[sessionID] == nil,
              !continuations.awaitsRestartContinuation(sessionID), !followUps.isStopping,
              waitsForPlannedSwitch(sessionID) || !followUps.queue(for: sessionID).contains(where: { $0.state != .failed }),
              composerDrafts.tasks.existingDraft(for: sessionID)?.startsPlannedSwitch != true,
              let delivery = pendingShellDeliveries[sessionID]?.first else { return }
        continuations.startingShellOutput.insert(sessionID)
        defer { continuations.startingShellOutput.remove(sessionID) }
        var journaled = false
        do {
            if handlesBySessionID[sessionID] == nil {
                try await attach(session, resumesExistingSession: session.providerSessionID != nil)
            }
            guard let adapter = adaptersBySessionID[sessionID], let handle = handlesBySessionID[sessionID] else {
                throw HarnessAdapterError.invalidProviderEvent(L10n.string("Task did not attach to its harness"))
            }
            if !(transcriptBySessionID[sessionID] ?? []).contains(where: { $0.id == delivery.entryID }) {
                mutateTranscript(for: sessionID, publishImmediately: true) { $0.appendUser(delivery.text) }
            }
            await markSubmissionStarted(for: sessionID)
            try await applyChosenHarnessSwitchMode(sessionID)
            let submission = try contextualDraft(CodexComposerDraft(inputs: [.text(delivery.text)]), for: sessionID)
            try checkPlanLimit(session)
            guard !followUps.isStopping else { return }
            let waiting = pendingShellDeliveries[sessionID] ?? []
            takeShellDelivery(delivery, for: sessionID)
            await followUps.settle()
            guard !followUps.isStopping else {
                followUps.saveShellDeliveries(waiting, for: sessionID)
                return
            }
            continuations.startingShellOutput.remove(sessionID)
            var input = HarnessUserInput(text: submission.text)
            input.clientMessageID = try await harnessSwitchWillSend(sessionID, sending: submission.text,
                                                                    person: CodexComposerDraft(delivery.text),
                                                                    entryID: delivery.entryID)
            journaled = input.clientMessageID != nil
            try await adapter.send(input, to: handle)
            journaled = false
            try await contextWasDelivered(to: sessionID)
        } catch {
            guard !followUps.isStopping else { return }
            takeShellDelivery(delivery, for: sessionID)
            guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
            if journaled, await !harnessSwitchSendWasReturned(sessionID) {
                await turnEnded(sessionID, as: .failed, cause: .notStarted, notificationDetail: error.localizedDescription)
                return
            }
            await turnEnded(sessionID, as: .failed, cause: .notStarted, notificationDetail: error.localizedDescription)
            errorBySessionID[sessionID] = error.localizedDescription
            recordLocalError(error.localizedDescription, for: sessionID)
        }
    }

    private func discardShellCommands(for sessionID: UUID) {
        if let entryID = runningShellCommandBySessionID.removeValue(forKey: sessionID) {
            shellProcesses.removeValue(forKey: entryID)?.terminate()
        }
        taskShells.close(sessionID)
        shellDeliveryTasks.removeValue(forKey: sessionID)?.cancel()
        pendingShellDeliveries.removeValue(forKey: sessionID)
        shellRunsByEntryID = shellRunsByEntryID.filter { $0.value.sessionID != sessionID }
    }

    func loadMoreCodexTurns(for session: SessionRecord) async {
        guard session.harness == .codex,
              store.sessions.contains(where: { $0.id == session.id }),
              let cursor = codexPresentationBySessionID[session.id]?.thread?.turnsNextCursor,
              !cursor.isEmpty,
              codexTurnPageLoads.insert(session.id).inserted else { return }
        defer { codexTurnPageLoads.remove(session.id) }

        guard handlesBySessionID[session.id] != nil else {
            await loadEarlierDetachedCodexTurns(for: session, before: cursor)
            return
        }
        do {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            guard let adapter = adaptersBySessionID[session.id],
                  let provider = adapter as? any CodexPresentationProviding,
                  let handle = handlesBySessionID[session.id] else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("Codex history is unavailable for this task")
                )
            }
            _ = try await provider.loadTurns(for: handle, cursor: cursor, limit: CodexThreadPaging.earlierTurns)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            updateCodexActionError(error, for: session.id)
        }
    }

    func loadMoreCodexItems(for session: SessionRecord, turnID: String) async {
        guard session.harness == .codex,
              store.sessions.contains(where: { $0.id == session.id }),
              let cursor = codexPresentationBySessionID[session.id]?.thread?.turns
                  .first(where: { $0.id == turnID })?.itemsNextCursor,
              !cursor.isEmpty else { return }
        let loadKey = "\(session.id.uuidString):\(turnID)"
        guard codexItemPageLoads.insert(loadKey).inserted else { return }
        defer { codexItemPageLoads.remove(loadKey) }

        do {
            if handlesBySessionID[session.id] == nil {
                try await attach(session, resumesExistingSession: session.providerSessionID != nil)
            }
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            guard let adapter = adaptersBySessionID[session.id],
                  let provider = adapter as? any CodexPresentationProviding,
                  let handle = handlesBySessionID[session.id] else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("Codex history is unavailable for this task")
                )
            }
            _ = try await provider.loadItems(
                for: handle,
                turnID: turnID,
                cursor: cursor,
                limit: 100
            )
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            updateCodexActionError(error, for: session.id)
        }
    }

    func retryTurn(_ turnID: String, in session: SessionRecord) async {
        guard continuations.retryingSessionIDs.insert(session.id).inserted else { return }
        defer { continuations.retryingSessionIDs.remove(session.id) }
        if session.harness == .codex, codexPresentationBySessionID[session.id]?.thread?.turns.isEmpty == false {
            await retryCodexTurn(turnID, in: session)
        } else {
            await retryTranscriptTurn(in: session)
        }
    }

    private func retryCodexTurn(_ turnID: String, in session: SessionRecord) async {
        guard canRetryCodexTurn(turnID, in: session) else { return }
        guard let state = codexPresentationBySessionID[session.id],
              CodexTurnRecoveryProjection.canRetryNatively(turnID, in: state) else {
            await send(HarnessUserInput(text: RestartContinuation.claudeRetry), to: session)
            return
        }
        guard beginConversationChange(of: session.id) else { return }
        defer { endConversationChange(of: session.id) }
        do {
            let (adapter, _, handle) = try await codexProviderLookingStarted(for: session)
            guard !continuations.startLooks.isStopped(session.id),
                  canRetryCodexTurn(turnID, in: session, allowingMutation: true) else {
                return await endStartLook(of: session.id, hasStarted: false)
            }
            guard let recovery = adapter as? any CodexTurnRecovering else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("Retry is unavailable for this Codex runtime."))
            }
            if let message = modelRestoreErrors[session.id] {
                throw HarnessAdapterError.capabilityUnavailable(message)
            }
            await markSubmissionStarted(for: session.id)
            await endStartLook(of: session.id, hasStarted: true)
            guard matchingSession(session) != nil else { return }
            try checkPlanLimit(session)
            try await recovery.retryFailedTurn(turnID, in: handle)
            if continuations.stoppedByPerson.contains(session.id) { try? await adapter.interrupt(handle) }
        } catch {
            await endStartLook(of: session.id, hasStarted: false)
            guard matchingSession(session) != nil else { return }
            if store.sessions.first(where: { $0.id == session.id })?.status == .running,
               codexPresentationBySessionID[session.id]?.activeTurnID == nil {
                await turnEnded(session.id, as: .failed, cause: .notStarted, notificationDetail: error.localizedDescription)
            }
            updateCodexActionError(error, for: session.id)
        }
    }

    private func retryTranscriptTurn(in source: SessionRecord) async {
        flushTranscriptDeltas(for: source.id)
        guard let session = matchingSession(source),
              session.status == .ready || session.status == .failed,
              let entries = transcriptBuilders[session.id]?.entries, let last = entries.last,
              TranscriptRecoveryProjection.offersRetry(last.content, harness: session.harness),
              entries.contains(where: { if case .user = $0.content { true } else { false } }),
              composerDrafts.tasks.draft(for: session.id).editState == nil,
              followUps.queue(for: session.id).isEmpty,
              !isHeld(session, by: TaskBlocker.holdingOffActions) else { return }
        let asked = entries.last { if case .user = $0.content { true } else { false } }
        if let refused = harnessSwitchHoldsChanges(session) {
            composerDrafts.tasks.draft(for: session.id).notice = refused
            return
        }
        guard harnessSwitchAllowsEdit(of: session, turnAt: asked?.createdAt) else { return }
        guard let request = asked, request.isUnsent == true, case let .user(text, images) = request.content else {
            await send(HarnessUserInput(text: RestartContinuation.claudeRetry), to: session)
            return
        }
        if let limit = planLimit(for: session) { return reportTaskError(limit.message, in: session.id) }
        mutateTranscript(for: session.id, publishImmediately: true) { $0.removeUnsentRequest(request.id) }
        var unsent = HarnessUserInput(text: text)
        unsent.images = (images ?? []).compactMap { $0.url.flatMap { HarnessUserInput.ImageAttachment(url: $0) } }
        await send(unsent, to: session)
    }

    func canRetryCodexTurn(_ turnID: String, in source: SessionRecord, allowingMutation: Bool = false) -> Bool {
        guard let session = matchingSession(source), session.harness == .codex,
              session.status == .ready || session.status == .failed || continuations.startLooks.contains(session.id),
              !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse),
              allowingMutation || !isHeld(session, by: TaskBlocker.holdingOffConversationUse),
              composerDrafts.tasks.draft(for: session.id).editState == nil,
              followUps.queue(for: session.id).isEmpty, harnessSwitchHoldsChanges(session) == nil,
              let state = codexPresentationBySessionID[session.id],
              let turn = state.thread?.turns.last(where: { $0.id == turnID }),
              harnessSwitchAllowsEdit(of: session, turnAt: turn.startedAt) else { return false }
        return state.thread?.id == session.providerSessionID
            && CodexTurnRecoveryProjection.canRetry(turnID, in: state)
    }

    private func submitCodexCommand(_ input: CodexComposerDraft, action: CodexComposerAction, to source: SessionRecord,
                                    allowing approval: PlanLimit?) async -> Bool {
        let draft = composerDrafts.tasks.draft(for: source.id)
        guard let session = matchingSession(source) else { return false }
        if let refused = harnessSwitchHoldsChanges(session) {
            draft.notice = refused
            return false
        }
        let command = input.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard command == "/compact" || command == "/review", input.inputs.count == 1,
              action == .automatic, draft.editState == nil, followUps.queue(for: session.id).isEmpty,
              session.status != .running, session.status != .waitingForApproval,
              !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse), beginConversationChange(of: session.id) else {
            draft.notice = L10n.string("Use this command with an empty composer while the chat is idle.")
            return false
        }
        defer { endConversationChange(of: session.id) }
        let snapshot = draft.snapshot
        if command == "/review" {
            pendingCodexReview = CodexReviewRequest(session: session, draft: snapshot)
            return false
        }
        do {
            guard try await startLookingStarted(session, allowing: approval, { try await $0.compactConversation(in: $1) })
            else { return false }
            if matchingSession(session, allowingInitialAttachment: true) != nil, draft.snapshot == snapshot,
               snapshot.text.trimmingCharacters(in: .whitespacesAndNewlines) == command { draft.clear() }
            return true
        } catch {
            if matchingSession(session, allowingInitialAttachment: true) != nil { draft.notice = error.localizedDescription }
            return false
        }
    }

    func runCodexComposerCommand(_ command: CodexComposerCommand, in source: SessionRecord) async {
        guard source.harness == .codex, let session = matchingSession(source) else { return }
        let draft = composerDrafts.tasks.draft(for: session.id)
        if let refused = harnessSwitchHoldsChanges(session) {
            draft.notice = refused
            return
        }
        let isRunning = session.status == .running || session.status == .waitingForApproval
        switch command {
        case .compact:
            guard !isRunning else {
                draft.notice = L10n.string("Compact is disabled while a chat is in progress")
                return
            }
            guard draft.editState == nil, followUps.queue(for: session.id).isEmpty, !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse),
                  beginConversationChange(of: session.id) else {
                draft.notice = L10n.string("Use this command with an empty composer while the chat is idle.")
                return
            }
            defer { endConversationChange(of: session.id) }
            do {
                _ = try await startLookingStarted(session) { try await $0.compactConversation(in: $1) }
            } catch {
                if matchingSession(session, allowingInitialAttachment: true) != nil { draft.notice = error.localizedDescription }
            }
        case .codeReview:
            guard !isRunning, draft.editState == nil, followUps.queue(for: session.id).isEmpty,
                  !isHeld(session, by: TaskBlocker.holdingOffActions) else {
                draft.notice = L10n.string("Use this command with an empty composer while the chat is idle.")
                return
            }
            pendingCodexReview = CodexReviewRequest(session: session, draft: nil)
        case .fork:
            _ = await branch(session)
        case .newChat:
            _ = await branch(session, at: .start)
        case .pin:
            await togglePinned(session)
        case .archive:
            await archive(session)
        case let .serviceTier(tier):
            let catalog = composerCodexCapabilities(for: matchingSession(session) ?? session).modelCatalog
            guard let selection = catalog.selectingServiceTier(catalog.serviceTier == tier ? "default" : tier) else { return }
            await changeCodexSettings(of: session) {
                guard isAttached(session.id) else { return await chooseCodexModelBeforeAttach(selection, for: session) }
                try await applyCodexModel(selection, for: session)
            }
        case .planMode:
            await changeCodexSettings(of: session) { try await switchCodexPlanMode(in: session) }
        case .initialize:
            guard !isRunning, draft.editState == nil else { return }
            let instructions = session.workspaceURL.appending(path: CodexInitPrompt.fileName)
            guard await !DiskLook.answer(at: instructions, {
                FileManager.default.fileExists(atPath: instructions.path(percentEncoded: false))
            }) else {
                draft.notice = L10n.string("AGENTS.md already exists here. Skipping /init to avoid overwriting it")
                return
            }
            await submitCodex(CodexComposerDraft(inputs: [.text(CodexInitPrompt.text)]), action: .automatic, to: session)
        case .status:
            await openCodexStatus(for: session)
        case .rename, .sideChat, .model, .reasoning, .skill:
            break
        }
    }

    private func changeCodexSettings(of session: SessionRecord, _ change: () async throws -> Void) async {
        await followUps.changeSettings(of: session.id) {
            do {
                try await change()
                return true
            } catch {
                if matchingSession(session, allowingInitialAttachment: true) != nil {
                    composerDrafts.tasks.draft(for: session.id).notice = error.localizedDescription
                }
                return false
            }
        }
    }

    private func switchCodexPlanMode(in session: SessionRecord) async throws {
        var state = codexCapabilitiesBySessionID[session.id] ?? .empty
        if state.modes.isEmpty {
            let (_, provider, _) = try await codexProvider(for: session)
            let modes = try await provider.collaborationModes()
            guard let current = matchingSession(session, allowingInitialAttachment: true) else { return }
            if codexCapabilitiesBySessionID[session.id]?.modes.isEmpty != false {
                codexCapabilitiesBySessionID[session.id, default: .empty].modes = modes
                restoreCodexMode(in: &codexCapabilitiesBySessionID[session.id, default: .empty], from: current)
            }
            state = codexCapabilitiesBySessionID[session.id] ?? .empty
        }
        let isPlan = state.modes.first { $0.id == state.selectedModeID }?.mode == "plan"
        let preset = isPlan ? state.modes.first { $0.mode == "default" } : state.modes.first { $0.mode == "plan" }
        guard isPlan || preset != nil else { return }
        try await applyCodexMode(preset, for: session)
    }

    func openCodexStatus(for source: SessionRecord) async {
        guard source.harness == .codex, let session = matchingSession(source) else { return }
        let previous = codexStatusBySessionID[session.id]?.rateLimits
        codexStatusBySessionID[session.id] = CodexStatusReading(rateLimits: previous, isReading: true)
        let limits = await readCodexRateLimits(for: session)
        guard codexStatusBySessionID[session.id] != nil else { return }
        let sameAccount = store.sessions.contains {
            $0.id == session.id && $0.connection == session.connection && $0.environmentScope == session.environmentScope
        }
        codexStatusBySessionID[session.id] = CodexStatusReading(
            rateLimits: sameAccount ? limits ?? previous : previous, isReading: false)
    }

    func closeCodexStatus(for session: SessionRecord) {
        codexStatusBySessionID.removeValue(forKey: session.id)
    }

    private func readCodexRateLimits(for session: SessionRecord) async -> CodexAccountRateLimits? {
        guard !isVisualFixture, !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse) else { return nil }
        if let connection = session.connection {
            guard (try? connection.validate(for: session.harness)) != nil else { return nil }
            if let home = connection.homePath, !FileManager.default.fileExists(atPath: home) { return nil }
        }
        let adapter: any HarnessAdapter
        if let attached = adaptersBySessionID[session.id] {
            adapter = attached
        } else {
            adapter = await registryAdapter(for: session)
        }
        guard let provider = adapter as? any CodexCapabilityProviding else { return nil }
        return try? await provider.accountRateLimits()
    }

    func prepareCodexComposerCommands(for source: SessionRecord) async {
        guard source.harness == .codex, !isVisualFixture, let session = matchingSession(source),
              handlesBySessionID[session.id] != nil || session.providerSessionID != nil,
              !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse) else { return }
        let state = codexCapabilitiesBySessionID[session.id] ?? .empty
        modelCatalogs.reloadIfChangedOnDisk()
        let needsModels = state.modelCatalog.models.isEmpty || modelCatalogs.isStale(for: .codex, connection: session.connection)
        guard needsModels || state.modes.isEmpty || state.skills.isEmpty,
              preparingCodexCommands.insert(session.id).inserted else { return }
        defer { preparingCodexCommands.remove(session.id) }
        guard let attached = try? await codexProvider(for: session),
              matchingSession(session, allowingInitialAttachment: true) != nil else { return }
        let provider = attached.1, handle = attached.2
        if needsModels, let catalog = try? await provider.modelCatalog(for: handle),
           matchingSession(session, allowingInitialAttachment: true) != nil {
            codexCapabilitiesBySessionID[session.id, default: .empty].modelCatalog = catalog
            modelCatalogs.recordCodex(catalog, for: session)
        }
        if state.modes.isEmpty, let modes = try? await provider.collaborationModes(),
           let current = matchingSession(session, allowingInitialAttachment: true),
           codexCapabilitiesBySessionID[session.id]?.modes.isEmpty != false {
            codexCapabilitiesBySessionID[session.id, default: .empty].modes = modes
            restoreCodexMode(in: &codexCapabilitiesBySessionID[session.id, default: .empty], from: current)
        }
        if state.skills.isEmpty, let skills = try? await provider.skills(in: session.workspaceURL),
           matchingSession(session, allowingInitialAttachment: true) != nil,
           codexCapabilitiesBySessionID[session.id]?.skills.isEmpty != false {
            codexCapabilitiesBySessionID[session.id, default: .empty].skills = skills
        }
    }

    @discardableResult
    private func appendCodexDraftToTranscript(_ draft: CodexComposerDraft, for sessionID: UUID) -> UUID? {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = draft.inputs.compactMap(\.sentImage)
        let fallback = images.isEmpty && draft.inputs.contains { input in
            if case .text = input { return false }
            return true
        } ? L10n.string("Attached context") : ""
        guard !text.isEmpty || !fallback.isEmpty || !images.isEmpty else { return nil }
        var entryID: UUID?
        mutateTranscript(for: sessionID, publishImmediately: true) { builder in
            entryID = builder.appendUser(text.isEmpty ? fallback : text, images: images)
        }
        return entryID
    }

    private func returnToTranscript(_ item: QueuedFollowUp, in sessionID: UUID) {
        guard let entryID = item.unstartedEntryID,
              transcriptBuilders[sessionID]?.entries.contains(where: { $0.id == entryID }) != true else { return }
        appendCodexDraftToTranscript(item.draft, for: sessionID)
    }

    func markSubmissionStarted(for sessionID: UUID, isPersonTurn: Bool = false, priorTurnID: String? = nil) async {
        guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
        if isPersonTurn {
            sessionTools.activePersonTurnSessionIDs.insert(sessionID)
        } else if !isRunning(sessionID), !sessionTools.activePersonTurnSessionIDs.contains(sessionID) {
            sessionTools.noteNewTurnStarted(in: sessionID, priorTurnID: priorTurnID)
        }
        pendingStopAndSendItemBySessionID.removeValue(forKey: sessionID)
        continuations.stoppedByPerson.remove(sessionID)
        continuations.unstartedByStop.remove(sessionID)
        continuations.unseenRestartResumes.removeValue(forKey: sessionID)
        idleCompactionTurnStarted(sessionID)
        endBrowserHandoffsAfterTurn(in: sessionID)
        submissionStartedAt[sessionID] = Date()
        fileRewindTurnStarted(sessionID, replacesStaleTurn: !isRunning(sessionID))
        errorBySessionID.removeValue(forKey: sessionID)
        composerDrafts.tasks.existingDraft(for: sessionID)?.nextMessageSuggestion = nil
        try? await store.updateSession(
            id: sessionID,
            status: .running,
            completionState: SessionCompletionState.none
        )
        if !continuations.stoppedByPerson.contains(sessionID) { liftStop(of: sessionID) }
    }

    func stopByPress(_ session: SessionRecord) async {
        guard let stop = presses.beginStop(session.id) else { return }
        await interrupt(session)
        guard !followUps.isTurnStartStopped(session.id) else { return }
        presses.endStop(session.id, stop, stillRuns: isRunning(session.id) && errorBySessionID[session.id] == nil)
    }

    func interrupt(_ session: SessionRecord, byPerson: Bool = true) async {
        if byPerson {
            continuations.startLooks.stop(session.id)
            followUps.stopTurnStart(session.id)
            if stopQueuedChildTask(session.id, tellsCaller: true), !isRunning(session.id) { return }
            if isRunning(session.id), handlesBySessionID[session.id] != nil {
                continuations.stoppedByPerson.insert(session.id)
                stopQueuedChildTasks(of: session.id)
            }
        }
        await stopSessionToolWork(for: session.id)
        guard let current = store.sessions.first(where: { $0.id == session.id }),
              let adapter = adaptersBySessionID[session.id],
              let handle = handlesBySessionID[session.id] else {
            if followUps.isTurnStartStopped(session.id) { _ = followUps.pause(session.id) }
            return
        }
        continuations.personActed(on: session.id)
        let isRunning = current.status == .running || current.status == .waitingForApproval
        if isRunning {
            if byPerson { continuations.stoppedByPerson.insert(session.id) }
            continuations.cancelUsageLimitAutoContinue(for: session.id)
        }
        pendingStopAndSendItemBySessionID.removeValue(forKey: session.id)
        let pausesQueue = isRunning && followUps.pause(session.id)
        if isRunning { await withdrawBeforeStop(in: current) }
        do {
            try await adapter.interrupt(handle)
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            if byPerson, self.isRunning(session.id) { liftStop(of: session.id) }
            if pausesQueue { resumeQueue(for: current) }
            errorBySessionID[session.id] = error.localizedDescription
        }
    }

    @discardableResult
    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: SessionRecord
    ) async -> Bool {
        await respond(to: permissionRequestID, action: nil, decision: decision, in: session)
    }

    @discardableResult
    func respond(
        to permissionRequestID: String,
        action: PermissionRequestAction,
        in session: SessionRecord
    ) async -> Bool {
        await respond(
            to: permissionRequestID,
            action: action,
            decision: action.decision,
            in: session
        )
    }

    @discardableResult
    func respond(
        to permissionRequestID: String,
        answer: PermissionStructuredAnswer,
        in session: SessionRecord
    ) async -> Bool {
        await respond(
            to: permissionRequestID,
            action: nil,
            answer: answer,
            decision: answer.decision,
            in: session
        )
    }

    private func respond(
        to permissionRequestID: String,
        action: PermissionRequestAction?,
        answer: PermissionStructuredAnswer? = nil,
        decision: PermissionDecision,
        in session: SessionRecord
    ) async -> Bool {
        guard sessionTools.beginAnswering(permissionRequestID, in: session.id) else { return false }
        defer { sessionTools.endAnswering(permissionRequestID, in: session.id) }
        if await answerSessionToolRequest(permissionRequestID, action: action, answer: answer, decision: decision,
                                          in: session.id) { return true }
        if await continuations.answerRestartQuestion(permissionRequestID, answer: answer, in: session) { return true }
        guard !isAnswered(permissionRequestID, in: session.id) else { return false }
        guard store.sessions.contains(where: { $0.id == session.id }),
              let adapter = adaptersBySessionID[session.id],
              let handle = handlesBySessionID[session.id] else { return false }
        do {
            if let answer, let responder = adapter as? any HarnessStructuredPermissionResponding {
                try await responder.respond(
                    to: permissionRequestID,
                    answer: answer,
                    in: handle
                )
            } else if let action,
                      let responder = adapter as? any HarnessPermissionActionResponding {
                try await responder.respond(
                    to: permissionRequestID,
                    selectedActionID: action.id,
                    in: handle
                )
            } else {
                try await adapter.respond(
                    to: permissionRequestID,
                    decision: decision,
                    in: handle
                )
            }
            guard store.sessions.contains(where: { $0.id == session.id }) else { return true }
            var pending = codexPendingRequestRepository.load(for: session.id)
            pending.removeAll { $0.id == permissionRequestID }
            if pending.isEmpty {
                codexPendingRequestRepository.remove(for: session.id)
            } else {
                codexPendingRequestRepository.save(pending, for: session.id)
            }
            mutateTranscript(for: session.id, publishImmediately: true) { builder in
                builder.resolvePermission(id: permissionRequestID, decision: decision)
            }
            withdrawAnsweredApprovalNotifications(for: session.id)
        } catch is HarnessRequestAlreadyAnswered {
            return false
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return false }
            errorBySessionID[session.id] = error.localizedDescription
            recordLocalError(error.localizedDescription, for: session.id)
            return false
        }
        return true
    }

    private func isAnswered(_ requestID: String, in taskID: UUID) -> Bool {
        if let request = codexPresentationBySessionID[taskID]?.serverRequestsByID[requestID] {
            return request.resolution != .pending
        }
        let entries = transcriptBuilders[taskID]?.entries ?? transcriptBySessionID[taskID] ?? []
        if let state = entries.permissionState(of: requestID) { return state != .pending }
        return sessionTools.hasSettled(requestID, in: taskID)
    }

    @discardableResult
    func respondCodex(
        to serverRequestID: String,
        response: CodexServerRequestResponse,
        in session: SessionRecord
    ) async -> Bool {
        guard sessionTools.beginAnswering(serverRequestID, in: session.id) else { return false }
        defer { sessionTools.endAnswering(serverRequestID, in: session.id) }
        if await answerSessionToolCodexRequest(serverRequestID, response: response, in: session.id) { return true }
        if await continuations.answerRestartQuestion(serverRequestID, codexResponse: response, in: session) { return true }
        guard !isAnswered(serverRequestID, in: session.id) else { return false }
        guard session.harness == .codex,
              store.sessions.contains(where: { $0.id == session.id }) else { return true }
        guard let adapter = adaptersBySessionID[session.id],
              let provider = adapter as? any CodexPresentationProviding,
              let handle = handlesBySessionID[session.id] else {
            if isVisualFixture {
                await resolveVisualFixtureCodexRequest(
                    serverRequestID,
                    response: response,
                    for: session.id
                )
            }
            return isVisualFixture
        }
        do {
            try await provider.respond(to: serverRequestID, response: response, in: handle)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return true }
            if var state = codexPresentationBySessionID[session.id],
               let request = state.serverRequestsByID[serverRequestID],
               request.resolution == .pending,
               let result = response.result(for: request.method),
               CodexTaskReducer().resolveServerRequest(
                   id: serverRequestID,
                   response: result,
                   in: &state
               ) {
                codexPresentations[session.id] = state
                persistCodexServerRequests(state, for: session.id)
                persistCodexTimelineItems(state, for: session.id)
            }
            withdrawAnsweredApprovalNotifications(for: session.id)
        } catch is HarnessRequestAlreadyAnswered {
            return false
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return false }
            errorBySessionID[session.id] = error.localizedDescription
            recordLocalError(error.localizedDescription, for: session.id)
            return false
        }
        return true
    }

    private func resolveVisualFixtureCodexRequest(
        _ serverRequestID: String,
        response: CodexServerRequestResponse,
        for sessionID: UUID
    ) async {
        guard var state = codexPresentationBySessionID[sessionID],
              let request = state.serverRequestsByID[serverRequestID],
              let result = response.result(for: request.method),
              CodexTaskReducer().resolveServerRequest(
                  id: serverRequestID,
                  response: result,
                  in: &state
              ) else { return }
        codexPresentations[sessionID] = state
        persistCodexServerRequests(state, for: sessionID)
        persistCodexTimelineItems(state, for: sessionID)
        if store.sessions.first(where: { $0.id == sessionID })?.status == .waitingForApproval {
            try? await store.updateSession(id: sessionID, status: .running)
        }
    }

    func archive(_ session: SessionRecord) async {
        worktreeNotice = nil
        guard let archived = await archiveTask(session) else { return }
        await cleanUpWorktree(of: archived)
    }

    @discardableResult
    private func archiveTask(
        _ session: SessionRecord, ifStillEligible: ((SessionRecord) -> Bool)? = nil
    ) async -> SessionRecord? {
        guard let session = store.sessions.first(where: { $0.id == session.id }) else { return nil }
        let end = presses.begin(session.id)
        defer { end() }
        bootstrapError = nil
        if ifStillEligible == nil { leaveStartQueue(session.id) }
        var archivedInProvider = false
        var heldForArchive = false
        defer { if heldForArchive { endConversationChange(of: session.id) } }
        do {
            let lifecycle = try await providerSessionLifecycle(for: session)
            guard let current = store.sessions.first(where: { $0.id == session.id }) else { return nil }
            if let ifStillEligible {
                guard current.providerSessionID == session.providerSessionID, current.connection == session.connection,
                      ifStillEligible(current), beginConversationChange(of: current.id) else { return nil }
                heldForArchive = true
                leaveStartQueue(session.id)
            }
            if let (provider, providerSessionID) = lifecycle {
                try await provider.archiveProviderSession(providerSessionID: providerSessionID)
                archivedInProvider = true
                guard store.sessions.contains(where: { $0.id == session.id }) else { return nil }
            }
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return nil }
            bootstrapError = error.localizedDescription
            return nil
        }
        guard store.sessions.contains(where: { $0.id == session.id }) else { return nil }
        await removeSessionState(for: session, removal: .archive(providerArchived: archivedInProvider))
        return store.sessions.contains(where: { $0.id == session.id }) ? nil : session
    }

    @discardableResult
    private func cleanUpWorktree(of session: SessionRecord) async -> String? {
        let layout = worktrees.layout
        guard !isVisualFixture,
              !store.sessions.contains(where: { $0.id == session.id }),
              !store.sessions.contains(where: { layout.shareWorktree($0.workspaceURL, session.workspaceURL) })
        else { return nil }
        let message: String? = switch await worktrees.cleanUp(
            workspaceURL: session.workspaceURL, recordedBranch: session.branch
        ) {
        case .removed, .untouched:
            nil
        case .keptUncommittedChanges:
            L10n.format("Kept the worktree of “%@” because it has uncommitted changes.", session.title)
        case let .keptUnmergedCommits(branch?):
            L10n.format("Kept the worktree of “%@” because %@ has commits that aren't on another branch.",
                        session.title, branch)
        case .keptUnmergedCommits(nil):
            L10n.format("Kept the worktree of “%@” because it has commits that aren't on any branch.", session.title)
        case let .keptSubmoduleCommits(name):
            L10n.format("Kept the worktree of “%@” because its submodule %@ may have commits or stashed changes that weren't pushed.",
                        session.title, name)
        case let .failed(reason):
            L10n.format("Couldn't remove the worktree of “%@”: %@", session.title, reason)
        }
        if let message { addWorktreeNotice(message) }
        return message
    }

    private func worktreeRepository(of session: SessionRecord) async -> URL? {
        if let origin = session.originWorkspaceURL { return origin }
        return await worktrees.repository(ofWorktree: session.workspaceURL, branch: session.branch,
                                          among: projects.project(for: session)?.roots ?? [])
    }

    private func restoreWorktree(for session: SessionRecord, worktreeName: String? = nil) async {
        guard !isVisualFixture else { return }
        let message: String? = switch await worktrees.restore(
            workspaceURL: session.workspaceURL, repositoryURL: await worktreeRepository(of: session), branch: session.branch,
            worktreeName: worktreeName
        ) {
        case .notNeeded:
            nil
        case .recreated:
            L10n.format("Recreated the worktree of “%@” from %@.", session.title, session.branch ?? "")
        case let .recreatedBeside(leftovers):
            L10n.format("Recreated the worktree of “%@” from %@. What was left in its old folder is now in %@.",
                        session.title, session.branch ?? "", leftovers)
        case .repositoryMissing(""):
            L10n.format("Couldn't recreate the worktree of “%@” because its repository isn't known.", session.title)
        case let .repositoryMissing(path):
            L10n.format("Couldn't recreate the worktree of “%@” because the repository at %@ no longer exists.",
                        session.title, path)
        case let .branchMissing(branch?):
            L10n.format("Couldn't recreate the worktree of “%@” because %@ no longer exists.", session.title, branch)
        case .branchMissing(nil):
            L10n.format("Couldn't recreate the worktree of “%@” because it has no branch to check out.", session.title)
        case let .failed(reason):
            L10n.format("Couldn't recreate the worktree of “%@”: %@", session.title, reason)
        }
        if let message { addWorktreeNotice(message) }
    }

    private func addWorktreeNotice(_ message: String) {
        worktreeNotice = [worktreeNotice, message].compactMap { $0 }.joined(separator: "\n")
    }

    func dismissWorktreeNotice() {
        worktreeNotice = nil
    }

    private var checksTaskFolders: Bool { !isVisualFixture && registry.startsHarnessesInTaskFolders }

    @discardableResult
    func taskFolderMissing(_ session: SessionRecord) -> TaskFolderMissing? {
        guard checksTaskFolders else { return noteTaskFolder(nil, of: session) }
        guard DiskLook.isQuick(session.workspaceURL) else { return missingTaskFolders[session.id] }
        return noteTaskFolder(TaskFolderMissing(workspaceURL: session.workspaceURL), of: session)
    }

    private static var taskFolderLooks: [URL: Task<TaskFolderMissing?, Never>] = [:]

    @discardableResult
    func lookForTaskFolder(_ session: SessionRecord) async -> TaskFolderMissing? {
        let folder = session.workspaceURL
        guard checksTaskFolders, !DiskLook.isQuick(folder) else { return taskFolderMissing(session) }
        let look = Self.taskFolderLooks[folder] ?? Task {
            await DiskLook.wait(at: folder) { TaskFolderMissing(workspaceURL: folder) }
        }
        Self.taskFolderLooks[folder] = look
        let missing = await look.value
        if Self.taskFolderLooks[folder] == look { Self.taskFolderLooks[folder] = nil }
        guard store.sessions.first(where: { $0.id == session.id })?.workspaceURL == folder else { return missing }
        return noteTaskFolder(missing, of: session)
    }

    private func noteTaskFolder(_ missing: TaskFolderMissing?, of session: SessionRecord) -> TaskFolderMissing? {
        guard var missing else {
            if let previous = missingTaskFolders[session.id] {
                missingTaskFolders.removeValue(forKey: session.id)
                retryUndeliveredReplies(to: session.id)
                if let draft = composerDrafts.tasks.existingDraft(for: session.id),
                   draft.notice == previous.localizedDescription {
                    draft.notice = nil
                }
            }
            return nil
        }
        if let previous = missingTaskFolders[session.id], previous.path == missing.path {
            missing = previous
        }
        if missingTaskFolders[session.id] != missing { missingTaskFolders[session.id] = missing }
        return missing
    }

    func refreshTaskFolder(_ id: UUID) async {
        guard let session = store.sessions.first(where: { $0.id == id }), await lookForTaskFolder(session) != nil,
              await !followMovedClaudeFolder(of: session) else { return }
        let recovery = await worktrees.folderRecovery(
            workspaceURL: session.workspaceURL, repositoryURL: await worktreeRepository(of: session), branch: session.branch,
            worktreeName: session.worktreeName
        )
        let folder = session.workspaceURL
        let canCreate = await DiskLook.answer(at: folder) { recovery == .emptyFolder && MissingTaskDirectory.canCreate(folder) }
        var origin = session.originWorkspaceURL
        if let place = origin, await !DiskLook.answer(at: place, { DiskLook.holdsFolder(place) }) { origin = nil }
        var moved = PersonalFolder.movedPlace(of: folder)
        if let place = moved, await !DiskLook.answer(at: place, { DiskLook.holdsFolder(place) }) { moved = nil }
        guard var missing = await lookForTaskFolder(session), matchingSession(session) != nil else { return }
        missing.worktreeBranch = if case let .worktree(branch) = recovery { branch } else { nil }
        missing.canRecreateEmptyFolder = canCreate
        missing.availableOrigin = origin
        missing.movedTo = moved
        if missingTaskFolders[id] != missing { missingTaskFolders[id] = missing }
    }

    func beginTaskFolderRecovery(_ id: UUID) -> Bool {
        recoveringTaskFolders.insert(id).inserted
    }

    func endTaskFolderRecovery(_ id: UUID) {
        recoveringTaskFolders.remove(id)
        taskMayHaveSettled(id)
    }

    func recreateTaskWorktree(_ id: UUID) async {
        await recreateTaskFolder(id, fromBranch: true)
    }

    func recreateMissingFolder(_ id: UUID) async {
        await recreateTaskFolder(id, fromBranch: false)
    }

    private func recreateTaskFolder(_ id: UUID, fromBranch: Bool) async {
        guard let session = store.sessions.first(where: { $0.id == id }), !isHeld(session, by: [.change]),
              taskFolderMissing(session) != nil else { return }
        recoveringTaskFolders.insert(id)
        defer { recoveringTaskFolders.remove(id); taskMayHaveSettled(id) }

        func canProceed() async -> Bool {
            await refreshTaskFolder(id)
            guard let current = matchingSession(session), let missing = missingTaskFolders[id],
                  fromBranch ? missing.worktreeBranch != nil : missing.canRecreateEmptyFolder else { return false }
            let handle = attachedRuntime(for: id)?.handle
            let terminalsIdle = await hasNoCodexBackgroundTerminals(current)
            guard let latest = matchingSession(current), attachedRuntime(for: id)?.handle == handle,
                  taskFolderMissing(latest) != nil else { return false }
            let blockers = TaskBlocker.keepingRuntime.filter { $0 != .change && $0 != .queuedMessages }
            guard terminalsIdle, !isHeld(latest, by: blockers) else {
                addWorktreeNotice(L10n.string("Finish active work before recreating the task folder."))
                return false
            }
            return true
        }

        guard await canProceed() else { return }
        if isAttached(id) {
            await detachRuntime(of: id, reason: .workspaceRecovery)?.value
            guard await canProceed() else { return }
        }
        if fromBranch {
            await restoreWorktree(for: session, worktreeName: session.worktreeName)
        } else {
            do { try MissingTaskDirectory.create(session.workspaceURL) }
            catch { addWorktreeNotice(error.localizedDescription) }
        }
        await refreshTaskFolder(id)
    }

    @discardableResult
    func continueInAnotherFolder(_ id: UUID, to folder: URL, selects: Bool = true) async -> SessionRecord? {
        guard let source = store.sessions.first(where: { $0.id == id }), !store.isTemporary(id),
              !isHeld(source, by: [.change, .accountSwitch, .conversationChange]),
              taskFolderMissing(source) != nil, recoveringTaskFolders.insert(id).inserted else { return nil }
        defer { recoveringTaskFolders.remove(id); taskMayHaveSettled(id) }
        let asked = splitWindows.askedPlace
        func destinationExists() async -> Bool {
            guard folder.isFileURL else { return false }
            return await DiskLook.answer(at: folder) { DiskLook.holdsFolder(folder) }
        }
        do {
            guard await destinationExists() else { throw CocoaError(.fileReadNoSuchFile) }
            if source.harness == .codex, let moved = try await continueCodexInFolder(source, to: folder) {
                return moved
            }
            guard matchingSession(source) != nil, taskFolderMissing(source) != nil else { return nil }
            if transcriptBySessionID[id]?.isEmpty != false, codexPresentationBySessionID[id]?.thread == nil {
                switch source.harness {
                case .claudeCode: await refreshNativeClaudeConversation(for: source)
                case .antigravityCLI: await refreshNativeAntigravityConversation(for: source)
                case .codex: await readDetachedCodexThread(for: source)
                default: await replayACPConversation(for: source)
                }
            }
            guard await destinationExists() else { throw CocoaError(.fileReadNoSuchFile) }
            guard let current = matchingSession(source), taskFolderMissing(current) != nil else { return nil }
            flushTranscriptDeltas(for: id)
            var entries = transcriptBuilders[id]?.entries ?? []
            if let state = codexPresentationBySessionID[id], state.thread?.turns.isEmpty == false {
                entries = codexTranscript(state, of: id)
            }
            let context = SideChatContext(source: current, entries: entries)
            let project = current.isMovedToChats ? nil : await projectForNewTask(workspaceURL: folder, projectID: nil)
            let origin = await store.resolvedWorkspaceOrigin(for: folder)
            let staysInChats = if current.isMovedToChats { true } else { await startsInChats(in: folder) }
            let child = try await store.createSession(
                harness: current.harness, workspaceURL: folder, runtimeExecutableURL: runtime(of: current),
                title: L10n.format("Continuation of %@", current.title), titleOrigin: .automatic,
                environmentScope: current.environmentScope, selectsSession: false,
                inheritedContext: context.messages.isEmpty ? nil : context,
                providerOptions: Self.inheritedOptions(current.providerOptions, harness: current.harness, chosen: [:]),
                connection: current.connection, projectID: project?.id,
                additionalRoots: TaskProjectMove.additionalRoots(for: folder, origin: origin.originWorkspaceURL, in: project),
                isMovedToChats: staysInChats, parentTaskID: id)
            guard matchingSession(current) != nil else {
                try await discardSession(id: child.id)
                return nil
            }
            if !context.messages.isEmpty {
                transcriptBuilders[child.id] = TranscriptBuilder(entries: context.readingEntries)
                publishTranscript(for: child.id)
            }
            if let draft = composerDrafts.tasks.existingDraft(for: id) {
                let next = composerDrafts.tasks.draft(for: child.id)
                next.text = draft.text
                next.attachments = draft.attachments
            }
            if selects { select(child.id, askedIn: asked) }
            return child
        } catch {
            if store.sessions.contains(where: { $0.id == id }) {
                composerDrafts.tasks.draft(for: id).notice = error.localizedDescription
            }
            return nil
        }
    }

    func archiveTaskWithMissingFolder(_ id: UUID) async {
        guard let task = store.listedSessions.first(where: { $0.id == id }), !Self.isWorking(task),
              await lookForTaskFolder(task) != nil, recoveringTaskFolders.insert(id).inserted else { return }
        defer { recoveringTaskFolders.remove(id); taskMayHaveSettled(id) }
        await archiveTask(task, ifStillEligible: { current in
            current.workspaceURL == task.workspaceURL && !Self.isWorking(current)
                && self.taskFolderMissing(current) != nil
        })
    }

    func sendRefusal(for session: SessionRecord) -> TaskSendRefusal? {
        if isHeldElsewhere(session) { return .heldElsewhere }
        if let unsettled = harnessSwitchUnsettled(session.id) { return .switchUnsettled(unsettled) }
        guard let missing = taskFolderMissing(session) else { return nil }
        if !DiskLook.isQuick(session.workspaceURL) { Task { await refreshTaskFolder(session.id) } }
        return .folderMissing(missing)
    }

    private func keepUnsent(_ unsent: CodexComposerDraft, for sessionID: UUID, place: UnsentMessagePlace, reason: String) {
        guard place != .sender else { return }
        let draft = composerDrafts.tasks.draft(for: sessionID)
        if place.isPersons {
            giveBack(unsent, to: place, in: sessionID, reason: reason)
        } else {
            draft.keepDiffComments(sentIn: unsent.text, images: unsent.imageURLs)
        }
        draft.notice = reason
    }

    func loadArchivedTasks() async {
        do {
            try await store.loadArchivedSessions()
            archivedTaskError = nil
        } catch {
            archivedTaskError = error.localizedDescription
        }
    }

    func unarchive(_ archived: ArchivedSessionRecord) async {
        let session = archived.session
        guard !store.sessions.contains(where: { $0.id == session.id }),
              unarchivingSessionIDs.insert(session.id).inserted else { return }
        defer { unarchivingSessionIDs.remove(session.id); taskMayHaveSettled(session.id) }
        archivedTaskError = nil
        worktreeNotice = nil
        do {
            if archived.isProviderArchived,
               let (provider, providerSessionID) = try await providerSessionLifecycle(for: session) {
                try await provider.unarchiveProviderSession(providerSessionID: providerSessionID)
            }
            await restoreWorktree(for: session)
            guard let restored = try await store.unarchiveSession(id: session.id) else { return }
            followArchiveSegment(of: restored)
            if restored.sessionChain?.spansHarnesses == true {
                transcriptBuilders.expectAgain(restored.id)
                await loadPersistedTranscripts([restored.id])
            }
            if FollowUpPolicy(harness: restored.harness) != nil { followUps.takeBack(restored.id) }
            if [.claudeCode, .codex].contains(restored.harness), restored.providerSessionID != nil {
                keepListedWhileSourceArchives(restored.id)
            }
            if let project = projects.project(for: restored), project.isHidden {
                projects.reveal(project.id)
            }
        } catch {
            archivedTaskError = error.localizedDescription
        }
    }

    func unarchiveInCodex(_ id: UUID) async {
        guard let session = store.sessions.first(where: { $0.id == id }), let shown = errorBySessionID[id],
              CodexThreadArchived.explains(shown), unarchivingSessionIDs.insert(id).inserted else { return }
        defer { unarchivingSessionIDs.remove(id); taskMayHaveSettled(id) }
        var failure: String?
        do {
            guard let (provider, providerSessionID) = try await providerSessionLifecycle(for: session) else { return }
            try await provider.unarchiveProviderSession(providerSessionID: providerSessionID)
            if matchingSession(session) != nil { keepListedWhileSourceArchives(id) }
        } catch {
            failure = error.localizedDescription
        }
        if errorBySessionID[id] == shown { errorBySessionID[id] = failure }
    }

    struct TaskArchiveOutcome: Equatable {
        let sessionID: UUID
        var failure: String?
        var worktreeNotice: String?
    }

    @discardableResult
    func archiveChats(of group: WorkspaceGroup) async -> [TaskArchiveOutcome] {
        await archive(group.sessions.compactMap { listed in
            store.listedSessions.first {
                $0.id == listed.id && project(for: $0)?.id == group.project?.id
                    && (group.project != nil || $0.workspaceURL == listed.workspaceURL)
            }
        })
    }

    @discardableResult
    func archive(_ sessions: [SessionRecord]) async -> [TaskArchiveOutcome] {
        worktreeNotice = nil
        var firstFailure: String?
        var archived: [SessionRecord] = []
        var outcomes: [TaskArchiveOutcome] = []
        let end = presses.begin(sessions.map(\.id))
        for session in sessions {
            defer { end(session.id) }
            guard store.sessions.contains(where: { $0.id == session.id }) else {
                outcomes.append(TaskArchiveOutcome(sessionID: session.id, failure: "that task is no longer listed."))
                continue
            }
            if let record = await archiveTask(session) {
                archived.append(record)
                outcomes.append(TaskArchiveOutcome(sessionID: session.id))
            } else {
                outcomes.append(TaskArchiveOutcome(
                    sessionID: session.id, failure: bootstrapError ?? "that task left the list while it was archived."))
            }
            if firstFailure == nil { firstFailure = bootstrapError }
        }
        if let firstFailure { bootstrapError = firstFailure }
        for session in archived {
            let notice = await cleanUpWorktree(of: session)
            if let index = outcomes.firstIndex(where: { $0.sessionID == session.id }) {
                outcomes[index].worktreeNotice = notice
            }
        }
        return outcomes
    }

    func isArchiveHeld(_ taskID: UUID) -> Bool {
        guard let session = store.sessions.first(where: { $0.id == taskID }) else { return true }
        return archiveRefusal(for: session) != nil
    }

    @discardableResult
    func archiveUnlessHeld(_ sessions: [SessionRecord]) async -> Bool {
        var free: [SessionRecord] = []
        for session in sessions {
            guard let listed = store.sessions.first(where: { $0.id == session.id }),
                  archiveRefusal(for: listed) == nil,
                  await codexBackgroundTerminals(of: listed)?.isEmpty != false,
                  let current = store.sessions.first(where: { $0.id == session.id }),
                  archiveRefusal(for: current) == nil else { continue }
            free.append(current)
        }
        guard !free.isEmpty else { return false }
        await archive(free)
        return true
    }

    struct MissingFolderArchivePlan {
        var tasks: [SessionRecord] = []
        var skipped = 0
    }

    private nonisolated static func folderIsAbsent(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.nativePath)
            return false
        } catch CocoaError.fileReadNoSuchFile {
            return !MissingTaskDirectory.isOnUnmountedVolume(url)
        } catch {
            return false
        }
    }

    private func canArchiveMissingFolderTask(_ task: SessionRecord) -> Bool {
        guard scheduledTasks.schedules(continuing: task.id).isEmpty,
              !scheduledTasks.schedules.contains(where: {
                  $0.destination.mode == .newTask && $0.destination.parentTaskID == task.id
              }),
              !scheduledTasks.isRunningScheduledTurn(in: task.id),
              !store.isTemporary(task.id),
              taskWorkspaces.loadedState(for: task.id)?.sideChatSessionID == nil,
              !isHeld(task, by: [.codexTurn, .runtimeStarting, .change, .startingAsChild, .sessionJobs,
                                 .sessionJobRelaunch, .cutOffTurn, .limitContinue, .shellOutput, .processes]),
              archiveRefusal(for: task) == nil else { return false }
        return !isHeldElsewhere(task)
    }

    func missingFolderArchivePlan(in sessions: [SessionRecord]) async -> MissingFolderArchivePlan {
        var plan = MissingFolderArchivePlan()
        guard checksTaskFolders else { return plan }
        let paths = Set(sessions.map(\.workspaceURL))
        let missing = await Task.detached(priority: .userInitiated) {
            paths.filter(Self.folderIsAbsent)
        }.value
        for task in sessions where missing.contains(task.workspaceURL) {
            guard let current = store.sessions.first(where: { $0.id == task.id }),
                  current.workspaceURL == task.workspaceURL, current.projectID == task.projectID,
                  canArchiveMissingFolderTask(current),
                  await hasNoCodexBackgroundTerminals(current) else {
                plan.skipped += 1
                continue
            }
            plan.tasks.append(current)
        }
        return plan
    }

    func archiveMissingFolderTasks(_ plan: MissingFolderArchivePlan) async {
        var archived = 0
        var firstFailure: String?
        for task in plan.tasks {
            let folder = task.workspaceURL
            guard await DiskLook.answer(at: folder, { Self.folderIsAbsent(folder) }),
                  let current = store.sessions.first(where: { $0.id == task.id }),
                  current.workspaceURL == folder, current.projectID == task.projectID, canArchiveMissingFolderTask(current),
                  await hasNoCodexBackgroundTerminals(current) else { continue }
            if await archiveTask(current, ifStillEligible: { listed in
                listed.workspaceURL == folder && listed.projectID == task.projectID
                    && (!DiskLook.isQuick(folder) || Self.folderIsAbsent(folder)) && self.canArchiveMissingFolderTask(listed)
            }) != nil {
                archived += 1
            } else if firstFailure == nil {
                firstFailure = bootstrapError
            }
        }
        if let firstFailure { bootstrapError = firstFailure }
        worktreeNotice = L10n.format("Archived %lld tasks. Skipped %lld.", Int64(archived),
                                     Int64(plan.skipped + plan.tasks.count - archived))
    }

    func togglePinned(_ session: SessionRecord) async {
        do {
            try await store.togglePinned(id: session.id)
        } catch {
            bootstrapError = error.localizedDescription
        }
    }

    func detachFromParent(_ session: SessionRecord) async {
        await nest(session.id, under: nil)
    }

    func nest(_ taskID: UUID, under parent: UUID?) async {
        guard let flattening = TaskNesting.flattening(moving: taskID, under: parent, in: sidebarLists) else { return }
        do {
            try await store.nest(id: taskID, under: parent, flattening: flattening)
        } catch {
            bootstrapError = error.localizedDescription
        }
    }

    func projectMoveOptions(for session: SessionRecord, visibleProjects: [Project]) -> TaskProjectMove.Options {
        TaskProjectMove.options(for: session, visibleProjects: visibleProjects, projects: projects.projects)
    }

    @discardableResult
    func moveTask(_ session: SessionRecord, to project: Project?) async -> SessionRecord? {
        guard let current = store.sessions.first(where: { $0.id == session.id }) else { return nil }
        let target = project.flatMap { projects.project(id: $0.id) }
        guard project == nil || target != nil else { return nil }
        let options = projectMoveOptions(for: current, visibleProjects: projects.projects)
        guard options.allows(target) else { return nil }
        let moved = TaskProjectMove.moved(current, to: target)
        do {
            return try await store.moveSession(id: current.id, toProject: moved.projectID,
                                               additionalRoots: moved.additionalRoots)
        } catch {
            bootstrapError = error.localizedDescription
            return nil
        }
    }

    func newProjectRequest(for session: SessionRecord) -> NewProjectRequest {
        if let existing = projects.project(containingRoot: session.workspaceURL) {
            return NewProjectRequest(session: session, name: existing.name, primaryRoot: existing.primaryRoot,
                                     otherRoots: existing.additionalRoots)
        }
        let name = projects.isChatFolder(session.workspaceURL)
            ? TaskProjectMove.projectName(for: session)
            : session.workspaceURL.lastPathComponent
        return NewProjectRequest(session: session, name: name)
    }

    @discardableResult
    func makeProject(from session: SessionRecord, name: String? = nil, additionalRoots: [URL]? = nil) async -> Project? {
        guard let current = store.sessions.first(where: { $0.id == session.id }),
              projectMoveOptions(for: current, visibleProjects: projects.projects).canMakeProject else { return nil }
        let root = current.workspaceURL
        let existing = projects.project(containingRoot: root)
        var target = existing ?? Project(name: "", primaryRoot: root)
        target.name = Project.normalizedName(name ?? newProjectRequest(for: current).name, fallback: root)
        if let additionalRoots {
            let kept = [target.primaryRoot, root] + additionalRoots
            for other in target.roots where !kept.contains(where: { Project.isSamePath($0, other) }) {
                target.removeRoot(other)
            }
            for extra in additionalRoots { target.addRoot(extra) }
        }
        let moved = TaskProjectMove.moved(current, to: target)
        do {
            _ = try await store.moveSession(id: current.id, toProject: moved.projectID,
                                            additionalRoots: moved.additionalRoots)
        } catch {
            bootstrapError = error.localizedDescription
            return nil
        }
        let saved = projects.ensureProject(target)
        if existing != nil {
            projects.rename(saved.id, to: target.name)
            for other in saved.roots where !target.contains(root: other) { projects.removeRoot(other, from: saved.id) }
            for kept in target.roots { projects.addRoot(kept, to: saved.id) }
        }
        return projects.project(id: saved.id) ?? saved
    }

    func delete(_ session: SessionRecord, providerCopy: TaskProviderCopy = .deletedIfAttached) async {
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        let end = presses.begin(session.id)
        defer { end() }
        worktreeNotice = nil
        bootstrapError = nil
        do {
            let deletesCopy = providerCopy == .deleted && !isVisualFixture
                && (session.providerSessionID != nil || isAttached(session.id))
            if deletesCopy { try await attach(session, resumesExistingSession: true) }
            if providerCopy != .kept, let (provider, handle) = attachedSessionLifecycle(for: session.id) {
                try await provider.deleteProviderSession(handle)
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            } else if deletesCopy {
                throw TaskProviderCopy.Unsupported(harness: session.harness)
            }
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            bootstrapError = providerCopy == .deleted
                ? L10n.format("The task stays in Yardlet because %@ could not delete it: %@",
                              session.harness.displayName, error.localizedDescription)
                : error.localizedDescription
            return
        }
        guard let session = store.sessions.first(where: { $0.id == session.id }) else { return }
        await removeSessionState(for: session, removal: .discard)
        await cleanUpWorktree(of: session)
    }

    private enum SessionRemoval {
        case archive(providerArchived: Bool)
        case discard
    }

    func discardSession(id: UUID) async throws {
        try await store.discardSession(id: id)
        agentTools?.taskRemoved(id, discarded: true)
        taskWorkspaces.remove(for: id)
        conversationArchive.deleteTask(id)
        fileRewind?.deleteTask(id)
    }

    private func leaveStartQueue(_ id: UUID) {
        stopQueuedChildTask(id, tellsCaller: false)
        stopQueuedChildTasks(of: id)
    }

    private func removeSessionState(for session: SessionRecord, removal: SessionRemoval) async {
        leaveStartQueue(session.id)
        if let side = taskWorkspaces.loadedState(for: session.id)?.sideChatSessionID, store.isTemporary(side),
           let child = store.sessions.first(where: { $0.id == side }) {
            await removeSessionState(for: child, removal: .discard)
        }
        let closing = detachRuntime(of: session.id, reason: .taskRemoved)
        discardShellCommands(for: session.id)
        sessionTitleResolutionTasks.removeValue(forKey: session.id)?.cancel()
        sessionTitleRefreshes.removeValue(forKey: session.id)
        continuations.removeSession(session.id)
        sessionJobReads.removeValue(forKey: session.id)?.cancel()
        sessionJobsBySessionID.removeValue(forKey: session.id)
        clearBackgroundNotificationDeduplication(for: session.id)
        agentTools?.releaseAgentTools(for: session.id)
        agentTools?.taskRemoved(session.id, discarded: false)
        connectorScopeBySessionID.removeValue(forKey: session.id)
        await closing?.value
        splitWindows.removeSession(session.id)
        do {
            switch removal {
            case let .archive(providerArchived) where !store.isTemporary(session.id):
                try await store.archiveSession(id: session.id, providerArchived: providerArchived)
                composerDrafts.tasks.existingDraft(for: session.id)?.clearPlannedSwitch()
                taskWorkspaces.setAside(session.id)
                followUps.setAside(session.id)
            case .archive, .discard:
                try await discardSession(id: session.id)
                composerDrafts.remove(for: session.id)
                followUps.discard(session.id)
            }
            sessionTools.forgetReplies(to: session.id)
            simulators.taskRemoved(session.id)
            simulatorTools.taskRemoved(session.id)
            pullRequestDetails.forget(session.id)
            pullRequests.forget(session.id)
            connectorViewHosts.removeValue(forKey: session.id)
            withdrawApprovalNotifications(for: session.id)
            endAgentScreenInput(for: session.id)
            eventsBySessionID.removeValue(forKey: session.id)
            providerActivityBySessionID.removeValue(forKey: session.id)
            transcriptBuilders.removeValue(forKey: session.id)
            pendingTranscriptDeltas.removeValue(forKey: session.id)
            transcriptPublicationTasks.removeValue(forKey: session.id)?.cancel()
            transcripts.removeValue(forKey: session.id)
            answerLines.removeValue(forKey: session.id)
            answerLineReads.removeValue(forKey: session.id)
            latestTurns.removeValue(forKey: session.id)
            claudeTranscriptTails.removeValue(forKey: session.id)
            antigravityHistoryShown.removeValue(forKey: session.id)
            generatedFiles.removeValue(forKey: session.id)
            acpConversationsReplayed.removeValue(forKey: session.id)
            errorBySessionID.removeValue(forKey: session.id)
            codexCapabilitiesBySessionID.removeValue(forKey: session.id)
            codexStatusBySessionID.removeValue(forKey: session.id)
            codexTurnPageLoads.remove(session.id)
            codexItemPageLoads = codexItemPageLoads.filter {
                !$0.hasPrefix("\(session.id.uuidString):")
            }
            codexSnapshotCheckpointTasks.removeValue(forKey: session.id)?.cancel()
            modelRestoreErrors.removeValue(forKey: session.id)
            savedCodexRequests.removeValue(forKey: session.id)
            savedCodexItems.removeValue(forKey: session.id)
            codexPersistedTimelines.removeValue(forKey: session.id)
            codexSettledTurns.removeValue(forKey: session.id)
            codexItemSaveTasks.removeValue(forKey: session.id)?.cancel()
            codexPresentations.removeValue(forKey: session.id)
            if taskAttentionDetails[session.id] != nil { taskAttentionDetails.removeValue(forKey: session.id) }
            _ = codexRailStates.removeValue(forKey: session.id)
            missingTaskFolders.removeValue(forKey: session.id)
            providerRetryBySessionID.removeValue(forKey: session.id)
            rateLimitWarningBySessionID.removeValue(forKey: session.id)
            codexPendingRequestRepository.remove(for: session.id)
            codexTimelineItemRepository.remove(for: session.id)
            codexHistorySelectionRepository.remove(for: session.id)
            if case .discard = removal {
                taskSuggestions.remove(for: session.id)
                accountAssignments.remove(for: session.id)
                conversationArchive.deleteTask(session.id)
            }
            if case .archive = removal { conversationArchive.release(session.id) }
            if case .discard = removal { await fileTaskIndex?.remove(session.id) } else { await fileTaskIndex?.release(session.id) }
            await stopSessionToolWork(for: session.id)
            closeIdleAgentRuns { $0.hostTaskID == session.id }
            sessionTools.letGoOfRuns(hostedBy: session.id)
            sessionTools.activePersonTurnSessionIDs.remove(session.id)
            sessionTools.clearPendingTurnReport(for: session.id)
            sessionTools.cancelPendingTurnReports(forCaller: session.id)
            sessionTools.clearDeliveredTurn(for: session.id)
            if case .discard = removal {
                sessionTools.forget(session.id)
                connectorCenter?.appCalls.forget(task: session.id)
            }
            if case .archive = removal, session.sessionChain?.spansHarnesses == true {
                transcriptSnapshots.keepSaved(session.id)
            } else {
                transcriptSnapshots.remove(for: session.id)
            }
            providerCapabilitiesBySessionID.removeValue(forKey: session.id)
            harnessSwitchesBySessionID.removeValue(forKey: session.id)
            providerUsageBySessionID.removeValue(forKey: session.id)
            restoredCodexTokenUsageBySessionID.removeValue(forKey: session.id)
            savedContextUsage.removeValue(forKey: session.id)
            contextUsageSaves.removeValue(forKey: session.id)
            liveContextUsageSessionIDs.remove(session.id)
        } catch {
            bootstrapError = error.localizedDescription
        }
    }

    func rename(_ session: SessionRecord, to title: String) async {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              store.sessions.contains(where: { $0.id == session.id }) else { return }
        bootstrapError = nil
        sessionTitleResolutionTasks.removeValue(forKey: session.id)?.cancel()
        do {
            if let (provider, handle) = attachedSessionLifecycle(for: session.id) {
                try await provider.renameProviderSession(handle, to: trimmed)
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            }
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            try await store.renameSession(id: session.id, title: trimmed, titleOrigin: .manual)
            if !isVisualFixture, let renaming = adaptersBySessionID[session.id] as? any HarnessRunningSessionRenaming,
               let handle = handlesBySessionID[session.id] {
                try? await renaming.renameRunningSession(handle, to: trimmed)
            }
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            bootstrapError = error.localizedDescription
        }
    }

    func renameFromRecentConversation(_ session: SessionRecord) async {
        guard !isVisualFixture, RecentConversationTitle.isOffered(for: session.harness),
              let before = store.sessions.first(where: { $0.id == session.id }),
              presses.beginRenaming(session.id) else { return }
        defer { presses.endRenaming(session.id) }
        bootstrapError = nil
        guard let excerpt = await recentConversationExcerpt(of: before) else {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            bootstrapError = L10n.string("This task has no conversation to name it from yet.")
            return
        }
        do {
            let title = try await recentConversationTitle(for: before, excerpt: excerpt)
            guard let current = store.sessions.first(where: { $0.id == session.id }),
                  current.title == before.title || current.titleOrigin != .manual else { return }
            await rename(current, to: title)
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            bootstrapError = L10n.format("The task could not be renamed from its recent conversation: %@",
                                         error.localizedDescription)
        }
    }

    private func providerSessionLifecycle(
        for session: SessionRecord
    ) async throws -> (any HarnessSessionLifecycleProviding, String)? {
        guard !isVisualFixture else { return nil }
        if let (provider, handle) = attachedSessionLifecycle(for: session.id) {
            return (provider, handle.providerSessionID)
        }
        guard handlesBySessionID[session.id] == nil, let providerSessionID = session.providerSessionID,
              session.connection?.homePath.map({ FileManager.default.fileExists(atPath: $0) }) ?? true
        else { return nil }
        let adapter = await registryAdapter(for: session)
        guard let provider = adapter as? any HarnessSessionLifecycleProviding else { return nil }
        try session.connection?.validate(for: session.harness)
        _ = try await adapter.probeRuntime()
        return (provider, providerSessionID)
    }

    private func attachedSessionLifecycle(
        for sessionID: UUID
    ) -> (any HarnessSessionLifecycleProviding, HarnessSessionHandle)? {
        guard !isVisualFixture,
              let provider = adaptersBySessionID[sessionID] as? any HarnessSessionLifecycleProviding,
              let handle = handlesBySessionID[sessionID] else { return nil }
        return (provider, handle)
    }

    func isAttached(_ sessionID: UUID) -> Bool {
        handlesBySessionID[sessionID] != nil
    }

    func containsAttachedCodexTask(_ sessions: [SessionRecord]) -> Bool {
        sessions.contains { $0.harness == .codex && isAttached($0.id) }
    }

    func harnessRuntimeChanged(_ harness: HarnessKind) async {
        var replaced: [(UUID, ObjectIdentifier)] = []
        for session in store.sessions where session.harness == harness && handlesBySessionID[session.id] != nil {
            guard let adapter = adaptersBySessionID[session.id] else { continue }
            replaced.append((session.id, ObjectIdentifier(adapter as AnyObject)))
        }
        for (id, adapter) in replaced { memorySaverState.runtimesOfReplacedCLIs[id] = adapter }
        closeIdleAgentRuns { $0.harness == harness }
        await registry.invalidate(harness: harness)
        if branchMethodsByRuntime.keys.contains(where: { $0.harness == harness }) {
            branchMethodsByRuntime = branchMethodsByRuntime.filter { $0.key.harness != harness }
        }
        for (id, adapter) in replaced { await endReplacedRuntime(id, of: adapter) }
    }

    private func endReplacedRuntime(_ id: UUID, of replaced: ObjectIdentifier) async {
        guard memorySaverState.runtimesOfReplacedCLIs[id] == replaced, let adapter = adaptersBySessionID[id],
              ObjectIdentifier(adapter as AnyObject) == replaced,
              let session = store.sessions.first(where: { $0.id == id }) else {
            if memorySaverState.runtimesOfReplacedCLIs[id] == replaced {
                memorySaverState.runtimesOfReplacedCLIs.removeValue(forKey: id)
            }
            return
        }
        if HarnessCatalog.descriptor(for: session.harness)?.transport == .acp,
           (adapter as? any HarnessReleasedSessionReopening)?.reopensReleasedSessions != true {
            memorySaverState.runtimesOfReplacedCLIs.removeValue(forKey: id)
            return
        }
        await endRuntimeToSaveMemory(id, evenOnScreen: true, reason: .cliChanged)
    }

    private func endReplacedRuntimeSoon(_ id: UUID, of replaced: ObjectIdentifier) {
        let rest = harnessMemorySaverTiming.replacedRest
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(rest))
            await self?.endReplacedRuntime(id, of: replaced)
        }
    }

    func followRuntimeChoices() {
        runtimeSelections.runtimeChosen = { [weak self] harness in
            Task { await self?.harnessRuntimeChanged(harness) }
        }
    }

    var activeLocalSessions: [SessionRecord] {
        let hostingSubagents = Set(sessionTools.runs.values.filter { !$0.state.isFinished }.map(\.hostTaskID))
        return store.sessions
            .filter {
                $0.status == .running || $0.status == .waitingForApproval
                    || runningShellCommandBySessionID[$0.id] != nil || hostingSubagents.contains($0.id)
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func loadCodexCapabilities(for session: SessionRecord) async {
        guard session.harness == .codex,
              store.sessions.contains(where: { $0.id == session.id }) else { return }
        var state = codexCapabilitiesBySessionID[session.id] ?? .empty
        state.isLoading = true
        state.errors = []
        state.actionMessage = nil
        codexCapabilitiesBySessionID[session.id] = state
        var errors: [String] = []

        do {
            let (_, provider, _) = try await codexProvider(for: session)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            do {
                let modes = try await provider.collaborationModes()
                guard let current = store.sessions.first(where: { $0.id == session.id }) else { return }
                codexCapabilitiesBySessionID[session.id, default: .empty].modes = modes
                restoreCodexMode(in: &codexCapabilitiesBySessionID[session.id, default: .empty], from: current)
            } catch {
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
                errors.append(L10n.format("Modes unavailable: %@", error.localizedDescription))
            }
            do {
                let known = codexCapabilitiesBySessionID[session.id]?.skills ?? []
                let skills = try await provider.skills(in: session.workspaceURL)
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
                if codexCapabilitiesBySessionID[session.id]?.skills ?? [] == known {
                    codexCapabilitiesBySessionID[session.id, default: .empty].skills = skills
                }
            } catch {
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
                errors.append(L10n.format("Skills unavailable: %@", error.localizedDescription))
            }
            do {
                let plugins = try await provider.plugins(in: session.workspaceURL)
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
                codexCapabilitiesBySessionID[session.id, default: .empty].plugins = plugins
            } catch {
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
                errors.append(L10n.format("Plugins unavailable: %@", error.localizedDescription))
            }
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            errors = [error.localizedDescription]
        }
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        state = codexCapabilitiesBySessionID[session.id] ?? .empty
        state.errors = errors
        state.isLoading = false
        state.hasListedCapabilities = true
        codexCapabilitiesBySessionID[session.id] = state
    }

    func loadCodexModels(for session: SessionRecord) async {
        do {
            let (_, provider, handle) = try await codexProvider(for: session)
            let catalog = try await provider.modelCatalog(for: handle)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            codexCapabilitiesBySessionID[session.id, default: .empty].modelCatalog = catalog
            modelCatalogs.recordCodex(catalog, for: session)
        } catch { updateCodexActionError(error, for: session.id) }
    }

    func selectCodexModel(_ selection: CodexModelSelection, for session: SessionRecord) async {
        await followUps.changeSettings(of: session.id) {
            if !isAttached(session.id) {
                await chooseCodexModelBeforeAttach(selection, for: session)
                guard await isAttachedOnceStarted(session.id) else { return true }
            }
            do { try await applyCodexModel(selection, for: session) }
            catch {
                updateCodexActionError(error, for: session.id)
                return false
            }
            return true
        }
    }

    private func applyCodexModel(_ selection: CodexModelSelection, for session: SessionRecord) async throws {
        let (_, provider, handle) = try await codexProvider(for: session)
        let catalog = try await provider.selectModel(selection, for: handle)
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        if let value = selection.storedValue {
            try await store.updateProviderOption(id: session.id, optionID: CodexModelSelection.storageKey, value: value)
        }
        codexCapabilitiesBySessionID[session.id, default: .empty].modelCatalog = catalog
        modelCatalogs.recordCodex(catalog, for: session)
        if modelRestoreErrors.removeValue(forKey: session.id) != nil {
            errorBySessionID.removeValue(forKey: session.id)
        }
    }

    func selectCodexMode(
        _ presetID: CodexCollaborationPreset.ID?,
        for session: SessionRecord
    ) async {
        let preset = codexCapabilitiesBySessionID[session.id]?.modes.first { $0.id == presetID }
        await followUps.changeSettings(of: session.id) {
            do { try await applyCodexMode(preset, for: session) }
            catch {
                updateCodexActionError(error, for: session.id)
                return false
            }
            return true
        }
    }

    private func applyCodexMode(_ preset: CodexCollaborationPreset?, for session: SessionRecord) async throws {
        let (_, provider, handle) = try await codexProvider(for: session)
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        try await selectAndKeepCodexMode(preset, provider: provider, handle: handle, for: session)
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        var state = codexCapabilitiesBySessionID[session.id] ?? .empty
        state.selectedModeID = preset?.id
        state.actionMessage = preset.map {
            L10n.format("Mode selected: %@", $0.name)
        } ?? L10n.string("Using harness default mode")
        codexCapabilitiesBySessionID[session.id] = state
    }

    private func selectAndKeepCodexMode(_ preset: CodexCollaborationPreset?, provider: any CodexCapabilityProviding,
                                        handle: HarnessSessionHandle, for session: SessionRecord) async throws {
        let state = codexCapabilitiesBySessionID[session.id] ?? .empty
        let previous = state.modes.first { $0.id == state.selectedModeID }
            ?? store.sessions.first { $0.id == session.id }.flatMap { CodexCollaborationPreset.restored(from: $0.providerOptions) }
        try await provider.selectCollaborationMode(preset, for: handle)
        do {
            if let value = preset?.storedValue {
                try await store.updateProviderOption(id: session.id, optionID: CodexCollaborationPreset.storageKey, value: value)
            } else {
                try await store.removeProviderOption(id: session.id, optionID: CodexCollaborationPreset.storageKey)
            }
        } catch {
            await restoreCodexProviderMode(previous, provider: provider, handle: handle, for: session)
            throw error
        }
    }

    private func restoreCodexProviderMode(_ previous: CodexCollaborationPreset?, provider: any CodexCapabilityProviding,
                                          handle: HarnessSessionHandle, for session: SessionRecord) async {
        do { return try await provider.selectCollaborationMode(previous, for: handle) } catch {}
        guard let previous, let listed = try? await provider.collaborationModes(),
              let current = previous.matching(listed),
              (try? await provider.selectCollaborationMode(current, for: handle)) != nil,
              store.sessions.contains(where: { $0.id == session.id }) else { return }
        codexCapabilitiesBySessionID[session.id, default: .empty].modes = listed
        codexCapabilitiesBySessionID[session.id]?.selectedModeID = current.id
    }

    private func restoreCodexMode(in state: inout CodexCapabilityState, from session: SessionRecord) {
        guard !state.modes.contains(where: { $0.id == state.selectedModeID }),
              let saved = CodexCollaborationPreset.restored(from: session.providerOptions) else { return }
        state.selectedModeID = saved.matching(state.modes)?.id
    }

    func implementCodexPlan(_ plan: String, in session: SessionRecord) async {
        guard session.harness == .codex,
              store.sessions.contains(where: { $0.id == session.id }),
              implementingCodexPlans.insert(session.id).inserted else { return }
        defer { implementingCodexPlans.remove(session.id) }
        do {
            let (_, provider, handle) = try await codexProvider(for: session)
            var modes = codexCapabilitiesBySessionID[session.id]?.modes ?? []
            if !modes.contains(where: { $0.mode == "default" }) {
                modes = try await provider.collaborationModes()
            }
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            let preset = modes.first { $0.mode == "default" }
            try await selectAndKeepCodexMode(preset, provider: provider, handle: handle, for: session)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            var state = codexCapabilitiesBySessionID[session.id] ?? .empty
            if state.modes.isEmpty { state.modes = modes }
            state.selectedModeID = preset?.id
            codexCapabilitiesBySessionID[session.id] = state
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            composerDrafts.tasks.draft(for: session.id).notice = error.localizedDescription
            return
        }
        await submitCodex(
            CodexComposerDraft(inputs: [.text(CodexPlanImplementation.request(for: plan))]),
            action: .automatic,
            to: session
        )
    }

    func selectCodexRunLocation(
        _ location: CodexRunLocation,
        for session: SessionRecord
    ) async {
        await followUps.changeSettings(of: session.id) { await applyCodexRunLocation(location, for: session) }
    }

    private func applyCodexRunLocation(_ location: CodexRunLocation, for session: SessionRecord) async -> Bool {
        do {
            if let value = location.storedValue {
                try await store.updateProviderOption(id: session.id, optionID: CodexRunLocation.storageKey, value: value)
            } else {
                try await store.removeProviderOption(id: session.id, optionID: CodexRunLocation.storageKey)
            }
            let (_, provider, handle) = try await codexProvider(for: session)
            try await provider.selectRunLocation(location, for: handle)
            guard store.sessions.contains(where: { $0.id == session.id }) else { return false }
            var state = codexCapabilitiesBySessionID[session.id] ?? .empty
            state.selectedRunLocation = location
            state.actionMessage = L10n.format("Permissions selected: %@", location.displayName)
            codexCapabilitiesBySessionID[session.id] = state
            return true
        } catch {
            updateCodexActionError(error, for: session.id)
            return false
        }
    }

    private func forkSavedConversation(_ source: SessionRecord, selectsSession: Bool) async -> SessionRecord? {
        guard let source = matchingSession(source), source.harness == .claudeCode,
              !isHeld(source, by: TaskBlocker.holdingOffRuntimeUse), forkingSessions.insert(source.id).inserted else { return nil }
        defer { forkingSessions.remove(source.id); taskMayHaveSettled(source.id) }
        do {
            guard let providerID = source.providerSessionID else { throw ClaudeSubagentTranscriptReader.noReply() }
            let reader = claudeSessionReader(for: source)
            let pending = source.inheritedContext?.nativeForkSource
            let snapshot = try await Task.detached(priority: .userInitiated) {
                if let saved = try reader.readSession(sessionID: providerID) { return saved }
                if let pending, let saved = try reader.readSession(sessionID: pending.providerSessionID,
                    throughMessageID: pending.throughMessageID) { return saved }
                throw ClaudeSubagentTranscriptReader.noReply()
            }.value
            guard let current = matchingSession(source) else { return nil }
            let context = SideChatContext(source: current, entries: snapshot.transcript.entries,
                nativeForkSource: snapshot.forkSource, isTruncated: snapshot.transcript.isTruncated)
            let child = try await store.createSession(
                harness: .claudeCode, workspaceURL: current.workspaceURL,
                runtimeExecutableURL: current.runtimeExecutableURL,
                title: selectsSession ? L10n.format("Fork of %@", current.title) : L10n.string("Side chat"),
                titleOrigin: .automatic, providerSessionID: UUID().uuidString.lowercased(),
                environmentScope: current.environmentScope, selectsSession: false,
                inheritedContext: context,
                providerOptions: Self.inheritedOptions(current.providerOptions, harness: .claudeCode, chosen: [:]),
                connection: current.connection,
                projectID: current.projectID, additionalRoots: current.additionalRoots,
                isMovedToChats: current.isMovedToChats,
                parentTaskID: selectsSession ? current.id : nil, isTemporary: !selectsSession
            )
            guard matchingSession(current) != nil else {
                try? await discardSession(id: child.id)
                return nil
            }
            if selectsSession { noteConversationStarted(child) }
            transcriptBuilders[child.id] = TranscriptBuilder(entries: snapshot.transcript.entries)
            publishTranscript(for: child.id)
            return child
        } catch {
            guard matchingSession(source) != nil else { return nil }
            if selectsSession { errorBySessionID[source.id] = error.localizedDescription }
            else { sideChatErrors[source.id] = error.localizedDescription }
            return nil
        }
    }

    private func forkAgentSession(_ source: SessionRecord, selectsSession: Bool) async -> SessionRecord? {
        guard let source = matchingSession(source), !isHeld(source, by: TaskBlocker.holdingOffRuntimeUse),
              forkingSessions.insert(source.id).inserted else { return nil }
        defer { forkingSessions.remove(source.id); taskMayHaveSettled(source.id) }
        func fail(_ message: String) {
            guard matchingSession(source) != nil else { return }
            if selectsSession { errorBySessionID[source.id] = message } else { sideChatErrors[source.id] = message }
        }
        guard let providerID = source.providerSessionID else {
            fail(L10n.string("The saved conversation cannot be forked."))
            return nil
        }
        let child: SessionRecord
        do {
            child = try await store.createSession(
                harness: source.harness, workspaceURL: source.workspaceURL,
                runtimeExecutableURL: source.runtimeExecutableURL,
                title: selectsSession ? L10n.format("Fork of %@", source.title) : L10n.string("Side chat"),
                titleOrigin: .automatic,
                environmentScope: source.environmentScope, selectsSession: false,
                providerOptions: Self.inheritedOptions(source.providerOptions, harness: source.harness, chosen: [:]),
                connection: source.connection,
                projectID: source.projectID, additionalRoots: source.additionalRoots,
                isMovedToChats: source.isMovedToChats,
                parentTaskID: selectsSession ? source.id : nil, isTemporary: !selectsSession
            )
        } catch {
            fail(error.localizedDescription)
            return nil
        }
        do {
            guard matchingSession(source) != nil else { throw CancellationError() }
            let adapter = await registryAdapter(for: child)
            guard let forking = adapter as? any HarnessSessionForkOnStartConfiguring else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("The saved conversation cannot be forked."))
            }
            try await forking.setForkedProviderSessionID(providerID, for: child.id)
            do {
                try await attach(child, resumesExistingSession: false)
            } catch {
                try? await forking.setForkedProviderSessionID(nil, for: child.id)
                throw error
            }
            guard (adaptersBySessionID[child.id] as AnyObject?) === (adapter as AnyObject) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("The saved conversation cannot be forked."))
            }
            guard matchingSession(source) != nil, let started = store.sessions.first(where: { $0.id == child.id }) else {
                throw CancellationError()
            }
            flushTranscriptDeltas(for: source.id)
            flushTranscriptDeltas(for: child.id)
            if selectsSession { noteConversationStarted(started) }
            let inherited = transcriptBuilders[source.id]?.entries ?? transcriptBySessionID[source.id] ?? []
            transcriptBuilders[child.id] = TranscriptBuilder(entries: inherited + (transcriptBuilders[child.id]?.entries ?? []))
            publishTranscript(for: child.id)
            return started
        } catch {
            if let record = store.sessions.first(where: { $0.id == child.id }) {
                await removeSessionState(for: record, removal: .discard)
            }
            if !(error is CancellationError) { fail(error.localizedDescription) }
            return nil
        }
    }

    @discardableResult
    func restartClaudeConversation(_ source: SessionRecord, placement: BranchPlacement = .sidebar) async -> SessionRecord? {
        guard let source = matchingSession(source), !isHeld(source, by: TaskBlocker.holdingOffRuntimeUse),
              !restartingSessions.contains(source.id) else { return nil }
        guard source.status != .running, source.status != .waitingForApproval else {
            composerDrafts.tasks.draft(for: source.id).notice =
                L10n.string("Stop the current turn before starting a new conversation.")
            return nil
        }
        return await branch(source, at: .start, placement: placement)
    }

    private func startNewChat(from source: SessionRecord) async -> SessionRecord? {
        guard let source = matchingSession(source),
              !isHeld(source, by: TaskBlocker.holdingOffRuntimeUse), restartingSessions.insert(source.id).inserted else { return nil }
        defer { restartingSessions.remove(source.id); taskMayHaveSettled(source.id) }
        do {
            let next = try await store.createSession(harness: source.harness, workspaceURL: source.workspaceURL,
                runtimeExecutableURL: source.runtimeExecutableURL, title: L10n.string("New task"), titleOrigin: .automatic,
                environmentScope: source.environmentScope, selectsSession: false, providerOptions: source.providerOptions,
                connection: source.connection, projectID: source.projectID, additionalRoots: source.additionalRoots,
                isMovedToChats: source.isMovedToChats)
            guard matchingSession(source) != nil else {
                try? await discardSession(id: next.id)
                return nil
            }
            noteConversationStarted(next)
            return next
        } catch {
            if matchingSession(source) != nil {
                composerDrafts.tasks.draft(for: source.id).notice = error.localizedDescription
            }
            return nil
        }
    }

    func matchingSession(_ source: SessionRecord, allowingInitialAttachment: Bool = false) -> SessionRecord? {
        store.sessions.first { $0.id == source.id && $0.harness == source.harness
            && ($0.providerSessionID == source.providerSessionID || (allowingInitialAttachment
                && source.providerSessionID == nil && $0.providerSessionID == handlesBySessionID[source.id]?.providerSessionID))
            && $0.environmentScope == source.environmentScope
            && $0.connection == source.connection && $0.workspaceURL == source.workspaceURL
            && $0.runtimeExecutableURL == source.runtimeExecutableURL }
    }

    func claudeSessionReader(for session: SessionRecord) -> ClaudeSubagentTranscriptReader {
        var reader = ClaudeSubagentTranscriptReader(configDirectory: ClaudeSubagentTranscriptReader.configDirectory(
            connection: session.connection, workspaceURL: session.workspaceURL))
        reader.idleCompactions = Set(store.sessions.first { $0.id == session.id }?.idleCompactions ?? session.idleCompactions)
        return reader
    }

    func isReadingSavedConversation(_ id: UUID) -> Bool {
        (savedConversationReads[id] ?? 0) > 0
    }

    private func beginSavedConversationRead(_ id: UUID) {
        savedConversationReads[id] = (savedConversationReads[id] ?? 0) + 1
    }

    private func endSavedConversationRead(_ id: UUID) {
        let remaining = (savedConversationReads[id] ?? 1) - 1
        savedConversationReads[id] = remaining > 0 ? remaining : nil
    }

    static func readsSavedConversation(of harness: HarnessKind) -> Bool {
        [.claudeCode, .codex, .antigravityCLI].contains(harness) || ACPSessionHistory.reads(harness)
    }

    func readSavedConversation(of id: UUID) {
        guard !isVisualFixture, let session = store.sessions.first(where: { $0.id == id }),
              handlesBySessionID[id] == nil else { return }
        let readsOwn = Self.readsSavedConversation(of: session.harness) && session.providerSessionID != nil
        let chained = session.sessionChain?.spansHarnesses == true
        guard readsOwn || chained else { return }
        beginSavedConversationRead(id)
        Task { [weak self] in
            if readsOwn {
                switch session.harness {
                case .claudeCode: await self?.refreshNativeClaudeConversation(for: session)
                case .codex: await self?.readDetachedCodexThread(for: session)
                case .antigravityCLI: await self?.refreshNativeAntigravityConversation(for: session)
                default: await self?.replayACPConversation(for: session)
                }
            }
            if chained { await self?.restoreChainedHistory(of: id) }
            self?.endSavedConversationRead(id)
        }
    }

    func prefetchSavedConversation(of id: UUID) {
        guard !isReadingSavedConversation(id), (transcriptBySessionID[id] ?? []).isEmpty,
              codexPresentationBySessionID[id]?.thread?.turns.isEmpty != false,
              !(store.sessions.first { $0.id == id }.map { ACPSessionHistory.reads($0.harness) } ?? false) else { return }
        readSavedConversation(of: id)
    }

    private func readSavedConversationOnce(_ key: String, afterChange: Bool,
                                           _ read: @escaping @MainActor () async -> Void) async {
        if let inFlight = savedConversationReadTasks[key] {
            await inFlight.value
            guard afterChange else { return }
            if let next = savedConversationReadTasks[key] {
                await next.value
                return
            }
        }
        let task = Task { @MainActor in await read() }
        savedConversationReadTasks[key] = task
        await task.value
        if savedConversationReadTasks[key] == task { savedConversationReadTasks.removeValue(forKey: key) }
    }

    func refreshNativeClaudeConversation(for source: SessionRecord, afterChange: Bool = false) async {
        await readSavedConversationOnce("claude|\(source.id)", afterChange: afterChange) {
            await self.readNativeClaudeConversation(for: source)
        }
    }

    private func letEarlierClaudeHistoryGo(now: Date) async {
        for session in store.sessions where isUnseenWithEarlierClaudeHistory(session, now: now) {
            guard isUnseenWithEarlierClaudeHistory(session, now: now),
                  memorySaverState.historiesLookedAt[session.id] != lastOnScreen[session.id] else { continue }
            memorySaverState.historiesLookedAt[session.id] = lastOnScreen[session.id]
            await readSavedConversationOnce("claude|\(session.id)", afterChange: false) {
                await self.readNativeClaudeConversation(for: session, unseenAt: now)
            }
        }
    }

    private func isUnseenWithEarlierClaudeHistory(_ session: SessionRecord, now: Date) -> Bool {
        guard session.harness == .claudeCode, handlesBySessionID[session.id] == nil,
              (claudeTranscriptTails[session.id]?.bytes ?? 0) > ClaudeTranscriptTail.placeBytes,
              let seen = lastOnScreen[session.id], conversationPlaceRequests[session.id] == nil else { return false }
        return now.timeIntervalSince(seen) >= harnessMemorySaverTiming.unseenBeforeRelease
            && !memorySaverOnScreenIDs().contains(session.id)
    }

    private func readNativeClaudeConversation(for source: SessionRecord, unseenAt: Date? = nil) async {
        guard let session = matchingSession(source), session.harness == .claudeCode,
              handlesBySessionID[session.id] == nil, session.status != .running,
              session.status != .waitingForApproval, !isHeld(session, by: TaskBlocker.holdingOffConversationUse),
              runningShellCommandBySessionID[session.id] == nil, pendingShellDeliveries[session.id] == nil,
              let providerID = session.providerSessionID else { return }
        if isChainedAcrossHarnesses(session) {
            if unseenAt == nil { await readNativeAppTurns(of: session) }
            return
        }
        let stored = claudeTranscriptTails[session.id]
        let window = unseenAt != nil ? nil : stored.flatMap { $0.providerSessionID == providerID ? $0.window : nil }
        let before = transcriptBySessionID[session.id] ?? []
        let reading = taskWorkspaces.state(for: session.id).transcript
        let savedPlace = reading.bookmark.followsLatest ? nil : reading.bookmark.anchorID.flatMap { anchor in
            before.contains { $0.id.uuidString == anchor } ? anchor : nil
        }
        let reader = claudeSessionReader(for: session)
        beginSavedConversationRead(session.id)
        defer { endSavedConversationRead(session.id) }
        do {
            let read = try await Task.detached(priority: .utility) {
                try reader.refreshConversation(sessionID: providerID, window: window, shown: before, keeping: savedPlace)
            }.value
            if let usage = read?.contextUsage { adoptClaudeHistoryContextUsage(usage, for: session) }
            guard let read, matchingSession(session) != nil, handlesBySessionID[session.id] == nil,
                  (transcriptBySessionID[session.id] ?? []) == before,
                  claudeTranscriptTails[session.id] == stored else { return }
            if let unseenAt {
                guard let stored, isUnseenWithEarlierClaudeHistory(session, now: unseenAt),
                      read.replaces(stored.bytes, keeping: taskWorkspaces.placesLeft(in: session.id)) else { return }
            }
            let entries = SavedConversationEnding.kept(from: before, in: read.entries, isFailed: session.status == .failed)
            if let anchor = reading.bookmark.anchorID,
               let old = before.first(where: { $0.id.uuidString == anchor }) {
                let matches = entries.filter { $0.content == old.content }
                if matches.count == 1 { reading.bookmark.anchorID = matches[0].id.uuidString }
            }
            transcriptBuilders[session.id] = TranscriptBuilder(entries: entries,
                                                               limit: Self.claudeEntryLimit(holding: entries.count))
            publishTranscript(for: session.id)
            setClaudeTranscriptTail(ClaudeTranscriptTail(providerSessionID: providerID, window: read.window),
                                    for: session.id)
        } catch {
        }
    }

    func refreshNativeAntigravityConversation(for source: SessionRecord, afterChange: Bool = false) async {
        await refreshGeneratedFiles(for: source)
        await readSavedConversationOnce("antigravity|\(source.id)", afterChange: afterChange) {
            await self.readNativeAntigravityConversation(for: source)
        }
    }

    @discardableResult
    func refreshGeneratedFiles(for source: SessionRecord) async -> Bool {
        guard source.harness == .antigravityCLI, !isVisualFixture, let session = matchingSession(source),
              let providerID = session.providerSessionID,
              UUID(uuidString: providerID) != session.id else { return false }
        let conversations = antigravityConversationStore
        let images = await Task.detached(priority: .userInitiated) {
            conversations.generatedImages(conversationID: providerID)
        }.value
        let files = images.reversed().map { SessionRailContent.Output(url: $0.url, writtenAt: $0.createdAt) }
        guard matchingSession(session) != nil, (generatedFiles[session.id] ?? []) != files else { return false }
        generatedFiles[session.id] = files
        return true
    }

    private func readNativeAntigravityConversation(for source: SessionRecord) async {
        guard !isVisualFixture, let session = matchingSession(source), session.harness == .antigravityCLI,
              handlesBySessionID[session.id] == nil, session.status != .running,
              session.status != .waitingForApproval, !isHeld(session, by: TaskBlocker.holdingOffConversationUse),
              let providerID = session.providerSessionID,
              UUID(uuidString: providerID) != session.id,
              !antigravityHistoryReads.contains(session.id) else { return }
        if isChainedAcrossHarnesses(session) { return await readNativeAppTurns(of: session) }
        let store = antigravityConversationStore
        let stamp = store.transcriptURL(conversationID: providerID).flatMap { DetachedConversationStamp(file: $0) }
        guard let stamp else { return }
        let shown = antigravityHistoryShown[session.id]
        guard shown?.providerSessionID != providerID || shown?.stamp != stamp else { return }
        antigravityHistoryReads.insert(session.id)
        beginSavedConversationRead(session.id)
        defer {
            antigravityHistoryReads.remove(session.id)
            endSavedConversationRead(session.id)
        }
        let before = transcriptBySessionID[session.id] ?? []
        do {
            let read = try await Task.detached(priority: .utility) {
                try store.readTranscript(conversationID: providerID)
            }.value
            guard matchingSession(session) != nil, handlesBySessionID[session.id] == nil,
                  (transcriptBySessionID[session.id] ?? []) == before else { return }
            let showsLog = shown?.providerSessionID == providerID && shown?.showsLog == true
            let cachedRequests = before.reduce(0) { count, entry in
                if case .user = entry.content { return count + 1 }
                return count
            }
            let replaces = !read.entries.isEmpty
                && (before.isEmpty || read.requestCount > cachedRequests || (showsLog && read.requestCount >= cachedRequests))
            antigravityHistoryShown[session.id] = AntigravityHistoryShown(
                providerSessionID: providerID, stamp: read.stamp ?? stamp, showsLog: replaces || showsLog)
            let entries = SavedConversationEnding.kept(from: before, in: read.entries, isFailed: session.status == .failed)
            guard replaces, entries != before else { return }
            transcriptBuilders[session.id] = TranscriptBuilder(entries: entries,
                                                               limit: Self.claudeEntryLimit(holding: entries.count))
            publishTranscript(for: session.id)
        } catch {
        }
    }

    func replayACPConversation(for source: SessionRecord) async {
        await readSavedConversationOnce("acp|\(source.id)", afterChange: false) {
            await self.readReplayedACPConversation(for: source)
        }
    }

    private func readReplayedACPConversation(for source: SessionRecord) async {
        guard !isVisualFixture, let session = matchingSession(source), ACPSessionHistory.reads(session.harness),
              handlesBySessionID[session.id] == nil, session.status != .running,
              session.status != .waitingForApproval, !isHeld(session, by: TaskBlocker.holdingOffConversationUse),
              let providerID = session.providerSessionID, acpConversationsReplayed[session.id] != providerID else { return }
        if isChainedAcrossHarnesses(session) {
            acpConversationsReplayed[session.id] = providerID
            return await readNativeAppTurns(of: session)
        }
        guard (transcriptBuilders[session.id]?.entries ?? []).isEmpty else { return }
        acpConversationsReplayed[session.id] = providerID
        beginSavedConversationRead(session.id)
        defer { endSavedConversationRead(session.id) }
        let history = acpSessionHistory
        let executable = await startedExecutable(of: session)
        do {
            let entries = try await Task.detached(priority: .utility) {
                try await history.conversation(of: session.harness, executableURL: executable,
                    connection: session.connection, providerSessionID: providerID, workspaceURL: session.workspaceURL)
            }.value
            guard !entries.isEmpty, matchingSession(session) != nil else { return }
            mutateTranscript(for: session.id, publishImmediately: true) { builder in
                guard let first = builder.entries.first else {
                    builder = TranscriptBuilder(entries: entries, limit: Self.claudeEntryLimit(holding: entries.count))
                    return
                }
                builder.raiseLimit(to: Self.claudeEntryLimit(holding: builder.entries.count + entries.count))
                builder.replaceEntries(before: first.id, with: entries)
            }
        } catch {
        }
    }

    func readEarlierClaudeHistory(for source: SessionRecord) async {
        guard !isVisualFixture, let session = matchingSession(source), session.harness == .claudeCode,
              let providerID = session.providerSessionID,
              let tail = claudeTranscriptTails[session.id], tail.providerSessionID == providerID,
              let window = tail.window, window.hasEarlierRecords,
              claudeEarlierHistoryReads.insert(session.id).inserted else { return }
        defer { claudeEarlierHistoryReads.remove(session.id) }
        let reader = claudeSessionReader(for: session)
        let read = try? await Task.detached(priority: .utility) { try reader.readEarlierTurns(window) }.value
        guard let read = read ?? nil, matchingSession(session) != nil,
              claudeTranscriptTails[session.id] == tail else { return }
        var builder = transcriptBuilders[session.id] ?? TranscriptBuilder()
        if !read.entries.isEmpty {
            builder.raiseLimit(to: Self.claudeEntryLimit(holding: builder.entries.count + read.entries.count))
            if let seam = read.replacesThrough ?? window.seamEntry {
                guard builder.entries.contains(where: { $0.id == seam }) else {
                    setClaudeTranscriptTail(ClaudeTranscriptTail(providerSessionID: providerID), for: session.id)
                    return
                }
                if read.replacesThrough != nil {
                    builder.replaceEntries(through: seam, with: read.entries)
                } else {
                    builder.replaceEntries(before: seam, with: read.entries)
                }
            } else {
                builder = TranscriptBuilder(entries: read.entries + builder.entries,
                                            limit: Self.claudeEntryLimit(holding: read.entries.count + builder.entries.count))
            }
            transcriptBuilders[session.id] = builder
            publishTranscript(for: session.id)
        }
        setClaudeTranscriptTail(ClaudeTranscriptTail(providerSessionID: providerID, window: read.window), for: session.id)
    }

    func readEarlierConversation(of session: SessionRecord) async {
        if HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline,
           codexPresentationBySessionID[session.id]?.thread?.turnsNextCursor != nil {
            await loadMoreCodexTurns(for: session)
        } else if hasEarlierClaudeHistory(session) {
            await readEarlierClaudeHistory(for: session)
        }
    }

    func hasEarlierClaudeHistory(_ session: SessionRecord) -> Bool {
        guard session.harness == .claudeCode, let providerID = session.providerSessionID,
              let tail = claudeTranscriptTailBySessionID[session.id] else { return false }
        return tail.providerSessionID == providerID && tail.hasEarlierHistory
    }

    private static func claudeEntryLimit(holding count: Int) -> Int {
        count + 2_000
    }

    private func setClaudeTranscriptTail(_ tail: ClaudeTranscriptTail, for sessionID: UUID) {
        guard claudeTranscriptTails[sessionID] != tail else { return }
        claudeTranscriptTails[sessionID] = tail
    }

    func readDetachedCodexThread(for source: SessionRecord, afterChange: Bool = false) async {
        await readSavedConversationOnce("codex|\(source.id)", afterChange: afterChange) {
            await self.readDetachedCodexThreadNow(for: source)
        }
    }

    private func readDetachedCodexThreadNow(for source: SessionRecord) async {
        guard !isVisualFixture, let session = matchingSession(source) ?? preparedSwitchOrigin(of: source),
              session.harness == .codex,
              handlesBySessionID[session.id] == nil, session.status != .running,
              session.status != .waitingForApproval, !isHeld(session, by: TaskBlocker.holdingOffActions),
              let threadID = session.providerSessionID,
              codexThreadReads.insert(session.id).inserted else { return }
        beginSavedConversationRead(session.id)
        defer {
            codexThreadReads.remove(session.id)
            endSavedConversationRead(session.id)
        }
        guard let reader = await detachedCodexThreadReader(for: session) else { return }
        let shown = codexPresentationBySessionID[session.id]?.thread
        var state: CodexTaskState
        if shown?.id == threadID, shown?.turns.isEmpty == false {
            guard let page = try? await reader.readThreadTurns(threadID: threadID, cursor: nil,
                                                                limit: CodexThreadPaging.newestTurns),
                  !page.turns.isEmpty, let current = codexPresentationBySessionID[session.id],
                  current.thread?.id == threadID else { return }
            state = current
            CodexTaskReducer().mergeNewestTurnPage(page, into: &state)
        } else {
            guard let read = try? await reader.readThreadPresentation(
                threadID: threadID, newestTurns: CodexThreadPaging.newestTurns) else { return }
            state = read
        }
        guard state.thread?.id == threadID, state.thread?.turns.isEmpty == false,
              let current = matchingSession(session) ?? preparedSwitchOrigin(of: session),
              current.providerSessionID == threadID, handlesBySessionID[session.id] == nil,
              current.status != .running, current.status != .waitingForApproval,
              !isHeld(session, by: TaskBlocker.holdingOffConversationUse) else { return }
        if let path = state.thread?.raw["path"]?.stringValue, PathRules.current.isAbsolute(path) {
            codexRolloutPathBySessionID[session.id] = path
        }
        settleDetachedCodexState(&state, for: session.id)
        guard codexPresentationBySessionID[session.id] != state else { return }
        codexPresentations[session.id] = state
        syncCodexStateToArchive(state, for: session.id, force: true)
    }

    private func loadEarlierDetachedCodexTurns(for source: SessionRecord, before cursor: String) async {
        guard !isVisualFixture, let session = matchingSession(source), let threadID = session.providerSessionID,
              let reader = await detachedCodexThreadReader(for: session) else { return }
        do {
            let page = try await reader.readThreadTurns(threadID: threadID, cursor: cursor,
                                                         limit: CodexThreadPaging.earlierTurns)
            guard matchingSession(session) != nil, handlesBySessionID[session.id] == nil,
                  var state = codexPresentationBySessionID[session.id], state.thread?.id == threadID,
                  state.thread?.turnsNextCursor == cursor else { return }
            CodexTaskReducer().mergeTurnPage(page, prepending: true, into: &state)
            settleDetachedCodexState(&state, for: session.id)
            codexPresentations[session.id] = state
            syncCodexStateToArchive(state, for: session.id, force: true)
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            updateCodexActionError(error, for: session.id)
        }
    }

    func attachedRuntime(for sessionID: UUID) -> (adapter: any HarnessAdapter, handle: HarnessSessionHandle)? {
        guard let adapter = adaptersBySessionID[sessionID], let handle = handlesBySessionID[sessionID] else { return nil }
        return (adapter, handle)
    }

    func detachedCodexThreadReader(for session: SessionRecord) async -> (any CodexThreadReading)? {
        let key = runtimeKey(of: session)
        guard ExecutableLookup.current.isProgram(key.executableURL),
              session.connection.map({ (try? $0.validate(for: .codex)) != nil }) ?? true,
              session.connection?.homePath.map({ FileManager.default.fileExists(atPath: $0) }) ?? true
        else { return nil }
        let adapter = await registry.adapter(for: key)
        guard let program = adapter as? any CodexProgramEnding, await program.programHasEnded else {
            return adapter as? any CodexThreadReading
        }
        await registry.invalidate(adapter)
        return await registry.adapter(for: key) as? any CodexThreadReading
    }

    private func settleDetachedCodexState(_ state: inout CodexTaskState, for sessionID: UUID) {
        mergePersistedCodexServerRequests(into: &state, for: sessionID)
        mergePersistedCodexTimelineItems(into: &state, for: sessionID)
        CodexTaskReducer().endRuntime(in: &state)
        SavedCodexTurnEnding.keep(in: &state, shown: codexPresentationBySessionID[sessionID]?.thread,
                                  saved: transcriptBySessionID[sessionID] ?? [])
    }

    func offersOriginalConversation(of session: SessionRecord) -> Bool {
        session.harness == .claudeCode && session.inheritedContext?.nativeConversationOrigin != nil
    }

    func canOpenOriginalConversation(in session: SessionRecord) -> Bool {
        session.harness == .claudeCode && session.inheritedContext?.nativeConversationOrigin?.harness == .claudeCode
            && session.inheritedContext?.nativeConversationOrigin?.providerSessionID != session.providerSessionID
            && session.status != .running && session.status != .waitingForApproval
            && !isHeld(session, by: TaskBlocker.holdingOffActions)
    }

    @discardableResult
    func openOriginalClaudeConversation(from source: SessionRecord, selectsSession: Bool = true) async -> SessionRecord? {
        guard let current = matchingSession(source), canOpenOriginalConversation(in: current),
              let origin = current.inheritedContext?.nativeConversationOrigin,
              origin.providerSessionID != current.providerSessionID,
              beginConversationChange(of: current.id) else { return nil }
        defer { endConversationChange(of: current.id) }
        let asked = splitWindows.askedPlace
        if let existing = store.sessions.first(where: { $0.id != current.id && origin.matches($0) }) {
            if selectsSession { select(existing.id, askedIn: asked) }
            return existing
        }
        do {
            let reader = claudeSessionReader(for: origin.record)
            let snapshot = try await Task.detached(priority: .utility) {
                try reader.readConversation(sessionID: origin.providerSessionID)
            }.value
            guard let snapshot else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("The original conversation is unavailable."))
            }
            guard let saved = matchingSession(current), saved.inheritedContext?.nativeConversationOrigin == origin else { return nil }
            if let existing = store.sessions.first(where: { $0.id != current.id && origin.matches($0) }) {
                if selectsSession { select(existing.id, askedIn: asked) }
                return existing
            }
            let original = try await store.createSession(harness: .claudeCode, workspaceURL: origin.workspaceURL,
                runtimeExecutableURL: origin.runtimeExecutableURL, title: L10n.format("Original of %@", origin.title),
                titleOrigin: .automatic, providerSessionID: origin.providerSessionID,
                environmentScope: origin.environmentScope, selectsSession: false,
                providerOptions: origin.providerOptions, connection: origin.connection,
                projectID: current.isMovedToChats ? nil : origin.projectID,
                additionalRoots: current.isMovedToChats ? [] : origin.additionalRoots,
                isMovedToChats: current.isMovedToChats, parentTaskID: current.id)
            guard matchingSession(current)?.inheritedContext?.nativeConversationOrigin == origin else {
                try? await discardSession(id: original.id)
                return nil
            }
            if selectsSession { noteConversationStarted(original) }
            transcriptBuilders[original.id] = TranscriptBuilder(entries: snapshot.entries)
            publishTranscript(for: original.id)
            if selectsSession { select(original.id, askedIn: asked) }
            return original
        } catch {
            if matchingSession(current) != nil { errorBySessionID[current.id] = error.localizedDescription }
            return nil
        }
    }

    private func forkAttachedSession(
        _ session: SessionRecord,
        selectsSession: Bool,
        throughTurnID: String? = nil
    ) async -> SessionRecord? {
        guard let saved = matchingSession(session), !isHeld(saved, by: TaskBlocker.holdingOffRuntimeUse),
              forkingSessions.insert(saved.id).inserted else { return nil }
        var session = saved
        defer { forkingSessions.remove(session.id); taskMayHaveSettled(session.id) }
        do {
            if let throughTurnID {
                guard let turn = codexPresentationBySessionID[session.id]?.thread?.turns
                    .first(where: { $0.id == throughTurnID }), turn.status.isTerminal else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("This turn cannot be forked."))
                }
            }
            session = await sessionWithCurrentRuntime(session)
            guard matchingSession(session) != nil else { return nil }
            let (adapter, provider, handle) = try await codexProvider(for: session)
            guard let attached = matchingSession(session, allowingInitialAttachment: true) else { return nil }
            session = attached
            let forkedSession = try await store.createSession(
                harness: .codex,
                workspaceURL: session.workspaceURL,
                runtimeExecutableURL: session.runtimeExecutableURL,
                title: selectsSession ? L10n.format("Fork of %@", session.title) : L10n.string("Side chat"),
                titleOrigin: .automatic,
                environmentScope: session.environmentScope, selectsSession: false,
                providerOptions: store.sessions.first(where: { $0.id == session.id })?.providerOptions ?? session.providerOptions,
                connection: session.connection,
                projectID: session.projectID,
                additionalRoots: session.additionalRoots,
                isMovedToChats: session.isMovedToChats,
                parentTaskID: selectsSession ? session.id : nil, isTemporary: !selectsSession
            )
            do {
                guard matchingSession(session) != nil else {
                    try? await discardSession(id: forkedSession.id)
                    return nil
                }
                await configureAgentTools(on: adapter, for: forkedSession)
                await configureYardletInstructions(on: adapter, harness: forkedSession.harness,
                                                   projectID: projects.project(for: forkedSession)?.id, for: forkedSession.id)
                if let roots = adapter as? any HarnessWorkspaceRootsConfiguring {
                    await roots.setAdditionalWorkspaceRoots(forkedSession.additionalRootURLs, for: forkedSession.id)
                }
                if !selectsSession, let history = adapter as? any HarnessHistoryFreeSessionConfiguring {
                    _ = await history.keepNoHistory(for: forkedSession.id)
                }
                let forkedHandle = try await provider.fork(
                    handle,
                    newLocalSessionID: forkedSession.id,
                    throughTurnID: throughTurnID
                )
                guard matchingSession(session) != nil,
                      store.sessions.contains(where: { $0.id == forkedSession.id }) else {
                    await adapter.close(forkedHandle)
                    try? await discardSession(id: forkedSession.id)
                    return nil
                }
                adaptersBySessionID[forkedSession.id] = adapter
                handlesBySessionID[forkedSession.id] = forkedHandle
                try await store.updateSession(
                    id: forkedSession.id,
                    status: .ready,
                    providerSessionID: forkedHandle.providerSessionID,
                    setProviderSessionID: true
                )
                startEventCollection(adapter: adapter, handle: forkedHandle)
                if let presentation = adapter as? any CodexPresentationProviding {
                    startCodexPresentationCollection(
                        provider: presentation,
                        handle: forkedHandle
                    )
                }
                let sourceCapabilities = codexCapabilitiesBySessionID[session.id]
                var forkedCapabilities = CodexCapabilityState.empty
                forkedCapabilities.modelCatalog = sourceCapabilities?.modelCatalog ?? CodexModelCatalog()
                forkedCapabilities.modes = sourceCapabilities?.modes ?? []
                forkedCapabilities.selectedModeID = sourceCapabilities?.selectedModeID
                forkedCapabilities.selectedRunLocation =
                    sourceCapabilities?.selectedRunLocation ?? .askForApproval
                forkedCapabilities.skills = sourceCapabilities?.skills ?? []
                forkedCapabilities.plugins = sourceCapabilities?.plugins ?? []
                codexCapabilitiesBySessionID[forkedSession.id] = forkedCapabilities
                if throughTurnID != nil, let presentation = adapter as? any CodexPresentationProviding {
                    do {
                        _ = try await presentation.loadTurns(for: forkedHandle, cursor: nil, limit: 50)
                    } catch {
                        if store.sessions.contains(where: { $0.id == forkedSession.id }) {
                            errorBySessionID[forkedSession.id] = L10n.format(
                                "The fork was created, but its history could not be loaded: %@", error.localizedDescription)
                        }
                    }
                }
                guard matchingSession(session) != nil,
                      store.sessions.contains(where: { $0.id == forkedSession.id }) else { return nil }
                if selectsSession, let forkedRecord = store.sessions.first(where: { $0.id == forkedSession.id }) {
                    noteConversationStarted(forkedRecord)
                }
                return store.sessions.first { $0.id == forkedSession.id }
            } catch {
                try? await discardSession(id: forkedSession.id)
                throw error
            }
        } catch {
            if selectsSession { updateCodexActionError(error, for: session.id) }
            else { sideChatErrors[session.id] = error.localizedDescription }
            return nil
        }
    }

    func importableConversations(
        harness: HarnessKind,
        workspaceURL: URL,
        connection: ProviderConnection?,
        searchTerm: String = "",
        cursor: String? = nil
    ) async throws -> ImportableConversationPage {
        let query = searchTerm.trimmingCharacters(in: .whitespacesAndNewlines)
        switch harness {
        case .claudeCode:
            let config = ClaudeSubagentTranscriptReader.configDirectory(connection: connection)
            let conversations = await Task.detached(priority: .userInitiated) {
                ClaudeConversationCatalog.conversations(in: workspaceURL, configDirectory: config)
            }.value
            return ImportableConversationPage(conversations: conversations)
        case .codex:
            if isVisualFixture {
                let threads = visualFixtureCodexHistory.filter {
                    query.isEmpty || $0.title.localizedCaseInsensitiveContains(query)
                        || $0.preview.localizedCaseInsensitiveContains(query)
                }
                return ImportableConversationPage(conversations: threads.map {
                    ImportableConversation(codex: $0, snippet: query.isEmpty ? nil : $0.preview)
                })
            }
            let provider = try await codexHistoryProvider(connection: connection)
            if query.isEmpty {
                let page = try await provider.recentThreadsPage(in: workspaceURL, cursor: cursor, limit: 50)
                return ImportableConversationPage(conversations: page.threads.map { ImportableConversation(codex: $0) },
                    nextCursor: page.nextCursor)
            }
            let page = try await provider.searchThreads(in: workspaceURL, searchTerm: query, cursor: cursor, limit: 50)
            return ImportableConversationPage(conversations: page.matches.map {
                ImportableConversation(codex: $0.thread, snippet: $0.snippet)
            }, nextCursor: page.nextCursor)
        case .antigravityCLI:
            let store = antigravityConversationStore
            let startedByYardlet = await antigravityFoldersStartedByYardlet()
            let conversations = try await Task.detached(priority: .userInitiated) {
                try store.conversations(in: workspaceURL, startedByYardlet: startedByYardlet())
            }.value
            return ImportableConversationPage(conversations: query.isEmpty ? conversations : conversations.filter {
                $0.title.localizedCaseInsensitiveContains(query)
            })
        case let harness where ACPSessionHistory.reads(harness):
            guard !isVisualFixture else { return ImportableConversationPage(conversations: []) }
            guard let runtime = runtimeSelections.selectedURL(for: harness) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.format("%@ is not installed.", harness.displayName))
            }
            try connection?.validate(for: harness)
            let history = acpSessionHistory
            let executable = await registry.startedExecutable(for: harness, requested: runtime)
            let page = try await Task.detached(priority: .userInitiated) {
                try await history.sessions(of: harness, executableURL: executable, connection: connection,
                                           in: workspaceURL, cursor: cursor)
            }.value
            return query.isEmpty ? page : ImportableConversationPage(conversations: page.conversations.filter {
                $0.title.localizedCaseInsensitiveContains(query)
            }, nextCursor: page.nextCursor)
        default:
            return ImportableConversationPage(conversations: [])
        }
    }

    func antigravityFoldersStartedByYardlet() async -> @Sendable () -> [String: URL] {
        await store.loadArchivedSessionsIfNeeded()
        var tasks: [String: URL] = [:]
        for session in store.sessions where session.harness == .antigravityCLI {
            if let id = session.providerSessionID { tasks[id.lowercased()] = session.workspaceURL }
        }
        for record in store.archivedSessions ?? [] where record.session.harness == .antigravityCLI {
            if let id = record.session.providerSessionID { tasks[id.lowercased()] = record.session.workspaceURL }
        }
        let runDirectory = sessionTools.runDirectory
        return { [tasks] in
            var folders = runDirectory.map(SessionToolCenter.antigravityConversationFolders(in:)) ?? [:]
            folders.merge(tasks) { _, task in task }
            return folders
        }
    }

    func existingTask(for conversation: ImportableConversation, connection: ProviderConnection?) -> SessionRecord? {
        let id = conversation.providerSessionID.lowercased()
        return store.sessions.first {
            $0.harness == conversation.harness && $0.providerSessionID?.lowercased() == id
                && ImportedTaskIndex.holds($0, on: connection)
        }
    }

    @discardableResult
    func importConversation(
        _ conversation: ImportableConversation,
        connection: ProviderConnection?,
        historySelection: CodexHistorySearchSelection? = nil
    ) async -> SessionRecord? {
        let asked = splitWindows.askedPlace
        await store.loadArchivedSessionsIfNeeded()
        do {
            let task = try await importTask(conversation, connection: connection)
            select(task.id, askedIn: asked)
            await linkImportedConversations([conversation])
            if conversation.harness == .codex {
                await rememberCodexHistorySelection(historySelection, threadID: conversation.providerSessionID,
                                                    for: task.id)
            }
            return store.sessions.first { $0.id == task.id }
        } catch {
            bootstrapError = error.localizedDescription
            return nil
        }
    }

    func importConversations(
        _ conversations: [ImportableConversation],
        claudeConnection: ProviderConnection?,
        codexConnection: ProviderConnection? = nil,
        onEach: (ImportableConversation) -> Void = { _ in }
    ) async -> [String: String] {
        var failures: [String: String] = [:]
        await store.loadArchivedSessionsIfNeeded()
        let enclosing = await importEnclosingRoots(among: conversations)
        for conversation in conversations {
            let connection: ProviderConnection? = switch conversation.harness {
            case .claudeCode: claudeConnection
            case .codex: codexConnection
            default: nil
            }
            do {
                _ = try await importTask(conversation, connection: connection,
                                         lastActivityAt: conversation.updatedAt,
                                         enclosingRoots: enclosing)
            } catch {
                failures[conversation.id] = error.localizedDescription
            }
            onEach(conversation)
        }
        await linkImportedConversations(conversations)
        return failures
    }

    private func importTask(
        _ conversation: ImportableConversation,
        connection: ProviderConnection?,
        lastActivityAt: Date? = nil,
        enclosingRoots: [URL] = []
    ) async throws -> SessionRecord {
        if let existing = existingTask(for: conversation, connection: connection) {
            return existing
        }
        guard !isVisualFixture else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("The conversation could not be imported."))
        }
        guard let runtime = runtimeSelections.selectedURL(for: conversation.harness) else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.format("%@ is not installed.", conversation.harness.displayName))
        }
        try connection?.validate(for: conversation.harness)
        try connections.saveIfFound(connection)
        let resolved = await resolvingOrigin(for: conversation)
        let project = await importProject(for: resolved, enclosingRoots: enclosingRoots)
        let primaryFolder = ConversationImportPlacement.folder(of: resolved)
        let projectRoots = project.map { project in
            project.contains(root: primaryFolder) ? project.roots : []
        } ?? []
        var seenRoots = Set([primaryFolder, resolved.workspaceURL].map(ProjectSidebarPresentation.folderKey(for:)))
        let additionalRoots = (projectRoots + resolved.additionalDirectories)
            .filter { seenRoots.insert(ProjectSidebarPresentation.folderKey(for: $0)).inserted }
            .map { ProjectSidebarPresentation.normalizedPath(for: $0) }
        let staysInChats = if project != nil {
            false
        } else if await startsInChats(in: primaryFolder) {
            true
        } else {
            await startsInChats(in: resolved.workspaceURL)
        }
        return try await store.createSession(
            harness: resolved.harness, workspaceURL: resolved.workspaceURL, runtimeExecutableURL: runtime,
            title: resolved.title, titleOrigin: .provider, providerSessionID: resolved.providerSessionID,
            environmentScope: .native, selectsSession: false, providerOptions: resolved.providerOptions,
            connection: connection, projectID: project?.id, additionalRoots: additionalRoots,
            isMovedToChats: staysInChats,
            workspaceOrigin: resolved.workspaceOrigin, lastActivityAt: lastActivityAt,
            parentTaskID: TaskLineage.task(continuing: resolved.parentProviderSessionID,
                                           harness: resolved.harness, among: store.sessions,
                                           archived: store.archivedSessions?.map(\.session) ?? [],
                                           environmentScope: resolved.harness == .codex ? .native : nil,
                                           connection: connection))
    }

    private func linkImportedConversations(_ conversations: [ImportableConversation]) async {
        for harness in Set(conversations.map(\.harness)) {
            let parents = Dictionary(
                conversations.compactMap { conversation -> (String, String)? in
                    guard conversation.harness == harness, let parent = conversation.parentProviderSessionID else { return nil }
                    return (conversation.providerSessionID, parent)
                },
                uniquingKeysWith: { first, _ in first })
            let links = TaskLineage.links(parents: parents, harness: harness, sessions: store.sessions,
                                          archived: store.archivedSessions?.map(\.session) ?? [])
            _ = try? await store.linkParents(links)
        }
        if conversations.contains(where: { $0.harness == .claudeCode }) {
            await linkTasksStartedInTheClaudeApp()
        }
    }

    func linkTasksStartedInTheClaudeApp() async {
        guard !isVisualFixture, store.sessions.contains(where: {
            $0.harness == .claudeCode && $0.parentTaskID == nil && !$0.isLineageDetached && $0.providerSessionID != nil
        }) else { return }
        let root = claudeDesktopSessionsRoot
        let parents = await Task.detached(priority: .utility) {
            ClaudeDesktopSessionCatalog.parentSessionIDs(of: ClaudeDesktopSessionCatalog.sessions(in: root))
        }.value
        let links = TaskLineage.links(parents: parents, harness: .claudeCode, sessions: store.sessions,
                                      archived: store.archivedSessions?.map(\.session) ?? [])
        _ = try? await store.linkParents(links)
    }

    func linkTasksStartedInTheClaudeAppOnce(defaults: UserDefaults = .yardlet) async {
        let key = "Yardlet.taskLineage.claudeAppLinksRead"
        guard !isVisualFixture, !defaults.bool(forKey: key) else { return }
        await linkTasksStartedInTheClaudeApp()
        defaults.set(true, forKey: key)
    }

    private func resolvingOrigin(
        for conversation: ImportableConversation,
        origin: (URL) -> WorkspaceGitOrigin
    ) -> ImportableConversation {
        guard conversation.workspaceOrigin == nil else { return conversation }
        let resolved = origin(conversation.workspaceURL)
        guard resolved.isWorktree else { return conversation }
        var copy = conversation
        copy.workspaceOrigin = resolved
        return copy
    }

    private func resolvingOrigin(for conversation: ImportableConversation) async -> ImportableConversation {
        guard conversation.workspaceOrigin == nil else { return conversation }
        let resolved = await store.resolvedWorkspaceOrigin(for: conversation.workspaceURL)
        return resolvingOrigin(for: conversation, origin: { _ in resolved })
    }

    private func shownProjectRoots() -> [URL] {
        projects.projects.filter { !$0.isHidden }.flatMap(\.roots)
    }

    private func hiddenProjectRoots() -> [URL] {
        projects.projects.filter(\.isHidden).flatMap(\.roots)
    }

    private func importProject(for conversation: ImportableConversation, enclosingRoots: [URL]) async -> Project? {
        switch ConversationImportPlacement.of(
            conversation,
            home: projects.chatWorkspaceHome,
            projectRoots: shownProjectRoots(),
            enclosingRoots: enclosingRoots,
            hiddenProjectRoots: hiddenProjectRoots()
        ) {
        case .chat: nil
        case let .project(root): await projectForNewTask(workspaceURL: root, projectID: nil, registersProject: true)
        }
    }

    private func importEnclosingRoots(among conversations: [ImportableConversation]) async -> [URL] {
        var resolved: [ImportableConversation] = []
        for conversation in conversations { resolved.append(await resolvingOrigin(for: conversation)) }
        return importEnclosingRoots(amongResolved: resolved, shown: shownProjectRoots(), hidden: hiddenProjectRoots())
    }

    private func importEnclosingRoots(
        amongResolved conversations: [ImportableConversation],
        shown: [URL],
        hidden: [URL]
    ) -> [URL] {
        var seen = Set<[String]>()
        let candidates = conversations.compactMap { conversation -> URL? in
            let folder = ConversationImportPlacement.folder(of: conversation)
            guard seen.insert([conversation.workspaceURL, folder].map(ProjectSidebarPresentation.folderKey)).inserted,
                  !projects.isChatFolder(conversation.workspaceURL),
                  !projects.isChatFolder(folder),
                  !hidden.contains(where: {
                      Project.isSamePath($0, folder) || Project.isSamePath($0, conversation.workspaceURL)
                  }) else { return nil }
            return folder
        }
        let all = shown + candidates
        return candidates.filter { folder in
            ConversationImportPlacement.nearestEnclosing(folder, in: all, home: projects.chatWorkspaceHome) == nil
        }
    }

    func importDestinations(for conversations: [ImportableConversation]) -> [String: ConversationImportDestination] {
        var originsByFolderKey: [String: WorkspaceGitOrigin] = [:]
        func origin(for folder: URL) -> WorkspaceGitOrigin {
            let key = ProjectSidebarPresentation.folderKey(for: folder)
            if let cached = originsByFolderKey[key] { return cached }
            let resolved = store.workspaceOrigin(for: folder)
            originsByFolderKey[key] = resolved
            return resolved
        }
        let resolved = conversations.map { resolvingOrigin(for: $0, origin: origin) }
        let shown = shownProjectRoots()
        let hidden = hiddenProjectRoots()
        let enclosing = importEnclosingRoots(amongResolved: resolved, shown: shown, hidden: hidden)
        var known: [[String]: ConversationImportDestination] = [:]
        return Dictionary(
            resolved.map { conversation in
                let folders = [conversation.workspaceURL, ConversationImportPlacement.folder(of: conversation)]
                    .map(ProjectSidebarPresentation.folderKey)
                let destination = known[folders] ?? importDestination(
                    forResolved: conversation, shown: shown, enclosing: enclosing, hidden: hidden, origin: origin)
                known[folders] = destination
                return (conversation.id, destination)
            },
            uniquingKeysWith: { first, _ in first }
        )
    }

    func importDestination(
        for conversation: ImportableConversation,
        among conversations: [ImportableConversation] = []
    ) -> ConversationImportDestination {
        var originsByFolderKey: [String: WorkspaceGitOrigin] = [:]
        func origin(for folder: URL) -> WorkspaceGitOrigin {
            let key = ProjectSidebarPresentation.folderKey(for: folder)
            if let cached = originsByFolderKey[key] { return cached }
            let resolved = store.workspaceOrigin(for: folder)
            originsByFolderKey[key] = resolved
            return resolved
        }
        let shown = shownProjectRoots()
        let hidden = hiddenProjectRoots()
        let resolved = resolvingOrigin(for: conversation, origin: origin)
        let enclosing = importEnclosingRoots(amongResolved: conversations.map { resolvingOrigin(for: $0, origin: origin) },
                                             shown: shown, hidden: hidden)
        return importDestination(forResolved: resolved, shown: shown, enclosing: enclosing, hidden: hidden, origin: origin)
    }

    private func importDestination(
        forResolved resolved: ImportableConversation,
        shown: [URL],
        enclosing: [URL],
        hidden: [URL],
        origin: (URL) -> WorkspaceGitOrigin
    ) -> ConversationImportDestination {
        switch ConversationImportPlacement.of(
            resolved,
            home: projects.chatWorkspaceHome,
            projectRoots: shown,
            enclosingRoots: enclosing,
            hiddenProjectRoots: hidden
        ) {
        case .chat:
            return .chats
        case let .project(root):
            let rootOrigin = origin(root).originWorkspaceURL
            let owner = projects.project(containingRoot: root)
                ?? rootOrigin.flatMap { projects.project(containingRoot: $0) }
            if let owner {
                return owner.isHidden ? .chats : ConversationImportDestination(id: owner.id.uuidString, name: owner.name)
            }
            let target = rootOrigin ?? root
            if projects.isChatFolder(target) { return .chats }
            return ConversationImportDestination(
                id: ProjectSidebarPresentation.folderKey(for: target),
                name: target.lastPathComponent
            )
        }
    }

    func otherAppConversations(claudeConnection: ProviderConnection?,
                               codexConnection: ProviderConnection? = nil) async -> OtherAppConversations {
        var result = OtherAppConversations()
        guard !isVisualFixture else {
            result.codex = visualFixtureCodexHistory.map { ImportableConversation(codex: $0) }
            return result
        }
        let root = claudeDesktopSessionsRoot
        let config = ClaudeSubagentTranscriptReader.configDirectory(connection: claudeConnection)
        let history = modelCatalogs.locations.folder(for: .claudeCode, connection: claudeConnection) ?? config
        result.claude = await Task.detached(priority: .userInitiated) {
            let app = ClaudeDesktopSessionCatalog.conversations(root: root, configDirectory: config)
            let listed = Set(app.map(\.providerSessionID))
            return app + ClaudeConversationCatalog.recentConversations(configDirectory: history)
                .filter { !listed.contains($0.providerSessionID) }
        }.value
        do {
            let provider = try await codexHistoryProvider(connection: codexConnection)
            result.codex = try await codexInteractiveThreads(provider, archived: false).map { ImportableConversation(codex: $0) }
        } catch {
            result.codexError = error.localizedDescription
        }
        if runtimeSelections.selectedURL(for: .antigravityCLI) != nil {
            let store = antigravityConversationStore
            let startedByYardlet = await antigravityFoldersStartedByYardlet()
            do {
                result.antigravity = try await Task.detached(priority: .userInitiated) {
                    try store.conversations(startedByYardlet: startedByYardlet())
                }.value
            } catch {
                result.antigravityError = error.localizedDescription
            }
        }
        let listed = result
        return await Task.detached(priority: .userInitiated) { listed.resolvingWorktreeOrigins() }.value
    }

    private func codexInteractiveThreads(
        _ provider: any CodexCapabilityProviding, archived: Bool
    ) async throws -> [CodexThreadSummary] {
        var threads: [CodexThreadSummary] = []
        var cursor: String?
        for _ in 0..<20 {
            let page = archived
                ? try await provider.archivedInteractiveThreadsPage(cursor: cursor, limit: 100)
                : try await provider.interactiveThreadsPage(cursor: cursor, limit: 100)
            threads += page.threads
            cursor = page.nextCursor
            guard cursor != nil else { break }
        }
        var seen = Set<String>()
        return threads.filter { seen.insert($0.id).inserted }
    }

    func followSessionListsIfDue(now: Date = Date()) async {
        guard !isVisualFixture, sessionListFollowIsReady, sessionListFollowSchedule.begin(at: now) else { return }
        isFollowingSessionLists = true
        defer {
            sessionListFollowSchedule.end()
            isFollowingSessionLists = false
        }
        await followSessionLists(now: now)
    }

    func followSessionListsNow(now: Date = Date()) async {
        guard !isVisualFixture, sessionListFollowIsReady,
              sessionListFollowSchedule.begin(at: now, asked: true) else { return }
        isFollowingSessionLists = true
        defer {
            sessionListFollowSchedule.end()
            isFollowingSessionLists = false
        }
        await followSessionLists(now: now)
    }

    func followSessionLists(now: Date = Date()) async {
        guard !isVisualFixture else { return }
        let claudeConnection = connections.defaultImportChoice(for: .claudeCode)?.connection
        let root = claudeDesktopSessionsRoot
        let config = ClaudeSubagentTranscriptReader.configDirectory(connection: claudeConnection)
        var entries = await Task.detached(priority: .utility) {
            ClaudeDesktopSessionCatalog.followedConversations(root: root, configDirectory: config)
        }.value
        if runtimeSelections.selectedURL(for: .codex) != nil {
            do {
                entries += try await codexFollowedThreads()
            } catch {
            }
        }
        guard !Task.isCancelled, let indexed = try? await store.indexedProviderSessions() else { return }
        let keptListed = sessionListFollowKeptListed()
        let attached = handlesBySessionID.dictionary.values.map {
            SessionListFollow.IndexedSession(harness: $0.harness, providerSessionID: $0.providerSessionID)
        }
        let imported = ImportedTaskIndex(store.sessions)
        let plan = SessionListFollow.plan(entries, state: SessionListFollow.State(
            tasks: store.sessions, indexed: indexed.union(attached),
            task: { imported.task(for: $0, connection: $0.harness == .claudeCode ? claudeConnection : nil) },
            isBusy: { [unowned self] in self.sessionListFollowKeepsListed($0) },
            keptListed: keptListed, skipsFolder: sessionListFollowSkipsFolder, now: now))
        guard !plan.isEmpty else {
            sessionListFollowForget(keptListed.subtracting(store.sessions.map(\.id)))
            return
        }
        for (id, folder) in plan.folders.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            if let task = store.sessions.first(where: { $0.id == id }) { await moveClaudeTask(task, to: folder) }
        }
        for (id, date) in plan.activity.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            _ = try? await store.moveLastActivity(id: id, forwardTo: date)
        }
        for (id, title) in plan.titles.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            guard let task = store.session(id), task.titleOrigin == .provider, !isChainedAcrossHarnesses(task) else { continue }
            try? await store.renameSession(id: id, title: title, titleOrigin: .provider, updatesRecency: false)
        }
        for (id, sourceActivity) in plan.archives.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            await archiveFollowingSource(id, sourceActivity: sourceActivity)
        }
        sessionListFollowForget(plan.keptListedReleased.union(keptListed.subtracting(store.sessions.map(\.id))))
        let imports = plan.imports.filter { runtimeSelections.selectedURL(for: $0.harness) != nil }
        guard !imports.isEmpty else { return }
        let listed = OtherAppConversations(claude: imports.filter { $0.harness == .claudeCode },
                                           codex: imports.filter { $0.harness == .codex })
        let resolved = await Task.detached(priority: .utility) { listed.resolvingWorktreeOrigins() }.value
        _ = await importConversations(resolved.all, claudeConnection: claudeConnection)
    }

    private func codexFollowedThreads() async throws -> [SessionListFollow.Entry] {
        let provider = try await codexHistoryProvider(connection: nil)
        let open = try await codexInteractiveThreads(provider, archived: false)
        let archived = (try? await codexInteractiveThreads(provider, archived: true)) ?? []
        let openIDs = Set(open.map(\.id))
        func entry(_ thread: CodexThreadSummary, archived: Bool) -> SessionListFollow.Entry {
            SessionListFollow.Entry(conversation: ImportableConversation(codex: thread), isArchived: archived,
                                    sourceTitle: thread.title != thread.preview ? thread.title : nil)
        }
        return open.map { entry($0, archived: false) }
            + archived.filter { !openIDs.contains($0.id) }.map { entry($0, archived: true) }
    }

    func sessionListFollowKeepsListed(_ task: SessionRecord) -> Bool {
        let id = task.id
        return task.status == .running || task.status == .waitingForApproval
            || handlesBySessionID[id] != nil || adaptersBySessionID[id] != nil
            || runningShellCommandBySessionID[id] != nil
            || composerDrafts.tasks.existingDraft(for: id).map { !$0.snapshot.isEmpty } == true
            || !followUps.queue(for: id).isEmpty
            || store.selectedSessionID == id
            || splitWindows.stores.contains { $0.focusedSessionID == id || $0.groupedSessionIDs.contains(id) }
            || isHeld(task, by: TaskBlocker.holdingOffActions) || unarchivingSessionIDs.contains(id)
    }

    private func archiveFollowingSource(_ id: UUID, sourceActivity: Date) async {
        guard let task = store.sessions.first(where: { $0.id == id }), !task.isPinned,
              task.updatedAt <= sourceActivity, !sessionListFollowKept(id),
              !sessionListFollowKeepsListed(task) else { return }
        await removeSessionState(for: task, removal: .archive(providerArchived: true))
    }

    private static let sessionListFollowKeptListedKey = "Yardlet.sessionListFollow.keptListed"

    func sessionListFollowKeptListed() -> Set<UUID> {
        Set((preferences.stringArray(forKey: Self.sessionListFollowKeptListedKey) ?? []).compactMap(UUID.init(uuidString:)))
    }

    private func sessionListFollowKept(_ id: UUID) -> Bool { sessionListFollowKeptListed().contains(id) }

    private func keepListedWhileSourceArchives(_ id: UUID) {
        var kept = sessionListFollowKeptListed()
        guard kept.insert(id).inserted else { return }
        preferences.set(kept.map(\.uuidString).sorted(), forKey: Self.sessionListFollowKeptListedKey)
    }

    private func sessionListFollowForget(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let kept = sessionListFollowKeptListed().subtracting(ids)
        if kept.isEmpty {
            preferences.removeObject(forKey: Self.sessionListFollowKeptListedKey)
        } else {
            preferences.set(kept.map(\.uuidString).sorted(), forKey: Self.sessionListFollowKeptListedKey)
        }
    }

    func isHeldElsewhere(_ session: SessionRecord) -> Bool {
        guard !isVisualFixture, session.harness == .claudeCode, handlesBySessionID[session.id] == nil,
              let id = session.providerSessionID else { return false }
        let config = ClaudeSubagentTranscriptReader.configDirectory(connection: session.connection,
                                                                   workspaceURL: session.workspaceURL)
        return ClaudeConversationCatalog.runningSessionIDs(configDirectory: config).contains(id.lowercased())
    }

    private func endLeftoverHolding(_ session: SessionRecord) async {
        guard !isVisualFixture, session.harness == .claudeCode, let id = session.providerSessionID else { return }
        let config = ClaudeSubagentTranscriptReader.configDirectory(connection: session.connection,
                                                                   workspaceURL: session.workspaceURL)
        _ = await Task.detached(priority: .userInitiated) {
            ClaudeConversationCatalog.endYardletLeftovers(holding: id, configDirectory: config)
        }.value
    }

    func followDetachedConversation(for source: SessionRecord) async {
        guard !isVisualFixture,
              [.claudeCode, .codex, .antigravityCLI].contains(source.harness) else { return }
        var seen: DetachedConversationStamp?
        while !Task.isCancelled {
            guard let session = matchingSession(source), handlesBySessionID[session.id] == nil else { return }
            let stamp = await detachedConversationStamp(for: session)
            guard !Task.isCancelled, handlesBySessionID[session.id] == nil else { return }
            if let stamp, let previous = seen, stamp != previous {
                switch session.harness {
                case .claudeCode: await refreshNativeClaudeConversation(for: session, afterChange: true)
                case .antigravityCLI: await refreshNativeAntigravityConversation(for: session, afterChange: true)
                default:
                    await readDetachedCodexThread(for: session, afterChange: true)
                    await readCodexRolloutTokenUsage(for: session)
                }
            }
            if stamp != nil { seen = stamp }
            do { try await Task.sleep(for: detachedFollowInterval) } catch { return }
        }
    }

    private func detachedConversationStamp(for session: SessionRecord) async -> DetachedConversationStamp? {
        let locate: @Sendable () -> URL?
        switch session.harness {
        case .claudeCode:
            guard let id = session.providerSessionID else { return nil }
            let workspace = session.workspaceURL
            let config = ClaudeSubagentTranscriptReader.configDirectory(connection: session.connection,
                                                                       workspaceURL: workspace)
            locate = { ClaudeConversationCatalog.transcriptURL(sessionID: id, workspace: workspace, configDirectory: config) }
        case .codex:
            guard let path = codexRolloutPathBySessionID[session.id] else { return nil }
            locate = { URL(filePath: path) }
        case .antigravityCLI:
            guard let id = session.providerSessionID else { return nil }
            let store = antigravityConversationStore
            locate = { store.transcriptURL(conversationID: id) }
        default:
            return nil
        }
        return await Task.detached(priority: .utility) { locate().flatMap(DetachedConversationStamp.init(file:)) }.value
    }

    private func rememberCodexHistorySelection(
        _ selection: CodexHistorySearchSelection?,
        threadID: String,
        for sessionID: UUID
    ) async {
        guard let selection else {
            codexHistorySelectionBySessionID.removeValue(forKey: sessionID)
            codexHistorySelectionRepository.remove(for: sessionID)
            return
        }
        let resolved = await resolveCodexHistorySelection(selection, threadID: threadID, sessionID: sessionID)
        guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
        codexHistorySelectionBySessionID[sessionID] = resolved
        codexHistorySelectionRepository.save(resolved, for: sessionID)
    }

    private func resolveCodexHistorySelection(
        _ selection: CodexHistorySearchSelection,
        threadID: String,
        sessionID: UUID
    ) async -> CodexHistorySearchSelection {
        guard !selection.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let session = store.sessions.first(where: { $0.id == sessionID }) else { return selection }
        let adapter: any HarnessAdapter
        if let attached = adaptersBySessionID[sessionID] {
            adapter = attached
        } else {
            adapter = await registryAdapter(for: session)
        }
        guard let provider = adapter as? any CodexCapabilityProviding else {
            return selection
        }

        do {
            let page = try await provider.searchOccurrences(
                threadID: threadID,
                searchTerm: selection.query,
                cursor: nil,
                limit: 30
            )
            guard let occurrence = page.occurrences.first else { return selection }
            return CodexHistorySearchSelection(
                query: selection.query,
                snippet: occurrence.snippet,
                threadID: threadID,
                turnID: occurrence.turnID,
                itemID: occurrence.itemID,
                turnCursor: occurrence.turnCursor,
                snippetMatchRange: occurrence.snippetMatchRange
            )
        } catch {
            return selection
        }
    }

    func readClaudeSubtask(activityID: String, from sourceSession: SessionRecord) async throws -> HarnessSubtaskTranscript {
        let (session, activity) = try claudeSubtask(activityID: activityID, sourceSession: sourceSession)
        guard let parentID = session.providerSessionID, let reference = activity.subtask else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("The child conversation could not be read."))
        }
        let reader = ClaudeSubagentTranscriptReader(configDirectory:
            ClaudeSubagentTranscriptReader.configDirectory(connection: session.connection, workspaceURL: session.workspaceURL))
        let snapshot = try await Task.detached(priority: .utility) {
            try reader.read(parentSessionID: parentID, reference: reference)
        }.value
        _ = try claudeSubtask(activityID: activityID, sourceSession: session)
        return snapshot
    }

    func stopClaudeSubtask(activityID: String, from sourceSession: SessionRecord) async throws {
        let (session, _) = try claudeSubtask(activityID: activityID, sourceSession: sourceSession)
        guard let handle = handlesBySessionID[session.id],
              let controller = adaptersBySessionID[session.id] as? any HarnessSubtaskControlling else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Task control is unavailable."))
        }
        try await controller.stopSubtask(activityID: activityID, in: handle)
    }

    func backgroundClaudeSubtask(activityID: String, from sourceSession: SessionRecord) async throws {
        let (session, _) = try claudeSubtask(activityID: activityID, sourceSession: sourceSession)
        guard let handle = handlesBySessionID[session.id],
              let controller = adaptersBySessionID[session.id] as? any HarnessSubtaskControlling else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Task control is unavailable."))
        }
        try await controller.backgroundSubtask(activityID: activityID, in: handle)
    }

    private func claudeSubtask(activityID: String, sourceSession: SessionRecord) throws -> (SessionRecord, HarnessActivity) {
        guard sourceSession.harness == .claudeCode,
              sourceSession.connection == nil || sourceSession.connection?.harness == .claudeCode,
              let session = store.sessions.first(where: { $0.id == sourceSession.id }),
              session.harness == sourceSession.harness,
              session.providerSessionID == sourceSession.providerSessionID,
              session.environmentScope == sourceSession.environmentScope,
              session.connection == sourceSession.connection,
              session.workspaceURL == sourceSession.workspaceURL,
              let activity = transcriptBySessionID[session.id]?.compactMap({ entry -> HarnessActivity? in
                  if case let .activity(activity, _) = entry.content, activity.id == activityID { return activity }
                  return nil
              }).last, activity.subtask != nil else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This task is no longer available."))
        }
        return (session, activity)
    }

    @discardableResult
    func openCodexSubagent(threadID: String, from sourceSession: SessionRecord, askedIn windowID: UUID? = nil) async -> UUID? {
        guard sourceSession.harness == .codex,
              !threadID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let sourceSession = matchingSession(sourceSession) else { return nil }
        let asked = splitWindows.place(in: windowID)
        if let existingID = TaskLineage.task(continuing: threadID, harness: .codex, among: store.sessions,
                                             environmentScope: sourceSession.environmentScope,
                                             connection: sourceSession.connection),
           let existing = store.sessions.first(where: { $0.id == existingID }) {
            select(existing.id, askedIn: asked)
            if existing.parentTaskID == nil, existing.id != sourceSession.id {
                _ = try? await store.linkParents([existing.id: sourceSession.id])
            }
            return existing.id
        }

        if isVisualFixture {
            do {
                let child = try await store.createSession(
                    harness: .codex,
                    workspaceURL: sourceSession.workspaceURL,
                    runtimeExecutableURL: sourceSession.runtimeExecutableURL,
                    title: L10n.format("Subagent %@", String(threadID.prefix(12))),
                    titleOrigin: .automatic,
                    providerSessionID: threadID,
                    environmentScope: sourceSession.environmentScope, selectsSession: false,
                    connection: sourceSession.connection,
                    projectID: sourceSession.projectID, additionalRoots: sourceSession.additionalRoots,
                    isMovedToChats: sourceSession.isMovedToChats, parentTaskID: sourceSession.id
                )
                select(child.id, askedIn: asked)
                guard matchingSession(sourceSession) != nil else {
                    try? await discardSession(id: child.id)
                    return nil
                }
                let parentThreadID = codexPresentationBySessionID[sourceSession.id]?.thread?.id
                    ?? sourceSession.providerSessionID
                let childThread = CodexThreadState(
                    id: threadID,
                    sessionID: nil,
                    name: child.title,
                    preview: "",
                    workspacePath: sourceSession.workspaceURL.path(percentEncoded: false),
                    cliVersion: nil,
                    modelProvider: nil,
                    parentThreadID: parentThreadID,
                    forkedFromID: nil,
                    status: .notLoaded,
                    canAcceptDirectInput: nil,
                    createdAt: child.createdAt,
                    updatedAt: child.updatedAt,
                    turns: [],
                    turnsNextCursor: nil,
                    turnsBackwardsCursor: nil,
                    itemsBackwardsCursor: nil,
                    raw: .object([
                        "id": .string(threadID),
                        "parentThreadId": parentThreadID.map(JSONValue.string) ?? .null,
                        "source": .string("visual-fixture-child-navigation")
                    ])
                )
                codexPresentations[child.id] = CodexTaskState(
                    thread: childThread,
                    approvalsByID: [:],
                    serverRequestsByID: [:],
                    lastAppliedSequence: nil
                )
                return child.id
            } catch {
                updateCodexActionError(error, for: sourceSession.id)
            }
            return nil
        }
        do {
            let child = try await store.createSession(
                harness: .codex,
                workspaceURL: sourceSession.workspaceURL,
                runtimeExecutableURL: sourceSession.runtimeExecutableURL,
                title: L10n.format("Subagent %@", String(threadID.prefix(12))),
                titleOrigin: .automatic,
                providerSessionID: threadID,
                environmentScope: sourceSession.environmentScope, selectsSession: false,
                connection: sourceSession.connection,
                projectID: sourceSession.projectID, additionalRoots: sourceSession.additionalRoots,
                isMovedToChats: sourceSession.isMovedToChats, parentTaskID: sourceSession.id
            )
            select(child.id, askedIn: asked)
            do {
                guard matchingSession(sourceSession) != nil else {
                    try? await discardSession(id: child.id)
                    return nil
                }
                try await attach(child, resumesExistingSession: true)
                guard matchingSession(sourceSession) != nil else {
                    await removeSessionState(for: child, removal: .discard)
                    return nil
                }
                return child.id
            } catch {
                try? await discardSession(id: child.id)
                throw error
            }
        } catch {
            updateCodexActionError(error, for: sourceSession.id)
            return nil
        }
    }

    func reviewCodexWorkingTree(_ session: SessionRecord) async {
        await startCodexReview(.uncommittedChanges, in: session)
    }

    func startCodexReview(_ target: CodexReviewTarget, in source: SessionRecord, submittedDraft: TaskDraftSnapshot? = nil) async {
        if let refused = harnessSwitchHoldsChanges(source) {
            composerDrafts.tasks.draft(for: source.id).notice = refused
            return
        }
        guard let session = matchingSession(source), session.status != .running, session.status != .waitingForApproval,
              !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse), followUps.queue(for: session.id).isEmpty,
              composerDrafts.tasks.draft(for: session.id).editState == nil,
              beginConversationChange(of: session.id) else {
            composerDrafts.tasks.existingDraft(for: source.id)?.notice = L10n.string(
                "Use this command with an empty composer while the chat is idle.")
            return
        }
        defer { endConversationChange(of: session.id) }
        do {
            guard try await startLookingStarted(session, { try await $0.startReview(target, in: $1) }) else { return }
            guard matchingSession(session, allowingInitialAttachment: true) != nil else { return }
            if let submittedDraft, composerDrafts.tasks.draft(for: session.id).snapshot == submittedDraft {
                composerDrafts.tasks.draft(for: session.id).clear()
            }
            var state = codexCapabilitiesBySessionID[session.id] ?? .empty
            state.actionMessage = L10n.string("Working tree review started")
            codexCapabilitiesBySessionID[session.id] = state
        } catch {
            if matchingSession(session, allowingInitialAttachment: true) != nil {
                composerDrafts.tasks.draft(for: session.id).notice = error.localizedDescription
            }
            updateCodexActionError(error, for: session.id)
        }
    }

    func loadProviderCapabilities(for session: SessionRecord) async {
        guard session.harness != .codex,
              store.sessions.contains(where: { $0.id == session.id }) else { return }
        guard supportsLiveProviderControls(session.harness) else {
            providerCapabilitiesBySessionID[session.id] = keepingNegotiatedImageInput(
                unsupportedProviderState(for: session.harness),
                for: session.id
            )
            return
        }
        var state = providerCapabilitiesBySessionID[session.id] ?? .empty
        state.isLoading = true
        state.errors = []
        providerCapabilitiesBySessionID[session.id] = state
        do {
            let (adapter, provider, handle) = try await providerCapabilityProvider(for: session)
            var options: [String: String]
            repeat {
                options = sessionWithCurrentOptions(session).providerOptions
                state = try await provider.providerCapabilities(for: handle)
            } while options != sessionWithCurrentOptions(session).providerOptions
            if session.harness == .antigravityCLI {
                await rememberAdvertisedModels(from: adapter, for: session)
                if let modes = state.selectors.first(where: { $0.id == AntigravityPermissionMode.optionID })?.choices {
                    modelCatalogs.recordAntigravityModes(modes)
                }
            }
        } catch HarnessAdapterError.capabilityUnavailable {
            state = unsupportedProviderState(for: session.harness)
        } catch {
            state = providerCapabilitiesBySessionID[session.id] ?? .empty
            state.errors = [error.localizedDescription]
        }
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        state.isLoading = false
        providerCapabilitiesBySessionID[session.id] = keepingNegotiatedImageInput(
            state,
            for: session.id
        )
    }

    func loadHarnessSwitches(for session: SessionRecord) async {
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        let adapter = await registryAdapter(for: session)
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        var state = harnessSwitchesBySessionID[session.id] ?? HarnessSwitchState()
        state.reach = harnessSwitchReach(for: session)
        guard let switching = adapter as? any HarnessAccountPluginSwitching, switching.switchesAccountPlugins else {
            harnessSwitchesBySessionID[session.id] = state
            return
        }
        state.isLoading = true
        state.errors = []
        harnessSwitchesBySessionID[session.id] = state
        let known = state.accountPlugins
        var plugins: [HarnessAccountPlugin]?
        var errors: [String] = []
        do {
            plugins = try await switching.accountPlugins()
        } catch {
            errors = [L10n.format("Plugins unavailable: %@", error.localizedDescription)]
        }
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        state = harnessSwitchesBySessionID[session.id] ?? HarnessSwitchState()
        if let plugins, state.accountPlugins == known { state.accountPlugins = plugins }
        if !errors.isEmpty { state.errors = errors }
        state.isLoading = false
        harnessSwitchesBySessionID[session.id] = state
    }

    func setHarnessSwitch(_ target: HarnessSettingsSwitch, enabled: Bool, for session: SessionRecord) async {
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        do {
            switch target {
            case let .codexSkill(path):
                let (adapter, provider, _) = try await codexProvider(for: session)
                guard let switching = adapter as? any HarnessSkillSwitching else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("This harness cannot turn skills on or off"))
                }
                try await switching.setSkill(at: path, enabled: enabled)
                let skills = try await provider.skills(in: session.workspaceURL)
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
                codexCapabilitiesBySessionID[session.id, default: .empty].skills = skills
            case let .accountPlugin(id):
                guard let switching = await registryAdapter(for: session) as? any HarnessAccountPluginSwitching,
                      switching.switchesAccountPlugins else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("This harness cannot turn plugins on or off"))
                }
                try await switching.setAccountPlugin(id, enabled: enabled)
                let plugins = try await switching.accountPlugins()
                guard store.sessions.contains(where: { $0.id == session.id }) else { return }
                harnessSwitchesBySessionID[session.id, default: HarnessSwitchState()].accountPlugins = plugins
            }
            harnessSwitchesBySessionID[session.id, default: HarnessSwitchState()].errors = []
        } catch {
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            let message = enabled
                ? L10n.format("Couldn't turn on %@: %@", harnessSwitchName(target, in: session), error.localizedDescription)
                : L10n.format("Couldn't turn off %@: %@", harnessSwitchName(target, in: session), error.localizedDescription)
            harnessSwitchesBySessionID[session.id, default: HarnessSwitchState()].errors = [message]
        }
    }

    private func harnessSwitchName(_ target: HarnessSettingsSwitch, in session: SessionRecord) -> String {
        switch target {
        case let .codexSkill(path):
            codexCapabilitiesBySessionID[session.id]?.skills.first { $0.path == path }?.displayName ?? path
        case let .accountPlugin(id):
            harnessSwitchesBySessionID[session.id]?.accountPlugins?.first { $0.id == id }?.name ?? id
        }
    }

    private func harnessSwitchReach(for session: SessionRecord) -> HarnessSwitchReach {
        guard !isVisualFixture else { return .account }
        let saved = connections.connections(for: session.harness).compactMap { $0.homePath.map { URL(filePath: $0) } }
        switch session.harness {
        case .claudeCode:
            let folder = ClaudeSubagentTranscriptReader.configDirectory(connection: session.connection,
                                                                       workspaceURL: session.workspaceURL)
            return .of(folder: folder, among: [connections.claudeDefaultHome] + saved, fileName: "settings.json")
        case .codex:
            let folder = session.environmentScope == .yardlet
                ? codexEnvironmentManager?.paths.runtimeHomeURL
                : session.connection?.homePath.map { URL(filePath: $0) } ?? connections.codexDefaultHome
            guard let folder else { return .account }
            return .of(folder: folder, among: [connections.codexDefaultHome] + saved, fileName: "config.toml")
        default:
            return .account
        }
    }

    func readHomeComposerCommands(
        workspaceURL: URL, runtimeURL: URL, connection: ProviderConnection?
    ) async throws -> [ProviderComposerCommand] {
        try connection?.validate(for: .claudeCode)
        if let home = connection?.homePath {
            var directory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: home, isDirectory: &directory), directory.boolValue else {
                throw ProviderConnectionError.invalidBinding
            }
        }
        let adapter = await registry.adapter(
            for: .claudeCode, executableURL: runtimeURL, environmentScope: .native, connection: connection
        )
        _ = try await adapter.probeRuntime()
        return try await ComposerCommandReader.read(using: adapter, workspaceURL: workspaceURL)
    }

    func refreshConversationStatus(for session: SessionRecord) async {
        guard store.sessions.contains(where: { $0.id == session.id }) else { return }
        await prepareComposerModel(for: session)
        await refreshNativeClaudeConversation(for: session)
        await refreshNativeAntigravityConversation(for: session)
        await replayACPConversation(for: session)
        await refreshProviderTitle(for: session)
        guard !Task.isCancelled, store.sessions.contains(where: { $0.id == session.id }) else { return }
        if session.harness == .codex {
            guard let handle = handlesBySessionID[session.id] else {
                await readDetachedCodexThread(for: session)
                await readCodexRolloutTokenUsage(for: session)
                return
            }
            guard let provider = adaptersBySessionID[session.id] as? any CodexCapabilityProviding else { return }
            let catalog = try? await provider.modelCatalog(for: handle)
            guard !Task.isCancelled, handlesBySessionID[session.id] == handle,
                  store.sessions.contains(where: { $0.id == session.id }) else { return }
            if let catalog {
                codexCapabilitiesBySessionID[session.id, default: .empty].modelCatalog = catalog
                modelCatalogs.recordCodex(catalog, for: session)
            }
            let skills = try? await provider.skills(in: session.workspaceURL)
            guard !Task.isCancelled, handlesBySessionID[session.id] == handle,
                  store.sessions.contains(where: { $0.id == session.id }),
                  catalog != nil || skills != nil else { return }
            if let skills { codexCapabilitiesBySessionID[session.id, default: .empty].skills = skills }
            await refreshMCPServers(for: session)
            return
        }
        await refreshPersistedGrokSessionMetadata(for: session)
        guard isAttached(session.id),
              supportsLiveProviderControls(session.harness) else { return }
        await loadProviderCapabilities(for: session)
    }

    func refreshMCPServers(for session: SessionRecord) async {
        guard let handle = handlesBySessionID[session.id],
              let reader = adaptersBySessionID[session.id] as? any HarnessMCPServerStatusReading,
              let servers = try? await reader.mcpServers(for: handle),
              handlesBySessionID[session.id] == handle,
              store.sessions.contains(where: { $0.id == session.id }) else { return }
        if session.harness == .codex {
            codexCapabilitiesBySessionID[session.id, default: .empty].mcpServers = servers
        } else if providerCapabilitiesBySessionID[session.id] != nil {
            providerCapabilitiesBySessionID[session.id]?.mcpServers = servers
        }
    }

    func refreshVisibleProviderTitles() async {
        guard !isRestoringIndex else { return }
        for session in store.sessions where isSessionVisible(session.id) {
            guard !Task.isCancelled else { return }
            await refreshProviderTitle(for: session)
        }
    }

    @discardableResult
    func setProviderOption(_ id: String, value: String, for session: SessionRecord) async -> Bool {
        if session.harness == .claudeCode, id == ClaudeLaunchOption.contextLimit {
            await continuations.chooseContextLimit(value, for: session)
            return true
        }
        return await followUps.changeSettings(of: session.id) { await applyProviderOption(id, value: value, for: session) }
    }

    private func applyProviderOption(_ id: String, value: String, for session: SessionRecord) async -> Bool {
        if session.harness == .claudeCode, !isAttached(session.id),
           id == ClaudeLaunchOption.model || id == ClaudeLaunchOption.effort {
            await chooseClaudeModelBeforeAttach(id, value: value, for: session)
            guard await isAttachedOnceStarted(session.id) else { return true }
        }
        do {
            let (_, provider, handle) = try await providerCapabilityProvider(for: session)
            let nextState = try await provider.setProviderOption(
                id: id, value: value, in: handle
            )
            guard store.sessions.contains(where: { $0.id == session.id }) else { return false }
            let applied = nextState.selectors.first(where: { $0.id == id })?.currentValue ?? value
            try await store.updateProviderOption(id: session.id, optionID: id, value: applied)
            let effortID: String? = switch session.harness {
            case .claudeCode: ClaudeLaunchOption.effort
            case .antigravityCLI: StructuredHeadlessOptionID.reasoningEffort
            default: nil
            }
            if let effortID, id == ClaudeLaunchOption.model,
               let kept = store.sessions.first(where: { $0.id == session.id })?.providerOptions[effortID],
               kept != "default",
               nextState.selectors.first(where: { $0.id == effortID })?.choices
                   .contains(where: { $0.value == kept }) != true {
                try await store.updateProviderOption(id: session.id, optionID: effortID, value: "default")
            }
            if session.harness == .antigravityCLI, id == StructuredHeadlessOptionID.model,
               let effort = nextState.selectors.first(where: { $0.id == StructuredHeadlessOptionID.reasoningEffort })?.currentValue,
               effort != "default",
               store.sessions.first(where: { $0.id == session.id })?.providerOptions[StructuredHeadlessOptionID.reasoningEffort] != effort {
                try await store.updateProviderOption(id: session.id, optionID: StructuredHeadlessOptionID.reasoningEffort, value: effort)
            }
            guard store.sessions.contains(where: { $0.id == session.id }) else { return false }
            providerCapabilitiesBySessionID[session.id] = keepingNegotiatedImageInput(
                nextState,
                for: session.id
            )
            if id == ClaudeLaunchOption.model, modelRestoreErrors.removeValue(forKey: session.id) != nil {
                errorBySessionID.removeValue(forKey: session.id)
            }
        } catch {
            updateProviderActionError(error, for: session.id)
            return false
        }
        return true
    }

    func proceedWithPlan(_ requestID: String, mode: String, in session: SessionRecord) async {
        guard await setProviderOption(ClaudeLaunchOption.permissionMode, value: mode, for: session) else { return }
        await respond(to: requestID, decision: .allow, in: session)
    }

    func composerProviderCapabilities(for session: SessionRecord) -> ProviderCapabilityState? {
        var state = composerCapabilities(for: session)
        if session.harness == .claudeCode, !store.isTemporary(session.id) {
            state?.offersContextLimit = true
            state?.defaultContextLimit = claudeDefaultContextLimit
        }
        if continuations.contextLimitRestarts[session.id] != nil { state?.contextLimitAppliesLater = true }
        return state
    }

    func followClaudeContextLimit() {
        guard claudeContextLimitObserver == nil else { return }
        nonisolated(unsafe) let watched = preferences
        claudeContextLimitObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: watched, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                let limit = ClaudeContextLimitPreference.tokens(in: watched)
                guard let self, limit != self.claudeDefaultContextLimit else { return }
                self.claudeDefaultContextLimit = limit
            }
        }
        claudeDefaultContextLimit = ClaudeContextLimitPreference.tokens(in: watched)
    }

    private func composerCapabilities(for session: SessionRecord) -> ProviderCapabilityState? {
        let live = providerCapabilitiesBySessionID[session.id]
        if session.harness == .antigravityCLI {
            guard !isAttached(session.id),
                  live?.selectors.contains(where: { $0.id == StructuredHeadlessOptionID.model }) != true else { return live }
            var state = live ?? .empty
            var catalog = modelCatalogs.antigravity
            let choice = TaskSuggestionStartOptions.modelChoice(from: session.providerOptions, harness: .antigravityCLI)
            if !catalog.isEmpty, let saved = choice?.model, saved != "default", !catalog.contains(where: { $0.value == saved }) {
                let effort = choice?.effort.flatMap { $0 == "default" ? nil : $0 }
                catalog.append(HarnessModelOption(value: saved, name: saved, effortLevels: effort.map { [$0] } ?? []))
            }
            let selectors = catalog.isEmpty ? AntigravityDetachedSelectors.model(options: session.providerOptions)
                : NewTaskModelProjection.antigravitySelectors(choice: choice, catalog: catalog)
            state.selectors = selectors + state.selectors
            state.offersModelsBeforeAttach = !catalog.isEmpty
            return state
        }
        guard session.harness == .claudeCode,
              live?.selectors.contains(where: { $0.id == ClaudeLaunchOption.model }) != true else { return live }
        let catalog = modelCatalogs.claudeModels(for: session.connection)
        var state = live ?? .empty
        state.selectors = ClaudeComposerModelProjection.selectors(
            model: session.providerOptions[ClaudeLaunchOption.model],
            effort: session.providerOptions[ClaudeLaunchOption.effort],
            defaults: modelCatalogs.defaults(for: .claudeCode, connection: session.connection,
                                             workspaceURL: session.workspaceURL),
            catalog: catalog
        ) + state.selectors
        state.offersModelsBeforeAttach = !isAttached(session.id) && !catalog.isEmpty
        return state
    }

    func composerCodexCapabilities(for session: SessionRecord) -> CodexCapabilityState {
        var state = codexCapabilitiesBySessionID[session.id] ?? .empty
        guard session.harness == .codex else { return state }
        state.selectedRunLocation = CodexRunLocation.restored(from: session.providerOptions)
        state.permissionConfig = modelCatalogs.defaults(for: .codex, connection: session.connection,
                                                        scope: session.environmentScope, workspaceURL: nil)?
            .codexPermissions ?? CodexPermissionConfig()
        if !state.modes.contains(where: { $0.id == state.selectedModeID }),
           let saved = CodexCollaborationPreset.restored(from: session.providerOptions) {
            if state.modes.isEmpty { state.modes = [saved] }
            state.selectedModeID = saved.matching(state.modes)?.id
        }
        state.modelCatalog = CodexComposerModelProjection.catalog(
            live: state.modelCatalog,
            stored: CodexModelSelection.restored(from: session.providerOptions) ?? modelCatalogs.codexThreads[session.id],
            defaults: modelCatalogs.defaults(for: .codex, connection: session.connection,
                                             scope: session.environmentScope, workspaceURL: nil),
            cached: state.modelCatalog.models.isEmpty ? modelCatalogs.codexModels(for: session.connection)
                : modelCatalogs.codex[HarnessModelCatalogStore.scope(for: session.connection)] ?? []
        )
        return state
    }

    func prepareComposerModel(for session: SessionRecord) async {
        guard session.harness == .claudeCode || session.harness == .codex else { return }
        await modelCatalogs.refreshDefaults(for: session.harness, connection: session.connection,
            scope: session.environmentScope, workspaceURL: session.workspaceURL)
    }

    private func chooseClaudeModelBeforeAttach(_ id: String, value: String, for session: SessionRecord) async {
        guard let current = store.sessions.first(where: { $0.id == session.id }) else { return }
        let catalog = modelCatalogs.claudeModels(for: current.connection)
        let model = id == ClaudeLaunchOption.model ? value
            : current.providerOptions[ClaudeLaunchOption.model]
                ?? modelCatalogs.defaults(for: .claudeCode, connection: current.connection,
                                          workspaceURL: current.workspaceURL)?.model
                ?? ClaudeComposerModelProjection.defaultModel
        let kept = current.providerOptions[ClaudeLaunchOption.effort]
        guard let chosen = ClaudeComposerModelProjection.choosing(id, value: value, model: model, effort: kept,
                                                                  catalog: catalog) else { return }
        do {
            if id == ClaudeLaunchOption.model {
                try await store.updateProviderOption(id: current.id, optionID: ClaudeLaunchOption.model, value: chosen.model)
            }
            if let effort = chosen.effort, effort != kept {
                try await store.updateProviderOption(id: current.id, optionID: ClaudeLaunchOption.effort, value: effort)
            }
        } catch { updateProviderActionError(error, for: current.id) }
    }

    private func chooseCodexModelBeforeAttach(_ selection: CodexModelSelection, for session: SessionRecord) async {
        guard let current = store.sessions.first(where: { $0.id == session.id }),
              let model = modelCatalogs.codexModels(for: current.connection).first(where: { $0.model == selection.model }),
              selection.reasoningEffort.map({ model.supportedReasoningEfforts.contains($0) }) ?? true,
              let value = selection.storedValue else { return }
        do { try await store.updateProviderOption(id: current.id, optionID: CodexModelSelection.storageKey, value: value) }
        catch { updateCodexActionError(error, for: current.id) }
    }

    func prepareModelPicker(for session: SessionRecord, hasChoices: Bool) async {
        switch session.harness {
        case .codex, .claudeCode, .antigravityCLI: await refreshModelsIfStale(for: session)
        default:
            if !hasChoices { await loadProviderCapabilities(for: session) }
        }
    }

    func refreshModelsIfStale(for session: SessionRecord) async {
        await refreshModelsIfStale(harness: session.harness, runtimeURL: runtime(of: session),
                                   connection: session.connection, workspaceURL: session.workspaceURL,
                                   environmentScope: session.environmentScope)
    }

    func refreshModelsIfStale(harness: HarnessKind, runtimeURL: URL, connection: ProviderConnection?,
                              workspaceURL: URL?, environmentScope: SessionEnvironmentScope = .native) async {
        guard harness == .codex || harness == .claudeCode || harness == .antigravityCLI else { return }
        await modelCatalogs.refreshIfStale(for: harness, connection: connection) {
            await self.loadNewTaskModels(harness: harness, runtimeURL: runtimeURL, connection: connection,
                                         workspaceURL: workspaceURL, environmentScope: environmentScope)
        }
    }

    func loadNewTaskModels(harness: HarnessKind, runtimeURL: URL, connection: ProviderConnection?,
                           workspaceURL: URL?, environmentScope: SessionEnvironmentScope = .native) async {
        guard !isVisualFixture else { return }
        if let connection {
            await connections.inspectRegistrations(for: harness, runtimeSelections: runtimeSelections, useRecent: true)
            guard connections.duplicateOwners[connection.id] == nil, !connections.heldAccountReads.contains(connection.id) else {
                return modelCatalogs.noteNotAsked(for: harness, connection: connection)
            }
        }
        do { try connection?.validate(for: harness) } catch { return }
        switch harness {
        case .claudeCode:
            let adapter = await registry.adapter(for: .claudeCode, executableURL: runtimeURL,
                                                 environmentScope: .native, connection: connection)
            guard (try? await adapter.probeRuntime()) != nil,
                  let handle = try? await adapter.createSession(CreateHarnessSessionRequest(
                      localSessionID: UUID(), workspaceURL: workspaceURL ?? FileManager.default.homeDirectoryForCurrentUser,
                      initialPrompt: nil)) else { return }
            let models = await (adapter as? any HarnessModelCatalogReporting)?.advertisedModels(for: handle.localSessionID)
            await adapter.close(handle)
            if let models { modelCatalogs.recordClaude(models, for: connection) }
        case .codex:
            let key = HarnessRegistry.Key(harness: harness, executableURL: runtimeURL,
                                          environmentScope: environmentScope, connection: connection)
            do {
                if let models = try await registry.runningCodexModels(for: key) {
                    modelCatalogs.recordCodex(models, for: connection)
                    return
                }
            } catch { return }
            let executable = await registry.startedExecutable(for: harness, requested: runtimeURL)
            let transport = CodexProcessTransport(executableURL: executable,
                environmentManager: connection?.codexEnvironmentManager() ?? codexEnvironmentManager,
                environmentScope: environmentScope)
            if let models = try? await CodexModelList.read(using: transport) {
                modelCatalogs.recordCodex(models, for: connection)
            }
        case .antigravityCLI:
            let executable = await registry.startedExecutable(for: .antigravityCLI, requested: runtimeURL)
            let folder = workspaceURL ?? FileManager.default.homeDirectoryForCurrentUser
            guard case let .success(output) = await StructuredHeadlessAdapter.runCatalogCommand(
                      executable, ["models"], workspaceURL: folder, environment: ["AGY_CLI_DISABLE_AUTO_UPDATE": "true"]),
                  let models = AntigravityACPOptions.catalog(from: StructuredHeadlessAdapter.catalogChoices(in: output.stdout))
            else { return }
            modelCatalogs.recordAntigravity(models, for: connection)
        default:
            return
        }
    }

    private func rememberAdvertisedModels(from adapter: any HarnessAdapter, for session: SessionRecord) async {
        guard session.harness == .claudeCode || session.harness == .antigravityCLI,
              let reporting = adapter as? any HarnessModelCatalogReporting,
              let models = await reporting.advertisedModels(for: session.id) else { return }
        if session.harness == .antigravityCLI {
            modelCatalogs.recordAntigravity(models, for: session.connection)
        } else {
            modelCatalogs.recordClaude(models, for: session.connection)
        }
    }

    func modelRefusal(_ error: any Error, provider: any ProviderCapabilityProviding,
                      handle: HarnessSessionHandle) async -> String {
        let offered = (try? await provider.providerCapabilities(for: handle))?.selectors
            .first { $0.id == ClaudeLaunchOption.model }?.choices.map(\.value) ?? []
        guard !offered.isEmpty else { return error.localizedDescription }
        return L10n.format("%@ (it offers %@)", error.localizedDescription, offered.joined(separator: ", "))
    }

    func performProviderAction(_ id: String, for session: SessionRecord) async {
        do {
            let (_, provider, handle) = try await providerCapabilityProvider(for: session)
            let nextState = try await provider.performProviderAction(
                id: id, in: handle
            )
            guard store.sessions.contains(where: { $0.id == session.id }) else { return }
            providerCapabilitiesBySessionID[session.id] = keepingNegotiatedImageInput(
                nextState,
                for: session.id
            )
        } catch { updateProviderActionError(error, for: session.id) }
    }

    func shutdown() async {
        memorySaverState.runtimesOfReplacedCLIs.removeAll()
        followUps.stopForQuit()
        continuations.shutdown()
        scheduledTasks.stop()
        stopFollowingAccountMoves()
        interruptAgentRunsForQuit()
        for id in Array(approvalNotificationIDs.keys) { withdrawApprovalNotifications(for: id) }
        keepStreamedAnswers()
        await sessionTools.keptRunWriter.flushed()
        await endSideChatsForQuit()
        sessionJobReads.values.forEach { $0.cancel() }
        sessionJobReads.removeAll()
        routingEvaluationLoop?.cancel()
        sessionTools.admissionLoop?.cancel()
        sessionTools.cancelTurnEndWatchers()
        sessionTools.activePersonTurnSessionIDs.removeAll()
        resourceMonitor.stop()
        pullRequests.stop()
        pullRequestDetails.stop()
        composerDrafts.persistNow()
        taskWorkspaces.persistNow()
        splitWindows.persistNow()
        await StateFileWriter.shared.flushed()
        await simulators.stopForQuit()
        await agentTools?.stopBotsForQuit()
        taskWorkspaces.persistNow()
        let attachments = handlesBySessionID.dictionary.compactMap { localSessionID, handle in
            adaptersBySessionID[localSessionID].map { ($0, handle) }
        }
        let codexStates = codexPresentations.dictionary
        for (id, state) in codexStates {
            if let waiting = codexItemSaveTasks.removeValue(forKey: id) {
                waiting.cancel()
                persistCodexTimelineItems(state, for: id)
            }
        }
        codexItemSaveTasks.values.forEach { $0.cancel() }
        codexItemSaveTasks.removeAll()
        await codexTimelineItemRepository.flushed()
        codexSnapshotCheckpointTasks.values.forEach { $0.cancel() }
        codexSnapshotCheckpointTasks.removeAll()
        modelRestoreErrors.removeAll()
        eventTasksBySessionID.values.forEach { $0.cancel() }
        publishWaitingTranscripts()
        codexPresentationTasks.values.forEach { $0.cancel() }
        followUpDrainTasks.values.forEach { $0.cancel() }
        for sessionID in Set(runningShellCommandBySessionID.keys).union(pendingShellDeliveries.keys) {
            discardShellCommands(for: sessionID)
        }
        taskShells.closeAll()
        sessionTitleResolutionTasks.values.forEach { $0.cancel() }
        eventTasksBySessionID.removeAll()
        codexPresentationTasks.removeAll()
        followUpDrainTasks.removeAll()
        pendingStopAndSendItemBySessionID.removeAll()
        sessionTitleResolutionTasks.removeAll()
        sessionTitleRefreshes.removeAll()
        codexTurnPageLoads.removeAll()
        codexItemPageLoads.removeAll()
        handlesBySessionID.removeAll()
        adaptersBySessionID.removeAll()
        codexPresentations.removeAll()
        codexHistorySelectionBySessionID.removeAll()
        let savedStates = codexStates.filter { $0.value.thread != nil && savesCodexTranscript(of: $0.key) }.map { id, state in
            (id: id, state: state, ranges: codexRanges(beside: state, of: id), said: transcriptBySessionID[id] ?? [])
        }
        let codexSnapshots = await Task.detached(priority: .userInitiated) {
            Dictionary(uniqueKeysWithValues: savedStates.map { saved in
                (saved.id, ChainedConversation.snapshot(codex: CodexTranscriptSnapshotProjection.entries(from: saved.state),
                                                        keeping: saved.said, codexRanges: saved.ranges))
            })
        }.value
        for (id, entries) in codexSnapshots {
            if entries.isEmpty { transcriptSnapshots.remove(for: id) } else { transcriptSnapshots.saveSoon(entries, for: id) }
        }
        await transcriptSnapshots.flushed()
        await codexPendingRequestRepository.flushed()

        for (adapter, handle) in attachments {
            await adapter.close(handle)
        }
        await registry.invalidateAll()
        await conversationArchive.close(within: ConversationArchiveCoordinator.shutdownLimit)
    }

    @discardableResult
    func switchAccount(to connection: ProviderConnection, for session: SessionRecord) async -> String? {
        guard let current = store.sessions.first(where: { $0.id == session.id }),
              !isHeld(current, by: TaskBlocker.holdingOffRuntimeUse),
              current.connection == session.connection, current.providerSessionID == session.providerSessionID,
              current.status != .running, current.status != .waitingForApproval,
              TaskAccountSwitch.binding(for: connection) != current.connection,
              TaskAccountSwitch.allows(connection, for: current, defaultHome: connections.codexDefaultHome,
                                       environment: connections.defaultLoginEnvironment) else { return nil }
        do {
            try await changeAccount(of: current, to: connection, .chosen)
            return nil
        } catch {
            errorBySessionID[current.id] = error.localizedDescription
            return error.localizedDescription
        }
    }

    func changeAccount(of task: SessionRecord, to connection: ProviderConnection, _ change: AccountChange) async throws {
        var held = false
        defer { if held { endAccountSwitch(of: task.id) } }
        func hold() throws {
            guard beginAccountSwitch(of: task.id, to: connection) else { throw ProviderConnectionError.invalidBinding }
            held = true
        }
        if task.harness == .codex {
            guard change != .automatic, !store.isTemporary(task.id), !isHeld(task, by: [.edit, .conversationChange, .runtimeStarting]),
                  TaskAccountSwitch.isDefault(connection) || connections.connections.contains(connection),
                  TaskAccountSwitch.allows(connection, for: task, defaultHome: connections.codexDefaultHome,
                                           environment: connections.defaultLoginEnvironment)
            else { throw ProviderConnectionError.invalidBinding }
        }
        guard connections.duplicateOwners[connection.id] == nil else { throw ProviderConnectionError.invalidBinding }
        if change == .chosen { try hold() }
        if change == .automatic || change == .chosen { _ = try await taskReadyToResume(task, under: connection) }
        guard let current = store.sessions.first(where: { $0.id == task.id }), current.connection == task.connection,
              current.providerSessionID == task.providerSessionID,
              change != .automatic || canMoveAutomatically(current) && settlesForAccountMove(current)
        else { throw ProviderConnectionError.invalidBinding }
        if !held { try hold() }
        let hadRuntime = handlesBySessionID[current.id] != nil
        let armed = continuations.usageLimitAutoContinue[current.id]
        try await rebind(current, to: connection)
        guard let updated = store.sessions.first(where: { $0.id == current.id }) else { return }
        if change == .removal(sameAccount: true) {
            if let armed {
                continuations.setUsageLimitAutoContinue(true, resetsAt: armed.resetsAt, armedBy: armed.armedBy, for: updated)
            }
        } else {
            continuations.cancelUsageLimitAutoContinue(for: current.id)
            rateLimitWarningBySessionID.removeValue(forKey: current.id)
            codexStatusBySessionID.removeValue(forKey: current.id)
        }
        guard change == .chosen || hadRuntime else { return }
        do { try await attach(updated, resumesExistingSession: updated.providerSessionID != nil) }
        catch {
            if current.harness == .codex, matchingSession(updated) != nil {
                await detachRuntime(of: current.id, reason: .accountChange)?.value
                try await store.updateConnection(id: current.id, connection: current.connection)
                throw error
            }
            errorBySessionID[current.id] = error.localizedDescription
        }
    }

    func taskReadyToResume(_ task: SessionRecord, under connection: ProviderConnection) async throws -> SessionRecord {
        guard connection.harness == task.harness else { throw ProviderConnectionError.invalidBinding }
        let binding = TaskAccountSwitch.binding(for: connection)
        try binding?.validate(for: task.harness)
        let task = await sessionWithCurrentRuntime(task)
        let runtime = runtime(of: task)
        guard ExecutableLookup.current.isProgram(runtime) else {
            throw HarnessAdapterError.runtimeNotFound(runtime)
        }
        if task.harness == .codex {
            try await confirmCodexLogin(connection)
            return task
        }
        let status = try await AccountCommandRunner.run(executableURL: runtime,
            arguments: ["auth", "status"],
            environment: RuntimeProcessEnvironment.accountCommand(for: .claudeCode, connection: binding))
        guard HarnessAccountBroker.commandAccountState(for: .claudeCode, result: status) == .signedIn
        else { throw ProviderConnectionError.signedOut }
        guard connections.snapshot(for: .claudeCode, connection: binding)?.state != .paymentRequired
        else { throw ProviderConnectionError.paymentRequired }
        return task
    }

    private func confirmCodexLogin(_ connection: ProviderConnection) async throws {
        let target = TaskAccountSwitch.binding(for: connection)
        let choice = connections.choice(for: .codex, connection: target)
        if connections.needsSubscriptionRecheck(for: .codex, connection: target) {
            throw ProviderConnectionError.paymentRequired
        }
        await connections.check(choice, policy: .refresh, runtimeSelections: runtimeSelections)
        let checked = connections.choice(for: .codex, connection: target)
        if checked.snapshot?.state == .paymentRequired { throw ProviderConnectionError.paymentRequired }
        guard checked.snapshot?.state == .signedIn else { throw ProviderConnectionError.signedOut }
        guard checked.canSelect, connections.readingStatus(for: checked) == .current else {
            throw ProviderConnectionError.invalidBinding
        }
    }

    private func rebind(_ current: SessionRecord, to connection: ProviderConnection) async throws {
        func stillIdle() -> Bool {
            guard let value = store.sessions.first(where: { $0.id == current.id }) else { return false }
            if current.harness == .codex {
                let binding = TaskAccountSwitch.binding(for: connection)
                guard binding.map({ connections.connections.contains($0) && !connections.isMovingAway($0) }) ?? true,
                      connections.choice(for: .codex, connection: binding).snapshot?.state == .signedIn,
                      !store.sessions.contains(where: { $0.id != current.id && $0.harness == .codex
                          && $0.providerSessionID == current.providerSessionID && $0.connection?.id == binding?.id
                          && $0.environmentScope == current.environmentScope }) else { return false }
            }
            return value.connection == current.connection && value.providerSessionID == current.providerSessionID
                && value.environmentScope == current.environmentScope && value.runtimeExecutableURL == current.runtimeExecutableURL
                && value.workspaceURL == current.workspaceURL && value.status != .running && value.status != .waitingForApproval
        }
        guard stillIdle(), TaskAccountSwitch.allows(connection, for: current, defaultHome: connections.codexDefaultHome,
                                                    environment: connections.defaultLoginEnvironment) else {
            throw ProviderConnectionError.invalidBinding
        }
        let homes = TaskAccountSwitch.homes(for: current, target: connection, defaultHome: connections.codexDefaultHome)
        if let (source, _) = homes, let runtime = attachedRuntime(for: current.id) {
            let codex = runtime.adapter as? CodexAdapter ?? (runtime.adapter as? YHPCodexCompatibilityAdapter)?.codexAdapter
            try await codex?.releaseWriter(runtime.handle)
            do {
                try await CodexAccountRollout.waitForWriter(threadID: runtime.handle.providerSessionID, in: source)
            } catch {
                await detachRuntime(of: current.id, reason: .accountChange)?.value
                throw error
            }
        }
        await detachRuntime(of: current.id, reason: .accountChange)?.value
        guard stillIdle() else { throw ProviderConnectionError.invalidBinding }
        if current.harness == .codex {
            guard let threadID = current.providerSessionID, let (source, destination) = homes else {
                throw ProviderConnectionError.invalidBinding
            }
            try await Task.detached(priority: .userInitiated) {
                try CodexAccountRollout.copy(threadID: threadID, from: source, to: destination)
            }.value
            guard stillIdle() else { throw ProviderConnectionError.invalidBinding }
        }
        try await store.updateConnection(id: current.id, connection: TaskAccountSwitch.binding(for: connection))
    }

    @discardableResult
    func detachRuntime(of id: UUID, reason: RuntimeDetachReason,
                       finalCodexState: CodexTaskState? = nil) -> Task<Void, Never>? {
        withdrawApprovalNotifications(for: id)
        endAgentScreenInput(for: id)
        if reason != .streamEnded, !isRunning(id) { fileRewindTurnDidNotStart(id) }
        let events = eventTasksBySessionID.removeValue(forKey: id)
        if reason != .streamEnded { events?.cancel() }
        codexPresentationTasks.removeValue(forKey: id)?.cancel()
        followUpDrainTasks.removeValue(forKey: id)?.cancel()
        pendingStopAndSendItemBySessionID.removeValue(forKey: id)
        if reason.keepsConversation {
            followUps.holdAllSent(in: id)
            if var state = finalCodexState ?? codexPresentationBySessionID[id] {
                mergePersistedCodexServerRequests(into: &state, for: id)
                mergePersistedCodexTimelineItems(into: &state, for: id)
                CodexTaskReducer().endRuntime(in: &state)
                SavedCodexTurnEnding.keep(in: &state, shown: codexPresentationBySessionID[id]?.thread, saved: [])
                if codexPresentations.unobservedValue(for: id) != state {
                    codexPresentations[id] = state
                    publicationCounts.codexStates += 1
                    if store.selectedSessionID != id { publicationCounts.backgroundCodexStates += 1 }
                }
                persistCodexServerRequests(state, for: id)
                persistCodexTimelineItems(state, for: id)
                codexSnapshotCheckpointTasks.removeValue(forKey: id)?.cancel()
                if !transcriptSnapshots.holdsSource(of: id) { persistCodexTranscriptSnapshot(state, for: id) }
            }
            endTranscriptRuntime(for: id)
        }
        runtimesWithoutSuggestions.remove(id)
        suggestionRestarts.remove(id)
        memorySaverState.runtimesOfReplacedCLIs.removeValue(forKey: id)
        guard let adapter = adaptersBySessionID.removeValue(forKey: id),
              let handle = handlesBySessionID.removeValue(forKey: id) else { return nil }
        coordinationLog.record(.init(event: "runtime-detached", task: id.uuidString,
                                     harness: store.sessions.first { $0.id == id }?.harness.rawValue,
                                     reason: reason.rawValue))
        let closing = Task { @MainActor [registry] in
            defer { self.runtimeClosings[id] = nil }
            await adapter.close(handle)
            let identity = ObjectIdentifier(adapter as AnyObject)
            if !self.adaptersBySessionID.values.contains(where: { ObjectIdentifier($0 as AnyObject) == identity }) {
                await registry.invalidate(adapter)
            }
        }
        runtimeClosings[id] = closing
        return closing
    }

    func moveTasks(from source: ProviderConnection, to target: ProviderConnection) async {
        guard connections.connections.contains(where: { $0.id == source.id }), !movingAccounts.contains(source.id),
              connections.taskMoveTargets(for: source).contains(target) else { return }
        await continueTaskMove(from: source, to: target)
    }

    func continueAccountTaskMoves() {
        for (id, move) in connections.taskMoves where !movingAccounts.contains(id) {
            guard let source = connections.connections.first(where: { $0.id == id }) else { continue }
            Task { await continueTaskMove(from: source, to: move.target) }
        }
    }

    private func continueTaskMove(from source: ProviderConnection, to target: ProviderConnection) async {
        guard movingAccounts.insert(source.id).inserted else { return }
        defer { movingAccounts.remove(source.id) }
        let underway = connections.taskMoves[source.id].map { $0.isUnderway && $0.target == target } ?? false
        let expected = underway ? connections.taskMoves[source.id]?.expectedAccount : connections.accountKey(for: target)
        connections.noteTaskMove(AccountTaskMove(target: target, isConfirmed: underway, expectedAccount: expected), for: source.id)
        func validateTarget() throws {
            guard connections.taskMoves[source.id]?.target == target, let expected,
                  connections.accountKey(for: target) == expected, connections.canMoveTasks(from: source, to: target)
            else { throw ProviderConnectionError.invalidBinding }
        }
        do {
            let binding = TaskAccountSwitch.binding(for: target)
            guard target.harness == source.harness else { throw ProviderConnectionError.invalidBinding }
            try binding?.validate(for: target.harness)
            guard let runtime = runtimeSelections.selectedURL(for: target.harness) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("Runtime unavailable"))
            }
            if target.harness == .codex {
                try await confirmCodexLogin(target)
            } else {
                let status = try await AccountCommandRunner.run(executableURL: runtime, arguments: ["auth", "status"],
                    environment: RuntimeProcessEnvironment.accountCommand(for: target.harness, connection: binding))
                guard HarnessAccountBroker.commandAccountState(for: target.harness, result: status) == .signedIn
                else { throw ProviderConnectionError.signedOut }
                guard connections.isSameAccount(HarnessAccountBroker.claudeAccountIdentity(from: status.output), as: target)
                else { throw ProviderConnectionError.invalidBinding }
            }
            if store.archivedSessions == nil { try await store.loadArchivedSessions() }
            guard !Task.isCancelled else { return }
            try validateTarget()
        } catch {
            connections.noteTaskMove(AccountTaskMove(target: target, failure: error.localizedDescription), for: source.id)
            return
        }
        guard let expected else { return }
        let change = AccountChange.removal(sameAccount: expected == connections.accountKey(for: source))
        connections.beginTaskMove(from: source, to: target, expectedAccount: expected)
        scheduledTasks.moveAccount(source.id, to: target.id)
        var failures: [UUID: String] = [:]
        while true {
            guard connections.taskMoves[source.id]?.target == target, !Task.isCancelled else { return }
            let look = ContinuousClock.now
            var waiting: [UUID] = []
            for record in store.archivedSessions ?? [] where record.session.connection?.id == source.id
                && failures[record.id] == nil {
                guard !unarchivingSessionIDs.contains(record.id) else { waiting.append(record.id); continue }
                do {
                    try validateTarget()
                    try await moveArchivedTask(record, to: target)
                } catch { failures[record.id] = error.localizedDescription }
            }
            for task in store.listedSessions where task.connection?.id == source.id && failures[task.id] == nil {
                guard settlesForAccountMove(task) else { waiting.append(task.id); continue }
                do {
                    try validateTarget()
                    try await moveListedTask(task, to: target, change)
                } catch { failures[task.id] = error.localizedDescription }
            }
            guard !waiting.isEmpty else { break }
            connections.noteTaskMove(AccountTaskMove(target: target, waiting: waiting.count, isConfirmed: true, expectedAccount: expected),
                                     for: source.id)
            await taskWaits.wait(for: waiting, since: look, spacing: taskWaitTiming.moveSpacing,
                                 fallback: taskWaitTiming.moveFallback)
        }
        if let reason = failures.values.first {
            connections.noteTaskMove(AccountTaskMove(target: target, failure: L10n.format(
                "%lld tasks could not move, so they and this account stay: %@", Int64(failures.count), reason)),
                for: source.id)
            return
        }
        do {
            try validateTarget()
            scheduledTasks.moveAccount(source.id, to: target.id)
            try await connections.remove(source, runtimeSelections: runtimeSelections)
        } catch {
            connections.noteTaskMove(AccountTaskMove(target: target, failure: error.localizedDescription), for: source.id)
        }
    }

    private func moveListedTask(_ task: SessionRecord, to target: ProviderConnection, _ change: AccountChange) async throws {
        guard task.harness == .codex, task.providerSessionID == nil, handlesBySessionID[task.id] == nil else {
            return try await changeAccount(of: task, to: target, change)
        }
        guard settlesForAccountMove(task), beginAccountSwitch(of: task.id) else { throw ProviderConnectionError.invalidBinding }
        defer { endAccountSwitch(of: task.id) }
        guard let current = store.sessions.first(where: { $0.id == task.id }), current.connection == task.connection,
              current.providerSessionID == nil, handlesBySessionID[task.id] == nil
        else { throw ProviderConnectionError.invalidBinding }
        try await store.updateConnection(id: task.id, connection: TaskAccountSwitch.binding(for: target))
    }

    private func moveArchivedTask(_ record: ArchivedSessionRecord, to target: ProviderConnection) async throws {
        let session = record.session
        if session.harness == .codex, let thread = session.providerSessionID {
            let binding = TaskAccountSwitch.binding(for: target)
            func sharesThread(_ other: SessionRecord) -> Bool {
                other.id != record.id && other.harness == .codex && other.providerSessionID == thread
                    && other.connection?.id == binding?.id && other.environmentScope == session.environmentScope
            }
            guard !store.sessions.contains(where: sharesThread),
                  !(store.archivedSessions ?? []).contains(where: { sharesThread($0.session) }),
                  let (source, destination) = TaskAccountSwitch.homes(for: session, target: target,
                                                                      defaultHome: connections.codexDefaultHome)
            else { throw ProviderConnectionError.invalidBinding }
            let archived = record.isProviderArchived
            try await Task.detached(priority: .userInitiated) {
                try CodexAccountRollout.copy(threadID: thread, from: source, to: destination, archived: archived)
            }.value
            guard !unarchivingSessionIDs.contains(record.id),
                  store.archivedSessions?.first(where: { $0.id == record.id })?.session.connection == session.connection
            else { throw ProviderConnectionError.invalidBinding }
        }
        try await store.updateArchivedConnection(id: record.id, connection: TaskAccountSwitch.binding(for: target))
    }

    func accountTasks(on connection: ProviderConnection) -> AccountTaskCount {
        let listed = store.listedSessions.filter { $0.connection?.id == connection.id }
        return AccountTaskCount(listed: listed.count,
            archived: (store.archivedOutline ?? [:]).values.count(where: { $0.connectionID == connection.id }),
            working: listed.count(where: Self.isWorking))
    }

    func taskMayHaveSettled(_ id: UUID, urgent: Bool = true) {
        taskWaits.wake(id, urgent: urgent)
        scheduledTasks.taskMayBeFree(id)
        if composerDrafts.tasks.existingDraft(for: id)?.plannedSwitch != nil { startPlannedHarnessSwitchSoon(id) }
        if let replaced = memorySaverState.runtimesOfReplacedCLIs[id] { endReplacedRuntimeSoon(id, of: replaced) }
    }

    private func watchSessionTools() {
        sessionTools.taskMayHaveSettled = { [weak self] id in self?.taskMayHaveSettled(id) }
    }

    func settlesForAccountMove(_ session: SessionRecord, heldMessagesGoAfter: Bool = false) -> Bool {
        accountMoveBlocker(of: session, heldMessagesGoAfter: heldMessagesGoAfter) == nil
    }

    func accountMoveBlocker(of session: SessionRecord, heldMessagesGoAfter: Bool = false) -> AccountMoveBlocker? {
        firstBlocker(of: session, among: TaskBlocker.accountMoveWaits(heldMessagesGoAfter: heldMessagesGoAfter))?
            .accountMoveWait(heldMessagesGoAfter: heldMessagesGoAfter)
    }

    func firstBlocker(of session: SessionRecord, among kinds: [TaskBlocker]) -> TaskBlocker? {
        kinds.first { blocks(session, $0) }
    }

    func isHeld(_ session: SessionRecord, by kinds: [TaskBlocker]) -> Bool {
        firstBlocker(of: session, among: kinds) != nil
    }

    func beginConversationChange(of id: UUID) -> Bool {
        sessionMutations.insert(id).inserted
    }

    func endConversationChange(of id: UUID) {
        sessionMutations.remove(id)
        sendWhatAChangeHeld(in: id)
    }

    func beginAccountSwitch(of id: UUID, to target: ProviderConnection? = nil) -> Bool {
        switchingAccounts.begin(id, to: target)
    }

    func endAccountSwitch(of id: UUID) {
        switchingAccounts.end(id)
        taskMayHaveSettled(id)
    }

    private func sendWhatAChangeHeld(in id: UUID) {
        taskMayHaveSettled(id)
        if store.sessions.first(where: { $0.id == id })?.status == .ready { scheduleFollowUpDrain(for: id) }
        scheduleShellDelivery(for: id)
    }

    private func blocks(_ session: SessionRecord, _ kind: TaskBlocker) -> Bool {
        let id = session.id
        return switch kind {
        case .sideChat: store.isTemporary(id)
        case .turn: Self.isWorking(session)
        case .codexTurn: codexPresentationBySessionID[id]?.activeTurnID != nil
        case .shellCommand: runningShellCommandBySessionID[id] != nil
        case .request:
            TaskAttentionProjection.waitingRequest(of: session, detail: taskAttentionDetails[id]) != nil
                || !heldRequests(in: id).isEmpty
        case .queuedMessages: !followUps.queue(for: id).isEmpty
        case .messageOnItsWay: followUps.queue(for: id).contains { $0.state == .sent || followUps.isClaimed($0.id) }
        case .shellOutput: pendingShellDeliveries[id]?.isEmpty == false
        case .backgroundWork: hasBackgroundTasks(id)
        case .sessionJobs: !sessionJobs(of: id).isEmpty
        case .processes: !resourceMonitor.servers(of: id).isEmpty || !resourceMonitor.busyCPU(of: [id]).isEmpty
        case .agents: sessionTools.runs(hostedBy: id).contains { !$0.state.isFinished }
        case .childStartWaiting: sessionTools.queue.contains { $0.callerID == id }
        case .childTasks: store.sessions.contains { $0.parentTaskID == id && Self.isWorking($0) }
        case .edit: composerDrafts.tasks.existingDraft(for: id)?.editState != nil
        case .conversationChange: sessionMutations.contains(id)
        case .accountSwitch: switchingAccounts.contains(id)
        case .change:
            forkingSessions.contains(id) || restartingSessions.contains(id) || openingSideChats.contains(id)
                || unarchivingSessionIDs.contains(id) || recoveringTaskFolders.contains(id)
        case .runtimeStarting: runtimeStarts[id] != nil
        case .startingAsChild: sessionTools.isQueued(id) || sessionTools.starting.contains(id)
        case .cutOffTurn: continuations.continuesCutOffTurn(id)
        case .sessionJobRelaunch: continuations.sessionJobRelaunches.contains(id)
        case .limitContinue: continuations.usageLimitAutoContinue[id] != nil
        }
    }

    func usageLimitAccounts(for session: SessionRecord) -> [ProviderConnection] {
        guard let current = store.sessions.first(where: { $0.id == session.id }) else { return [] }
        return AccountListProjection.choices(.continueAfterLimit(current), store: connections)
            .compactMap { $0.connection == current.connection ? nil : $0.switchTarget }
    }

    func usageLimitAccountOptions(for session: SessionRecord) -> UsageLimitAccounts {
        let current = store.sessions.first { $0.id == session.id } ?? session
        return UsageLimitAccounts(session: current, store: connections, runtimeSelections: runtimeSelections,
            others: usageLimitAccounts(for: current))
    }

    func refreshUsageLimitAccounts(for session: SessionRecord) async {
        let offered = usageLimitAccounts(for: session)
        guard !offered.isEmpty else { return }
        let savedIDs = Set(offered.compactMap { TaskAccountSwitch.binding(for: $0)?.id })
        await connections.check(defaultsOf: offered.contains(where: TaskAccountSwitch.isDefault) ? [session.harness] : [],
            savedOf: savedIDs.isEmpty ? [] : [session.harness], connectionIDs: savedIDs,
            runtimeSelections: runtimeSelections)
    }

    func sessionJobs(of id: UUID) -> [ClaudeSessionJob] {
        handlesBySessionID[id] == nil ? [] : sessionJobsBySessionID[id] ?? []
    }

    var scheduledSessionJobs: [ScheduledSessionJob] {
        store.sessions.flatMap { session in
            sessionJobs(of: session.id).map { ScheduledSessionJob(session: session, job: $0) }
        }
    }

    private func readSessionJobs(of id: UUID) {
        guard let session = store.sessions.first(where: { $0.id == id }), session.harness == .claudeCode,
              let conversation = session.providerSessionID, handlesBySessionID[id] != nil else {
            if sessionJobsBySessionID[id] != nil { sessionJobsBySessionID.removeValue(forKey: id) }
            return
        }
        let reader = claudeSessionReader(for: session)
        let since = runtimeStartedAt[id]
        sessionJobReads.removeValue(forKey: id)?.cancel()
        sessionJobReads[id] = Task { [weak self] in
            let jobs = await Task.detached(priority: .utility) {
                let records = (try? reader.recordsNamingSessionJobs(sessionID: conversation)) ?? []
                return ClaudeSessionJobs.held(in: records, now: Date(), runningSince: since)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.sessionJobReads[id] = nil
            let held = self.handlesBySessionID[id] == nil || jobs.isEmpty ? nil : jobs
            if self.sessionJobsBySessionID[id] != held { self.sessionJobsBySessionID[id] = held }
        }
    }

    private func latestTurnTouchedSessionJobs(_ id: UUID) -> Bool {
        for entry in (transcriptBySessionID[id] ?? []).reversed() {
            if case let .activity(activity, _) = entry.content, ClaudeSessionJobs.toolNames.contains(activity.kind) {
                return true
            }
            if entry.opensTurn { return false }
        }
        return false
    }

    func startHarnessMemorySaver() {
        guard harnessMemorySaverTask == nil else { return }
        noteMemorySaverScreen()
        harnessMemorySaverTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.harnessMemorySaverTiming.checkInterval else { return }
                try? await Task.sleep(for: .seconds(interval))
                await self?.checkHarnessMemory()
            }
        }
        memoryPressureSource = MemoryPressureWatch.start { [weak self] in
            _ = Task { await self?.checkHarnessMemory() }
        }
    }

    func checkHarnessMemory(now: Date = Date(), pressure: MacLoad.MemoryPressure = MacConditionReader.memoryPressure(),
                            physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) async {
        noteMemorySaverScreen(now: now)
        for id in suggestionRestarts { await restartToSuggest(id, now: now) }
        for (id, adapter) in memorySaverState.runtimesOfReplacedCLIs { await endReplacedRuntime(id, of: adapter) }
        guard MemorySaverPreference.isOn(in: preferences) else { return }
        let runtimes = store.sessions.compactMap { session -> HarnessMemorySaver.Runtime? in
            guard handlesBySessionID[session.id] != nil else { return nil }
            let kind: HarnessMemorySaver.Kind
            switch session.harness {
            case .claudeCode: kind = .claudeProcess
            case .codex: kind = .codexThread
            default:
                guard (adaptersBySessionID[session.id] as? any HarnessReleasedSessionReopening)?.reopensReleasedSessions == true
                else { return nil }
                kind = .acpSession
            }
            let idleSince = [session.updatedAt, providerActivityBySessionID[session.id], lastOnScreen[session.id],
                             runtimeStartedAt[session.id]].compactMap { $0 }.max() ?? session.updatedAt
            return HarnessMemorySaver.Runtime(task: session.id, kind: kind, idleSince: idleSince,
                                              keptBy: memorySaverKeeps(session))
        }
        let pressureSweep = HarnessMemorySaver.pressureSweep(pressure, now: now, last: memorySaverState.lastPressureSweep,
                                                             timing: harnessMemorySaverTiming)
        if let pressureSweep {
            memorySaverState.lastPressureSweep = (now, pressureSweep)
            closeIdleAgentRuns()
        }
        for id in HarnessMemorySaver.releases(runtimes, now: now, pressureSweep: pressureSweep,
                                              physicalMemory: physicalMemory, timing: harnessMemorySaverTiming) {
            await endRuntimeToSaveMemory(id)
        }
        await letEarlierClaudeHistoryGo(now: now)
        await recycleSharedACPProcesses(now: now)
    }

    private func recycleSharedACPProcesses(now: Date) async {
        guard MemorySaverPreference.isOn(in: preferences) else { return }
        var seen = Set<ObjectIdentifier>()
        var recyclers: [any HarnessSharedProcessRecycling] = []
        for adapter in adaptersBySessionID.values {
            guard let recycler = adapter as? any HarnessSharedProcessRecycling else { continue }
            let oid = ObjectIdentifier(recycler as AnyObject)
            guard seen.insert(oid).inserted else { continue }
            guard (recycler as? any HarnessReleasedSessionReopening)?.reopensReleasedSessions == true else { continue }
            recyclers.append(recycler)
        }
        for adapter in sessionTools.runs.values.compactMap(\.adapter) {
            guard let recycler = adapter as? any HarnessSharedProcessRecycling else { continue }
            let oid = ObjectIdentifier(recycler as AnyObject)
            guard seen.insert(oid).inserted else { continue }
            guard (recycler as? any HarnessReleasedSessionReopening)?.reopensReleasedSessions == true else { continue }
            recyclers.append(recycler)
        }
        guard !recyclers.isEmpty else { return }
        var idleSinceMap: [UUID: Date] = [:]
        var busySessions = Set<UUID>()
        var sessionsWithActiveAgentRuns = Set<UUID>()
        for session in store.sessions where handlesBySessionID[session.id] != nil {
            if workKeepingRuntime(of: session) != nil {
                busySessions.insert(session.id)
            } else {
                idleSinceMap[session.id] = [session.updatedAt, providerActivityBySessionID[session.id],
                                            runtimeStartedAt[session.id]]
                    .compactMap { $0 }.max() ?? session.updatedAt
            }
        }
        for run in sessionTools.runs.values {
            if run.isIdle {
                if let idleInstant = run.idleSince {
                    let elapsed = ContinuousClock.now - idleInstant
                    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                    idleSinceMap[run.id] = now.addingTimeInterval(-seconds)
                }
            } else if !run.state.isFinished {
                sessionsWithActiveAgentRuns.insert(run.id)
                sessionsWithActiveAgentRuns.insert(run.hostTaskID)
            }
        }
        for recycler in recyclers {
            let statuses = await recycler.sharedLaneStatuses(
                idleSince: idleSinceMap, busySessions: busySessions,
                sessionsWithActiveAgentRuns: sessionsWithActiveAgentRuns
            )
            for status in statuses {
                guard HarnessMemorySaver.shouldRecycleLane(status, now: now, timing: harnessMemorySaverTiming) else { continue }
                for run in sessionTools.idleRuns where status.sessions.contains(run.id) {
                    guard run.isIdle else { continue }
                    run.idleSince = nil
                    run.idleExpiry?.cancel()
                    run.idleExpiry = nil
                    for consumer in run.consumers { consumer.cancel() }
                    run.consumers = []
                    agentTools?.releaseAgentTools(for: run.id)
                    if let adapter = run.adapter, let handle = run.handle {
                        await adapter.close(handle)
                    }
                    run.adapter = nil
                    run.handle = nil
                }
                for id in status.sessions {
                    await endRuntimeToSaveMemory(id, evenOnScreen: true, reason: .memorySaver)
                }
            }
        }
    }

    private func memorySaverOnScreenIDs() -> Set<UUID> { withSideChats(sessionToolOnScreenIDs()) }

    private func memorySaverSeenIDs() -> Set<UUID> {
        var seen = Set(splitWindows.seenSessionIDs)
        if let selected = store.selectedSessionID, splitWindows.isSeen(splitWindows.front.id) { seen.insert(selected) }
        return withSideChats(seen)
    }

    private func withSideChats(_ shown: Set<UUID>) -> Set<UUID> {
        var onScreen = shown.union(remoteWatchedTaskIDs)
        for id in onScreen {
            guard let workspace = taskWorkspaces.loadedState(for: id), workspace.panels.trailingSurfaceID == "sideChat",
                  let side = workspace.sideChatSessionID else { continue }
            onScreen.insert(side)
        }
        return onScreen
    }

    func noteMemorySaverScreen(now: Date = Date()) {
        let onScreen = memorySaverOnScreenIDs()
        let seen = memorySaverSeenIDs()
        for id in seen.union(memorySaverState.seen) { lastOnScreen[id] = now }
        memorySaverState.seen = seen
        let changed = onScreen.symmetricDifference(memorySaverOnScreen)
        memorySaverOnScreen = onScreen
        for id in changed {
            guard let sight = adaptersBySessionID[id] as? any HarnessTaskSightReceiving else { continue }
            let since = onScreen.contains(id) ? nil : now
            Task { await sight.setUnseen(since: since, for: id) }
        }
        for id in changed.intersection(runtimesWithoutSuggestions) where onScreen.contains(id) {
            suggestionRestarts.insert(id)
            Task { await restartToSuggest(id) }
        }
    }

    func memorySaverKeeps(_ session: SessionRecord) -> String? {
        memorySaverSeenIDs().contains(session.id) ? "on screen" : workKeepingRuntime(of: session)
    }

    private func workKeepingRuntime(of session: SessionRecord) -> String? {
        firstBlocker(of: session, among: TaskBlocker.keepingRuntime)?.memorySaverWord
    }

    func endRuntimeToSaveMemory(_ id: UUID, evenOnScreen: Bool = false,
                                reason: RuntimeDetachReason = .memorySaver) async {
        guard let adapter = adaptersBySessionID[id], let handle = handlesBySessionID[id],
              let session = store.sessions.first(where: { $0.id == id }),
              (evenOnScreen ? workKeepingRuntime(of: session) : memorySaverKeeps(session)) == nil else { return }
        if session.harness == .codex {
            guard let terminals = await codexBackgroundTerminals(of: session), terminals.isEmpty else { return }
        }
        let finalState: CodexTaskState?
        if let provider = adapter as? any CodexPresentationProviding {
            finalState = try? await provider.presentationState(for: handle)
        } else {
            finalState = nil
        }
        guard handlesBySessionID[id] == handle,
              adaptersBySessionID[id].map({ ObjectIdentifier($0 as AnyObject) }) == ObjectIdentifier(adapter as AnyObject),
              let current = store.sessions.first(where: { $0.id == id }),
              (evenOnScreen ? workKeepingRuntime(of: current) : memorySaverKeeps(current)) == nil else { return }
        await detachRuntime(of: id, reason: reason, finalCodexState: finalState)?.value
    }

    private func asksForSuggestionsAtLaunch(_ id: UUID) -> Bool {
        startsAskingForSuggestions.contains(id) || memorySaverOnScreenIDs().contains(id)
    }

    private func unseenSince(_ id: UUID) -> Date? {
        memorySaverOnScreenIDs().contains(id) ? nil : lastOnScreen[id] ?? .distantPast
    }

    private func restartToSuggest(_ id: UUID, now: Date = Date()) async {
        guard suggestionRestarts.contains(id) else { return }
        let seen = memorySaverOnScreenIDs().contains(id)
            || NextMessageSuggestionPreference.isSeen(unseenSince: lastOnScreen[id] ?? .distantPast, now: now)
        guard seen, runtimesWithoutSuggestions.contains(id), handlesBySessionID[id] != nil,
              NextMessageSuggestionPreference.isOn(in: preferences),
              let session = store.sessions.first(where: { $0.id == id }) else {
            suggestionRestarts.remove(id)
            return
        }
        guard workKeepingRuntime(of: session) == nil else { return }
        suggestionRestarts.remove(id)
        let marked = startsAskingForSuggestions.insert(id).inserted
        defer { if marked { startsAskingForSuggestions.remove(id) } }
        await detachRuntime(of: id, reason: .nextMessageSuggestions)?.value
        guard handlesBySessionID[id] == nil, let current = store.sessions.first(where: { $0.id == id }) else { return }
        try? await attach(current, resumesExistingSession: current.providerSessionID != nil)
    }

    func configureYardletInstructions(on adapter: any HarnessAdapter, harness: HarnessKind,
                                      projectID: UUID?, for id: UUID) async {
        guard let configurable = adapter as? any HarnessYardletInstructionsConfiguring else { return }
        guard YardletInstructionsRoute.route(for: harness) != nil, let instructions = yardletInstructions else {
            await configurable.setYardletInstructions(nil, for: id)
            return
        }
        await configurable.setYardletInstructions(
            instructions.delivery(forProject: projectID, routing: routingEvaluation?.routingBlock), for: id)
    }

    private func configureAgentTools(on adapter: any HarnessAdapter, for session: SessionRecord) async {
        guard let configurable = adapter as? any HarnessAgentToolConfiguring else { return }
        let routed = AgentToolInjectionRoute.route(for: session.harness) != nil
        let scope = routed && agentTools != nil ? await connectorScope(for: session) : nil
        let server = routed
            ? agentTools?.agentToolServer(
                for: session.id,
                workspaceRoots: [session.workspaceURL] + session.additionalRootURLs,
                connectorScope: scope
            )
            : nil
        if connectorScopeBySessionID[session.id] != scope { connectorScopeBySessionID[session.id] = scope }
        await configurable.setAgentToolServer(server, for: session.id)
    }

    func connectorScope(for session: SessionRecord) async -> ConnectorTaskScope {
        let native = ConnectorCenter.scope(for: session)
        let scope = connectorCenter?.withYardletStandIns(native) ?? native
        await connectorCenter?.waitForInitialWorkspaceTools(for: session.id, scope: scope)
        return scope
    }

    func attach(
        _ session: SessionRecord,
        resumesExistingSession: Bool,
        workspaceRecovery: CodexWorkspaceRecovery? = nil
    ) async throws {
        while let starting = runtimeStarts[session.id] { _ = await starting.result }
        if handlesBySessionID[session.id] != nil { return }
        let start = Task { @MainActor in
            defer { runtimeStarts[session.id] = nil; taskMayHaveSettled(session.id) }
            try await startRuntime(session, resumesExistingSession: resumesExistingSession, workspaceRecovery: workspaceRecovery)
        }
        runtimeStarts[session.id] = start
        try await withTaskCancellationHandler { try await start.value } onCancel: { start.cancel() }
    }

    private func isAttachedOnceStarted(_ sessionID: UUID) async -> Bool {
        while let starting = runtimeStarts[sessionID] { _ = await starting.result }
        return isAttached(sessionID)
    }

    private func startRuntime(
        _ session: SessionRecord,
        resumesExistingSession: Bool,
        workspaceRecovery: CodexWorkspaceRecovery?
    ) async throws {
        guard store.sessions.contains(where: { $0.id == session.id && $0.connection == session.connection }) else {
            throw HarnessAdapterError.invalidProviderEvent(
                L10n.string("Task was deleted during harness attach")
            )
        }
        if let closing = runtimeClosings[session.id] { await closing.value }
        if let replay = savedConversationReadTasks["acp|\(session.id)"] { await replay.value }
        if handlesBySessionID[session.id] != nil { return }
        if continuations.contextLimitRestarts[session.id] != nil { continuations.contextLimitRestarts[session.id] = nil }
        if resumesExistingSession {
            await endLeftoverHolding(session)
            if isHeldElsewhere(session) { throw ConversationHeldElsewhere() }
        }
        if HarnessCatalog.retired.contains(session.harness) { throw UnsupportedHarnessAdapter.unavailable(session.harness) }
        let folder = session.workspaceURL
        let missing = if workspaceRecovery == nil { await lookForTaskFolder(session) } else {
            await DiskLook.answer(at: folder) { TaskFolderMissing(workspaceURL: folder) }
        }
        if let missing { throw missing }
        let session = sessionWithCurrentOptions(workspaceRecovery == nil ? await sessionWithCurrentRuntime(session) : session)
        if session.harness != .codex, await isSignedOut(session.harness, connection: session.connection) {
            throw HarnessSignInRequired()
        }
        if workspaceRecovery == nil { _ = try? await store.recordWorkspaceOriginIfMissing(id: session.id) }
        try session.connection?.validate(for: session.harness)
        if let home = session.connection?.homePath {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: home, isDirectory: &isDirectory), isDirectory.boolValue else {
                throw ProviderConnectionError.invalidBinding
            }
        }
        let adapter = await registryAdapter(for: session)
        do {
            _ = try await adapter.probeRuntime()
            guard store.sessions.contains(where: { $0.id == session.id && $0.connection == session.connection }) else {
                throw HarnessAdapterError.invalidProviderEvent(
                    L10n.string("Task was deleted during harness attach")
                )
            }
            if let rootsConfigurable = adapter as? any HarnessWorkspaceRootsConfiguring {
                await rootsConfigurable.setAdditionalWorkspaceRoots(
                    session.additionalRootURLs,
                    for: session.id
                )
            }
            if store.isTemporary(session.id), let history = adapter as? any HarnessHistoryFreeSessionConfiguring {
                _ = await history.keepNoHistory(for: session.id)
            }
            if let source = session.inheritedContext?.nativeForkSource {
                guard session.harness == .claudeCode, let childID = session.providerSessionID,
                      let configurable = adapter as? any HarnessSessionForkConfiguring else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("The saved conversation cannot be forked."))
                }
                let reader = claudeSessionReader(for: session)
                let pendingSource = try await Task.detached(priority: .utility) {
                    if try reader.readSession(sessionID: childID) != nil { return Optional<HarnessSessionForkSource>.none }
                    guard try reader.readSession(sessionID: source.providerSessionID,
                        throughMessageID: source.throughMessageID) != nil else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("The saved conversation cannot be forked."))
                    }
                    return Optional(source)
                }.value
                guard matchingSession(session) != nil else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("This task changed while it was starting. Try again."))
                }
                try await configurable.setSessionForkSource(pendingSource, for: session.id)
            }
            if session.harness == .claudeCode, session.inheritedContext?.nativeForkSource == nil {
                if let origin = session.inheritedContext?.nativeConversationOrigin,
                   origin.connection == session.connection, origin.environmentScope == session.environmentScope,
                   origin.workspaceURL == session.workspaceURL, let plannedID = session.providerSessionID,
                   plannedID != origin.providerSessionID {
                    guard let configurable = adapter as? any HarnessNewSessionConfiguring else {
                        throw HarnessAdapterError.capabilityUnavailable("New native session preparation is unavailable")
                    }
                    let reader = claudeSessionReader(for: session)
                    let exists = try await Task.detached(priority: .utility) {
                        try reader.hasSavedTranscript(sessionID: plannedID)
                    }.value
                    guard matchingSession(session) != nil else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("This task changed while it was starting. Try again."))
                    }
                    try await configurable.setNewSessionID(exists ? nil : plannedID, for: session.id)
                } else if resumesExistingSession, let providerSessionID = session.providerSessionID,
                          let configurable = adapter as? any HarnessNewSessionConfiguring {
                    let startsFresh: Bool
                    if store.isTemporary(session.id) {
                        startsFresh = UUID(uuidString: providerSessionID) != nil
                    } else if UUID(uuidString: providerSessionID) != nil, !hasPriorClaudeConversation(for: session) {
                        let reader = claudeSessionReader(for: session)
                        let workspaceURL = session.workspaceURL
                        let state = await Task.detached(priority: .utility) {
                            reader.transcriptFileState(sessionID: providerSessionID, workspaceURL: workspaceURL)
                        }.value
                        guard matchingSession(session) != nil else {
                            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This task changed while it was starting. Try again."))
                        }
                        startsFresh = state == .absent
                    } else {
                        startsFresh = false
                    }
                    try await configurable.setNewSessionID(startsFresh ? providerSessionID : nil, for: session.id)
                }
            }
            let withoutSuggestions = session.harness == .claudeCode && !asksForSuggestionsAtLaunch(session.id)
            if let launchConfigurable = adapter as? any HarnessLaunchOptionConfiguring {
                var options = session.providerOptions
                if withoutSuggestions { options[ClaudeLaunchOption.nextMessageSuggestions] = ClaudeLaunchOption.off }
                if session.harness == .claudeCode {
                    options[ClaudeLaunchOption.sessionName] = store.sessions.first { $0.id == session.id }?.title
                }
                await launchConfigurable.setLaunchOptions(options, for: session.id)
            }
            await configureAgentTools(on: adapter, for: session)
            await configureYardletInstructions(on: adapter, harness: session.harness,
                                               projectID: projects.project(for: session)?.id, for: session.id)
            let handle: HarnessSessionHandle
            if resumesExistingSession, let providerSessionID = session.providerSessionID {
                if workspaceRecovery != nil {
                    let codex = adapter as? CodexAdapter ?? (adapter as? YHPCodexCompatibilityAdapter)?.codexAdapter
                    await codex?.requireWorkspaceConfirmation(onNextResumeOf: session.id)
                } else if switchingAccounts.contains(session.id), session.harness == .codex {
                    let codex = adapter as? CodexAdapter ?? (adapter as? YHPCodexCompatibilityAdapter)?.codexAdapter
                    await codex?.resumeTransferredThread(for: session.id)
                }
                do {
                    handle = try await adapter.resumeSession(
                        providerSessionID: providerSessionID,
                        localSessionID: session.id,
                        workspaceURL: session.workspaceURL
                    )
                } catch where session.harness == .claudeCode
                    && session.inheritedContext?.nativeForkSource == nil
                    && session.inheritedContext?.nativeConversationOrigin == nil
                    && ClaudeSessionNotFound.explains(error)
                    && (store.isTemporary(session.id) || !hasPriorClaudeConversation(for: session)) {
                    guard matchingSession(session) != nil else {
                        throw HarnessAdapterError.invalidProviderEvent(
                            L10n.string("Task was deleted during harness attach")
                        )
                    }
                    if let configurable = adapter as? any HarnessNewSessionConfiguring {
                        try await configurable.setNewSessionID(nil, for: session.id)
                    }
                    handle = try await adapter.createSession(
                        CreateHarnessSessionRequest(
                            localSessionID: session.id,
                            workspaceURL: session.workspaceURL,
                            initialPrompt: nil
                        )
                    )
                } catch {
                    guard await harnessSwitchStartsOver(session, after: error) else { throw error }
                    if let configurable = adapter as? any HarnessNewSessionConfiguring {
                        try await configurable.setNewSessionID(nil, for: session.id)
                    }
                    handle = try await adapter.createSession(
                        CreateHarnessSessionRequest(localSessionID: session.id, workspaceURL: session.workspaceURL,
                                                    initialPrompt: nil, title: harnessSwitchTitle(of: session.id)))
                }
            } else {
                if session.harness == .claudeCode, let configurable = adapter as? any HarnessNewSessionConfiguring {
                    try await configurable.setNewSessionID(nil, for: session.id)
                }
                handle = try await adapter.createSession(
                    CreateHarnessSessionRequest(
                        localSessionID: session.id,
                        workspaceURL: session.workspaceURL,
                        initialPrompt: nil,
                        title: harnessSwitchTitle(of: session.id)
                    )
                )
            }
            if let reporting = adapter as? any HarnessInstructionSourceReporting,
               let sources = await reporting.instructionSources(for: session.id) {
                instructionSourcesBySessionID[session.id] = sources
            }
            await rememberAdvertisedModels(from: adapter, for: session)
            let inputReporting = adapter as? any HarnessImageInputReporting
            let negotiatedImageInput = await inputReporting?.acceptsImageInput(for: session.id) ?? nil
            let negotiatedAudioInput = await inputReporting?.acceptsAudioInput(for: session.id) ?? nil
            var providerOptionRestoreErrors: [String] = []
            modelRestoreErrors.removeValue(forKey: session.id)
            if let selection = CodexModelSelection.restored(from: session.providerOptions),
               let provider = adapter as? any CodexCapabilityProviding {
                do {
                    _ = try await provider.selectModel(selection, for: handle)
                } catch {
                    modelRestoreErrors[session.id] = error.localizedDescription
                    providerOptionRestoreErrors.append(error.localizedDescription)
                }
            }
            if !session.providerOptions.isEmpty,
               let provider = adapter as? any ProviderCapabilityProviding {
                let ordered = session.providerOptions.sorted {
                    ($0.key == ClaudeLaunchOption.model ? 0 : 1, $0.key) < ($1.key == ClaudeLaunchOption.model ? 0 : 1, $1.key)
                }
                for option in ordered {
                    do {
                        _ = try await provider.setProviderOption(
                            id: option.key,
                            value: option.value,
                            in: handle
                        )
                    } catch where option.key == ClaudeLaunchOption.model {
                        let message = await modelRefusal(error, provider: provider, handle: handle)
                        modelRestoreErrors[session.id] = message
                        providerOptionRestoreErrors.append(message)
                    } catch {
                        providerOptionRestoreErrors.append(error.localizedDescription)
                    }
                }
            }
            guard store.sessions.contains(where: { $0.id == session.id && $0.connection == session.connection }) else {
                await adapter.close(handle)
                throw HarnessAdapterError.invalidProviderEvent(
                    L10n.string("Task was deleted during harness attach")
                )
            }
            if let workspaceRecovery {
                do {
                    try await confirmCodexWorkspace(workspaceRecovery, resumed: handle, on: adapter)
                } catch {
                    await adapter.close(handle)
                    throw error
                }
            }
            adaptersBySessionID[session.id] = adapter
            handlesBySessionID[session.id] = handle
            if withoutSuggestions, NextMessageSuggestionPreference.isOn(in: preferences), !store.isTemporary(session.id) {
                runtimesWithoutSuggestions.insert(session.id)
            } else {
                runtimesWithoutSuggestions.remove(session.id)
            }
            suggestionRestarts.remove(session.id)
            if let sight = adapter as? any HarnessTaskSightReceiving {
                let since = unseenSince(session.id)
                Task { await sight.setUnseen(since: since, for: session.id) }
            }
            antigravityHistoryShown.removeValue(forKey: session.id)
            followUps.holdAllSent(in: session.id)
            if !providerOptionRestoreErrors.isEmpty {
                providerCapabilitiesBySessionID[session.id] = ProviderCapabilityState(
                    errors: providerOptionRestoreErrors
                )
            }
            if negotiatedImageInput != nil || negotiatedAudioInput != nil {
                var state = providerCapabilitiesBySessionID[session.id] ?? .empty
                state.acceptsImageInput = negotiatedImageInput ?? state.acceptsImageInput
                state.acceptsAudioInput = negotiatedAudioInput ?? state.acceptsAudioInput
                providerCapabilitiesBySessionID[session.id] = state
            }
            errorBySessionID.removeValue(forKey: session.id)
            codexCapabilitiesBySessionID.removeValue(forKey: session.id)
            if session.harness == .codex, !providerOptionRestoreErrors.isEmpty {
                errorBySessionID[session.id] = providerOptionRestoreErrors.joined(separator: "\n")
            }
            try await store.updateSession(
                id: session.id,
                status: continuations.startLooks.contains(session.id) ? nil : .ready,
                providerSessionID: handle.providerSessionID,
                setProviderSessionID: true,
                updatesRecency: false
            )
            guard store.sessions.contains(where: { $0.id == session.id && $0.connection == session.connection }) else {
                if handlesBySessionID[session.id] == handle {
                    handlesBySessionID.removeValue(forKey: session.id)
                    adaptersBySessionID.removeValue(forKey: session.id)
                    await adapter.close(handle)
                }
                throw HarnessAdapterError.invalidProviderEvent(
                    L10n.string("Task was deleted during harness attach")
                )
            }
            startEventCollection(adapter: adapter, handle: handle)
            if let branching = adapter as? any HarnessSessionBranching, branching.knowsSessionBranchMethod {
                let key = branchKey(of: session)
                let method = branching.sessionBranchMethod
                if branchMethodsByRuntime[key] != .some(method) { branchMethodsByRuntime[key] = .some(method) }
            }
            let persistedCodexRequests = codexPendingRequestRepository.load(for: session.id)
            var answerableCodexRequestIDs = Set<String>()
            if let validator = adapter as? any CodexPendingServerRequestValidating {
                answerableCodexRequestIDs = await validator.answerablePendingServerRequestIDs(
                    persistedCodexRequests.filter(\.isPending),
                    for: handle
                )
                guard store.sessions.contains(where: { $0.id == session.id && $0.connection == session.connection }) else { return }
            }
            reconcileCodexRequestsAfterAttach(
                persistedCodexRequests,
                answerableRequestIDs: answerableCodexRequestIDs,
                for: session.id
            )
            if let provider = adapter as? any CodexPresentationProviding {
                startCodexPresentationCollection(provider: provider, handle: handle)
            }
        } catch {
            if let recovery = workspaceRecovery, let source = matchingSession(recovery.source) {
                await configureAgentTools(on: adapter, for: source)
            }
            if !adaptersBySessionID.values.contains(where: {
                ObjectIdentifier($0 as AnyObject) == ObjectIdentifier(adapter as AnyObject)
            }) {
                await registry.invalidate(adapter)
            }
            throw error
        }
    }

    private func hasPriorClaudeConversation(for session: SessionRecord) -> Bool {
        if session.inheritedContext?.isDelivered == false,
           session.inheritedContext?.nativeForkSource == nil,
           session.inheritedContext?.nativeConversationOrigin == nil {
            return false
        }
        if session.titleOrigin == .provider || session.completionState == .completed
            || !session.idleCompactions.isEmpty {
            return true
        }
        let entries = transcriptBuilders[session.id]?.entries ?? transcriptBySessionID[session.id] ?? []
        return entries.contains { entry in
            switch entry.content {
            case .user, .error, .usageLimit: false
            case .assistant, .reasoning, .activity, .permission, .plan, .compaction: true
            }
        }
    }

    private func reconcileCodexRequestsAfterAttach(
        _ requests: [CodexPendingServerRequest],
        answerableRequestIDs: Set<String>,
        for sessionID: UUID
    ) {
        guard !requests.isEmpty else { return }
        let reconciled = requests.map { request -> CodexPendingServerRequest in
            guard request.isPending, !answerableRequestIDs.contains(request.id) else {
                return request
            }
            var state = request.state
            state.resolution = .rejected(
                code: CodexPendingServerRequest.expiredRuntimeCode,
                message: L10n.string("Approval expired because the provider runtime stopped.")
            )
            return CodexPendingServerRequest(state)
        }
        codexPendingRequestRepository.save(reconciled, for: sessionID)
    }

    private func codexHistoryProvider(
        connection: ProviderConnection?
    ) async throws -> any CodexCapabilityProviding {
        guard let runtime = runtimeSelections.selectedURL(for: .codex) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Codex history is unavailable for this runtime"))
        }
        let adapter = await registry.adapter(for: .codex, executableURL: runtime, environmentScope: .native,
            connection: connection)
        _ = try await adapter.probeRuntime()
        guard let provider = adapter as? any CodexCapabilityProviding else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("Codex history is unavailable for this runtime")
            )
        }
        return provider
    }

    private func startEventCollection(
        adapter: any HarnessAdapter,
        handle: HarnessSessionHandle
    ) {
        eventTasksBySessionID[handle.localSessionID]?.cancel()
        eventTasksBySessionID[handle.localSessionID] = Task { [weak self] in
            let stream = await adapter.events(for: handle)
            for await event in stream {
                guard !Task.isCancelled else { break }
                guard self?.handlesBySessionID[handle.localSessionID] == handle else { break }
                await self?.accept(event)
            }
            guard !Task.isCancelled else { return }
            await self?.eventStreamEnded(adapter: adapter, handle: handle)
        }
    }

    private func eventStreamEnded(adapter: any HarnessAdapter, handle: HarnessSessionHandle) async {
        let id = handle.localSessionID
        guard !Task.isCancelled, handlesBySessionID[id] == handle,
              let session = store.sessions.first(where: { $0.id == id }) else { return }
        let finalState: CodexTaskState?
        if let provider = adapter as? any CodexPresentationProviding {
            finalState = try? await provider.presentationState(for: handle)
        } else {
            finalState = nil
        }
        await registry.invalidate(adapter)
        guard !Task.isCancelled, !followUps.isStopping, handlesBySessionID[id] == handle,
              store.sessions.contains(where: { $0.id == id }) else { return }
        let interrupted = session.status == .running || session.status == .waitingForApproval
        let wasStopped = interrupted && continuations.stoppedTurns.contains(id)
        let sendsNext = wasStopped ? pendingStopAndSendItemBySessionID[id] : nil
        let losesJobs = session.status != .failed && !sessionJobs(of: id).isEmpty
        let closing = detachRuntime(of: id, reason: .streamEnded, finalCodexState: finalState)
        if wasStopped {
            if let sendsNext { pendingStopAndSendItemBySessionID[id] = sendsNext }
            await turnEnded(id, as: .ready, cause: .providerStatus)
        } else if interrupted || losesJobs {
            let message = L10n.format("Connection to %@ ended.", session.harness.displayName)
            reportTaskError(message, in: id)
            await turnEnded(id, as: .failed, cause: .streamEnded, notificationDetail: message)
        }
        if !wasStopped {
            flushTranscriptDeltas(for: id)
            if let unanswered = TranscriptRecoveryProjection.unansweredRequest(in: transcriptBuilders[id]?.entries ?? [],
                                                                               harness: session.harness) {
                mutateTranscript(for: id, publishImmediately: true) { $0.markUnsent(unanswered) }
            }
        }
        if store.isTemporary(id) {
            recordLocalError(L10n.format("Connection to %@ ended. This chat keeps no history, so it starts over with your next message.",
                                         session.harness.displayName), for: id)
        }
        await closing?.value
    }

    private func startCodexPresentationCollection(
        provider: any CodexPresentationProviding,
        handle: HarnessSessionHandle
    ) {
        codexPresentationTasks[handle.localSessionID]?.cancel()
        codexPresentationTasks[handle.localSessionID] = Task { [weak self] in
            guard let stream = try? await provider.presentationStates(for: handle) else { return }
            for await state in stream {
                guard !Task.isCancelled else { break }
                let providerTitle = state.thread?.name
                await MainActor.run {
#if DEBUG
                    let eventStart = EventCostLog.start()
                    defer { EventCostLog.record(.codexState, since: eventStart) }
#endif
                    guard let self else { return }
                    guard let session = self.store.session(handle.localSessionID) else { return }
                    self.noteFileActivity(state, in: handle.localSessionID)
                    var merged = state
                    if !self.isHeld(session, by: TaskBlocker.holdingOffConversationUse) {
                        self.mergePersistedCodexServerRequests(into: &merged, for: handle.localSessionID)
                        self.mergePersistedCodexTimelineItems(into: &merged, for: handle.localSessionID)
                    }
                    let reducer = CodexTaskReducer()
                    reducer.reconcileResolvedServerRequestItems(in: &merged)
                    reducer.reconcileTerminalActivityItems(
                        in: &merged,
                        settledTurns: &self.codexSettledTurns[handle.localSessionID, default: CodexSettledTurns()]
                    )
                    let prior = self.codexPresentationBySessionID[handle.localSessionID]
                    SavedCodexTurnEnding.keep(
                        in: &merged, shown: prior?.thread,
                        saved: prior?.thread == nil ? self.transcriptBySessionID[handle.localSessionID] ?? [] : [])
                    let activeTurnID = merged.activeTurnID, priorActiveTurnID = prior?.activeTurnID
                    if activeTurnID != nil || priorActiveTurnID != nil {
                        self.noteProviderActivity(handle.localSessionID, at: Date())
                    }
                    self.codexPresentations[handle.localSessionID] = merged
                    self.publicationCounts.codexStates += 1
                    if self.store.selectedSessionID != handle.localSessionID {
                        self.publicationCounts.backgroundCodexStates += 1
                    }
                    self.persistCodexServerRequests(merged, for: handle.localSessionID)
                    self.persistCodexTimelineItems(merged, for: handle.localSessionID, deferringStreamedContent: true)
                    let priorTurns = prior?.thread?.turns, turns = merged.thread?.turns
                    let lifecycleChanged = priorActiveTurnID != activeTurnID || priorTurns?.count != turns?.count
                        || priorTurns?.last?.status != turns?.last?.status
                    self.checkpointCodexTranscript(merged, for: handle.localSessionID, immediately: lifecycleChanged)
                }
                await self?.adoptProviderTitle(
                    providerTitle,
                    for: handle.localSessionID
                )
            }
        }
    }

    private func comesBeforeTurn(_ event: HarnessEventEnvelope) -> Bool {
        continuations.startLooks.isProgramStarting(event.localSessionID)
            || (submissionStartedAt[event.localSessionID].map { event.timestamp < $0 } ?? false)
    }

    func accept(_ event: HarnessEventEnvelope) async {
        guard store.session(event.localSessionID) != nil else { return }
        harnessSwitchHeard(event.payload, in: event.localSessionID)
        publicationCounts.events += 1
        eventsBySessionID[event.localSessionID, default: []].appendKeepingLast(event.withoutProviderData, limit: 100)
        if Self.changesTranscript(event.payload) { noteProviderActivity(event.localSessionID, at: event.timestamp) }
        noteFileActivity(event.payload, in: event.localSessionID)
        noteAgentScreenInput(event.payload, in: event.localSessionID)
        switch event.payload {
        case let .assistantDelta(delta):
            enqueueTranscriptDelta(.answer(delta), for: event.localSessionID)
            scheduleTranscriptPublication(for: event.localSessionID)
        case let .reasoningDelta(delta):
            enqueueTranscriptDelta(.reasoning(delta), for: event.localSessionID)
            scheduleTranscriptPublication(for: event.localSessionID)
        case .activityUpdated:
            mutateTranscript(for: event.localSessionID, publishImmediately: false) { builder in
                builder.apply(event.payload)
            }
        case _ where !Self.changesTranscript(event.payload):
            break
        default:
            flushTranscriptDeltas(for: event.localSessionID)
            let idle = idleCompactionRuns.isEmpty ? nil : idleCompactionEvent(event.payload, for: event.localSessionID)
            guard let payload = idle == nil ? event.payload : idle?.payload else { break }
            mutateTranscript(
                for: event.localSessionID,
                publishImmediately: true
            ) { builder in
                if idle?.opensTurn == true { builder.appendUser("", origin: .provider) }
                builder.apply(payload)
            }
        }

        if providerRetryBySessionID[event.localSessionID] != nil, Self.endsProviderRetry(event.payload) {
            providerRetryBySessionID.removeValue(forKey: event.localSessionID)
        }

        switch event.payload {
        case let .sessionStarted(handle):
            handlesBySessionID[event.localSessionID] = handle
            runtimeStartedAt[event.localSessionID] = event.timestamp
            readSessionJobs(of: event.localSessionID)
            clearBackgroundNotificationDeduplication(for: event.localSessionID)
            try? await store.updateSession(
                id: event.localSessionID,
                status: comesBeforeTurn(event) ? nil : .ready,
                providerSessionID: handle.providerSessionID,
                setProviderSessionID: true,
                updatesRecency: false
            )
        case .sessionStatusChanged(.ready) where comesBeforeTurn(event):
            break
        case .sessionStatusChanged(.running) where idleCompactionRuns[event.localSessionID]?.ended == false:
            break
        case let .sessionStatusChanged(status):
            guard status == .running || status == .waitingForApproval else {
                await turnEnded(event.localSessionID, as: status, cause: .providerStatus, at: event.timestamp)
                break
            }
            idleCompactionTurnStarted(event.localSessionID)
            endBrowserHandoffsAfterTurn(in: event.localSessionID)
            if !isRunning(event.localSessionID) {
                if status == .running, idleCompactionRuns[event.localSessionID] == nil {
                    fileRewindTurnStarted(event.localSessionID, replacesStaleTurn: false)
                }
                liftStop(of: event.localSessionID)
                continuations.stoppedTurns.remove(event.localSessionID)
                if status == .running, !sessionTools.activePersonTurnSessionIDs.contains(event.localSessionID) {
                    sessionTools.noteNewTurnStarted(in: event.localSessionID)
                }
            }
            composerDrafts.tasks.existingDraft(for: event.localSessionID)?.nextMessageSuggestion = nil
            continuations.stopAskingRestartQuestion(event.localSessionID)
            if continuations.connectionResumes[event.localSessionID]?.isWaiting == true {
                continuations.forgetConnectionResume(event.localSessionID)
            }
            if continuations.automaticAccountMoves[event.localSessionID] != nil {
                continuations.cancelAccountSwitchAfterTurn(for: event.localSessionID, declined: false)
            }
            continuations.declinedAccountMoves.remove(event.localSessionID)
            let shouldMarkUnread = status == .waitingForApproval && !isSessionVisible(event.localSessionID)
            try? await store.updateSession(
                id: event.localSessionID,
                status: status,
                hasUnreadUpdate: shouldMarkUnread ? true : nil,
                completionState: status == .running ? SessionCompletionState.none : nil
            )
            if shouldMarkUnread { splitWindows.onUnseenUpdate(event.localSessionID) }
            if status == .waitingForApproval {
                announceApproval(in: event.localSessionID)
            } else {
                withdrawAnsweredApprovalNotifications(for: event.localSessionID)
            }
            if status == .running {
                clearBackgroundNotificationDeduplication(for: event.localSessionID)
                if store.sessions.first(where: { $0.id == event.localSessionID })?.titleOrigin == .provisional {
                    scheduleSessionTitleResolution(for: event.localSessionID)
                }
            } else if shouldMarkUnread {
                await postBackgroundNotification(
                    for: event.localSessionID,
                    status: status
                )
            }
        case let .followUpDelivery(delivery):
            acceptFollowUpDelivery(delivery, for: event.localSessionID)
        case let .providerStartedTurn(messageID):
            openProviderTurn(messageID, for: event.localSessionID)
        case let .turnCutOff(cut):
            continuations.acceptTurnCut(cut, for: event.localSessionID, at: event.timestamp)
        case let .nextMessageSuggestion(text):
            acceptNextMessageSuggestion(text, for: event.localSessionID)
        case .turnStopped:
            continuations.stoppedTurns.insert(event.localSessionID)
            sessionTools.noteStop(of: event.localSessionID)
        case .turnCompleted:
            let wasStopped = continuations.stoppedTurns.contains(event.localSessionID)
                || continuations.stoppedByPerson.contains(event.localSessionID)
            continuations.usageLimitAutoContinueHandedOver.removeValue(forKey: event.localSessionID)
            guard idleCompactionRuns[event.localSessionID] == nil else {
                await reloadAttachedProviderCapabilities(for: event.localSessionID)
                break
            }
            let task = store.sessions.first(where: { $0.id == event.localSessionID })
            let failed = task?.status == .failed
            let stopped = !failed && wasStopped
            if !failed, let task, task.harness == .claudeCode,
               connections.snapshot(for: .claudeCode, connection: task.connection)?.state == .paymentRequired,
               !stopped,
               event.rawProviderEvent.map({ (try? JSONDecoder().decode(JSONValue.self, from: $0))?["is_error"]?.boolValue == false }) ?? true {
                connections.recordSubscriptionPayment(required: false, for: task.connection)
            }
            let shouldMarkUnread = !stopped && !isSessionVisible(event.localSessionID)
            try? await store.updateSession(
                id: event.localSessionID,
                hasUnreadUpdate: shouldMarkUnread ? true : nil,
                readByParent: shouldMarkUnread && !failed && turnEndReachedParent(event.localSessionID),
                completionState: failed ? nil : stopped ? SessionCompletionState.none : .completed
            )
            if shouldMarkUnread { splitWindows.onUnseenUpdate(event.localSessionID) }
            if !failed, !stopped {
                await postBackgroundNotification(
                    for: event.localSessionID,
                    status: .completed
                )
            }
            scheduleSessionTitleResolution(for: event.localSessionID)
            if let session = store.sessions.first(where: { $0.id == event.localSessionID }) {
                if session.harness == .grokBuild { await refreshPersistedGrokSessionMetadata(for: session) }
                await refreshGeneratedFiles(for: session)
            }
            await reloadAttachedProviderCapabilities(for: event.localSessionID)
        case .providerCapabilitiesChanged:
            await reloadAttachedProviderCapabilities(for: event.localSessionID)
            await keepAnnouncedPermissionMode(for: event.localSessionID)
        case let .rateLimitUpdated(limit):
            recordRateLimit(limit, for: event.localSessionID)
        case let .usageLimitReached(limit):
            recordRateLimit(limit, for: event.localSessionID)
            continuations.armAtUsageLimit(limit, for: event.localSessionID)
        case let .providerRetrying(retry):
            providerRetryBySessionID[event.localSessionID] = retry
        case let .usageUpdated(usage):
            providerUsageBySessionID[event.localSessionID] = mergedUsage(
                newest: usage,
                fallback: providerUsageBySessionID[event.localSessionID]
            )
            keepLiveContextUsage(usage, for: event.localSessionID)
        case let .error(message, _, _):
            errorBySessionID[event.localSessionID] = message
            let session = store.sessions.first(where: { $0.id == event.localSessionID })
            let needsPayment = session.map { ProviderSignIn.needsSubscriptionPayment(message, harness: $0.harness) } == true
            if needsPayment, let session {
                connections.recordSubscriptionPayment(required: true, for: session.connection)
            }
            let asksToSignIn = !needsPayment && ProviderSignIn.asksToSignIn(message)
            if asksToSignIn { continuations.noteSignInRefused(message, for: event.localSessionID) }
            await turnEnded(event.localSessionID, as: .failed, cause: .providerError, at: event.timestamp,
                            notificationDetail: asksToSignIn ? ProviderSignIn.prompt : message)
        default:
            break
        }
    }

    func turnEnded(_ id: UUID, as status: SessionStatus, cause: TurnEndCause, at timestamp: Date = Date(),
                   notificationDetail: String? = nil, isMessageUnsent: Bool = false) async {
        await harnessSwitchTurnEnded(id, as: status, cause: cause)
        let follows = cause.followUps
        if status != .running, status != .waitingForApproval {
            if [.notStarted, .continuationEnded].contains(cause) {
                fileRewindTurnDidNotStart(id)
            } else {
                fileRewind?.turnEnded(taskID: id)
            }
        }
        let isIdleCompaction = idleCompactionRuns[id] != nil
        if isIdleCompaction, status != .running, status != .waitingForApproval { idleCompactionRuns[id]?.ended = true }
        if follows.contains(.browserPreview) {
            BrowserAgentUse.shared.endTurn(session: id)
        }
        if follows.contains(.sessionJobs), sessionJobsBySessionID[id] != nil || latestTurnTouchedSessionJobs(id) {
            readSessionJobs(of: id)
        }
        if follows.contains(.connectionResume), let resume = continuations.connectionResumes[id], !resume.isWaiting {
            continuations.forgetConnectionResume(id)
        }
        let marksUnread = follows.contains(.unreadMark) && !isIdleCompaction && !isSessionVisible(id)
            && [.waitingForApproval, .completed, .failed].contains(status)
        let previous = store.sessions.first(where: { $0.id == id })?.status
        let endsTurn = previous == .running || previous == .waitingForApproval
        try? await store.updateSession(
            id: id,
            status: status,
            hasUnreadUpdate: marksUnread ? true : nil,
            readByParent: marksUnread && status == .completed && turnEndReachedParent(id),
            updatesRecency: !isIdleCompaction && (cause != .providerStatus || status != .ready || endsTurn)
        )
        if marksUnread { splitWindows.onUnseenUpdate(id) }
        if endsTurn, status == .ready, cause != .notStarted { markStoppedTurn(of: id, at: timestamp) }
        if !isRunning(id) { conversationArchive.turnEnded(id) }
        sessionTools.reportedToParent.remove(id)
        sessionTools.activePersonTurnSessionIDs.remove(id)
        sessionTools.refuseApprovals(of: id)
        if follows.contains(.toolChanges), !isInTurn(id) {
            let keepsHandoffs = status == .ready && !continuations.stoppedByPerson.contains(id)
            agentTools?.taskTurnEnded(id, keepsBrowserHandoffs: keepsHandoffs)
        }
        let wasStopped = continuations.stoppedTurns.remove(id) != nil || continuations.stoppedByPerson.contains(id)
        if endsTurn {
            coordinationLog.record(.init(event: "turn-ended", task: id.uuidString,
                                         harness: store.sessions.first { $0.id == id }?.harness.rawValue,
                                         reason: cause.rawValue, status: status.rawValue))
            let ending: ScheduledTaskRun.Ending = status == .failed ? .failed
                : wasStopped ? .stopped : .completed
            if scheduledTasks.turnEnded(in: id, at: timestamp, as: ending) {
                taskWorkspaces.browserClient()?.scheduledRunEnded(forSession: id)
            }
        }
        if follows.contains(.routingEvaluation), endsTurn, !isIdleCompaction {
            recordTurnForRoutingEvaluation(id, status: status, at: timestamp)
            refreshBrowserWaits()
        }
        if follows.contains(.approvalNotifications) { withdrawAnsweredApprovalNotifications(for: id) }
        if follows.contains(.notification), follows.contains(.unreadMark), !isIdleCompaction {
            await postBackgroundNotification(for: id, status: status, detail: notificationDetail, isMessageUnsent: isMessageUnsent)
        }
        if (follows.contains(.queue) && status == .ready) || (cause == .notStarted && followUps.takeHeldByStart(id)) {
            scheduleFollowUpDrain(for: id)
        }
        if follows.contains(.autoFix) { pullRequestDetails.taskBecameIdle(id) }
        if follows.contains(.toolChanges) { simulatorTools.taskTurnEnded(id) }
        taskMayHaveSettled(id)
        if cause != .notStarted { retryUndeliveredReplies(to: id) }
        if let parentID = store.sessions.first(where: { $0.id == id })?.parentTaskID {
            taskMayHaveSettled(parentID)
        }
        if sessionTools.pendingTurnReport(for: id) != nil, !sessionTools.hasTurnEndWatcher(for: id) {
            watchForTurnEndReport(of: id)
        }
        if follows.contains(.accountMove) {
            continuations.switchAccountAfterTurn(id)
            considerAccountMoveAfterTurn(id)
        }
        if follows.contains(.contextLimit), continuations.contextLimitRestarts[id] != nil {
            Task { await continuations.restartForContextLimit(id) }
        }
        if follows.contains(.contextLimit), suggestionRestarts.contains(id) {
            Task { await restartToSuggest(id) }
        }
        if follows.contains(.shellOutput) { scheduleShellDelivery(for: id) }
        if follows.contains(.dueConnectionResumes), continuations.connectionResumes[id]?.isDue == true {
            continuations.continueDueConnectionResumes()
        }
        if follows.contains(.idleCompaction), !isIdleCompaction, status == .ready || status == .failed {
            armIdleCompaction(for: id)
        }
    }

    private func markStoppedTurn(of id: UUID, at date: Date) {
        guard continuations.stoppedByPerson.contains(id),
              store.sessions.first(where: { $0.id == id })?.harness != .codex,
              let last = transcriptBuilders[id]?.entries.last, last.turnStoppedAt == nil else { return }
        mutateTranscript(for: id, publishImmediately: true) { $0.markTurnStopped(at: date) }
    }

    private static func endsProviderRetry(_ payload: HarnessEventPayload) -> Bool {
        switch payload {
        case .providerRetrying, .rateLimitUpdated, .usageUpdated, .providerCapabilitiesChanged,
             .sessionStatusChanged(.running), .nextMessageSuggestion:
            false
        default:
            true
        }
    }

    private func recordRateLimit(_ limit: HarnessRateLimit, for sessionID: UUID) {
        guard let session = store.sessions.first(where: { $0.id == sessionID }),
              session.harness == .claudeCode else { return }
        if limit.status == .warning, !limit.isUsingOverage {
            if rateLimitWarningBySessionID[sessionID] != limit { rateLimitWarningBySessionID[sessionID] = limit }
        } else if rateLimitWarningBySessionID[sessionID] != nil {
            rateLimitWarningBySessionID.removeValue(forKey: sessionID)
        }
        connections.recordRateLimit(limit, for: session.connection)
    }

    private func keepAnnouncedPermissionMode(for sessionID: UUID) async {
        guard let session = store.sessions.first(where: { $0.id == sessionID }),
              session.harness == .claudeCode,
              let mode = providerCapabilitiesBySessionID[sessionID]?.selectors
                .first(where: { $0.id == ClaudeLaunchOption.permissionMode })?.currentValue,
              ClaudePermissionMode.selectable.contains(mode),
              mode != session.providerOptions[ClaudeLaunchOption.permissionMode] ?? ClaudePermissionMode.manual
        else { return }
        try? await store.updateProviderOption(id: sessionID, optionID: ClaudeLaunchOption.permissionMode, value: mode)
    }

    private func reloadAttachedProviderCapabilities(for sessionID: UUID) async {
        guard let session = store.sessions.first(where: { $0.id == sessionID }),
              session.harness != .codex,
              isAttached(session.id),
              supportsLiveProviderControls(session.harness) else { return }
        await loadProviderCapabilities(for: session)
    }

    private func clearBackgroundNotificationDeduplication(for sessionID: UUID) {
        let prefix = "\(sessionID.uuidString):"
        let open = Set(sessionToolRequests(in: sessionID).map(\.id))
        let told = Set(open.map { "\(prefix)\(SessionStatus.waitingForApproval.rawValue):\($0)" })
        notifiedBackgroundStates = notifiedBackgroundStates.filter { !$0.hasPrefix(prefix) || told.contains($0) }
        dockAttention?.forgetApprovals(in: sessionID, except: open)
    }

    func notifyOfHeldRequest(_ requestID: String, in sessionID: UUID) async {
        guard let session = store.sessions.first(where: { $0.id == sessionID }),
              pendingApproval(requestID, in: session) != nil else { return }
        await postBackgroundNotification(for: sessionID, status: .waitingForApproval, asking: requestID)
    }

    private func postBackgroundNotification(
        for sessionID: UUID,
        status: SessionStatus,
        detail: String? = nil,
        isMessageUnsent: Bool = false,
        asking askedID: String? = nil
    ) async {
        guard let session = store.sessions.first(where: { $0.id == sessionID }) else { return }
        let request = status == .waitingForApproval
            ? askedID.flatMap { pendingApproval($0, in: session) } ?? newestPendingApproval(in: session) : nil
        guard let kind = TaskNotificationKind(status, asksQuestion: request?.asksQuestion == true),
              kind.notifies(whileShown: isSessionVisible(sessionID), in: preferences),
              status != .completed || announcesCompletion(of: session) else { return }
        let requestID = request?.id
        let key = "\(sessionID.uuidString):\(status.rawValue)" + (requestID.map { ":\($0)" } ?? "")
        guard notifiedBackgroundStates.insert(key).inserted else { return }

        let asking = request == nil ? nil : AppModelRemoteBridge.requestSummary(of: session, in: self, requestID: requestID)
            .flatMap(\.summary).map { "\(session.title): \($0)" }
        let title: String
        let body: String
        switch status {
        case .waitingForApproval where kind == .question:
            title = L10n.string("Task has a question")
            body = asking ?? L10n.format("%@ is waiting for your answer.", session.title)
        case .waitingForApproval:
            title = L10n.string("Task needs your attention")
            body = asking ?? L10n.format("%@ is waiting for approval.", session.title)
        case .completed:
            title = L10n.string("Task completed")
            body = L10n.format("%@ finished.", session.title)
        case .failed where isMessageUnsent:
            title = L10n.string("Message not sent")
            body = detail.map { "\(session.title): \(Self.shownFailure($0))" } ?? session.title
        case .failed:
            title = L10n.string("Task failed")
            body = detail.map { L10n.format("%@ failed: %@", session.title, Self.shownFailure($0)) }
                ?? L10n.format("%@ failed.", session.title)
        case .ready, .running:
            return
        }
        guard (await systemNotificationCenter.authorization()).isDeliverable, await alertsOnThisComputer() else { return }
        guard let current = store.sessions.first(where: { $0.id == sessionID }),
              kind.notifies(whileShown: isSessionVisible(sessionID), in: preferences) else { return }
        let identifier = "yardlet-session-\(sessionID.uuidString)-\(status.rawValue)"
            + (requestID.map { "-\($0)" } ?? "")
        var offersAllowOnce = false
        if status == .waitingForApproval {
            guard current.status == .waitingForApproval || sessionToolWaitsForPerson(in: sessionID) else { return }
            offersAllowOnce = requestID.flatMap { pendingApproval($0, in: current)?.allowOnce } != nil
            approvalNotificationIDs[sessionID, default: [:]][requestID ?? ""] = identifier
        }
        await systemNotificationCenter.post(SystemNotification(
            title: title,
            body: body,
            identifier: identifier,
            target: SystemNotificationTarget(sessionID: sessionID, requestID: requestID),
            offersAllowOnce: offersAllowOnce,
            showsWhileActive: kind.showsWhileActive(drawn: isSessionDrawn(sessionID), in: preferences)
        ))
    }

    func mutateTranscript(
        for sessionID: UUID,
        publishImmediately: Bool,
        _ mutation: (inout TranscriptBuilder) -> Void
    ) {
        flushTranscriptDeltas(for: sessionID)
        var builder = transcriptBuilders.removeValue(forKey: sessionID) ?? TranscriptBuilder()
        mutation(&builder)
        transcriptBuilders[sessionID] = builder
        if publishImmediately {
            publishTranscript(for: sessionID)
        } else {
            scheduleTranscriptPublication(for: sessionID)
        }
    }

    private func endTranscriptRuntime(for sessionID: UUID) {
        flushTranscriptDeltas(for: sessionID)
        transcriptPublicationTasks.removeValue(forKey: sessionID)?.cancel()
        transcriptBuilders[sessionID]?.endRuntime()
        guard transcriptBuilders[sessionID]?.hasUnpublishedChange == true else { return }
        publishTranscript(for: sessionID)
    }

    func hasBackgroundTasks(_ sessionID: UUID) -> Bool {
        !backgroundTasks(of: sessionID).isEmpty
    }

    func backgroundTasks(of sessionID: UUID) -> [BackgroundTasksProjection.Row] {
        guard let entries = transcripts[sessionID] else { return [] }
        return BackgroundTasksProjection(entries: transcriptTurns.runningActivities(in: entries, of: sessionID)).rows
    }

    private enum PendingTranscriptDelta {
        case answer(String)
        case reasoning(String)
    }

    private func noteProviderActivity(_ sessionID: UUID, at date: Date) {
        if continuations.restartResumesAwaitingWork.contains(sessionID) { continuations.restartResumeStarted(sessionID) }
        if let known = providerActivityBySessionID[sessionID], known >= date { return }
        providerActivityBySessionID[sessionID] = date
    }

    private static func changesTranscript(_ payload: HarnessEventPayload) -> Bool {
        switch payload {
        case .sessionStarted, .sessionStatusChanged, .usageUpdated, .providerCapabilitiesChanged,
             .rateLimitUpdated, .providerRetrying, .followUpDelivery, .nextMessageSuggestion, .providerStartedTurn,
             .turnCutOff:
            false
        default:
            true
        }
    }

    private func enqueueTranscriptDelta(_ delta: PendingTranscriptDelta, for sessionID: UUID) {
        switch delta {
        case let .answer(text), let .reasoning(text):
            guard !text.isEmpty else { return }
        }
        pendingTranscriptDeltas[sessionID, default: []].append(delta)
    }

    func heldTranscript(of sessionID: UUID) -> [TranscriptEntry]? {
        flushTranscriptDeltas(for: sessionID)
        return transcriptBuilders[sessionID]?.entries
    }

    func flushTranscriptDeltas(for sessionID: UUID) {
        guard let chunks = pendingTranscriptDeltas.removeValue(forKey: sessionID),
              !chunks.isEmpty else { return }
        var builder = transcriptBuilders.removeValue(forKey: sessionID) ?? TranscriptBuilder()
        var run: [String] = []
        var runIsReasoning = false
        func applyRun() {
            guard !run.isEmpty else { return }
            let text = run.joined()
            builder.apply(runIsReasoning ? .reasoningDelta(text) : .assistantDelta(text))
            run.removeAll(keepingCapacity: true)
        }
        for chunk in chunks {
            switch chunk {
            case let .answer(text):
                if runIsReasoning { applyRun() }
                runIsReasoning = false
                run.append(text)
            case let .reasoning(text):
                if !runIsReasoning { applyRun() }
                runIsReasoning = true
                run.append(text)
            }
        }
        applyRun()
        transcriptBuilders[sessionID] = builder
    }

    private func publishWaitingTranscripts() {
        for id in Set(pendingTranscriptDeltas.keys).union(transcriptPublicationTasks.keys) { publishTranscript(for: id) }
    }

    func keepStreamedAnswers() {
        publishWaitingTranscripts()
        for (id, state) in codexPresentations.dictionary {
            if codexItemSaveTasks[id] != nil { persistCodexTimelineItems(state, for: id) }
            if codexSnapshotCheckpointTasks[id] != nil { checkpointCodexTranscript(state, for: id, immediately: true) }
        }
    }

    func finishStreamedAnswers() {
        keepStreamedAnswers()
        codexTimelineItemRepository.flush()
        transcriptSnapshots.flush()
    }

    func finishSavingCodexRequests() {
        codexPendingRequestRepository.flush()
    }

    static let transcriptPublicationInterval: Duration = .milliseconds(100)

    private func scheduleTranscriptPublication(for sessionID: UUID) {
        guard transcriptPublicationTasks[sessionID] == nil else { return }
        transcriptPublicationTasks[sessionID] = Task { [weak self] in
            try? await Task.sleep(for: Self.transcriptPublicationInterval)
            guard !Task.isCancelled else { return }
            self?.publishTranscript(for: sessionID)
        }
    }

    private func publishTranscript(for sessionID: UUID, archivesChange: Bool = true) {
#if DEBUG
        let eventStart = EventCostLog.start()
        defer { EventCostLog.record(.transcriptPublication, since: eventStart) }
#endif
        transcriptPublicationTasks.removeValue(forKey: sessionID)?.cancel()
        flushTranscriptDeltas(for: sessionID)
        let entries = transcriptBuilders[sessionID]?.entries ?? []
        let hasLiveCodex = codexPresentationBySessionID[sessionID]?.activeTurnID != nil
        var takenChange: TranscriptChange?
        if !hasLiveCodex {
            let running = transcriptBuilders[sessionID]?.runningActivityEntries
            if let change = transcriptBuilders[sessionID]?.takeChange() {
                takenChange = change
                transcriptTurns.willPublish(change, runningActivities: running, for: sessionID)
            }
            transcripts[sessionID] = entries
            publicationCounts.transcripts += 1
            if store.selectedSessionID != sessionID { publicationCounts.backgroundTranscripts += 1 }
        }
        guard !entries.isEmpty else { return }
        if codexPresentationBySessionID[sessionID]?.thread != nil, !archivesTranscript(of: sessionID) { return }
        guard !store.isTemporary(sessionID) else { return }
        transcriptSnapshots.scheduleSave(entries, for: sessionID)
        if archivesChange {
            syncTranscriptToArchive(entries, change: takenChange, for: sessionID)
        }
    }

    func conversationSearch() -> ConversationSearchMemo {
        let search = ConversationSearchMemo { [weak self] id in
            ConversationSearchMemo.Conversation(transcript: self?.transcripts.unobservedValue(for: id),
                                                codex: self?.codexPresentations.unobservedValue(for: id))
        }
        conversationSearches.removeAll { $0.search == nil }
        conversationSearches.append(WeakConversationSearch(search: search))
        return search
    }

    func transcript(for id: UUID) -> TranscriptTurns {
        guard let entries = transcriptBySessionID[id], !entries.isEmpty else { return .empty }
        return transcriptTurns.turns(entries, of: id)
    }

    func railEntries(for id: UUID) -> [TranscriptEntry] {
        transcripts.willRead?(id)
        _ = transcriptTurns.railChanges[id]
        guard let entries = transcripts.unobservedValue(for: id), !entries.isEmpty else { return [] }
        return transcriptTurns.turns(entries, of: id).railEntries
    }

    private static let transcriptsReadAtOnce = 24

    private func loadPersistedTranscripts(_ ids: [UUID]) async {
        var next = ids.startIndex
        while next < ids.endIndex {
            let end = min(next + Self.transcriptsReadAtOnce, ids.endIndex)
            let unread = ids[next..<end].filter(transcriptBuilders.isUnread)
            next = end
            guard !unread.isEmpty else { continue }
            let restored = await transcriptSnapshots.restore(unread, transcriptRestoring(unread))
            for id in unread where transcriptBuilders.isUnread(id) { showPersistedTranscript(restored[id], for: id) }
        }
    }

    private func showPersistedTranscript(_ builder: TranscriptBuilder?, for id: UUID) {
        guard var builder, store.session(id) != nil else {
            transcriptBuilders.fill(id, with: nil)
            return
        }
        _ = builder.takeChange()
        transcriptBuilders.fill(id, with: builder)
        transcripts[id] = builder.entries
    }

    private func transcriptRestoring(_ ids: [UUID]) -> TranscriptSnapshotWriter.Restore<TranscriptBuilder> {
        let ids = Set(ids)
        var grokSessions: [UUID: (providerSessionID: String, root: URL)] = [:]
        for session in store.sessions where session.harness == .grokBuild && ids.contains(session.id) {
            guard let providerSessionID = session.providerSessionID else { continue }
            grokSessions[session.id] = (providerSessionID,
                                        ProviderSessionTitlePaths.live().forAccount(session.connection).grokSessionsRoot)
        }
        return { [grokSessions] id, saved in
            var repaired: [TranscriptEntry]?
            if let grok = grokSessions[id] {
                repaired = GrokTranscriptSnapshotProjection.repairedEntries(
                    providerSessionID: grok.providerSessionID, existing: saved, grokSessionsRoot: grok.root
                )
            }
            let entries = repaired ?? saved
            return (entries.isEmpty ? nil : TranscriptBuilder(entries: entries), repaired)
        }
    }

    private func loadPersistedGrokSessionMetadata() async {
        for session in store.sessions where session.harness == .grokBuild {
            await refreshPersistedGrokSessionMetadata(for: session)
        }
    }

    private func refreshPersistedGrokSessionMetadata(for session: SessionRecord) async {
        guard session.harness == .grokBuild,
              let providerSessionID = session.providerSessionID else { return }
        let root = ProviderSessionTitlePaths.live().forAccount(session.connection).grokSessionsRoot
        let snapshot = await Task.detached(priority: .utility) {
            GrokSessionMetadataProjection.snapshot(providerSessionID: providerSessionID, grokSessionsRoot: root)
        }.value
        guard store.sessions.contains(where: { $0.id == session.id }),
              let snapshot else { return }
        if let usage = snapshot.usage {
            providerUsageBySessionID[session.id] = mergedUsage(
                newest: usage,
                fallback: providerUsageBySessionID[session.id]
            )
        }
        if !isAttached(session.id),
           let state = snapshot.detachedCapabilityState {
            providerCapabilitiesBySessionID[session.id] = state
        }
    }

    private func mergedUsage(
        newest: HarnessProtocolUsage,
        fallback: HarnessProtocolUsage?
    ) -> HarnessProtocolUsage {
        let keepsLimit = newest.contextBreakdown == nil && fallback?.contextBreakdown?.autoCompactSource == "env"
        return HarnessProtocolUsage(
            inputTokens: newest.inputTokens ?? fallback?.inputTokens,
            cachedInputTokens: newest.cachedInputTokens ?? fallback?.cachedInputTokens,
            outputTokens: newest.outputTokens ?? fallback?.outputTokens,
            reasoningTokens: newest.reasoningTokens ?? fallback?.reasoningTokens,
            totalCostUSD: newest.totalCostUSD ?? fallback?.totalCostUSD,
            contextWindowTokens: keepsLimit ? fallback?.contextWindowTokens
                : newest.contextWindowTokens ?? fallback?.contextWindowTokens,
            contextUsedTokens: newest.contextUsedTokens ?? fallback?.contextUsedTokens,
            extensionValues: newest.extensionValues.isEmpty
                ? fallback?.extensionValues ?? [:]
                : newest.extensionValues,
            contextBreakdown: newest.contextBreakdown ?? fallback?.contextBreakdown,
            contextWindowModel: newest.contextWindowModel ?? fallback?.contextWindowModel
        )
    }

    private func loadSavedContextUsage() async {
        guard let saved = try? await store.loadContextUsage(), !saved.isEmpty else { return }
        for session in store.sessions {
            guard let snapshot = saved[session.id], snapshot.providerSessionID == session.providerSessionID else {
                continue
            }
            savedContextUsage[session.id] = snapshot
            guard !liveContextUsageSessionIDs.contains(session.id) else { continue }
            if session.harness == .codex {
                if let codex = snapshot.codex { restoredCodexTokenUsageBySessionID[session.id] = codex }
            } else if let usage = snapshot.provider, providerUsageBySessionID[session.id] == nil {
                providerUsageBySessionID[session.id] = usage
            }
        }
    }

    private func keepLiveContextUsage(_ usage: HarnessProtocolUsage, for id: UUID) {
        liveContextUsageSessionIDs.insert(id)
        if let model = usage.contextWindowModel, let window = usage.contextWindowTokens,
           usage.contextBreakdown?.autoCompactSource != "env",
           store.sessions.first(where: { $0.id == id })?.harness == .claudeCode {
            modelCatalogs.recordClaudeContextWindow(window, model: model)
        }
        saveContextUsage(for: id)
    }

    private func refreshCodexRailState(for id: UUID) {
        let state = codexRailReads.state(of: codexPresentations[id], for: id)
        if codexRailStates[id] != state { codexRailStates[id] = state }
    }

    func codexSubagentThreads(of id: UUID) -> Set<String> {
        codexRailReads.subagentThreads(of: id)
    }

    private func keepCodexTokenUsage(for id: UUID) {
        guard let usage = codexPresentations[id]?.thread?.turns.last(where: { $0.tokenUsage != nil })?.tokenUsage,
              savedContextUsage[id]?.codex != usage else { return }
        liveContextUsageSessionIDs.insert(id)
        saveContextUsage(for: id)
    }

    private func shownCodexTokenUsage(for id: UUID) -> CodexThreadTokenUsage? {
        codexPresentations[id]?.thread?.turns.last(where: { $0.tokenUsage != nil })?.tokenUsage
            ?? restoredCodexTokenUsageBySessionID[id]
    }

    private func saveContextUsage(for id: UUID) {
        guard let session = store.sessions.first(where: { $0.id == id }) else { return }
        let isCodex = session.harness == .codex
        let snapshot = TaskContextUsageSnapshot(
            providerSessionID: session.providerSessionID, recordedAt: Date(),
            provider: isCodex ? nil : providerUsageBySessionID[id],
            codex: isCodex ? shownCodexTokenUsage(for: id) : nil)
        guard !snapshot.isEmpty else { return }
        if let saved = savedContextUsage[id], saved.providerSessionID == snapshot.providerSessionID,
           saved.provider == snapshot.provider, saved.codex == snapshot.codex { return }
        savedContextUsage[id] = snapshot
        let previous = contextUsageSaves[id]
        contextUsageSaves[id] = Task { [store] in
            await previous?.value
            try? await store.saveContextUsage(snapshot, for: id)
        }
    }

    private func adoptClaudeHistoryContextUsage(_ read: ClaudeTranscriptContextUsage, for source: SessionRecord) {
        guard let session = matchingSession(source), handlesBySessionID[session.id] == nil,
              !liveContextUsageSessionIDs.contains(session.id) else { return }
        if let saved = savedContextUsage[session.id], saved.providerSessionID == session.providerSessionID,
           saved.provider?.contextUsedTokens != nil,
           read.timestamp.map({ $0 <= saved.recordedAt }) ?? true { return }
        let chosen = ClaudeLaunchOption.launchModel(session.providerOptions[ClaudeLaunchOption.model])
            ?? modelCatalogs.defaults(for: .claudeCode, connection: session.connection,
                                      workspaceURL: session.workspaceURL)?.model
        let current = providerUsageBySessionID[session.id]
        let limit = ClaudeLaunchOption.contextLimitTokens(session.providerOptions[ClaudeLaunchOption.contextLimit])
            ?? claudeDefaultContextLimit
        guard let modelWindow = read.model.flatMap({
                  modelCatalogs.claudeContextWindow(forResponseModel: $0, chosenModel: chosen)
              }) ?? current?.contextWindowTokens, case let window = min(modelWindow, limit ?? modelWindow), window > 0,
              current?.contextUsedTokens != read.usedTokens || current?.contextWindowTokens != window else { return }
        providerUsageBySessionID[session.id] = HarnessProtocolUsage(
            inputTokens: nil, cachedInputTokens: nil, outputTokens: nil, reasoningTokens: nil, totalCostUSD: nil,
            contextWindowTokens: window, contextUsedTokens: read.usedTokens, extensionValues: [:],
            contextWindowModel: read.model)
        saveContextUsage(for: session.id)
    }

    private func readCodexRolloutTokenUsage(for source: SessionRecord) async {
        guard let session = matchingSession(source), session.harness == .codex,
              handlesBySessionID[session.id] == nil, !liveContextUsageSessionIDs.contains(session.id),
              let path = codexRolloutPathBySessionID[session.id] else { return }
        let file = URL(filePath: path)
        let usage = await Task.detached(priority: .utility) { CodexRolloutTokenUsage.latest(in: file) }.value
        guard let usage, let current = matchingSession(session),
              current.providerSessionID == session.providerSessionID, handlesBySessionID[session.id] == nil,
              !liveContextUsageSessionIDs.contains(session.id),
              restoredCodexTokenUsageBySessionID[session.id] != usage else { return }
        restoredCodexTokenUsageBySessionID[session.id] = usage
        saveContextUsage(for: session.id)
    }

    private func reconcilePersistedProviderTitles() async {
        for session in store.sessions {
            guard !Task.isCancelled else { return }
            await refreshProviderTitle(for: session)
        }
    }

    private func refreshProviderTitle(for session: SessionRecord) async {
        switch ProviderTitleSource(harness: session.harness) {
        case .push:
            return
        case .pull:
            await pullProviderTitle(for: session)
        }
    }

    private func pullProviderTitle(for session: SessionRecord) async {
        guard !isVisualFixture, let snapshot = store.session(session.id),
              snapshot.providerSessionID != nil, snapshot.titleOrigin != .manual else { return }
        if snapshot.titleOrigin == .legacy {
            guard let firstUserMessage = firstUserMessage(for: snapshot.id),
                  snapshot.title == SessionTitleProjection.provisionalTitle(from: firstUserMessage) else { return }
        }
        let refreshID = UUID()
        sessionTitleRefreshes[snapshot.id] = refreshID
        defer {
            if sessionTitleRefreshes[snapshot.id] == refreshID {
                sessionTitleRefreshes.removeValue(forKey: snapshot.id)
            }
        }
        let resolver = sessionTitleResolver
        let providerTitle = await Task.detached(priority: .utility) { resolver(snapshot) }.value
        guard !Task.isCancelled, sessionTitleRefreshes[snapshot.id] == refreshID,
              let current = store.session(snapshot.id),
              current.providerSessionID == snapshot.providerSessionID,
              current.environmentScope == snapshot.environmentScope,
              current.titleOrigin == snapshot.titleOrigin,
              current.title == snapshot.title else { return }
        await adoptProviderTitle(providerTitle, for: snapshot.id)
    }

    private func scheduleSessionTitleResolution(for sessionID: UUID) {
        guard sessionTitleResolutionTasks[sessionID] == nil,
              let origin = store.sessions.first(where: { $0.id == sessionID })?.titleOrigin,
              origin == .provisional || origin == .automatic else {
            return
        }
        sessionTitleResolutionTasks[sessionID] = Task { [weak self] in
            await self?.resolveSessionTitle(for: sessionID)
        }
    }

    private func resolveSessionTitle(for sessionID: UUID) async {
        defer { sessionTitleResolutionTasks.removeValue(forKey: sessionID) }
        if let snapshot = store.sessions.first(where: { $0.id == sessionID }),
           snapshot.titleOrigin == .automatic {
            await refreshProviderTitle(for: snapshot)
            return
        }
        for attempt in 0...sessionTitleRetryCount {
            guard !Task.isCancelled,
                  let snapshot = store.sessions.first(where: { $0.id == sessionID }),
                  snapshot.titleOrigin == .provisional else { return }
            await refreshProviderTitle(for: snapshot)
            guard store.sessions.first(where: { $0.id == sessionID })?.titleOrigin == .provisional else { return }
            if attempt < sessionTitleRetryCount {
                do {
                    try await Task.sleep(for: sessionTitleRetryInterval)
                } catch {
                    return
                }
            }
        }

        guard !Task.isCancelled,
              let current = store.sessions.first(where: { $0.id == sessionID }),
              current.titleOrigin == .provisional,
              let firstUserMessage = firstUserMessage(for: sessionID) else { return }
        let fallback = SessionTitleProjection.fallbackTitle(
            firstUserMessage: firstUserMessage,
            workspaceURL: current.workspaceURL,
            home: projects.chatWorkspaceHome
        )
        try? await store.renameSession(
            id: sessionID,
            title: fallback,
            titleOrigin: .automatic
        )
    }

    func adoptProviderTitle(_ candidate: String?, for sessionID: UUID) async {
        guard let title = SessionTitleProjection.normalizedProviderTitle(candidate),
              let current = store.session(sessionID) else { return }
        switch current.titleOrigin {
        case .manual:
            return
        case .legacy:
            guard let firstUserMessage = firstUserMessage(for: sessionID),
                  current.title == SessionTitleProjection.provisionalTitle(from: firstUserMessage) else {
                return
            }
        case .automatic, .provider:
            guard !isChainedAcrossHarnesses(current) || hasFallbackTitle(current) else { return }
        case .provisional:
            break
        }
        try? await store.renameSession(
            id: sessionID,
            title: title,
            titleOrigin: .provider,
            updatesRecency: false
        )
    }

    private func hasFallbackTitle(_ record: SessionRecord) -> Bool {
        guard record.titleOrigin == .automatic, let message = firstUserMessage(for: record.id) else { return false }
        return record.title == SessionTitleProjection.fallbackTitle(
            firstUserMessage: message, workspaceURL: record.workspaceURL, home: projects.chatWorkspaceHome)
    }

    private func firstUserMessage(for sessionID: UUID) -> String? {
        let entries = transcriptBuilders[sessionID]?.entries ?? transcriptBySessionID[sessionID] ?? []
        for entry in entries {
            if case let .user(text, _) = entry.content, entry.origin == nil,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return TaskMessage.parse(text)?.body ?? ClaudeBashMessage.summary(of: text) ?? text
            }
        }
        return nil
    }

    static let codexTranscriptCheckpointInterval: Duration = .seconds(1)

    private func checkpointCodexTranscript(_ state: CodexTaskState, for id: UUID, immediately: Bool) {
        if immediately || state.activeTurnID == nil {
            codexSnapshotCheckpointTasks.removeValue(forKey: id)?.cancel()
            persistCodexTranscriptSnapshot(state, for: id)
        } else if codexSnapshotCheckpointTasks[id] == nil {
            codexSnapshotCheckpointTasks[id] = Task { [weak self] in
                try? await Task.sleep(for: Self.codexTranscriptCheckpointInterval)
                guard !Task.isCancelled, let self else { return }
                self.codexSnapshotCheckpointTasks.removeValue(forKey: id)
                if let latest = self.codexPresentationBySessionID[id] {
                    self.persistCodexTranscriptSnapshot(latest, for: id)
                }
            }
        }
    }

    private func persistCodexTranscriptSnapshot(_ state: CodexTaskState, for sessionID: UUID) {
        guard state.thread != nil, !store.isTemporary(sessionID) else { return }
        if savesCodexTranscript(of: sessionID) {
            let ranges = codexRanges(beside: state, of: sessionID)
            let said = ranges == nil ? [] : transcriptBySessionID[sessionID] ?? []
            transcriptSnapshots.saveSoon(for: sessionID) {
                ChainedConversation.snapshot(codex: CodexTranscriptSnapshotProjection.entries(from: state), keeping: said,
                                             codexRanges: ranges)
            }
        }
        syncCodexStateToArchive(state, for: sessionID)
    }

    func loadPersistedFollowUps() {
        followUps.load(for: store.sessions.filter { FollowUpPolicy(harness: $0.harness) != nil }.map(\.id))
        pendingShellDeliveries = Dictionary(uniqueKeysWithValues: store.sessions.compactMap { session in
            guard session.harness == .claudeCode else { return nil }
            let deliveries = followUps.savedShellDeliveries(for: session.id)
            return deliveries.isEmpty ? nil : (session.id, deliveries)
        })
    }

    private func mergePersistedCodexServerRequests(
        into state: inout CodexTaskState,
        for sessionID: UUID
    ) {
        let existing = Set(state.serverRequestsByID.keys)
        for request in codexPendingRequestRepository.load(for: sessionID) where !existing.contains(request.id) {
            state.serverRequestsByID[request.id] = request.state
        }
    }

    private func persistCodexServerRequests(
        _ state: CodexTaskState,
        for sessionID: UUID
    ) {
        let requests = state.serverRequestsByID.values
            .map(CodexPendingServerRequest.init).sorted { $0.id < $1.id }
        guard savedCodexRequests[sessionID] != requests else { return }
        savedCodexRequests[sessionID] = requests
        if requests.isEmpty {
            codexPendingRequestRepository.remove(for: sessionID)
        } else {
            codexPendingRequestRepository.save(requests, for: sessionID)
        }
    }

    private func mergePersistedCodexTimelineItems(
        into state: inout CodexTaskState,
        for sessionID: UUID
    ) {
        codexPersistedTimelines[sessionID, default: CodexPersistedTimeline()].merge(
            codexTimelineItemRepository.load(for: sessionID), into: &state)
    }

    private func persistCodexTimelineItems(
        _ state: CodexTaskState,
        for sessionID: UUID,
        deferringStreamedContent: Bool = false
    ) {
        let bounded = codexPersistedTimelines[sessionID, default: CodexPersistedTimeline()].items(from: state)
        if let saved = savedCodexItems[sessionID], let timeline = codexPersistedTimelines[sessionID],
           timeline.lastChange != .cards {
            if timeline.isLastWindow(saved) {
                codexItemSaveTasks.removeValue(forKey: sessionID)?.cancel()
                return
            }
            if deferringStreamedContent {
                guard codexItemSaveTasks[sessionID] == nil else { return }
                codexItemSaveTasks[sessionID] = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled, let self else { return }
                    self.codexItemSaveTasks.removeValue(forKey: sessionID)
                    if let latest = self.codexPresentationBySessionID[sessionID] {
                        self.persistCodexTimelineItems(latest, for: sessionID)
                    }
                }
                return
            }
        }
        codexItemSaveTasks.removeValue(forKey: sessionID)?.cancel()
        savedCodexItems[sessionID] = bounded
        if bounded.isEmpty {
            codexTimelineItemRepository.remove(for: sessionID)
        } else {
            codexTimelineItemRepository.save(bounded, for: sessionID)
        }
    }

    private func loadPersistedCodexHistorySelections() {
        codexHistorySelectionBySessionID = Dictionary(
            uniqueKeysWithValues: store.sessions.compactMap { session in
                guard session.harness == .codex,
                      let selection = codexHistorySelectionRepository.load(for: session.id) else {
                    return nil
                }
                return (session.id, selection)
            }
        )
    }

    private func isSignedOut(_ harness: HarnessKind, connection: ProviderConnection?) async -> Bool {
        guard ProviderSignIn.readingDecidesTurns(harness) else { return false }
        let account = connections.choice(for: harness, connection: connection)
        guard account.snapshot?.state == .signedOut else { return false }
        await connections.check(account, policy: .refresh, runtimeSelections: runtimeSelections)
        return connections.choice(for: harness, connection: connection).snapshot?.state == .signedOut
    }

    private func waitForFirstReading(of harness: HarnessKind, connection: ProviderConnection?) async {
        guard ProviderSignIn.readingDecidesTurns(harness) else { return }
        let deadline = ContinuousClock.now + firstReadingWait
        while ContinuousClock.now < deadline {
            let account = connections.choice(for: harness, connection: connection)
            guard account.snapshot == nil, connections.isChecking(account) else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func recordLocalError(_ message: String, for sessionID: UUID) {
        #if DEBUG
        if CommandLine.arguments.contains("--ui-fixture=lifecycle") {
            NSLog("Lifecycle fixture error: %@", message)
        }
        #endif
        mutateTranscript(for: sessionID, publishImmediately: true) { builder in
            builder.apply(.error(message: message, recoverable: true))
        }
    }

    private func codexProvider(
        for session: SessionRecord
    ) async throws -> (any HarnessAdapter, any CodexCapabilityProviding, HarnessSessionHandle) {
        guard session.harness == .codex else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("This capability is available only for Codex tasks")
            )
        }
        if handlesBySessionID[session.id] == nil {
            try await attach(session, resumesExistingSession: session.providerSessionID != nil)
        }
        guard let adapter = adaptersBySessionID[session.id],
              let provider = adapter as? any CodexCapabilityProviding,
              let handle = handlesBySessionID[session.id]
        else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("Codex capabilities are unavailable for this task")
            )
        }
        return (adapter, provider, handle)
    }

    private func codexProviderLookingStarted(
        for session: SessionRecord
    ) async throws -> (any HarnessAdapter, any CodexCapabilityProviding, HarnessSessionHandle) {
        guard handlesBySessionID[session.id] == nil, await beginStartLook(of: session.id) else {
            return try await codexProvider(for: session)
        }
        do {
            return try await codexProvider(for: session)
        } catch {
            await endStartLook(of: session.id, hasStarted: false)
            throw error
        }
    }

    private func startLookingStarted(
        _ session: SessionRecord, allowing approval: PlanLimit? = nil,
        _ start: (any CodexCapabilityProviding, HarnessSessionHandle) async throws -> Void
    ) async throws -> Bool {
        let (adapter, provider, handle) = try await codexProviderLookingStarted(for: session)
        do {
            guard matchingSession(session, allowingInitialAttachment: true) != nil,
                  !continuations.startLooks.isStopped(session.id) else {
                await endStartLook(of: session.id, hasStarted: false)
                return false
            }
            try checkPlanLimit(session, allowing: approval)
            await keepStartLook(of: session.id)
            try await start(provider, handle)
        } catch {
            await endStartLook(of: session.id, hasStarted: false)
            throw error
        }
        let wasStopped = continuations.startLooks.isStopped(session.id)
        await endStartLook(of: session.id, hasStarted: true)
        if wasStopped { try? await adapter.interrupt(handle) }
        return true
    }

    private func updateCodexActionError(_ error: Error, for sessionID: UUID) {
        guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
        var state = codexCapabilitiesBySessionID[sessionID] ?? .empty
        state.actionMessage = error.localizedDescription
        codexCapabilitiesBySessionID[sessionID] = state
    }

    private func providerCapabilityProvider(
        for session: SessionRecord
    ) async throws -> (any HarnessAdapter, any ProviderCapabilityProviding, HarnessSessionHandle) {
        if handlesBySessionID[session.id] == nil {
            try await attach(session, resumesExistingSession: session.providerSessionID != nil)
        }
        guard let adapter = adaptersBySessionID[session.id],
              let provider = adapter as? any ProviderCapabilityProviding,
              let handle = handlesBySessionID[session.id] else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("This harness does not expose live session controls")
            )
        }
        return (adapter, provider, handle)
    }

    private func unsupportedProviderState(for harness: HarnessKind) -> ProviderCapabilityState {
        ProviderCapabilityState(notes: [L10n.format(
            "%@ preserves its model and mode inside the harness; its current headless protocol does not expose live selectors.",
            harness.displayName
        )])
    }

    private func supportsLiveProviderControls(_ harness: HarnessKind) -> Bool {
        HarnessPresentationPolicy(harness: harness).loadsLiveProviderControls
    }

    private func keepingNegotiatedImageInput(
        _ next: ProviderCapabilityState,
        for sessionID: UUID
    ) -> ProviderCapabilityState {
        var next = next
        let current = providerCapabilitiesBySessionID[sessionID]
        next.acceptsImageInput = next.acceptsImageInput ?? current?.acceptsImageInput
        next.acceptsAudioInput = next.acceptsAudioInput ?? current?.acceptsAudioInput
        return next
    }

    func updateProviderActionError(_ error: Error, for sessionID: UUID) {
        guard store.sessions.contains(where: { $0.id == sessionID }) else { return }
        var state = providerCapabilitiesBySessionID[sessionID] ?? .empty
        state.actionMessage = error.localizedDescription
        providerCapabilitiesBySessionID[sessionID] = state
    }
}

extension AppModel {
    func beginCodexEdit(_ turn: CodexTurnState, in source: SessionRecord) {
        guard let session = matchingSession(source), session.harness == .codex,
              let thread = codexPresentationBySessionID[session.id]?.thread,
              thread.turns.last(where: \.hasNativeUserMessage)?.id == turn.id,
              thread.turns.allSatisfy({ $0.status.isTerminal }), followUps.queue(for: session.id).isEmpty,
              let input = turn.userInputDraft, let providerID = session.providerSessionID, !providerID.isEmpty,
              !isHeld(session, by: TaskBlocker.holdingOffConversationUse) else { return }
        let draft = composerDrafts.tasks.draft(for: session.id)
        guard draft.editState == nil else { return }
        if let refused = harnessSwitchRefusesEdit(of: session, turnAt: turn.startedAt) {
            draft.notice = refused
            return
        }
        let userTurns = thread.turns.filter(\.hasNativeUserMessage)
        var edit = ConversationEditState(session: session, targetID: turn.id,
            previousID: userTurns.dropLast().last?.id, originalText: input.text,
            draft: draft.snapshot, entries: transcriptBySessionID[session.id] ?? [])
        let (words, context) = input.takingOffSentContext
        edit.sentContext = context
        let request = words.codexRequestForEditing
        edit.codexRequestPrefix = request?.requestPrefix
        draft.restore(request?.draft
            ?? TaskMessage.parse(words.text).map { CodexComposerDraft(inputs: [.text($0.body)]) } ?? words)
        draft.editState = edit
        composerDrafts.persistNow()
    }

    func beginClaudeEdit(_ text: String, in source: SessionRecord) async {
        guard let session = matchingSession(source), session.harness == .claudeCode,
              session.status != .running, session.status != .waitingForApproval,
              !isHeld(session, by: TaskBlocker.holdingOffConversationUse) else { return }
        let draft = composerDrafts.tasks.draft(for: session.id)
        guard draft.editState == nil else { return }
        let asked = (transcriptBySessionID[session.id] ?? []).last { if case .user = $0.content { true } else { false } }
        if let refused = harnessSwitchRefusesEdit(of: session, turnAt: asked?.createdAt) {
            draft.notice = refused
            return
        }
        guard let providerID = session.providerSessionID, draft.beginReadingEdit() else { return }
        defer { draft.endReadingEdit() }
        let initial = draft.snapshot
        do {
            let reader = claudeSessionReader(for: session)
            let points = try await Task.detached(priority: .userInitiated) { try reader.conversationPoints(sessionID: providerID) }.value
            let shown = SentContext.words(in: text)
            guard matchingSession(session) != nil, draft.snapshot == initial,
                  let point = points.last, let images = point.imageInputs,
                  case let words = SentContext.words(in: point.text),
                  words == shown || (!words.isEmpty && shown.hasPrefix(words + "\n")
                    && point.hasAttachments && (transcriptBySessionID[session.id] ?? []).last(where: {
                        if case .user = $0.content { true } else { false }
                    })?.content == .user(text: text)) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("This message can no longer be edited."))
            }
            var edit = ConversationEditState(session: session, targetID: point.id,
                previousID: point.previousAssistantID, originalText: point.text,
                draft: initial, entries: transcriptBySessionID[session.id] ?? [])
            edit.originalInputFingerprint = point.inputFingerprint
            edit.sentContext = SentContext.split(point.text)?.context
            draft.restore(.init(inputs: [.text(TaskMessage.parse(words)?.body ?? words)] + images))
            draft.editState = edit
            composerDrafts.persistNow()
        } catch { draft.notice = error.localizedDescription }
    }

    enum ConversationEditStart {
        case codexTurn(CodexTurnState)
        case claudeMessage(String)
    }

    func editMessage(_ start: ConversationEditStart, to text: String, in source: SessionRecord) async -> String? {
        let refused = L10n.string("This message can no longer be edited.")
        guard let session = matchingSession(source) else { return refused }
        if let limit = planLimit(for: session) { return limit.message }
        let draft = composerDrafts.tasks.draft(for: session.id)
        guard draft.editState == nil else { return L10n.string("A message is being edited in this task.") }
        let kept = draft.snapshot
        let notice = draft.notice
        switch start {
        case let .codexTurn(turn): beginCodexEdit(turn, in: session)
        case let .claudeMessage(original): await beginClaudeEdit(original, in: session)
        }
        guard let edit = draft.editState else {
            let reason = draft.notice ?? refused
            draft.notice = notice
            return reason
        }
        draft.text = text
        await submitConversationEdit(draft.submission, to: session)
        if let unsent = draft.editState, unsent.id == edit.id {
            let reason = draft.notice ?? refused
            if unsent.preparedProviderSessionID == nil {
                cancelConversationEdit(in: session)
                draft.notice = notice
            }
            return reason
        }
        if draft.isMessageEmpty, !draft.isBashMode {
            draft.text = kept.text
            draft.attachments = kept.attachments
            draft.isBashMode = kept.isBashMode == true
            draft.notice = notice
            composerDrafts.persistNow()
        }
        return nil
    }

    func cancelConversationEdit(in session: SessionRecord) {
        let draft = composerDrafts.tasks.draft(for: session.id)
        guard let edit = draft.editState, edit.preparedProviderSessionID == nil,
              !isHeld(session, by: TaskBlocker.holdingOffConversationUse) else { return }
        draft.apply(.init(text: edit.previousDraftText, attachments: edit.previousDraftAttachments,
                          diffComments: draft.diffComments.isEmpty ? nil : draft.diffComments,
                          browserComments: draft.browserComments.isEmpty ? nil : draft.browserComments))
        composerDrafts.persistNow()
        taskMayHaveSettled(session.id)
        scheduleFollowUpDrain(for: session.id)
        scheduleShellDelivery(for: session.id)
    }

    private func submitConversationEdit(_ submitted: CodexComposerDraft, to source: SessionRecord,
                                        allowing approval: PlanLimit? = nil) async {
        var input = submitted
        let draft = composerDrafts.tasks.draft(for: source.id)
        draft.blockedAction = nil
        if let limit = planLimit(for: source), limit != approval {
            draft.notice = limit.message
            return
        }
        if let refused = harnessSwitchHoldsChanges(source) {
            draft.notice = refused
            return
        }
        guard !input.isEmpty, let initialEdit = draft.editState, let initialSession = matchingSession(source),
              initialEdit.matches(initialSession),
              !isHeld(initialSession, by: TaskBlocker.holdingOffRuntimeUse),
              initialSession.status != .running, initialSession.status != .waitingForApproval else { return }
        await settlePendingTurnReportBeforePersonTurn(for: initialSession.id)
        guard !input.isEmpty, var edit = draft.editState, var session = matchingSession(source), edit.matches(session),
              !isHeld(session, by: TaskBlocker.holdingOffRuntimeUse), session.status != .running, session.status != .waitingForApproval,
              beginConversationChange(of: session.id) else { return }
        sessionTools.activePersonTurnSessionIDs.insert(session.id)
        defer {
            if !isRunning(session.id) { sessionTools.activePersonTurnSessionIDs.remove(session.id) }
            endConversationChange(of: session.id)
        }
        do {
            guard followUps.queue(for: session.id).allSatisfy(\.canWaitForEdit) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("Queued messages are waiting in this task. Send or remove them before you edit this message."))
            }
            composerDrafts.persistNow()
            guard composerDrafts.storageFailure == nil else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("The draft could not be saved. Nothing new will be sent until it is saved."))
            }
            if session.harness == .claudeCode {
                guard case .send = HarnessComposerInputPolicy(harness: .claudeCode).submission(for: input) else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("This edited attachment cannot be sent."))
                }
            }
            input = try await withReadyFiles(input, for: session.harness)
            session = await sessionWithCurrentRuntime(session)
            if edit.preparedProviderSessionID == nil, let planned = edit.plannedProviderSessionID,
               session.providerSessionID == planned {
                guard session.harness == .claudeCode,
                      session.inheritedContext?.nativeForkSource?.providerSessionID == edit.originalProviderSessionID
                        || (edit.previousID == nil && (session.inheritedContext == nil
                            || session.inheritedContext?.nativeConversationOrigin?.providerSessionID == edit.originalProviderSessionID)) else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("This message can no longer be edited."))
                }
                edit.preparedProviderSessionID = planned
                draft.editState = edit
                composerDrafts.persistNow()
            }
            if edit.preparedProviderSessionID == nil {
                if session.harness == .codex {
                    let (adapter, _, handle) = try await codexProvider(for: session)
                    guard let editing = adapter as? any CodexConversationEditing else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("This message can no longer be edited."))
                    }
                    try await editing.prepareConversationEdit(edit, in: handle)
                    guard let current = matchingSession(session), edit.matches(current) else { return }
                    codexTimelineItemRepository.remove(for: session.id)
                    codexPendingRequestRepository.remove(for: session.id)
                    codexHistorySelectionRepository.remove(for: session.id)
                    codexHistorySelectionBySessionID.removeValue(forKey: session.id)
                    edit.preparedProviderSessionID = handle.providerSessionID
                } else if session.harness == .claudeCode {
                    try ClaudeComposerCommands.validateSubmission(input.text,
                        commands: providerCapabilitiesBySessionID[session.id]?.composerCommands ?? [])
                    guard let oldID = session.providerSessionID else { return }
                    let reader = claudeSessionReader(for: session)
                    let points = try await Task.detached(priority: .utility) { try reader.conversationPoints(sessionID: oldID) }.value
                    guard let point = points.last, point.id == edit.targetID, point.text == edit.originalText,
                          point.previousAssistantID == edit.previousID, point.imageInputs != nil,
                          (edit.originalInputFingerprint.map { $0 == point.inputFingerprint } ?? !point.hasAttachments) else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("This message can no longer be edited."))
                    }
                    if handlesBySessionID[session.id] == nil { try await attach(session, resumesExistingSession: true) }
                    guard let adapter = adaptersBySessionID[session.id], let handle = handlesBySessionID[session.id],
                          let quiescing = adapter as? any HarnessConversationQuiescing else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("This message can no longer be edited."))
                    }
                    try await quiescing.requireReadyForRewind(in: handle)
                    guard let current = matchingSession(session), edit.matches(current) else { return }
                    let newID = edit.plannedProviderSessionID ?? UUID().uuidString.lowercased()
                    edit.plannedProviderSessionID = newID
                    draft.editState = edit
                    composerDrafts.persistNow()
                    guard composerDrafts.storageFailure == nil else {
                        throw HarnessAdapterError.capabilityUnavailable(L10n.string("The draft could not be saved. Nothing new will be sent until it is saved."))
                    }
                    var context = SideChatContext(source: current, entries: point.precedingEntries,
                        nativeForkSource: point.previousAssistantID.map { .init(providerSessionID: oldID, throughMessageID: $0) })
                    context.nativeConversationOrigin = NativeConversationOrigin(session: current)
                    context.isDelivered = true
                    try await store.updateSession(id: session.id, status: .ready, providerSessionID: newID,
                        setProviderSessionID: true, inheritedContext: context, setInheritedContext: true)
                    await detachRuntime(of: session.id, reason: .conversationEdit)?.value
                    transcriptBuilders[session.id] = TranscriptBuilder(entries: point.precedingEntries)
                    publishTranscript(for: session.id, archivesChange: false)
                    edit.preparedProviderSessionID = newID
                    guard let fresh = store.sessions.first(where: { $0.id == session.id }) else { return }
                    session = fresh
                } else { throw HarnessAdapterError.capabilityUnavailable(L10n.string("This message can no longer be edited.")) }
                guard draft.editState?.id == edit.id else { return }
                draft.editState = edit
                composerDrafts.persistNow()
                guard composerDrafts.storageFailure == nil else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("The draft could not be saved. Nothing new will be sent until it is saved."))
                }
            }
            guard let current = store.sessions.first(where: { $0.id == session.id }), edit.matches(current) else { return }
            session = current
            if handlesBySessionID[session.id] == nil { try await attach(session, resumesExistingSession: true) }
            guard let adapter = adaptersBySessionID[session.id], let handle = handlesBySessionID[session.id] else { return }
            if session.harness == .codex, let editing = adapter as? any CodexConversationEditing {
                try await editing.prepareConversationEdit(edit, in: handle)
            }
            let retained = edit.originalEntries
            let boundary = retained.lastIndex { if case .user = $0.content { true } else { false } }
            let preceding = boundary.map { Array(retained[..<$0]) } ?? []
            let droppedCount = max(0, retained.count - preceding.count)
            recordConversationArchiveRevision(
                for: session.id,
                kind: .edit,
                affectedItemKey: boundary.map { retained[$0].id.uuidString } ?? edit.targetID,
                droppedCount: droppedCount > 0 ? droppedCount : nil,
                detail: "Edited message",
                rewoundToKey: preceding.last?.id.uuidString ?? ""
            )
            transcriptBuilders[session.id] = TranscriptBuilder(entries: preceding)
            let projected = HarnessUserInput.projecting(input).input
            let isClaude = session.harness == .claudeCode
            let request = edit.codexRequestPrefix.map { input.sendingCodexRequest(after: $0) } ?? input
            let sent = request.sending(context: edit.sentContext)
            mutateTranscript(for: session.id, publishImmediately: true) {
                $0.appendUser(isClaude ? projected.promptText : request.text, images: isClaude ? projected.transcriptImages : [])
            }
            await markSubmissionStarted(for: session.id)
            if let composer = adapter as? any CodexComposerProviding {
                guard await composer.activeTurnID(for: handle) == nil else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("Stop the current turn before editing a message."))
                }
                try checkPlanLimit(session, allowing: approval)
                try await composer.submit(sent, submission: .start, to: handle)
            } else {
                guard case let .send(outgoing) = HarnessComposerInputPolicy(harness: session.harness).submission(for: sent) else {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string("This edited attachment cannot be sent."))
                }
                try checkPlanLimit(session, allowing: approval)
                try await adapter.send(outgoing, to: handle)
            }
            guard store.sessions.contains(where: { $0.id == session.id }), draft.editState?.id == edit.id else { return }
            if draft.submission == submitted { draft.clear() }
            else { draft.editState = nil }
            composerDrafts.persistNow()
            errorBySessionID.removeValue(forKey: session.id)
        } catch {
            if store.sessions.contains(where: { $0.id == source.id }), draft.editState?.id == edit.id {
                draft.notice = error.localizedDescription
                if store.sessions.first(where: { $0.id == source.id })?.status == .running {
                    await turnEnded(source.id, as: .failed, cause: .notStarted, notificationDetail: error.localizedDescription)
                }
            }
        }
    }

    func loadClaudeFilePoints(in source: SessionRecord) async throws -> [ClaudeConversationPoint] {
        guard let session = matchingSession(source), session.harness == .claudeCode, !harnessSwitchIsPending(session),
              let providerID = session.providerSessionID else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is unavailable."))
        }
        let reader = claudeSessionReader(for: session)
        let points = try await Task.detached(priority: .utility) { try reader.conversationPoints(sessionID: providerID) }.value
        guard matchingSession(session) != nil else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is unavailable."))
        }
        return points
    }

    func previewClaudeFiles(pointID: String, in source: SessionRecord) async throws -> FileRewindPreview {
        guard var session = matchingSession(source), session.status != .running,
              session.status != .waitingForApproval, !isHeld(session, by: TaskBlocker.holdingOffConversationUse) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Stop active work before rewinding this conversation."))
        }
        let points = try await loadClaudeFilePoints(in: session)
        guard let point = points.first(where: { $0.id == pointID }) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is unavailable."))
        }
        session = await sessionWithCurrentRuntime(session)
        if handlesBySessionID[session.id] == nil { try await attach(session, resumesExistingSession: true) }
        guard let adapter = adaptersBySessionID[session.id] as? any HarnessFileRewinding,
              let handle = handlesBySessionID[session.id] else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is unavailable."))
        }
        let result = try await adapter.previewFileRewind(userMessageID: point.id, in: handle)
        guard matchingSession(session) != nil else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is unavailable."))
        }
        let hashes = try await Self.fileFingerprints(result.canRewind ? result.filesChanged ?? [] : [], in: session)
        let preview = FileRewindPreview(id: UUID(), session: session, point: point, result: result, fileFingerprints: hashes)
        reviewedFileRewinds[preview.id] = preview
        return preview
    }

    func forgetFileRewindReview(_ id: UUID) {
        reviewedFileRewinds.removeValue(forKey: id)
    }

    private static func fileFingerprints(_ paths: [String], in session: SessionRecord) async throws -> [String: String] {
        try await Task.detached(priority: .userInitiated) {
            try ClaudeSubagentTranscriptReader.fileFingerprints(paths, in: session)
        }.value
    }

    func restoreClaudeFiles(_ preview: FileRewindPreview, authorizing: HarnessFileRestoreAuthorization? = nil) async throws -> HarnessFileRewindResult {
        guard reviewedFileRewinds[preview.id] == preview, let session = matchingSession(preview.session),
              preview.result.canRewind, let files = preview.result.filesChanged,
              session.status != .running, session.status != .waitingForApproval,
              beginConversationChange(of: session.id) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Review the file changes before restoring them."))
        }
        defer { endConversationChange(of: session.id); reviewedFileRewinds.removeValue(forKey: preview.id) }
        guard try await Self.fileFingerprints(files, in: session) == preview.fileFingerprints else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("The file changes have changed. Review them again."))
        }
        let points = try await loadClaudeFilePoints(in: session)
        guard points.contains(where: { $0.id == preview.point.id }),
              let controller = adaptersBySessionID[session.id] as? any HarnessFileRewinding,
              let handle = handlesBySessionID[session.id] else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is unavailable."))
        }
        return try await controller.restoreFiles(userMessageID: preview.point.id, expecting: preview.result, in: handle, authorizing: authorizing)
    }
}
