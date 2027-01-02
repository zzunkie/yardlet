import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteHostModel: Identifiable {
    enum Connection: Equatable {
        case connecting
        case connected(RemoteClientPath)
        case unreachable(retryAt: Date?)
        case removed
        case stopped
    }

    enum Selection: Equatable {
        case none
        case task(String)
        case newTask
        case schedule(String)

        var taskID: String? {
            if case let .task(id) = self { id } else { nil }
        }
    }

    nonisolated let id: String
    private(set) var host: RemoteSavedHost
    @ObservationIgnored private var sidebarMemo: (projects: [RemoteProject], tasks: [RemoteTask], mirror: RemoteSidebarMirror)?
    private(set) var connection: Connection = .stopped
    private(set) var closingReason: String?
    private(set) var hasSnapshot = false
    private(set) var isListCurrent = false
    private(set) var isBehind = false
    private(set) var isLongAway = false
    @ObservationIgnored var awayGrace: Duration = .milliseconds(6500)
    private(set) var isOutOfReach = false
    @ObservationIgnored private var lastPath: RemoteClientPath?
    @ObservationIgnored private var isLineInDoubt = false
    @ObservationIgnored private var behindNotice: Task<Void, Never>?
    static let behindGrace: Duration = .milliseconds(500)
    @ObservationIgnored private(set) var snapshotRequests = 0
    @ObservationIgnored private(set) var snapshotRefusal: RemoteError?
    @ObservationIgnored private(set) var connectionFailure: String?
    private(set) var projects: [RemoteProject] = []
    private(set) var tasks: [RemoteTask] = []
    private(set) var newTask: RemoteNewTask?
    private(set) var newTaskReturns = 0
    private(set) var followUp: RemoteFollowUpMode?
    private(set) var offersSubtasks = false
    private(set) var offersFileRewind = false
    private(set) var offersSchedules = false
    private(set) var offersWorkspaceFiles = false
    private(set) var offersWorkspaceFileWrites = false
    private(set) var offersTaskFiles = false
    private(set) var offersReview = false
    private(set) var offersReviewChanges = false
    private(set) var offersTaskRail = false
    @ObservationIgnored private(set) var offersMessageIDs = false
    @ObservationIgnored private(set) var offersTaskIDs = false
    var taskRailFacts: [String: RemoteRailFacts] = [:]
    var runningRailActions: Set<String> = []
    @ObservationIgnored var askedMergeHeads: [String: String] = [:]
    @ObservationIgnored var forkAsks = RemoteForkAsks()
    let presses = TaskPresses()
    @ObservationIgnored var readingTaskRails: Set<String> = []
    @ObservationIgnored var taskRailReaders: [String: [CheckedContinuation<Void, Never>]] = [:]
    var showsSchedules = false
    let schedules = RemoteHostSchedules()
    let terminals = RemoteTerminalModel()
    private(set) var offersTerminals = false
    private(set) var offersTerminalReattach = false
    let files: RemoteHostFiles
    @ObservationIgnored private(set) var sendsFullConversation = false
    private(set) var selection: Selection = .none
    private(set) var hasLostTask = false
    @ObservationIgnored private var putAwayHere: Set<String> = []
    private(set) var conversations: [String: RemoteConversationModel] = [:]
    var commandError: String? {
        didSet {
            refusedPress = nil
            if refusedTaskID != nil { refusedTaskID = nil }
        }
    }
    private(set) var refusedTaskID: String?
    @ObservationIgnored private var refusedPress: [String]?
    private(set) var nextSteps = false
    private(set) var bankedResets = false
    var archivedTasks: [ArchivedSessionRecord]?
    var archiveProjectNames: [UUID: String] = [:]
    var archiveCursor: String?
    @ObservationIgnored var archivePages = 0
    var readingArchive = false
    @ObservationIgnored var dirtyArchive = false
    var restoringArchived: Set<UUID> = []
    var showsArchive = false
    var renameTask: SessionRecord?
    var renameTitle = ""
    @ObservationIgnored var untakenTitles: [UUID: String] = [:]
    var accountTask: SessionRecord?
    var deleteTask: SessionRecord?
    var archiveProject: WorkspaceGroup?
    var offersHostSettings = false
    var showsSettings = false
    var settingsRequests = 0
    var requestedSettingsSection: String?
    var hostSettings: RemoteHostSettings?
    var readingHostSettings = false
    @ObservationIgnored var dirtyHostSettings = false
    @ObservationIgnored var instructionsSaveTask: Task<Void, Never>?
    @ObservationIgnored var unsavedInstructions: String? {
        didSet {
            guard unsavedInstructions == nil else { return }
            instructionsOnHost = []
            checksHostInstructions = false
        }
    }
    @ObservationIgnored var instructionsOnHost: Set<String> = []
    @ObservationIgnored var checksHostInstructions = false
    @ObservationIgnored var changedHostInstructions: String?
    @ObservationIgnored var refusedInstructions: (text: String, reason: String)?
    @ObservationIgnored var instructionsHeld: String?
    @ObservationIgnored var hostSummaryFollowers = 0
    @ObservationIgnored var hostSummaryRead: Task<Void, Never>?
    @ObservationIgnored var hostSummaryFollowTask: Task<Void, Never>?
    private(set) var taskActions = false
    private(set) var composerExtensions = false
    private(set) var taskControls = false
    private(set) var offersSuggestionOptions = false
    private(set) var offersHarnessSwitch = false
    var taskSettings: [String: [RemoteSetting]] = [:]
    var settingPicks: [String: RemoteSettingPicks] = [:]
    let asks = RemotePresses()
    var composerStates: [String: RemoteComposerState] = [:]
    private(set) var offersBrowser = false
    let browser = RemoteBrowserModel()
    private(set) var offersHostAccounts = false
    var hostAccountsState: RemoteAccountsState?
    @ObservationIgnored var watchingHostAccountsCount = 0
    @ObservationIgnored lazy var remoteConnections: ProviderConnectionStore = makeRemoteConnectionsStore()
    @ObservationIgnored lazy var remoteRuntimeSelections: RuntimeSelectionStore = makeRemoteRuntimeSelectionsStore()
    @ObservationIgnored lazy var remoteConnectorCenter: ConnectorCenter = makeRemoteConnectorCenter()
    @ObservationIgnored lazy var remoteAccountCenterModel: AccountCenterModel = AccountCenterModel(connections: remoteConnections)
    private(set) var offersHostCalendar = false
    var mailCalendarState: RemoteMailCalendarState?
    @ObservationIgnored var mailCalendarReads = 0
    @ObservationIgnored var missedCalendar = false
    @ObservationIgnored var toldCalendarZone: String?
    @ObservationIgnored var mailFiles = RemoteKeptUploads()
    @ObservationIgnored var missedMail = false
    let calendar = CalendarCenter(defaults: nil)
    private(set) var offersHostMail = false
    let mailbox = MailboxCenter(defaults: nil)

    @ObservationIgnored var onAttention: ((RemoteEvent) -> Void)?
    @ObservationIgnored var onWithdrawTaskNotification: ((String) -> Void)?
    private(set) var attentionBadgeCount = 0
    @ObservationIgnored private(set) var attentionTaskIDs = Set<String>()
    @ObservationIgnored var noticeGrace: Duration = .seconds(60)
    @ObservationIgnored private var heldNotices = Set<String>()
    @ObservationIgnored private var noticeEnd: Task<Void, Never>?
    @ObservationIgnored var isWindowInFront = false
    private(set) var reveals = 0
    @ObservationIgnored var readMarks = RemoteReadMarks()
    @ObservationIgnored var readMarking: Task<Void, Never>?
    @ObservationIgnored private(set) var currentConversations: Set<String> = []
    @ObservationIgnored private let connector: RemoteHostConnection
    @ObservationIgnored private let timing: RemoteHostConnection.Timing
    @ObservationIgnored private var snapshotRetry: Task<Void, Never>?
    @ObservationIgnored private var newTaskAsk: Task<Void, Never>?
    private var looksForAgents = false
    @ObservationIgnored var newTaskWaits: [Duration] = [.seconds(3), .seconds(10), .seconds(30)]
    @ObservationIgnored private var newTaskSettlesUntil = Date.distantPast
    @ObservationIgnored var newTaskSettling: TimeInterval = 60
    @ObservationIgnored private let store: RemoteHostStore?
    @ObservationIgnored private let cache: RemoteHostCache?
    @ObservationIgnored private let discovery: RemoteHostDiscovery?
    @ObservationIgnored private var stopDiscovery: (@MainActor @Sendable () -> Void)?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var pending: [String: (RemoteResponse) -> Void] = [:]
    @ObservationIgnored private var nextRequest = 0
    @ObservationIgnored var isPresent = false
    @ObservationIgnored var toldPresence: Bool?
    @ObservationIgnored var hostTakesPresence = false
    @ObservationIgnored var hostTakesPresenceStates = false
    @ObservationIgnored var deskPresence: RemoteDeskPresence?
    @ObservationIgnored var toldDesk: RemoteToldDesk?
    @ObservationIgnored private var outbox: Task<Void, Never>?
    @ObservationIgnored var heldRequests: Task<Void, Never>?
    @ObservationIgnored var heldRequestCount = 0
    @ObservationIgnored private(set) var subscribed: [String] = []
    @ObservationIgnored var rest = RemoteConversationRest()
    @ObservationIgnored var restTimer: Task<Void, Never>?
    @ObservationIgnored var onConversationFollowed: ((String, Bool) -> Void)?
    @ObservationIgnored var deliver: @Sendable (String, RemoteRequest) async -> Bool
    @ObservationIgnored var viewers: [UUID: String] = [:]
    @ObservationIgnored private var presentViewers: Set<UUID> = []
    @ObservationIgnored var frontViewers: Set<UUID> = []
    @ObservationIgnored private var frontSelectionViewers: Set<UUID> = []
    @ObservationIgnored var coveredViewers: Set<UUID> = []
    @ObservationIgnored private(set) var isReconnectPaused = false
    @ObservationIgnored private(set) var listedAt: Date?
    @ObservationIgnored private var lifecycle: Task<Void, Never>?
    @ObservationIgnored private static let snapshotBackoff = RemoteHostConnection.Timing().backoff
    @ObservationIgnored static let keptSubscriptions = 6

    init(host: RemoteSavedHost, clientKey: RemoteKeyPair, hello: RemoteHandshakeHello, store: RemoteHostStore?,
         timing: RemoteHostConnection.Timing = .init(), cache: RemoteHostCache? = nil,
         discovery: RemoteHostDiscovery? = nil) {
        id = host.id
        self.host = host
        self.store = store
        self.cache = cache
        self.discovery = discovery
        sendsFullConversation = host.fullConversation == true
        files = RemoteHostFiles(hostID: host.id, hostFolder: cache?.folder)
        self.timing = timing
        connector = RemoteHostConnection(target: host.target ?? RemoteHostTarget(hostKey: Data(), direct: []),
                                         clientKey: clientKey, hello: hello, timing: timing)
        deliver = { [connector] in await connector.send(id: $0, $1) }
        schedules.model = self
        files.model = self
        terminals.model = self
        browser.hostName = host.name
        browser.send = { [weak self] request, onResponse in self?.requestInOrder(request, onResponse: onResponse) }
        mailbox.writing.restore(from: cache?.folder)
        mailbox.keepPictureSenders(in: MailPictureSendersStore(defaults: .yardlet, host: id))
        mailbox.readAccountsAgain = { [weak self] in self?.readAccountsAgain() }
        calendar.readAccountsAgain = { [weak self] in self?.readAccountsAgain() }
    }

    var name: String { host.name }

    var cacheFolder: URL? { cache?.folder }

    var sidebar: RemoteSidebarMirror {
        if let memo = sidebarMemo, memo.projects == projects, memo.tasks == tasks { return memo.mirror }
        let mirror = RemoteSidebarMirror(hostID: id, projects: projects, tasks: tasks)
        sidebarMemo = (projects, tasks, mirror)
        return mirror
    }

    var isConnected: Bool {
        if case .connected = connection { return true }
        return false
    }

    var settledConnection: Connection {
        switch connection {
        case .connecting where isOutOfReach: hasSnapshot && !isLongAway ? .connecting : .unreachable(retryAt: nil)
        case .unreachable where hasSnapshot && !isLongAway: .connecting
        default: connection
        }
    }

    var shownConnection: Connection {
        if isShortlyAway, let lastPath { return .connected(lastPath) }
        let settled = settledConnection
        return hasSnapshot && settled == .connecting ? .unreachable(retryAt: nil) : settled
    }

    var listedConnection: DesktopHostConnectionState {
        isPassingLoss && !isLongAway ? .connected : DesktopHostConnectionState(settledConnection)
    }

    var looksConnected: Bool { isConnected || isPassingLoss && !isBehind }

    private var isPassingLoss: Bool { hasSnapshot && connection != .removed && connection != .stopped }

    var isShortlyAway: Bool { !isConnected && looksConnected }

    var comesBackSoon: Bool { !isConnected && isPassingLoss && !isLongAway }

    var awayLine: String {
        switch settledConnection {
        case .unreachable, .removed: L10n.format("Can't reach %@ right now.", name)
        case .connecting, .connected, .stopped: behindLine
        }
    }

    var behindLine: String { L10n.format("Connecting to %@…", name) }

    func start() {
        guard reader == nil else { return }
        files.removeAll()
        connection = .connecting
        cache?.open(for: self)
        let stream = connector.inbound
        reader = Task { [weak self] in
            for await inbound in stream {
                guard let self else { return }
                self.handle(inbound)
            }
        }
        if let discovery, let key = host.target?.hostKey {
            stopDiscovery = discovery.watch(RemoteIdentity.discoveryID(for: key)) { [weak self] addresses in
                self?.toConnector { await $0.discovered(addresses) }
            }
        }
        let retries = !isReconnectPaused
        toConnector { connector in
            await connector.start()
            if !retries { await connector.reconnectNow() }
        }
    }

    func start(retrying: Bool) {
        if !retrying { pauseReconnecting() }
        start()
    }

    private func toConnector(_ step: @escaping @Sendable (RemoteHostConnection) async -> Void) {
        let previous = lifecycle
        lifecycle = Task { [connector] in
            await previous?.value
            await step(connector)
        }
    }

    func stop() {
        terminals.close()
        reader?.cancel()
        reader = nil
        snapshotRetry?.cancel()
        snapshotRetry = nil
        newTaskAsk?.cancel()
        newTaskAsk = nil
        cancelHostSummaryReads()
        restTimer?.cancel()
        restTimer = nil
        stopDiscovery?()
        stopDiscovery = nil
        cache?.close()
        toConnector { await $0.stop() }
        failPending()
        clearAttentionTasks()
        connection = .stopped
        reviewReach()
        reviewBehind()
        files.savePanels()
        files.removeAll()
        mailCalendarReads += 1
        mailCalendarState = nil
        calendar.setEnabled(false)
        mailbox.setEnabled(false)
    }

    func reconnectNow() {
        if isOutOfReach { isOutOfReach = false }
        doubtLine()
        askLine()
    }

    func askLine() {
        toConnector { await $0.reconnectNow() }
    }

    func networkMoved() {
        doubtLine()
        toConnector { await $0.networkMoved() }
    }

    private func doubtLine() {
        isLineInDoubt = isConnected
        reviewBehind()
    }

    private func reviewReach() {
        let isOut = switch connection {
        case .unreachable: true
        case .connecting: isOutOfReach
        case .connected, .removed, .stopped: false
        }
        if isOutOfReach != isOut { isOutOfReach = isOut }
    }

    private func reviewBehind() {
        let isBack = isConnected && isListCurrent && !isLineInDoubt
        guard hasSnapshot, !isBack, connection != .removed, connection != .stopped else {
            behindNotice?.cancel()
            behindNotice = nil
            if isBehind { isBehind = false }
            if isLongAway { isLongAway = false }
            return
        }
        guard behindNotice == nil else { return }
        behindNotice = Task { [weak self, awayGrace] in
            try? await Task.sleep(for: Self.behindGrace)
            guard !Task.isCancelled else { return }
            self?.isBehind = true
            try? await Task.sleep(for: awayGrace)
            guard !Task.isCancelled else { return }
            self?.noteLongLoss()
        }
    }

    private func noteLongLoss() {
        if !isLongAway { isLongAway = true }
        if !isConnected { clearAttentionTasks(withdraws: false) }
    }

    private static func isTold(_ reason: String?) -> Bool {
        ["disabled", "quitting", RemoteRelayClient.proxyWantsSignIn].contains(reason)
    }

    func pauseReconnecting() {
        guard !isReconnectPaused else { return }
        isReconnectPaused = true
        if case .unreachable = connection { connection = .unreachable(retryAt: nil) }
        toConnector { await $0.pause() }
    }

    func resumeReconnecting() {
        guard isReconnectPaused else { return }
        isReconnectPaused = false
        toConnector { await $0.resume() }
    }

    func handle(_ inbound: RemoteHostConnection.Inbound) {
        isLineInDoubt = false
        defer { reviewBehind() }
        switch inbound {
        case let .state(state):
            handle(state)
        case let .response(response):
            pending.removeValue(forKey: response.re)?(response)
        case let .event(event):
            handle(event)
        }
        cache?.changed()
    }

    private func handle(_ state: RemoteHostConnection.State) {
        defer { reviewReach() }
        switch state {
        case .idle, .connecting:
            if !isConnected {
                if !hasSnapshot || isLongAway { clearAttentionTasks(withdraws: false) }
                connection = .connecting
            }
        case let .connected(path, reply):
            terminals.disconnected(final: false)
            failPending()
            closingReason = nil
            connectionFailure = nil
            host.update(from: reply)
            browser.hostVersion = reply.server?.appVersion
            saveHost()
            if let target = host.target { toConnector { await $0.update(target: target) } }
            for conversation in conversations.values { conversation.renameHost(host.name) }
            browser.hostName = host.name
            if commandError == Self.message(for: Self.notConnected, host: name) { commandError = nil }
            isListCurrent = false
            currentConversations = []
            lastPath = path
            connection = .connected(path)
            resync()
            files.flushOpenPanelsOnReconnect()
        case let .waiting(retryAt, reason):
            connectionFailure = reason
            terminals.disconnected(final: false)
            failPending()
            letGoOfHarnessSwitches(isOver: false)
            connection = !isReconnectPaused && retryAt <= Date() ? .connecting : .unreachable(retryAt: isReconnectPaused ? nil : retryAt)
            if !hasSnapshot {
                clearAttentionTasks(withdraws: false)
            } else if isLongAway || isReconnectPaused || Self.isTold(closingReason ?? reason) {
                noteLongLoss()
            }
        case .revoked:
            terminals.disconnected(final: true)
            failPending()
            letGoOfHarnessSwitches(isOver: true)
            clearAttentionTasks()
            connection = .removed
        case .stopped:
            terminals.disconnected(final: true)
            failPending()
            letGoOfHarnessSwitches(isOver: true)
            clearAttentionTasks()
            connection = .stopped
        }
    }

    func stopOfferingHarnessSwitch() { offersHarnessSwitch = false }

    private func handle(_ event: RemoteEvent) {
        switch event.event {
        case .tasksChanged:
            if let projects = event.projects { self.projects = projects }
            if let offered = event.newTask { takeNewTask(offered) }
            if let mode = event.followUp { followUp = mode }
            applyTasks(changed: event.tasks ?? [], removed: event.removedTaskIds ?? [])
            listedAt = Date()
        case .attention:
            onAttention?(event)
        case .conversation:
            guard let taskID = event.taskId, let conversation = conversations[taskID] else { return }
            if !conversation.apply(event.changes ?? []), !rest.resting.contains(taskID) { subscribe(taskID) }
        case .conversationReset:
            guard let taskID = event.taskId, let conversation = conversations[taskID] else { return }
            conversation.load(event.items ?? [], cursor: event.cursor, hasOlder: event.hasOlder == true)
            if !rest.resting.contains(taskID) { currentConversations.insert(taskID) }
            readKeptAgain(taskID)
            readShown()
        case .conversationEnded:
            guard let taskID = event.taskId else { return }
            conversations[taskID] = nil
            taskSettings[taskID] = nil
            taskRailFacts[taskID] = nil
            composerStates[taskID] = nil
            subscribed.removeAll { $0 == taskID }
            rest.wake(taskID)
            applyTasks(changed: [], removed: [taskID])
        case .taskRailChanged:
            guard let taskID = event.taskId, isShowingTask(taskID) else { return }
            Task { await readTaskRail(taskID) }
        case .taskSettingsChanged:
            guard let taskID = event.taskId, conversations[taskID] != nil else { return }
            Task {
                if event.composerChanged == true {
                    _ = await readComposerState(taskID)
                } else {
                    await readTaskSettings(taskID)
                }
            }
        case .closing:
            closingReason = event.reason
        case .schedulesChanged:
            if schedules.isFollowing { schedules.load() }
        case .hostAccountsChanged:
            if watchingHostAccountsCount > 0 { Task { await loadHostAccounts() } }
        case .mailCalendarChanged:
            Task { await readMailCalendarState() }
        case .tabFrame, .browserTabsChanged, .tabCopied:
            browser.receive(event)
        case .terminalOutput, .terminalClosed:
            terminals.receive(event)
        case .hostSettingsChanged:
            if showsSettings {
                Task { await readHostSettings() }
            } else if hostSummaryFollowers > 0 {
                readHostSummaryLater()
            }
        case .revoked, .linked, .linkRefused, .linkRequest, .linkResolved:
            break
        }
    }

    private func saveHost() {
        guard let store, let saved = store.host(id) else { return }
        host.autoConnect = saved.autoConnect
        store.save(host)
    }

    private func resync() {
        snapshotRetry?.cancel()
        snapshotRetry = nil
        newTaskAsk?.cancel()
        newTaskAsk = nil
        snapshotRequests = 0
        snapshotRefusal = nil
        for taskID in subscribed where !rest.resting.contains(taskID) {
            if isShowingTask(taskID) { subscribe(taskID) } else { letGo(taskID, tellsHost: false) }
        }
        requestSnapshot()
        reviewConversations()
    }

    private func requestSnapshot() {
        snapshotRequests += 1
        requestInOrder(.snapshot) { [weak self] response in
            guard let self, isConnected else { return }
            guard response.ok else {
                snapshotRefusal = response.error
                let delay = Self.snapshotBackoff[min(snapshotRequests - 1, Self.snapshotBackoff.count - 1)]
                snapshotRetry = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled, let self, isConnected else { return }
                    requestSnapshot()
                }
                return
            }
            projects = response.projects ?? []
            let before = hasSnapshot ? tasks : nil
            noteReadMarks(in: response.tasks ?? [])
            readMarks.setPace(isQuick: response.quickReadMarks == true)
            tasks = (response.tasks ?? []).sorted { $0.lastActivityAt > $1.lastActivityAt }
            for task in tasks { conversations[task.id]?.follow(HarnessKind(rawValue: task.harness)) }
            forgetListedTitles()
            listedAt = Date()
            resetAttentionTasks(from: tasks)
            newTaskSettlesUntil = .distantPast
            takeNewTask(response.newTask)
            newTaskSettlesUntil = Date().addingTimeInterval(newTaskSettling)
            followUp = response.followUp
            offersSubtasks = response.subtasks == true
            offersFileRewind = response.fileRewind == true
            offersSchedules = response.scheduledTasks == true
            if let zone = response.scheduleTimeZone { schedules.timeZone = zone }
            offersTaskFiles = response.taskFiles == true
            offersReview = response.reviewReading == true
            offersReviewChanges = response.reviewWriting == true
            offersTaskRail = response.taskRail == true
            offersMessageIDs = response.clientMessageIds == true
            offersTaskIDs = response.clientTaskIds == true
            if !offersTaskRail { taskRailFacts.removeAll() }
            let listed = Set(tasks.map(\.id))
            viewers = viewers.filter { listed.contains($0.value) }
            for taskID in Set(viewers.values).union(selection.taskID.map { [$0] } ?? []) {
                Task { await readTaskRail(taskID) }
            }
            offersWorkspaceFiles = response.workspaceFiles == true
            offersWorkspaceFileWrites = response.workspaceFileWrites == true
            offersTerminals = response.terminals == true
            offersTerminalReattach = offersTerminals && response.terminalReattach == true
            terminals.connected()
            nextSteps = response.nextSteps == true
            bankedResets = response.bankedResets == true
            taskActions = response.taskActions == true
            composerExtensions = response.composerExtensions == true
            let hadTaskControls = taskControls
            taskControls = response.taskControls == true
            offersSuggestionOptions = response.suggestionOptions == true
            offersHarnessSwitch = response.harnessSwitch == true
            offersHostSettings = response.hostSettings == true
            if !offersHostSettings {
                hostSettings = nil
                showsSettings = false
                refusedInstructions = nil
            } else if showsSettings || hostSummaryFollowers > 0 {
                Task { await readHostSettings() }
            }
            resumeHostInstructionsSave()
            let full = response.fullConversation == true
            if full != sendsFullConversation {
                sendsFullConversation = full
                host.fullConversation = full
                saveHost()
                for taskID in subscribed where !rest.resting.contains(taskID) { subscribe(taskID) }
            } else if !hadTaskControls {
                for taskID in subscribed where !rest.resting.contains(taskID) { requestTaskSettings(taskID) }
            }
            offersBrowser = response.browserTabs == true
            browser.canControlTabs = response.tabControls == true
            browser.answersPermissions = response.tabPermissions == true
            browser.copiesFromPage = response.browserTabs == true && response.tabCopy == true
            rememberLinks()
            browser.listsTabs = response.browserTabs == true && response.tabLists == true
            browser.takesFramesInFlight = response.browserTabs == true && response.tabFramesInFlight == true
            offersHostAccounts = response.hostAccounts == true
            offersHostCalendar = response.hostCalendar == true
            offersHostMail = response.hostMail == true
            Task { await readMailCalendarState() }
            hasSnapshot = true
            isListCurrent = true
            hostTakesPresence = response.presence == true
            hostTakesPresenceStates = response.presenceStates == true
            toldPresence = nil
            toldDesk = nil
            tellPresence()
            if case let .task(id) = selection, !tasks.contains(where: { $0.id == id }) { loseTask(id) }
            reviewFollowedTask()
            if offersBrowser { browser.rewatch() } else { browser.hide() }
            if offersSchedules, schedules.isFollowing { schedules.load() }
            if offersHostAccounts, watchingHostAccountsCount > 0 { Task { await loadHostAccounts() } }
            readShown()
            sendReadMarks()
            if let before { tellWaits(begunSince: before) }
        }
    }

    private func rememberLinks() {
        let links = RemoteLinkOffers(files: offersTaskFiles, changes: offersReview, pages: offersPages)
        guard links != RemoteLinkOffers(host) else { return }
        (host.taskFiles, host.reviewReading, host.tabControls) = (links.files, links.changes, links.pages)
        saveHost()
    }

    private func takeNewTask(_ offered: RemoteNewTask?) {
        let hadNone = newTaskAsk != nil
        newTaskAsk?.cancel()
        newTaskAsk = nil
        looksForAgents = offered == nil
        if let offered {
            let isAnother = newTask != nil && newTask != offered
            newTask = offered
            if hadNone || isAnother && Date() < newTaskSettlesUntil { newTaskReturns += 1 }
            return
        }
        newTaskAsk = Task { [weak self, newTaskWaits] in
            var hasNone = false
            for wait in newTaskWaits {
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, let self, isConnected else { return }
                let answer = await response(to: .snapshot)
                guard !Task.isCancelled, isConnected else { return }
                if let offered = answer.newTask { return takeNewTask(offered) }
                hasNone = hasNone || answer.ok
            }
            self?.looksForAgents = false
            if hasNone { self?.newTask = nil }
        }
    }

    private func noteReadMarks(in listed: [RemoteTask]) {
        let before = Dictionary(hasSnapshot ? tasks.map { ($0.id, $0) } : [], uniquingKeysWith: { first, _ in first })
        for taskID in Set(before.keys).subtracting(listed.map(\.id)) { readMarks.forget(taskID) }
        for task in listed { readMarks.listed(task, before: before[task.id]) }
    }

    func setPresence(_ present: Bool, front: Bool, for viewer: UUID, followsSelection: Bool = true) {
        if present { presentViewers.insert(viewer) } else { presentViewers.remove(viewer) }
        if front { frontViewers.insert(viewer) } else { frontViewers.remove(viewer) }
        if front, followsSelection { frontSelectionViewers.insert(viewer) } else { frontSelectionViewers.remove(viewer) }
        isWindowInFront = !frontSelectionViewers.isSubset(of: coveredViewers)
        isPresent = !presentViewers.isEmpty
        tellPresence()
        readShown()
    }

    func setCovered(_ covered: Bool, for viewer: UUID) {
        guard coveredViewers.contains(viewer) != covered else { return }
        if covered { coveredViewers.insert(viewer) } else { coveredViewers.remove(viewer) }
        if frontSelectionViewers.contains(viewer) { isWindowInFront = !frontSelectionViewers.isSubset(of: coveredViewers) }
        tellPresence()
        reviewFollowedTask()
        reviewConversations()
        readShown()
    }

    func isShowingTaskInFront(_ taskID: String) -> Bool {
        isWindowInFront && selection == .task(taskID)
            || frontViewers.contains { viewers[$0] == taskID && !coveredViewers.contains($0) }
    }

    func isShowingTask(_ taskID: String) -> Bool {
        selection == .task(taskID) || viewers.values.contains(taskID)
    }

    var watchedTasks: Set<String> {
        var watched = Set(viewers.filter { rest.isSeen($0.key, covered: coveredViewers) }.values)
        if let taskID = selection.taskID, rest.isSelectionSeen(covered: coveredViewers) { watched.insert(taskID) }
        return watched
    }

    var taskInOwnWindow: String? {
        rest.isSelectionSeen(covered: coveredViewers) ? selection.taskID : nil
    }

    func reviewFollowedTask() {
        if let taskID = taskInOwnWindow { return browser.follow(taskID) }
        if let followed = browser.followedTaskID, viewers.values.contains(followed) { return }
        let pane = viewers.first { frontViewers.contains($0.key) } ?? viewers.first
        browser.follow(pane?.value ?? selection.taskID)
    }

    func letGo(_ taskID: String, tellsHost: Bool = true) {
        rest.rest(taskID)
        currentConversations.remove(taskID)
        if tellsHost, isConnected { requestInOrder(.unsubscribeTask(taskID: taskID)) }
        onConversationFollowed?(taskID, false)
    }

    func showTask(_ taskID: String, in viewer: UUID) {
        let previous = viewers[viewer]
        guard previous != taskID else { return }
        viewers[viewer] = taskID
        if let previous {
            stopWatchingRail(previous)
            dropRefusal(leaving: previous)
        }
        let isFollowedElsewhere = browser.followedTaskID.map { $0 != previous && viewers.values.contains($0) } ?? false
        if taskInOwnWindow == nil, !isFollowedElsewhere { browser.follow(taskID) }
        if let previous, browser.taskID == previous, !isShowingTask(previous) { browser.hide() }
        openConversation(taskID)
        reviewConversations()
        tellPresence()
        Task { await readTaskRail(taskID) }
    }

    func hideTasks(in viewer: UUID) {
        guard let previous = viewers.removeValue(forKey: viewer) else { return }
        stopWatchingRail(previous)
        reviewConversations()
        tellPresence()
        guard !isShowingTask(previous) else { return }
        reviewFollowedTask()
        if browser.taskID == previous { browser.hide() }
    }

    private func stopWatchingRail(_ taskID: String) {
        guard offersTaskRail, isConnected, !isShowingTask(taskID) else { return }
        requestInOrder(.taskRail(taskID: taskID, watching: false))
    }

    private func applyTasks(changed: [RemoteTask], removed: [String]) {
        terminals.removeTasks(removed)
        guard !changed.isEmpty || !removed.isEmpty else { return }
        var next = tasks
        let gone = Set(removed)
        for id in gone {
            browser.forgetTask(id)
            readMarks.forget(id)
            if attentionTaskIDs.remove(id) != nil { onWithdrawTaskNotification?(id) }
        }
        if !gone.isEmpty {
            next.removeAll { gone.contains($0.id) }
            viewers = viewers.filter { !gone.contains($0.value) }
        }
        for task in changed {
            let index = next.firstIndex { $0.id == task.id }
            readMarks.listed(task, before: index.map { next[$0] })
            conversations[task.id]?.follow(HarnessKind(rawValue: task.harness))
            if !task.running { presses.turnEnded(RemoteSidebarMirror.sessionID(for: task.id)) }
            if let index { next[index] = task } else { next.append(task) }
            if isConnected, RemoteSidebarMirror.needsAttention(task) {
                attentionTaskIDs.insert(task.id)
            } else if attentionTaskIDs.remove(task.id) != nil {
                onWithdrawTaskNotification?(task.id)
            }
        }
        next.sort { $0.lastActivityAt > $1.lastActivityAt }
        tasks = next
        forgetListedTitles()
        let count = isConnected ? attentionTaskIDs.count : 0
        if attentionBadgeCount != count { attentionBadgeCount = count }
        if case let .task(id) = selection, gone.contains(id) { loseTask(id) }
        if !gone.isEmpty { reviewFollowedTask() }
        readShown()
    }

    private func resetAttentionTasks(from list: [RemoteTask]) {
        guard isConnected else {
            clearAttentionTasks(withdraws: false)
            return
        }
        noticeEnd?.cancel()
        noticeEnd = nil
        let previous = attentionTaskIDs.union(heldNotices)
        heldNotices = []
        var next = Set<String>()
        for task in list where RemoteSidebarMirror.needsAttention(task) {
            next.insert(task.id)
        }
        attentionTaskIDs = next
        if attentionBadgeCount != next.count { attentionBadgeCount = next.count }
        for id in previous.subtracting(next) { onWithdrawTaskNotification?(id) }
    }

    private func tellWaits(begunSince before: [RemoteTask]) {
        let before = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for task in tasks where task.attention == .waiting {
            if let known = before[task.id], known.attention == .waiting, known.pendingRequest == task.pendingRequest,
               known.pendingSummary == task.pendingSummary { continue }
            var event = RemoteEvent(.attention)
            event.taskId = task.id
            event.title = task.title
            event.projectName = task.projectId.flatMap { id in projects.first { $0.id == id }?.name }
            event.harnessName = task.harnessName
            event.state = .waiting
            event.previousState = before[task.id]?.attention
            event.indicator = task.indicator
            event.pendingRequest = task.pendingRequest
            event.summary = task.pendingSummary
            event.pendingKind = task.pendingKind
            event.codeField = task.codeField
            if hostTakesPresenceStates {
                event.alert = deskPresence?.state(at: Date()) == .active
            }
            onAttention?(event)
        }
    }

    private func clearAttentionTasks(withdraws: Bool = true) {
        heldNotices.formUnion(attentionTaskIDs)
        attentionTaskIDs.removeAll()
        if attentionBadgeCount != 0 { attentionBadgeCount = 0 }
        guard withdraws else { return withdrawHeldNoticesLater() }
        noticeEnd?.cancel()
        noticeEnd = nil
        guard !heldNotices.isEmpty else { return }
        let withdrawn = Set(tasks.map(\.id)).union(heldNotices)
        heldNotices = []
        for id in withdrawn { onWithdrawTaskNotification?(id) }
    }

    private func withdrawHeldNoticesLater() {
        guard noticeEnd == nil, !heldNotices.isEmpty else { return }
        noticeEnd = Task { [weak self, noticeGrace] in
            try? await Task.sleep(for: noticeGrace)
            guard !Task.isCancelled, let self else { return }
            clearAttentionTasks()
        }
    }

    func task(_ id: String) -> RemoteTask? {
        tasks.first { $0.id == id }
    }

    func showCached(_ list: RemoteHostCache.List) {
        guard !hasSnapshot else { return }
        projects = list.projects
        tasks = list.tasks
        newTask = list.newTask
        followUp = list.followUp
    }

    func reveal(_ taskID: String) {
        select(.task(taskID))
        reveals += 1
    }

    func select(_ selection: Selection) {
        guard selection != self.selection else { return }
        let previous = self.selection
        self.selection = selection
        if hasLostTask { hasLostTask = false }
        defer {
            reviewConversations()
            tellPresence()
        }
        if case let .task(previous) = previous { stopWatchingRail(previous) }
        dropRefusal(leaving: previous.taskID)
        let shownTask: String? = if case let .task(taskID) = selection { taskID } else { nil }
        if let shownTask { browser.follow(shownTask) } else { reviewFollowedTask() }
        if let watched = browser.taskID, !isShowingTask(watched) {
            if let shownTask { browser.show(taskID: shownTask) } else { browser.hide() }
        }
        guard case let .task(taskID) = selection else { return }
        putAwayHere.remove(taskID)
        Task { await readTaskRail(taskID) }
        showsSchedules = false
        showsArchive = false
        openConversation(taskID)
    }

    private func loseTask(_ taskID: String) {
        selection = .none
        hasLostTask = putAwayHere.remove(taskID) == nil
    }

    var nothingChosenLine: String {
        guard hasSnapshot else { return awayLine }
        return hasLostTask ? L10n.format("This task is no longer on %@.", name)
            : L10n.format("Choose a task on %@, or start a new one.", name)
    }

    func openConversation(_ taskID: String) {
        if conversations[taskID] == nil {
            let harness = HarnessKind(rawValue: task(taskID)?.harness ?? HarnessKind.claudeCode.rawValue)
            let conversation = RemoteConversationModel(taskID: taskID, harness: harness, hostName: host.name)
            conversations[taskID] = conversation
            currentConversations.remove(taskID)
            cache?.show(taskID, in: conversation)
            rest.wake(taskID)
            subscribe(taskID)
        } else if rest.resting.contains(taskID) {
            takeAgain(taskID)
        } else {
            subscribed.removeAll { $0 == taskID }
            subscribed.append(taskID)
        }
        guard let task = self.task(taskID), task.unread else { return }
        guard isConnected else { return readMarks.readLater(taskID) }
        readMarks.ask(task)
        sendReadMarks()
        onWithdrawTaskNotification?(taskID)
    }

    func takeAgain(_ taskID: String) {
        guard rest.wake(taskID) else { return }
        onConversationFollowed?(taskID, true)
        subscribe(taskID, afterRest: true)
    }

    private func subscribe(_ taskID: String, afterRest: Bool = false, whole: Bool = false) {
        subscribed.removeAll { $0 == taskID }
        subscribed.append(taskID)
        while subscribed.count > Self.keptSubscriptions,
              let index = subscribed.firstIndex(where: { !isShowingTask($0) }) {
            let dropped = subscribed.remove(at: index)
            if let conversation = conversations.removeValue(forKey: dropped) { cache?.leave(conversation) }
            taskSettings[dropped] = nil
            taskRailFacts[dropped] = nil
            composerStates[dropped] = nil
            if !rest.wake(dropped) {
                requestInOrder(.unsubscribeTask(taskID: dropped))
                onConversationFollowed?(dropped, false)
            }
        }
        guard isConnected else { return }
        let detail: RemoteConversationDetail = sendsFullConversation ? .full : .basic
        let held = RemoteHeldItems(whole ? [] : conversations[taskID]?.newestItems ?? [])
        requestInOrder(making: {
            await Task.detached(priority: .userInitiated) {
                .subscribeTask(taskID: taskID, detail: detail, have: held.marks())
            }.value
        }) { [weak self] response in
            guard let conversation = self?.conversations[taskID] else { return }
            if response.ok {
                let sent = response.items ?? []
                guard let page = held.page(sent, order: response.order) ?? (whole ? sent : nil) else {
                    if self?.rest.resting.contains(taskID) == false {
                        self?.subscribe(taskID, afterRest: afterRest, whole: true)
                    }
                    return
                }
                conversation.load(page, cursor: response.cursor, hasOlder: response.hasOlder == true)
                if self?.rest.resting.contains(taskID) == false { self?.currentConversations.insert(taskID) }
                self?.readKeptAgain(taskID)
                self?.readShown()
                for itemID in conversation.takeMissedDetails() { self?.loadDetail(taskID, itemID: itemID) }
                if afterRest { Task { _ = await self?.readComposerState(taskID) } }
            } else if response.error?.code == .notFound {
                self?.conversations[taskID] = nil
            }
        }
        requestTaskSettings(taskID)
    }

    func loadOlder(_ taskID: String) {
        conversations[taskID]?.wantsOlder = true
        readOlder(taskID)
    }

    func readKeptAgain(_ taskID: String) {
        guard conversations[taskID]?.wantsKeptAgain() == true, !rest.resting.contains(taskID) else { return }
        readOlder(taskID)
    }

    private func readOlder(_ taskID: String) {
        guard let conversation = conversations[taskID], conversation.hasOlder, !conversation.isLoadingOlder,
              let cursor = conversation.cursor else { return }
        conversation.setLoadingOlder(true)
        request(.loadOlder(taskID: taskID, cursor: cursor)) { [weak self] response in
            guard let conversation = self?.conversations[taskID], conversation.cursor == cursor else { return }
            if response.ok {
                let wasHeld = conversation.prepend(response.items ?? [], cursor: response.cursor,
                                                   hasOlder: response.hasOlder == true)
                if !wasHeld { conversation.wantsOlder = false }
                if conversation.wantsOlder {
                    self?.readOlder(taskID)
                } else if response.items?.isEmpty == false {
                    self?.readKeptAgain(taskID)
                }
            } else {
                conversation.wantsOlder = false
                conversation.setLoadingOlder(false)
                if response.error?.code == .invalidCursor, self?.rest.resting.contains(taskID) == false { self?.subscribe(taskID) }
            }
        }
    }

    func loadDetail(_ taskID: String, itemID: String) {
        guard let conversation = conversations[taskID], conversation.beginLoadingDetail(itemID) else { return }
        request(.itemDetail(taskID: taskID, itemID: itemID)) { [weak self] response in
            if response.error == Self.notConnected {
                self?.conversations[taskID]?.cancelLoadingDetail(itemID)
                return
            }
            let detail = response.ok
                ? RemoteItemDetail(output: response.output, outputTruncated: response.outputTruncated == true, diffs: response.diffs ?? [])
                : nil
            self?.conversations[taskID]?.setDetail(detail, for: itemID)
        }
    }

    func request(_ request: RemoteRequest, onResponse: ((RemoteResponse) -> Void)? = nil) {
        _ = delivery(of: request, onResponse: onResponse)
    }

    func delivery(of request: RemoteRequest, onResponse: ((RemoteResponse) -> Void)?) -> Task<Void, Never> {
        let putAway: String? = switch request {
        case let .archiveTask(taskID): taskID
        case let .taskAction(taskID, action) where action.kind == .delete: taskID
        default: nil
        }
        if let putAway { putAwayHere.insert(putAway) }
        nextRequest += 1
        let id = "c\(nextRequest)"
        pending[id] = { [weak self] response in
            if let putAway, !response.ok, response.error != Self.notConnected { self?.putAwayHere.remove(putAway) }
            onResponse?(response)
        }
        return Task { [deliver] in
            let sent = await deliver(id, request)
            if !sent { self.fail(id) }
        }
    }

    func requestInOrder(_ request: RemoteRequest, onResponse: ((RemoteResponse) -> Void)? = nil) {
        requestInOrder(making: { request }, onResponse: onResponse)
    }

    private func requestInOrder(making request: @escaping @Sendable () async -> RemoteRequest,
                                onResponse: ((RemoteResponse) -> Void)?) {
        nextRequest += 1
        let id = "c\(nextRequest)"
        pending[id] = { onResponse?($0) }
        let previous = outbox
        outbox = Task { [deliver] in
            await previous?.value
            let sent = await deliver(id, request())
            if !sent { self.fail(id) }
        }
    }

    var noAgentLine: String {
        looksForAgents ? behindLine : L10n.format("No coding agent was found on %@. Install one there. If it was just installed, start Yardlet there again.", name)
    }

    func showBrowser(taskID: String, tabID: String? = nil) {
        guard offersBrowser else { return }
        browser.show(taskID: taskID, tabID: tabID)
    }

    @discardableResult
    func openHostBrowserLink(_ url: URL, taskID: String) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), BrowserURLPolicy.isLoopback(host) else { return false }
        guard offersBrowser, browser.canControlTabs else {
            commandError = !hasSnapshot ? awayLine : offersBrowser ? L10n.format("Update Yardlet on %@ to open addresses in its browser.", name)
                : L10n.format("This address opens only on %@, and Yardlet there has no browser.", name)
            return true
        }
        browser.show(taskID: taskID)
        browser.openAddress(url.absoluteString, inNewTab: true)
        return true
    }

    func openInHostBrowser(_ url: URL, taskID: String) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), offersBrowser, browser.canControlTabs else { return }
        browser.show(taskID: taskID)
        browser.openAddress(url.absoluteString, inNewTab: true)
    }

    var offersPages: Bool { offersBrowser && browser.canControlTabs }

    func openHostPage(_ path: String, taskID: String) {
        guard offersPages else { return }
        browser.openFile(path, in: files.openPanel(for: taskID)?.resolvedWorkspace, taskID: taskID) { [weak self] error in
            guard let self else { return }
            self.commandError = Self.message(for: error, host: self.name)
        }
    }

    func response(to request: RemoteRequest) async -> RemoteResponse {
        await withCheckedContinuation { continuation in
            self.request(request) { continuation.resume(returning: $0) }
        }
    }

    func returns(within limit: Duration = .seconds(30)) async -> Bool {
        let end = ContinuousClock.now + limit
        while !isConnected {
            guard connection != .removed, connection != .stopped, ContinuousClock.now < end, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    static let readsAgain = 2

    func responseToRead(_ request: RemoteRequest) async -> RemoteResponse {
        var answer = await response(to: request)
        for _ in 0..<Self.readsAgain where answer.error == Self.notConnected && isConnected && !Task.isCancelled {
            answer = await response(to: request)
        }
        return answer
    }

    func send(_ request: RemoteRequest, refused: (@MainActor () -> Void)? = nil) {
        self.request(request) { [weak self] response in
            guard !response.ok else { return }
            self?.refuse(response.error, of: request.taskID)
            refused?()
        }
    }

    func perform(_ request: RemoteRequest) async -> Bool {
        let response = await response(to: request)
        if response.ok { taken(request) } else { refuse(request, response.error) }
        return response.ok
    }

    func refuse(_ request: RemoteRequest, _ error: RemoteError?) {
        refuse(error, of: request.taskID)
        refusedPress = Self.press(request)
    }

    func refuse(_ error: RemoteError?, of taskID: String?) {
        commandError = Self.message(for: error, host: name)
        refusedTaskID = taskID
    }

    func refusal(for taskID: String?) -> String? {
        guard let refusedTaskID, refusedTaskID != taskID, isShowingTask(refusedTaskID) else { return commandError }
        return nil
    }

    func dropRefusal(leaving taskID: String?) {
        guard commandError != nil else { return }
        guard let refusedTaskID, refusedTaskID != taskID, isShowingTask(refusedTaskID) else { return commandError = nil }
    }

    func taken(_ request: RemoteRequest) {
        if refusedPress == Self.press(request) { commandError = nil }
    }

    private static func press(_ request: RemoteRequest) -> [String] {
        let target: [String] = switch request {
        case let .setTaskSetting(_, setting, _, _): [setting]
        case let .taskAction(_, action): [action.kind.rawValue]
        case let .harnessSwitch(_, .choose(harness)): [harness]
        case let .actOnSuggestion(_, id, _, _), let .actOnQueued(_, id, _), let .answerHandoff(_, id, _): [id]
        case let .railAction(_, action, id, _): [action, id ?? ""]
        default: []
        }
        return [request.type, request.taskID ?? ""] + target
    }

    private func fail(_ id: String) {
        pending.removeValue(forKey: id)?(.failure(id, Self.notConnected))
    }

    private func failPending() {
        let waiting = pending
        pending = [:]
        for (id, handler) in waiting { handler(.failure(id, Self.notConnected)) }
    }

    nonisolated static let notConnected = RemoteError(.unavailable, "Not connected")

    static func message(for error: RemoteError?, host: String) -> String {
        if let error, let reason = error.reason, let words = words(for: reason, message: error.message, host: host) {
            return words
        }
        return switch error?.code {
        case .unavailable?: L10n.format("Can't reach %@ right now.", host)
        case .busy?: L10n.format("%@ is changing this task. Try again in a moment.", host)
        case .requestNotFound?: L10n.string("This request was already answered.")
        case .notAllowed?: L10n.string("That isn't offered for this task now.")
        case .unsupportedCommand?: L10n.format("Slash commands run on %@.", host)
        case .tooLarge?: L10n.string("The message is too long.")
        case .emptyMessage?: L10n.string("Write a message first.")
        case .rateLimited?: L10n.string("Too many requests. Try again in a moment.")
        case .notRunning?: L10n.string("Nothing is running.")
        case .notFound?: L10n.format("%@ no longer lists this task.", host)
        default: L10n.format("%@ couldn't do that.", host)
        }
    }

    private static func words(for reason: RemoteRefusal, message: String, host: String) -> String? {
        switch reason {
        case .failed, .form: message.isEmpty ? nil : message
        case .folderMissing: L10n.format("This task's folder on %@ no longer exists.", host)
        case .notConnected: L10n.format("This task isn't connected to its harness on %@.", host)
        case .otherApp: L10n.format("Another app on %@ holds this conversation.", host)
        case .editing: L10n.format("A message is being edited on %@.", host)
        case .changing: L10n.format("%@ is changing this task. Try again in a moment.", host)
        case .queue: L10n.string("Messages are waiting in this task's queue.")
        case .running: L10n.string("Available when this turn ends.")
        case .hostOnly: L10n.format("Do this on %@.", host)
        case .signIn: L10n.format("Sign in to this harness on %@ first.", host)
        case .harness: L10n.format("%@ doesn't offer this harness now.", host)
        case .setting, .confirmation: L10n.format("That choice isn't offered on %@ now.", host)
        case .terminal: L10n.format("To use this from here, allow full access for this device in Settings › Remote › Paired devices on %@.", host)
        case .fileWrites: L10n.format("To change files from here, allow full access for this device in Settings › Remote › Paired devices on %@.", host)
        case .fileChanged: L10n.string("This file changed on disk. Your edits are preserved.")
        case .mailCalendar: L10n.format("To read mail and calendar from here, allow full access for this device in Settings › Remote › Paired devices on %@.", host)
        case .account: L10n.format("That account can't be used on %@ now.", host)
        case .worktree: L10n.string("The folder isn't in a Git repository, so it can't have a worktree.")
        case .attachments: L10n.string("This harness doesn't take these pictures or files.")
        case .upload: L10n.format("%@ no longer has this message's files. Send it again.", host)
        }
    }

    func upload(_ url: URL, name fileName: String? = nil, mediaType: String, sending: RemoteFileSending? = nil) async -> String? {
        let send: @Sendable (RemoteUploadPart) async -> RemoteResponse = { [weak self] part in
            guard let sending else { return await self?.response(to: .uploadFile(part)) ?? .failure("", RemoteError(.unavailable)) }
            return await self?.sendPart(part, of: sending) ?? .failure("", RemoteError(.unavailable))
        }
        var result = await RemoteFileUpload.send(url, name: fileName, mediaType: mediaType, through: send)
        if sending?.goesOnAfterLoss == true, case let .failure(.refused(error)) = result, error?.code == .notFound {
            result = await RemoteFileUpload.send(url, name: fileName, mediaType: mediaType, through: send)
        }
        switch result {
        case let .success(uploadID):
            return uploadID
        case .failure where sending?.isUnchanged == false:
            break
        case .failure(.tooLarge):
            commandError = L10n.string("The file is too large to send.")
        case let .failure(.refused(error)) where error?.code == .tooLarge:
            commandError = L10n.format("%@ doesn't have enough free disk space for this file.", name)
        case let .failure(.refused(error)):
            commandError = Self.message(for: error, host: name)
        case .failure(.unreadable):
            commandError = L10n.format("Couldn't read %@, or it is empty.", url.lastPathComponent)
        case .failure(.cancelled):
            break
        }
        return nil
    }
}
