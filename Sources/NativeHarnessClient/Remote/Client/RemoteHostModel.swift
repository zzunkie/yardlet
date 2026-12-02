import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Observation
import YardletRemote

/// Another Mac's Yardlet as this one follows it in a window of its own (docs/REMOTE_PROTOCOL.md, as a phone
/// follows it): its projects and tasks, the conversations open in the window, and every command, each sent
/// through the host's own paths. Nothing of the host's is stored here but its entry in `RemoteHostStore` and
/// what the window last showed (`RemoteHostCache`), shown again at once when the window opens until the
/// host's own arrives: provider sign-ins, sessions and histories stay on the host.
///
/// Responses and events are applied in the order they arrive (`RemoteHostConnection.inbound`): a
/// subscription's page before the changes to it. After every new connection the list and the open
/// conversations are read again, as a phone does after reconnecting.
@MainActor
@Observable
final class RemoteHostModel: Identifiable {
    enum Connection: Equatable {
        case connecting
        case connected(RemoteClientPath)
        /// Not reachable now; trying again (at `retryAt`).
        case unreachable(retryAt: Date?)
        /// The host removed this computer, or no longer knows it.
        case removed
        case stopped
    }

    /// What the window shows in its detail.
    enum Selection: Equatable {
        case none
        case task(String)
        case newTask
        /// One of the host's scheduled tasks (§15.21).
        case schedule(String)
    }

    nonisolated let id: String
    private(set) var host: RemoteSavedHost
    @ObservationIgnored private var sidebarMemo: (projects: [RemoteProject], tasks: [RemoteTask], mirror: RemoteSidebarMirror)?
    private(set) var connection: Connection = .stopped
    /// Why the host closed the last connection on purpose: its remote turned off, or Yardlet quit there.
    private(set) var closingReason: String?
    private(set) var hasSnapshot = false
    /// How many times the list was asked for on this connection, and the host's last refusal of it: what the window
    /// waits on when the list has not come.
    @ObservationIgnored private(set) var snapshotRequests = 0
    @ObservationIgnored private(set) var snapshotRefusal: RemoteError?
    /// Why the last attempt to connect failed, until one succeeds.
    @ObservationIgnored private(set) var connectionFailure: String?
    private(set) var projects: [RemoteProject] = []
    /// The host's listed tasks, most recently active first.
    private(set) var tasks: [RemoteTask] = []
    private(set) var newTask: RemoteNewTask?
    private(set) var followUp: RemoteFollowUpMode?
    /// The host lists its scheduled tasks (§15.21) and serves what its tasks made (§15.22).
    private(set) var offersSubtasks = false
    private(set) var offersFileRewind = false
    private(set) var offersSchedules = false
    private(set) var offersWorkspaceFiles = false
    /// The Files panel saves to the host (`writeFile`, §15.27).
    private(set) var offersWorkspaceFileWrites = false
    private(set) var offersTaskFiles = false
    private(set) var offersReview = false
    /// The host's Review stages, unstages and discards for this window (§15.26).
    private(set) var offersReviewChanges = false
    private(set) var offersTaskRail = false
    var taskRailFacts: [String: RemoteRailFacts] = [:]
    var runningRailActions: Set<String> = []
    @ObservationIgnored var readingTaskRails: Set<String> = []
    @ObservationIgnored var dirtyTaskRails: Set<String> = []
    /// The sidebar lists the host's scheduled tasks in place of its tasks, as the Mac's sidebar does.
    var showsSchedules = false
    /// The host's scheduled tasks, and its tasks' outputs and files, read when shown.
    let schedules = RemoteHostSchedules()
    let terminals = RemoteTerminalModel()
    private(set) var offersTerminals = false
    /// The host keeps this window's shells when it closes or loses the connection (§15.29).
    private(set) var offersTerminalReattach = false
    let files: RemoteHostFiles
    /// The host sends a conversation as its own timeline draws it (§15.24), which this Mac asks for.
    @ObservationIgnored private(set) var sendsFullConversation = false
    private(set) var selection: Selection = .none
    private(set) var conversations: [String: RemoteConversationModel] = [:]
    /// The last command the host refused, in a line for the window.
    var commandError: String?
    /// The host answers a task's settings, slash commands, edit and fork (§15.23).
    private(set) var nextSteps = false
    private(set) var bankedResets = false
    var archivedTasks: [ArchivedSessionRecord]?
    var archiveProjectNames: [UUID: String] = [:]
    var archiveCursor: String?
    var readingArchive = false
    var restoringArchived: Set<UUID> = []
    var showsArchive = false
    var renameTask: SessionRecord?
    var renameTitle = ""
    var accountTask: SessionRecord?
    var deleteTask: SessionRecord?
    var archiveProject: WorkspaceGroup?
    var offersHostSettings = false
    var showsSettings = false
    var requestedSettingsSection: String?
    var hostSettings: RemoteHostSettings?
    @ObservationIgnored var readingHostSettings = false
    @ObservationIgnored var dirtyHostSettings = false
    @ObservationIgnored var instructionsSaveTask: Task<Void, Never>?
    /// The windows that show the host's usage and accounts outside its Settings sheet (the sidebar's footer, the home's
    /// usage band), which keep the host's Settings and Account Center followed while they are open.
    @ObservationIgnored var hostSummaryFollowers = 0
    /// A coalesced read of the host's Settings after it said they changed while only those windows follow them.
    @ObservationIgnored var hostSummaryRead: Task<Void, Never>?
    /// The first read when a window starts following them, which its unfollowing cancels.
    @ObservationIgnored var hostSummaryFollowTask: Task<Void, Never>?
    private(set) var taskActions = false
    private(set) var composerExtensions = false
    private(set) var taskControls = false
    /// A suggested task's Options read and start with the host's choices (§15.9).
    private(set) var offersSuggestionOptions = false
    /// Each open task's composer settings as the host last answered them (§15.23).
    var taskSettings: [String: [RemoteSetting]] = [:]
    var composerStates: [String: RemoteComposerState] = [:]
    /// The host shows a task's browser tabs (§15.25).
    private(set) var offersBrowser = false
    /// The browser panel's task, tabs and picture.
    let browser = RemoteBrowserModel()
    /// The host's Account Center, harness runtimes and connectors (§15.37).
    private(set) var offersHostAccounts = false
    var hostAccountsState: RemoteAccountsState?
    @ObservationIgnored var watchingHostAccountsCount = 0
    @ObservationIgnored lazy var remoteConnections: ProviderConnectionStore = makeRemoteConnectionsStore()
    @ObservationIgnored lazy var remoteRuntimeSelections: RuntimeSelectionStore = makeRemoteRuntimeSelectionsStore()
    @ObservationIgnored lazy var remoteConnectorCenter: ConnectorCenter = makeRemoteConnectorCenter()
    @ObservationIgnored lazy var remoteAccountCenterModel: AccountCenterModel = AccountCenterModel(connections: remoteConnections)
    /// The host answers `mailCalendarState` and `calendar` (§15.38): whether its calendar is on and this device may read
    /// it, and the host's calendar as this window reads it, kept in memory only, its choices too.
    private(set) var offersHostCalendar = false
    var mailCalendarState: RemoteMailCalendarState?
    let calendar = CalendarCenter(defaults: nil)
    /// The host answers `mail` (§15.38): its mailbox as this window reads it, in memory only, telling no new mail here.
    private(set) var offersHostMail = false
    let mailbox = MailboxCenter(defaults: nil)

    /// Called for each `attention` event, for a notification of the host's task.
    @ObservationIgnored var onAttention: ((RemoteEvent) -> Void)?
    /// Called when a task's notification should be withdrawn (answered, read, or no longer waiting).
    @ObservationIgnored var onWithdrawTaskNotification: ((String) -> Void)?
    /// The tasks in the window's mirror that need the person (`TaskAttentionProjection`), updated for the tasks a
    /// snapshot or `tasksChanged` event touches so conversation and terminal events never recount the list.
    private(set) var attentionBadgeCount = 0
    @ObservationIgnored private(set) var attentionTaskIDs = Set<String>()
    /// Whether this host's window is the key window.
    @ObservationIgnored var isWindowInFront = false
    @ObservationIgnored private let connector: RemoteHostConnection
    /// The connection's pace, which asking for a refused list again follows too.
    @ObservationIgnored private let timing: RemoteHostConnection.Timing
    /// The list asked for again after the host refused it on a connection that stays.
    @ObservationIgnored private var snapshotRetry: Task<Void, Never>?
    @ObservationIgnored private let store: RemoteHostStore?
    @ObservationIgnored private let cache: RemoteHostCache?
    @ObservationIgnored private let discovery: RemoteHostDiscovery?
    @ObservationIgnored private var stopDiscovery: (@MainActor @Sendable () -> Void)?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var pending: [String: (RemoteResponse) -> Void] = [:]
    @ObservationIgnored private var nextRequest = 0
    /// The person is using this host's window now (`setPresence`), and what the host was last told.
    @ObservationIgnored private var isPresent = false
    @ObservationIgnored private var toldPresence: Bool?
    @ObservationIgnored private var hostTakesPresence = false
    /// The last request sent in order (`requestInOrder`), which the next waits for.
    @ObservationIgnored private var outbox: Task<Void, Never>?
    /// Subscriptions, the least recently shown first; a host takes 8 per connection (§7).
    @ObservationIgnored private var subscribed: [String] = []
    @ObservationIgnored static let keptSubscriptions = 6

    init(host: RemoteSavedHost, clientKey: RemoteKeyPair, hello: RemoteHandshakeHello, store: RemoteHostStore?,
         timing: RemoteHostConnection.Timing = .init(), cache: RemoteHostCache? = nil,
         discovery: RemoteHostDiscovery? = nil) {
        id = host.id
        self.host = host
        self.store = store
        self.cache = cache
        self.discovery = discovery
        files = RemoteHostFiles(hostID: host.id, hostFolder: cache?.folder)
        self.timing = timing
        connector = RemoteHostConnection(target: host.target ?? RemoteHostTarget(hostKey: Data(), direct: []),
                                         clientKey: clientKey, hello: hello, timing: timing)
        schedules.model = self
        files.model = self
        terminals.model = self
        browser.hostName = host.name
        browser.send = { [weak self] request, onResponse in self?.requestInOrder(request, onResponse: onResponse) }
    }

    var name: String { host.name }

    /// The host's folder in this Mac's caches, which goes with the host (`RemoteHostCache`); nil in tests.
    var cacheFolder: URL? { cache?.folder }

    /// The host's projects and tasks as this Mac's own sidebar reads them (`RemoteSidebarMirror`), made again only when
    /// either changed.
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

    func start() {
        guard reader == nil else { return }
        // Copies an earlier window left when Yardlet did not close it.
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
        // The host on this network, found by its key (§11.3): its addresses go first in the race.
        if let discovery, let key = host.target?.hostKey {
            stopDiscovery = discovery.watch(RemoteIdentity.discoveryID(for: key)) { [connector] addresses in
                Task { await connector.discovered(addresses) }
            }
        }
        Task { await connector.start() }
    }

    func stop() {
        terminals.close()
        reader?.cancel()
        reader = nil
        snapshotRetry?.cancel()
        snapshotRetry = nil
        cancelHostSummaryReads()
        stopDiscovery?()
        stopDiscovery = nil
        cache?.close()
        Task { await connector.stop() }
        failPending()
        clearAttentionTasks()
        connection = .stopped
        files.savePanels()
        files.removeAll()
        mailCalendarState = nil
        calendar.setEnabled(false)
        mailbox.setEnabled(false)
    }

    /// The person asked to try now, or the network changed.
    func reconnectNow() {
        Task { await connector.reconnectNow() }
    }

    // MARK: - Reading what arrives

    private func handle(_ inbound: RemoteHostConnection.Inbound) {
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
        switch state {
        case .idle, .connecting:
            if !isConnected {
                clearAttentionTasks()
                connection = .connecting
            }
        case let .connected(path, reply):
            // A new connection, also when a relay path moves to a direct one: the earlier one's shells left with it.
            terminals.disconnected(final: false)
            failPending()
            closingReason = nil
            connectionFailure = nil
            host.update(from: reply)
            store?.save(host)
            if let target = host.target { Task { await connector.update(target: target) } }
            for conversation in conversations.values { conversation.renameHost(host.name) }
            browser.hostName = host.name
            connection = .connected(path)
            resync()
        case let .waiting(retryAt, reason):
            connectionFailure = reason
            terminals.disconnected(final: false)
            failPending()
            clearAttentionTasks()
            connection = .unreachable(retryAt: retryAt)
        case .revoked:
            terminals.disconnected(final: true)
            failPending()
            clearAttentionTasks()
            connection = .removed
        case .stopped:
            terminals.disconnected(final: true)
            failPending()
            clearAttentionTasks()
            connection = .stopped
        }
    }

    private func handle(_ event: RemoteEvent) {
        switch event.event {
        case .tasksChanged:
            if let projects = event.projects { self.projects = projects }
            applyTasks(changed: event.tasks ?? [], removed: event.removedTaskIds ?? [])
        case .attention:
            onAttention?(event)
        case .conversation:
            guard let taskID = event.taskId, let conversation = conversations[taskID] else { return }
            if !conversation.apply(event.changes ?? []) { subscribe(taskID) }
        case .conversationReset:
            guard let taskID = event.taskId, let conversation = conversations[taskID] else { return }
            conversation.load(event.items ?? [], cursor: event.cursor, hasOlder: event.hasOlder == true)
        case .conversationEnded:
            guard let taskID = event.taskId else { return }
            conversations[taskID] = nil
            taskSettings[taskID] = nil
            taskRailFacts[taskID] = nil
            composerStates[taskID] = nil
            subscribed.removeAll { $0 == taskID }
            applyTasks(changed: [], removed: [taskID])
        case .taskRailChanged:
            guard let taskID = event.taskId, selection == .task(taskID) else { return }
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
                Task { await readHostSettings(watching: true) }
            } else if hostSummaryFollowers > 0 {
                readHostSummaryLater()
            }
        case .revoked, .linked, .linkRefused, .linkRequest, .linkResolved:
            break
        }
    }

    /// The list again, then each open conversation's latest page: what changed while away.
    private func resync() {
        snapshotRetry?.cancel()
        snapshotRetry = nil
        snapshotRequests = 0
        snapshotRefusal = nil
        requestSnapshot()
        for taskID in subscribed { subscribe(taskID) }
    }

    /// Asks for the list. Any request may be refused (§7), and a refusal on a connection that stays would leave the
    /// window empty until the next connection: the list is asked for again after the connection's next backoff delay.
    private func requestSnapshot() {
        snapshotRequests += 1
        request(.snapshot) { [weak self] response in
            guard let self, isConnected else { return }
            guard response.ok else {
                snapshotRefusal = response.error
                let delay = timing.backoff[min(snapshotRequests - 1, timing.backoff.count - 1)]
                snapshotRetry = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(delay))
                    guard !Task.isCancelled, let self, isConnected else { return }
                    requestSnapshot()
                }
                return
            }
            projects = response.projects ?? []
            tasks = (response.tasks ?? []).sorted { $0.lastActivityAt > $1.lastActivityAt }
            resetAttentionTasks(from: tasks)
            newTask = response.newTask
            followUp = response.followUp
            offersSubtasks = response.subtasks == true
            offersFileRewind = response.fileRewind == true
            offersSchedules = response.scheduledTasks == true
            offersTaskFiles = response.taskFiles == true
            offersReview = response.reviewReading == true
            offersReviewChanges = response.reviewWriting == true
            offersTaskRail = response.taskRail == true
            if !offersTaskRail { taskRailFacts.removeAll() }
            if case let .task(taskID) = selection { Task { await readTaskRail(taskID) } }
            offersWorkspaceFiles = response.workspaceFiles == true
            offersWorkspaceFileWrites = response.workspaceFileWrites == true
            offersTerminals = response.terminals == true
            offersTerminalReattach = offersTerminals && response.terminalReattach == true
            terminals.connected()
            nextSteps = response.nextSteps == true
            bankedResets = response.bankedResets == true
            taskActions = response.taskActions == true
            composerExtensions = response.composerExtensions == true
            taskControls = response.taskControls == true
            offersSuggestionOptions = response.suggestionOptions == true
            offersHostSettings = response.hostSettings == true
            if !offersHostSettings {
                hostSettings = nil
                showsSettings = false
            } else if showsSettings || hostSummaryFollowers > 0 {
                Task { await readHostSettings(watching: true) }
            }
            let full = response.fullConversation == true
            if full != sendsFullConversation {
                sendsFullConversation = full
                // Pages read before this answer came in the other detail.
                for taskID in subscribed { subscribe(taskID) }
            }
            offersBrowser = response.browserTabs == true
            browser.canControlTabs = response.tabControls == true
            browser.answersPermissions = response.tabPermissions == true
            browser.copiesFromPage = response.browserTabs == true && response.tabCopy == true
            browser.listsTabs = response.browserTabs == true && response.tabLists == true
            browser.takesFramesInFlight = response.browserTabs == true && response.tabFramesInFlight == true
            offersHostAccounts = response.hostAccounts == true
            offersHostCalendar = response.hostCalendar == true
            offersHostMail = response.hostMail == true
            Task { await readMailCalendarState() }
            hasSnapshot = true
            hostTakesPresence = response.presence == true
            toldPresence = nil
            tellPresence()
            if offersBrowser { browser.rewatch() } else { browser.hide() }
            if case let .task(id) = selection, !tasks.contains(where: { $0.id == id }) { selection = .none }
            // The host sends `schedulesChanged` to a connection that asked since it connected.
            if offersSchedules, schedules.isFollowing { schedules.load() }
            if offersHostAccounts, watchingHostAccountsCount > 0 { Task { await loadHostAccounts() } }
        }
    }

    /// Whether the person is using this host's window now: its phone pushes wait meanwhile (§18). The host is
    /// told only of a change, and again after each new connection.
    func setPresence(_ present: Bool) {
        isPresent = present
        tellPresence()
    }

    private func tellPresence() {
        guard hostTakesPresence, isConnected, toldPresence != isPresent else { return }
        toldPresence = isPresent
        request(.presence(active: isPresent))
    }

    private func applyTasks(changed: [RemoteTask], removed: [String]) {
        terminals.removeTasks(removed)
        guard !changed.isEmpty || !removed.isEmpty else { return }
        var next = tasks
        let gone = Set(removed)
        for id in gone {
            browser.forgetTask(id)
            if attentionTaskIDs.remove(id) != nil { onWithdrawTaskNotification?(id) }
        }
        if !gone.isEmpty { next.removeAll { gone.contains($0.id) } }
        for task in changed {
            if let index = next.firstIndex(where: { $0.id == task.id }) { next[index] = task } else { next.append(task) }
            if isConnected, RemoteSidebarMirror.needsAttention(task) {
                attentionTaskIDs.insert(task.id)
            } else if attentionTaskIDs.remove(task.id) != nil {
                onWithdrawTaskNotification?(task.id)
            }
        }
        next.sort { $0.lastActivityAt > $1.lastActivityAt }
        tasks = next
        let count = isConnected ? attentionTaskIDs.count : 0
        if attentionBadgeCount != count { attentionBadgeCount = count }
        if case let .task(id) = selection, gone.contains(id) { selection = .none }
    }

    private func resetAttentionTasks(from list: [RemoteTask]) {
        guard isConnected else {
            clearAttentionTasks()
            return
        }
        let previous = attentionTaskIDs
        var next = Set<String>()
        for task in list where RemoteSidebarMirror.needsAttention(task) {
            next.insert(task.id)
        }
        attentionTaskIDs = next
        if attentionBadgeCount != next.count { attentionBadgeCount = next.count }
        for id in previous.subtracting(next) { onWithdrawTaskNotification?(id) }
    }

    private func clearAttentionTasks() {
        let withdrawn = Set(tasks.map(\.id)).union(attentionTaskIDs)
        let hadAttention = !attentionTaskIDs.isEmpty || attentionBadgeCount != 0
        attentionTaskIDs.removeAll()
        if attentionBadgeCount != 0 { attentionBadgeCount = 0 }
        if hadAttention {
            for id in withdrawn { onWithdrawTaskNotification?(id) }
        }
    }

    func task(_ id: String) -> RemoteTask? {
        tasks.first { $0.id == id }
    }

    /// The list as the window last showed it (`RemoteHostCache`), until the host's own arrives.
    func showCached(_ list: RemoteHostCache.List) {
        guard !hasSnapshot else { return }
        projects = list.projects
        tasks = list.tasks
        newTask = list.newTask
        followUp = list.followUp
    }

    // MARK: - Showing tasks

    func select(_ selection: Selection) {
        guard selection != self.selection else { return }
        if offersTaskRail, isConnected, case let .task(previous) = self.selection {
            requestInOrder(.taskRail(taskID: previous, watching: false))
        }
        self.selection = selection
        commandError = nil
        // The panel follows the task shown, as each task's side panel is its own, and the task's tabs are listed from
        // the start, as the host's panel lists them.
        let shownTask: String? = if case let .task(taskID) = selection { taskID } else { nil }
        browser.follow(shownTask)
        if browser.taskID != nil {
            if let shownTask { browser.show(taskID: shownTask) } else { browser.hide() }
        }
        guard case let .task(taskID) = selection else { return }
        Task { await readTaskRail(taskID) }
        // A task opened from a schedule, a chip or a notification shows among the tasks.
        showsSchedules = false
        showsArchive = false
        if conversations[taskID] == nil {
            let harness = HarnessKind(rawValue: task(taskID)?.harness ?? HarnessKind.claudeCode.rawValue)
            let conversation = RemoteConversationModel(taskID: taskID, harness: harness, hostName: host.name)
            conversations[taskID] = conversation
            cache?.show(taskID, in: conversation)
            subscribe(taskID)
        } else {
            subscribed.removeAll { $0 == taskID }
            subscribed.append(taskID)
        }
        // A task shown before the host is reached (from the cache, or while it is away) stays unread there.
        if isConnected, task(taskID)?.unread == true {
            send(.markRead(taskID: taskID))
            onWithdrawTaskNotification?(taskID)
        }
    }

    private func subscribe(_ taskID: String) {
        subscribed.removeAll { $0 == taskID }
        subscribed.append(taskID)
        // The conversations shown longest ago are let go, the one shown kept.
        while subscribed.count > Self.keptSubscriptions {
            let dropped = subscribed.removeFirst()
            conversations[dropped] = nil
            taskSettings[dropped] = nil
            taskRailFacts[dropped] = nil
            composerStates[dropped] = nil
            send(.unsubscribeTask(taskID: dropped))
        }
        guard isConnected else { return }
        request(.subscribeTask(taskID: taskID, detail: sendsFullConversation ? .full : .basic)) { [weak self] response in
            guard let conversation = self?.conversations[taskID] else { return }
            if response.ok {
                conversation.load(response.items ?? [], cursor: response.cursor, hasOlder: response.hasOlder == true)
                // Read once subscribed, so the host tells of their changes from now on.
                Task { await self?.readTaskSettings(taskID) }
            } else if response.error?.code == .notFound {
                self?.conversations[taskID] = nil
            }
        }
    }

    /// Earlier turns of a shown conversation (§4.2 `loadOlder`).
    func loadOlder(_ taskID: String) {
        guard let conversation = conversations[taskID], conversation.hasOlder, !conversation.isLoadingOlder,
              let cursor = conversation.cursor else { return }
        conversation.setLoadingOlder(true)
        request(.loadOlder(taskID: taskID, cursor: cursor)) { [weak self] response in
            guard let conversation = self?.conversations[taskID] else { return }
            if response.ok {
                conversation.prepend(response.items ?? [], cursor: response.cursor, hasOlder: response.hasOlder == true)
            } else {
                conversation.setLoadingOlder(false)
                if response.error?.code == .invalidCursor { self?.subscribe(taskID) }
            }
        }
    }

    /// What a line holds beyond its words (§15.8), read once.
    func loadDetail(_ taskID: String, itemID: String) {
        guard let conversation = conversations[taskID], conversation.beginLoadingDetail(itemID) else { return }
        request(.itemDetail(taskID: taskID, itemID: itemID)) { [weak self] response in
            // Not reached: asked again when the line opens next, rather than kept as a line with nothing more.
            if response.error?.code == .unavailable {
                self?.conversations[taskID]?.cancelLoadingDetail(itemID)
                return
            }
            let detail = response.ok
                ? RemoteItemDetail(output: response.output, outputTruncated: response.outputTruncated == true, diffs: response.diffs ?? [])
                : nil
            self?.conversations[taskID]?.setDetail(detail, for: itemID)
        }
    }

    // MARK: - Commands

    /// Sends a request; `onResponse` runs in the order responses and events arrive. A request sent while
    /// no connection is open, or cut off by a dropped one, is answered `unavailable` here.
    func request(_ request: RemoteRequest, onResponse: ((RemoteResponse) -> Void)? = nil) {
        nextRequest += 1
        let id = "c\(nextRequest)"
        pending[id] = { onResponse?($0) }
        Task { [connector] in
            let sent = await connector.send(id: id, request)
            if !sent { self.fail(id) }
        }
    }

    /// Sends a request after the ones sent this way before it have gone out, so a page gets a person's clicks, keys
    /// and text in the order they made them.
    func requestInOrder(_ request: RemoteRequest, onResponse: ((RemoteResponse) -> Void)? = nil) {
        nextRequest += 1
        let id = "c\(nextRequest)"
        pending[id] = { onResponse?($0) }
        let previous = outbox
        outbox = Task { [connector] in
            await previous?.value
            let sent = await connector.send(id: id, request)
            if !sent { self.fail(id) }
        }
    }

    /// Shows the task's browser in the window's panel, on `tabID` or the tab its host's panel shows.
    func showBrowser(taskID: String, tabID: String? = nil) {
        guard offersBrowser else { return }
        browser.show(taskID: taskID, tabID: tabID)
    }

    /// Returns true for host-local web links, including when an older host cannot open them yet.
    /// The window uses this before handing a link to this Mac's default browser.
    @discardableResult
    func openHostBrowserLink(_ url: URL, taskID: String) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host(), BrowserURLPolicy.isLoopback(host) else { return false }
        guard offersBrowser, browser.canControlTabs else {
            commandError = L10n.format("Update Yardlet on %@ to open addresses in its browser.", name)
            return true
        }
        browser.show(taskID: taskID)
        browser.openAddress(url.absoluteString, inNewTab: true)
        return true
    }

    /// Opens a web page in a new tab of the host's browser and shows it in the task's panel, as the local link menu's
    /// "Open in the browser panel" opens one in the task's own browser.
    func openInHostBrowser(_ url: URL, taskID: String) {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), offersBrowser, browser.canControlTabs else { return }
        browser.show(taskID: taskID)
        browser.openAddress(url.absoluteString, inNewTab: true)
    }

    /// A request whose answer the caller waits for.
    func response(to request: RemoteRequest) async -> RemoteResponse {
        await withCheckedContinuation { continuation in
            self.request(request) { continuation.resume(returning: $0) }
        }
    }

    /// A command whose refusal the window shows.
    func send(_ request: RemoteRequest) {
        self.request(request) { [weak self] response in
            if !response.ok { self?.commandError = Self.message(for: response.error, host: self?.name ?? "") }
        }
    }

    /// Sends a command and says whether the host took it, the refusal shown as `send` shows it.
    func perform(_ request: RemoteRequest) async -> Bool {
        let response = await response(to: request)
        if !response.ok { commandError = Self.message(for: response.error, host: name) }
        return response.ok
    }

    private func fail(_ id: String) {
        pending.removeValue(forKey: id)?(.failure(id, RemoteError(.unavailable, "Not connected")))
    }

    private func failPending() {
        let waiting = pending
        pending = [:]
        for (id, handler) in waiting { handler(.failure(id, RemoteError(.unavailable, "Not connected"))) }
    }

    /// A refusal in the person's words: what it is about when the host said (`reason`), else what its code means. The
    /// host's `message` is shown only where the reason says it holds the host's own words (§2).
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
        case .terminal: L10n.format("To use this from here, allow Terminal for this device in Settings › Remote › Paired devices on %@.", host)
        case .fileWrites: L10n.format("To change files from here, allow Write files for this device in Settings › Remote › Paired devices on %@.", host)
        case .fileChanged: L10n.string("This file changed on disk. Your edits are preserved.")
        case .mailCalendar: L10n.format("To read mail and calendar from here, allow Mail and Calendar for this device in Settings › Remote › Paired devices on %@.", host)
        case .account: L10n.format("That account can't be used on %@ now.", host)
        case .worktree: L10n.string("The folder isn't in a Git repository, so it can't have a worktree.")
        case .attachments: L10n.string("This harness doesn't take these pictures or files.")
        }
    }

    // MARK: - Files

    /// Sends a file up in parts (§15.20); its upload ID once the host holds it all (`RemoteFileUpload`).
    func upload(_ url: URL, mediaType: String) async -> String? {
        let result = await RemoteFileUpload.send(url, mediaType: mediaType) { [weak self] part in
            await self?.response(to: .uploadFile(part)) ?? .failure("", RemoteError(.unavailable))
        }
        switch result {
        case let .success(uploadID):
            return uploadID
        case .failure(.tooLarge):
            commandError = L10n.string("The file is too large to send.")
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
