import Foundation
import Observation
import UserNotifications
import YardletMobileCore
import YardletRemote

@MainActor
@Observable
final class HostSession: Identifiable {
    enum Connection: Equatable {
        case connecting
        case connected(RemoteClientPath)
        case unreachable(retryAt: Date?)
        case removed
        case stopped
    }

    nonisolated let id: String
    let isDemo: Bool
    private(set) var host: RemoteSavedHost
    private(set) var connection: Connection = .stopped
    private(set) var closingReason: String?
    private(set) var hasSnapshot = false
    private(set) var projects: [RemoteProject] = []
    private(set) var tasks: [RemoteTask] = []
    private(set) var newTask: RemoteNewTask?
    private(set) var followUp: RemoteFollowUpMode?
    private(set) var taskControls = false
    private(set) var suggestionOptions = false
    private(set) var composerExtensions = false
    private(set) var subtasks = false
    private(set) var harnessSwitch = false
    private(set) var composerStates: [String: RemoteComposerState] = [:]
    private(set) var linkRequests: [LinkRequest] = []
    struct Capabilities: Equatable {
        var scheduledTasks = false
        var hostSettings = false
        var hostAccounts = false
        var hostCalendar = false
        var hostMail = false
        var mailCalendarV2 = false
    }

    private(set) var capabilities = Capabilities()
    private(set) var mailCalendarState: RemoteMailCalendarState?
    private(set) var mailCalendarV2State: RemoteMailCalendarV2State?
    private(set) var mailCalendarV2Changes = 0
    private(set) var hostSettings: RemoteHostSettings?
    private(set) var hostAccounts: RemoteAccountsState?
    private(set) var hostSettingsFailure: String?
    private(set) var hostAccountsFailure: String?
    private(set) var hostSettingsChanges = 0
    private(set) var hostAccountsChanges = 0
    private(set) var scheduledTasks = false
    private(set) var schedulesChanges = 0
    private(set) var taskFiles = false
    private(set) var outputs: [String: [RemoteOutput]] = [:]
    private(set) var nextSteps = false
    private(set) var conversations: [String: ConversationState] = [:]
    private(set) var shownTaskID: String?
    private(set) var hostTakesPresenceStates = false
    private(set) var isForegroundUnlocked = false
    private var toldPhonePresence: (active: Bool, shownTaskID: String?)?
    private(set) var taskSettings: [String: [RemoteSetting]] = [:]
    private(set) var clockOffset: TimeInterval = 0
    var commandError: String?
    let browser = TaskBrowser()

    @ObservationIgnored var pushRegistration: (provider: String, token: String)? {
        didSet { if pushRegistration?.token != oldValue?.token { registerPush() } }
    }
    @ObservationIgnored var onPushKey: ((_ key: Data, _ keyID: String) -> Void)?
    @ObservationIgnored var onReady: (() -> Void)?
    @ObservationIgnored var onRevoked: (() -> Void)?
    @ObservationIgnored private var snapshotConnection: Int?
    @ObservationIgnored private var snapshotSocket: Int?
    @ObservationIgnored private let instanceID = UUID()
    @ObservationIgnored private var clientMessageIDs = false

    @ObservationIgnored private var registeringPush: Task<Void, Never>?
    @ObservationIgnored private var newTaskAsk: Task<Void, Never>?
    @ObservationIgnored private var connector: RemoteHostConnection?
    @ObservationIgnored private let clientKey: RemoteKeyPair
    @ObservationIgnored private let hello: RemoteHandshakeHello
    @ObservationIgnored private let store: RemoteHostStore?
    @ObservationIgnored private var reader: Task<Void, Never>?
    @ObservationIgnored private var finder: BonjourFinder?
    @ObservationIgnored private var pending: [String: (RemoteResponse) -> Void] = [:]
    @ObservationIgnored private var nextRequest = 0
    @ObservationIgnored private var connectionNumber = 0
    @ObservationIgnored private var subscribed: [String] = []
    @ObservationIgnored private var fullConversation: Bool
    @ObservationIgnored private var subscribedDetail: [String: RemoteConversationDetail] = [:]
    @ObservationIgnored static let keptSubscriptions = 6
    @ObservationIgnored private var watchingHostSettingsCount = 0
    @ObservationIgnored private var watchingHostAccountsCount = 0
    @ObservationIgnored private var watchingMailCalendarV2Count = 0
    @ObservationIgnored private var mailCalendarV2StateSeq = 0
    @ObservationIgnored private var appliedMailCalendarV2StateSeq = 0
    @ObservationIgnored private var readingHostSettings = false
    @ObservationIgnored private var dirtyHostSettings = false

    init(host: RemoteSavedHost, clientKey: RemoteKeyPair, hello: RemoteHandshakeHello, store: RemoteHostStore?,
         isDemo: Bool = false) {
        id = host.id
        self.host = host
        self.clientKey = clientKey
        self.hello = hello
        self.store = store
        self.isDemo = isDemo
        fullConversation = host.fullConversation == true
        browser.transport = { [weak self] request, onResponse in self?.request(request, onResponse: onResponse) }
        browser.isConnected = { [weak self] in self?.isConnected == true }
    }

    var name: String { host.name }

    var isConnected: Bool {
        if case .connected = connection { return true }
        return false
    }

    func start() {
        guard connector == nil, let target = host.target else { return }
        let connector = RemoteHostConnection(target: target, clientKey: clientKey, hello: hello)
        self.connector = connector
        if case .removed = connection { return }
        connection = .connecting
        let stream = connector.inbound
        reader = Task { [weak self] in
            for await inbound in stream {
                guard let self else { return }
                self.handle(inbound)
            }
        }
        if !isDemo {
            let finder = BonjourFinder(discoveryID: RemoteIdentity.discoveryID(for: target.hostKey)) { addresses in
                Task { await connector.discovered(addresses) }
            }
            finder.start()
            self.finder = finder
        }
        Task { await connector.start() }
    }

    func stop() {
        reader?.cancel()
        reader = nil
        finder?.cancel()
        finder = nil
        if let connector { Task { await connector.stop() } }
        connector = nil
        failPending()
        harnessSwitch = false
        mailCalendarV2State = nil
        if connection != .removed { connection = .stopped }
    }

    func reconnectNow() {
        guard let connector else { return start() }
        Task { await connector.reconnectNow() }
    }

    private func handle(_ inbound: RemoteHostConnection.Inbound) {
        switch inbound {
        case let .state(state):
            handle(state)
        case let .response(response):
            pending.removeValue(forKey: response.re)?(response)
        case let .event(event):
            handle(event)
        }
    }

    private func handle(_ state: RemoteHostConnection.State) {
        switch state {
        case .idle, .connecting:
            if !isConnected { connection = .connecting }
        case let .connected(path, reply):
            failPending()
            closingReason = nil
            host.update(from: reply)
            store?.save(host)
            if let target = host.target, let connector { Task { await connector.update(target: target) } }
            if let serverTime = reply.serverTime {
                clockOffset = Double(serverTime) / 1000 - Date().timeIntervalSince1970
            }
            connection = .connected(path)
            resync()
            registerPush()
        case let .waiting(retryAt, _):
            failPending()
            mailCalendarV2State = nil
            connection = .unreachable(retryAt: retryAt)
        case .revoked:
            failPending()
            harnessSwitch = false
            mailCalendarV2State = nil
            connection = .removed
            if !isDemo { PushTargets.remove(hostID: id) }
            onRevoked?()
        case .stopped:
            failPending()
            harnessSwitch = false
            mailCalendarV2State = nil
            if connection != .removed { connection = .stopped }
        }
    }

    private func handle(_ event: RemoteEvent) {
        switch event.event {
        case .tasksChanged:
            if let projects = event.projects { self.projects = projects }
            if let offered = event.newTask { newTask = offered }
            if let mode = event.followUp { followUp = mode }
            applyTasks(changed: event.tasks ?? [], removed: event.removedTaskIds ?? [])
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
            composerStates[taskID] = nil
            outputs[taskID] = nil
            subscribed.removeAll { $0 == taskID }
            subscribedDetail[taskID] = nil
            applyTasks(changed: [], removed: [taskID])
        case .taskRailChanged:
            break
        case .taskSettingsChanged:
            guard let taskID = event.taskId, conversations[taskID] != nil else { return }
            if event.composerChanged == true {
                Task { await readComposerState(taskID) }
            } else {
                Task { await readTaskSettings(taskID) }
            }
        case .closing:
            closingReason = event.reason
        case .revoked:
            mailCalendarV2State = nil
            connection = .removed
            onRevoked?()
        case .linkRequest:
            guard let requestID = event.requestId, let code = event.code else { return }
            linkRequests.removeAll { $0.id == requestID }
            linkRequests.append(LinkRequest(id: requestID, name: event.name, code: code))
        case .linkResolved:
            linkRequests.removeAll { $0.id == event.requestId }
        case .attention:
            if let taskID = event.taskId, PushNotice.outdates(event) { withdrawNotices { $0 == taskID } }
            if event.alert == true, isForegroundUnlocked, event.taskId != shownTaskID { ring(event) }
        case .schedulesChanged:
            schedulesChanges += 1
        case .tabFrame, .browserTabsChanged, .tabCopied:
            browser.receive(event)
        case .mailCalendarChanged:
            if capabilities.mailCalendarV2 {
                mailCalendarV2Changes += 1
                if watchingMailCalendarV2Count > 0 {
                    Task { _ = try? await fetchMailCalendarV2State() }
                }
            } else {
                Task { await refreshMailCalendarState() }
            }
        case .hostSettingsChanged:
            hostSettingsChanges += 1
            if watchingHostSettingsCount > 0 {
                Task { _ = await fetchHostSettings(watching: true) }
            }
        case .hostAccountsChanged:
            hostAccountsChanges += 1
            if watchingHostAccountsCount > 0 {
                Task { _ = await fetchHostAccounts(watching: true) }
            }
        case .linked, .linkRefused, .terminalOutput, .terminalClosed:
            break
        }
    }

    private func resync() {
        linkRequests = []
        toldPhonePresence = nil
        if !isForegroundUnlocked {
            toldPhonePresence = (false, nil)
            send(.presence(active: false))
        }
        let number = connectionNumber
        let tag = SnapshotTag()
        let markReady = { [weak self] in
            guard let self, number == connectionNumber, let socket = tag.socket, let ids = tag.clientMessageIDs else { return }
            clientMessageIDs = ids
            snapshotConnection = number
            snapshotSocket = socket
            onReady?()
        }
        request(.snapshot, onSent: { socket in
            tag.socket = socket
            markReady()
        }, onResponse: { [weak self] response in
            guard let self, response.ok else { return }
            projects = response.projects ?? []
            tasks = (response.tasks ?? []).sorted { $0.lastActivityAt > $1.lastActivityAt }
            newTask = response.newTask
            followUp = response.followUp
            applyFlags(response)
            tellPresence()
            if let serverTime = response.serverTime {
                clockOffset = Double(serverTime) / 1000 - Date().timeIntervalSince1970
            }
            hasSnapshot = true
            askForNewTask(on: number)
            withdrawSettledNotices()
            browser.rewatch()
            takeFullConversation(response.fullConversation == true)
            tag.clientMessageIDs = response.clientMessageIds == true
            markReady()
        })
        for taskID in subscribed { subscribe(taskID) }
    }

    private func askForNewTask(on number: Int) {
        newTaskAsk?.cancel()
        guard newTask == nil else { return }
        newTaskAsk = Task { [weak self] in
            for wait in [3, 10, 30] {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self, newTask == nil, isConnected, number == connectionNumber else { return }
                let answer = await self.response(to: .snapshot)
                guard !Task.isCancelled, number == connectionNumber else { return }
                if newTask == nil, let offered = answer.newTask { newTask = offered }
            }
        }
    }

    private func takeFullConversation(_ full: Bool) {
        if full != fullConversation {
            fullConversation = full
            host.fullConversation = full ? true : nil
            store?.save(host)
        }
        for taskID in subscribed {
            if let detail = subscribedDetail[taskID], detail != (full ? .full : .basic) { requestPage(taskID) }
        }
    }

    func refresh() async {
        guard isConnected else {
            reconnectNow()
            return
        }
        let number = connectionNumber
        let response = await response(to: .snapshot)
        guard response.ok else { return }
        if number == connectionNumber, snapshotConnection == number {
            clientMessageIDs = response.clientMessageIds == true
            onReady?()
        }
        projects = response.projects ?? []
        tasks = (response.tasks ?? []).sorted { $0.lastActivityAt > $1.lastActivityAt }
        newTask = response.newTask
        followUp = response.followUp
        applyFlags(response)
        withdrawSettledNotices()
        takeFullConversation(response.fullConversation == true)
    }

    private func applyFlags(_ snapshot: RemoteResponse) {
        let hadControls = taskControls, hadComposer = composerExtensions || harnessSwitch
        taskControls = snapshot.taskControls == true
        suggestionOptions = snapshot.suggestionOptions == true
        composerExtensions = snapshot.composerExtensions == true
        scheduledTasks = snapshot.scheduledTasks == true
        taskFiles = snapshot.taskFiles == true
        nextSteps = snapshot.nextSteps == true
        subtasks = snapshot.subtasks == true
        harnessSwitch = snapshot.harnessSwitch == true
        if !harnessSwitch { letGoOfHarnessSwitches() }
        rereadOpenTasks(taskControls: (hadControls, taskControls), composer: (hadComposer, composerExtensions || harnessSwitch))
        hostTakesPresenceStates = snapshot.presenceStates == true
        capabilities = Capabilities(
            scheduledTasks: snapshot.scheduledTasks == true,
            hostSettings: snapshot.hostSettings == true,
            hostAccounts: snapshot.hostAccounts == true,
            hostCalendar: snapshot.hostCalendar == true,
            hostMail: snapshot.hostMail == true,
            mailCalendarV2: snapshot.mailCalendarV2 == true
        )
        browser.apply(snapshot)
        if capabilities.mailCalendarV2 {
            mailCalendarState = nil
            if watchingMailCalendarV2Count > 0 {
                Task { _ = try? await fetchMailCalendarV2State() }
            }
        } else if capabilities.hostCalendar || capabilities.hostMail {
            mailCalendarV2State = nil
            Task { await refreshMailCalendarState() }
        } else {
            mailCalendarState = nil
            mailCalendarV2State = nil
        }
        if capabilities.hostSettings {
            if watchingHostSettingsCount > 0 {
                Task { _ = await fetchHostSettings(watching: true) }
            }
        } else {
            hostSettings = nil
        }
        if capabilities.hostAccounts {
            if watchingHostAccountsCount > 0 {
                Task { _ = await fetchHostAccounts(watching: true) }
            }
        } else {
            hostAccounts = nil
        }
    }

    func refreshMailCalendarState() async {
        guard isConnected, !capabilities.mailCalendarV2, capabilities.hostCalendar || capabilities.hostMail else { return }
        let response = await response(to: .mailCalendarState(watching: true))
        if response.ok, let state = response.mailCalendarState {
            mailCalendarState = state
        }
    }

    func beginWatchingMailCalendarV2() {
        watchingMailCalendarV2Count += 1
        if isConnected, capabilities.mailCalendarV2 {
            Task { _ = try? await fetchMailCalendarV2State() }
        }
    }

    func endWatchingMailCalendarV2() {
        guard watchingMailCalendarV2Count > 0 else { return }
        watchingMailCalendarV2Count -= 1
        if watchingMailCalendarV2Count == 0, capabilities.mailCalendarV2, isConnected {
            request(.mailCalendarV2State(watching: false))
        }
    }

    @discardableResult
    func fetchMailCalendarV2State() async throws -> RemoteMailCalendarV2State {
        guard isConnected, capabilities.mailCalendarV2 else {
            throw RemoteError(.unavailable, "Not connected")
        }
        mailCalendarV2StateSeq += 1
        let seq = mailCalendarV2StateSeq
        let conn = connectionNumber
        let answer = await response(to: .mailCalendarV2State(watching: true))
        guard connectionNumber == conn, capabilities.mailCalendarV2 else {
            throw RemoteError(.unavailable, "Not connected")
        }
        if answer.ok, let state = answer.mailCalendarV2State {
            if seq >= appliedMailCalendarV2StateSeq {
                appliedMailCalendarV2StateSeq = seq
                if mailCalendarV2State != state { mailCalendarV2State = state }
            }
            return state
        }
        let error = answer.error ?? RemoteError(.internal, "Couldn't load Mail and Calendar state")
        if error.code == .notAllowed {
            revokeMailCalendarV2PermissionLocally()
        }
        throw error
    }

    func sendMailCalendarV2(_ request: RemoteMailCalendarV2Request) async throws -> RemoteMailCalendarV2Response {
        guard isConnected, capabilities.mailCalendarV2 else {
            throw RemoteError(.unavailable, "Not connected")
        }
        if let validationError = request.validationError {
            throw validationError
        }
        let conn = connectionNumber
        let answer = await response(to: .mailCalendarV2(request))
        guard connectionNumber == conn else {
            throw RemoteError(.unavailable, "Not connected")
        }
        if answer.ok {
            return answer.mailCalendarV2Result ?? RemoteMailCalendarV2Response()
        }
        let error = answer.error ?? RemoteError(.internal, "Request failed")
        if error.code == .notAllowed {
            revokeMailCalendarV2PermissionLocally()
        }
        throw error
    }

    func revokeMailCalendarV2PermissionLocally() {
        mailCalendarV2StateSeq += 1
        appliedMailCalendarV2StateSeq = mailCalendarV2StateSeq
        if var state = mailCalendarV2State {
            state.permitted = false
            state.mailAccounts = []
            state.calendarAccounts = []
            mailCalendarV2State = state
        } else {
            mailCalendarV2State = RemoteMailCalendarV2State(permitted: false)
        }
    }

    func beginWatchingHostSettings() {
        watchingHostSettingsCount += 1
        if isConnected, capabilities.hostSettings {
            Task { _ = await fetchHostSettings(watching: true) }
        }
    }

    func endWatchingHostSettings() {
        guard watchingHostSettingsCount > 0 else { return }
        watchingHostSettingsCount -= 1
        if watchingHostSettingsCount == 0, capabilities.hostSettings, isConnected {
            request(.hostSettings(watching: false))
        }
    }

    func watchHostSettings() async {
        beginWatchingHostSettings()
    }

    func unwatchHostSettings() {
        endWatchingHostSettings()
    }

    @discardableResult
    func fetchHostSettings(watching: Bool = true) async -> RemoteHostSettings? {
        guard isConnected, capabilities.hostSettings else { return nil }
        guard !readingHostSettings else {
            dirtyHostSettings = true
            return hostSettings
        }
        readingHostSettings = true
        hostSettingsFailure = nil
        defer { readingHostSettings = false }
        repeat {
            dirtyHostSettings = false
            let answer = await response(to: .hostSettings(watching: watching))
            guard capabilities.hostSettings else { return nil }
            if answer.ok, let page = answer.settingsPage {
                if hostSettings != page { hostSettings = page }
                hostSettingsFailure = nil
            } else if !answer.ok {
                hostSettingsFailure = readFailure(answer.error)
                if hostSettings != nil { commandError = hostSettingsFailure }
            }
        } while dirtyHostSettings && isConnected
        return hostSettings
    }

    @discardableResult
    func setHostSetting(id: String, value: String, confirmed: Bool = false) async -> Bool {
        guard isConnected, capabilities.hostSettings else { return false }
        let answer = await response(to: .setHostSetting(setting: id, value: value, confirmed: confirmed))
        if answer.ok, let page = answer.settingsPage {
            hostSettings = page
            return true
        }
        commandError = Self.message(for: answer.error, host: name, otherwise: [
            .notAllowed: String(localized: "Allow Change settings for this device on \(name) to edit settings.")
        ])
        return false
    }

    @discardableResult
    func saveHostInstructions(text: String) async -> Bool {
        guard isConnected, capabilities.hostSettings else { return false }
        let answer = await response(to: .saveHostInstructions(text: text))
        if answer.ok, let page = answer.settingsPage {
            hostSettings = page
            return true
        }
        commandError = Self.message(for: answer.error, host: name, otherwise: [
            .notAllowed: String(localized: "Allow Change settings for this device on \(name) to edit instructions.")
        ])
        return false
    }

    @discardableResult
    func runHostCLIUpdate(action: String, harness: String? = nil) async -> Bool {
        guard isConnected, capabilities.hostSettings else { return false }
        let answer = await response(to: .hostCLIUpdate(action: action, harness: harness))
        if answer.ok, let page = answer.settingsPage {
            hostSettings = page
            return true
        }
        commandError = Self.message(for: answer.error, host: name, otherwise: [
            .notAllowed: String(localized: "Allow Change settings for this device on \(name) to update CLIs.")
        ])
        return false
    }

    func beginWatchingHostAccounts() {
        watchingHostAccountsCount += 1
        if isConnected, capabilities.hostAccounts {
            Task { _ = await fetchHostAccounts(watching: true) }
        }
    }

    func endWatchingHostAccounts() {
        guard watchingHostAccountsCount > 0 else { return }
        watchingHostAccountsCount -= 1
        if watchingHostAccountsCount == 0, capabilities.hostAccounts, isConnected {
            request(.hostAccounts(watching: false))
        }
    }

    func watchHostAccounts() async {
        beginWatchingHostAccounts()
    }

    func unwatchHostAccounts() {
        endWatchingHostAccounts()
    }

    @discardableResult
    func fetchHostAccounts(watching: Bool = true, refreshHarnesses: [String] = []) async -> RemoteAccountsState? {
        guard isConnected, capabilities.hostAccounts else { return nil }
        hostAccountsFailure = nil
        let answer = await response(to: .hostAccounts(watching: watching, refreshHarnesses: refreshHarnesses))
        if answer.ok, let state = answer.hostAccountsState {
            if hostAccounts != state { hostAccounts = state }
            hostAccountsFailure = nil
            return state
        }
        if !answer.ok {
            hostAccountsFailure = readFailure(answer.error)
            if hostAccounts != nil { commandError = hostAccountsFailure }
        }
        return nil
    }

    private func readFailure(_ error: RemoteError?) -> String {
        if isConnected, error?.code == .unavailable, error?.reason == nil {
            return String(localized: "\(name) doesn't support this yet. Update Yardlet on \(name).")
        }
        return Self.message(for: error, host: name)
    }

    @discardableResult
    func setHostAccount(
        harness: String? = nil,
        accountID: String? = nil,
        automaticAssignment: Bool? = nil,
        settingID: String? = nil,
        enabled: Bool? = nil
    ) async -> Bool {
        guard isConnected, capabilities.hostAccounts else { return false }
        let answer = await response(to: .setHostAccount(
            harness: harness,
            accountID: accountID,
            automaticAssignment: automaticAssignment,
            settingID: settingID,
            enabled: enabled
        ))
        if answer.ok {
            if let state = answer.hostAccountsState { hostAccounts = state }
            return true
        }
        commandError = Self.message(for: answer.error, host: name, otherwise: [
            .notAllowed: String(localized: "Allow Change settings for this device on \(name) to change accounts.")
        ])
        return false
    }

    @discardableResult
    func setHostConnector(id: String, enabled: Bool) async -> Bool {
        guard isConnected, capabilities.hostAccounts else { return false }
        let answer = await response(to: .setHostConnector(id: id, enabled: enabled))
        if answer.ok {
            if let state = answer.hostAccountsState { hostAccounts = state }
            return true
        }
        commandError = Self.message(for: answer.error, host: name, otherwise: [
            .notAllowed: String(localized: "Allow Change settings for this device on \(name) to change connectors.")
        ])
        return false
    }

    @discardableResult
    func performHostConnectorAction(_ action: RemoteConnectorAction, id: String) async -> Bool {
        guard isConnected, capabilities.hostAccounts else { return false }
        let answer = await response(to: .hostConnectorAction(id: id, action: action, confirmed: action == .remove))
        if answer.ok {
            if let state = answer.hostAccountsState { hostAccounts = state }
            return true
        }
        commandError = Self.message(for: answer.error, host: name, otherwise: [
            .notAllowed: String(localized: "Allow Change settings for this device on \(name) to change connectors.")
        ])
        return false
    }

    func sendConnectorSetup(_ setup: RemoteConnectorSetupRequest) async -> RemoteResponse {
        guard isConnected, capabilities.hostAccounts else {
            return .failure(setup.operationID, RemoteError(.unavailable, "Not connected"))
        }
        return await response(to: .connectorSetup(setup))
    }

    private func applyTasks(changed: [RemoteTask], removed: [String]) {
        guard !changed.isEmpty || !removed.isEmpty else { return }
        var next = tasks
        let gone = Set(removed)
        if !gone.isEmpty { next.removeAll { gone.contains($0.id) } }
        for task in changed {
            if let index = next.firstIndex(where: { $0.id == task.id }) {
                if next[index].harness != task.harness, conversations[task.id] != nil {
                    Task { await readTaskSettings(task.id) }
                }
                next[index] = task
            } else {
                next.append(task)
            }
        }
        next.sort { $0.lastActivityAt > $1.lastActivityAt }
        tasks = next
    }

    func task(_ id: String) -> RemoteTask? {
        tasks.first { $0.id == id }
    }

    func project(_ id: String?) -> RemoteProject? {
        guard let id else { return nil }
        return projects.first { $0.id == id }
    }

    func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000 - clockOffset)
    }

    private func registerPush() {
        guard isConnected, !isDemo, let registration = pushRegistration,
              let relay = PushTargets.relay(for: host), let room = host.room else { return }
        let connection = connectionNumber
        let previous = registeringPush
        registeringPush = Task { [weak self, id] in
            await previous?.value
            guard let self, connectionNumber == connection, isConnected else { return }
            guard let target = await PushTargets.register(provider: registration.provider, token: registration.token,
                                                          relay: relay, room: room, hostID: id),
                  connectionNumber == connection, isConnected else { return }
            let answer = await response(to: .registerPush(provider: registration.provider, token: target))
            guard answer.ok, let text = answer.pushKey, let key = RemoteEncoding.data(base64url: text),
                  let keyID = answer.pushKeyId else { return }
            onPushKey?(key, keyID)
        }
    }

    private func ring(_ event: RemoteEvent) {
        guard PushNotice.kind(of: event) != nil, let taskID = event.taskId else { return }
        var event = event
        event.macName = event.macName ?? name
        let content = UNMutableNotificationContent()
        PushNotice.fill(content, with: event, hostID: id)
        let identifier = "live-\(id)-\(taskID)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    func setForegroundUnlocked(_ unlocked: Bool) {
        guard isForegroundUnlocked != unlocked else { return }
        isForegroundUnlocked = unlocked
        tellPresence()
    }

    func leave(_ taskID: String) {
        if shownTaskID == taskID {
            shownTaskID = nil
            tellPresence()
        }
    }

    private func tellPresence() {
        guard isConnected, hostTakesPresenceStates else { return }
        let active = isForegroundUnlocked
        let shown = active ? shownTaskID : nil
        if let told = toldPhonePresence, told.active == active, told.shownTaskID == shown { return }
        toldPhonePresence = (active, shown)
        send(.presence(active: active, shownTaskID: shown))
    }

    private func withdrawNotices(_ matching: @escaping @Sendable (_ taskID: String) -> Bool) {
        let hostID = id
        Task { await PushNotice.withdraw { $0 == hostID && matching($1) } }
    }

    private func withdrawSettledNotices() {
        let notified = Set(tasks.filter { $0.attention == .waiting || $0.attention == .unread }.map(\.id))
        withdrawNotices { !notified.contains($0) }
    }

    func allowOnceFromNotification(taskID: String, requestID: String, mayAnswer: () -> Bool) async {
        guard isConnected else {
            commandError = Self.message(for: RemoteError(.unavailable), host: name)
            return
        }
        let connection = connectionNumber
        if conversations[taskID] == nil { conversations[taskID] = ConversationState(taskID: taskID) }
        let page = await withCheckedContinuation { continuation in
            subscribe(taskID) { continuation.resume(returning: $0) }
        }
        guard connectionNumber == connection, isConnected, mayAnswer() else { return }
        guard page.ok else {
            commandError = Self.message(for: page.error, host: name)
            return
        }
        guard let request = conversations[taskID]?.pendingRequests.first(where: { $0.requestId == requestID }),
              (request.requestKind ?? "approval") == "approval",
              request.options?.contains(RemoteApprovalAnswer.allowOnce.rawValue) == true else {
            commandError = Self.message(for: RemoteError(.requestNotFound), host: name)
            return
        }
        guard Self.allowsUnread(request) else {
            commandError = String(localized: "This command is too long to allow from a notification. Read it whole, then allow it.")
            return
        }
        await perform(.answerApproval(taskID: taskID, requestID: requestID, answer: .allowOnce))
    }

    func denyFromNotification(taskID: String, requestID: String) async -> MobileNoticeDenyOutcome {
        guard isConnected else { return .notConnected }
        let number = connectionNumber
        let sent = SentFlag()
        let response = await withCheckedContinuation { continuation in
            request(.answerApproval(taskID: taskID, requestID: requestID, answer: .deny),
                    onSent: { _ in sent.value = true }, onResponse: { continuation.resume(returning: $0) })
        }
        if response.ok { return .ok }
        guard sent.value, connectionNumber == number, isConnected else { return .notConnected }
        return .failed(response.error ?? RemoteError(.internal))
    }

    static let noticeLine = 120

    static func allowsUnread(_ request: RemoteItem) -> Bool {
        let command = (request.command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return command.isEmpty
            || (request.truncated != true && command.count <= noticeLine && !command.contains(where: \.isNewline))
    }

    func open(_ taskID: String) -> ConversationState {
        let conversation: ConversationState
        if let open = conversations[taskID] {
            conversation = open
            subscribed.removeAll { $0 == taskID }
            subscribed.append(taskID)
        } else {
            conversation = ConversationState(taskID: taskID)
            conversations[taskID] = conversation
            subscribe(taskID)
        }
        shownTaskID = taskID
        tellPresence()
        if isConnected, task(taskID)?.unread == true { send(.markRead(taskID: taskID)) }
        withdrawNotices { $0 == taskID }
        return conversation
    }

    private func subscribe(_ taskID: String, then: ((RemoteResponse) -> Void)? = nil) {
        subscribed.removeAll { $0 == taskID }
        subscribed.append(taskID)
        while subscribed.count > Self.keptSubscriptions {
            let dropped = subscribed.removeFirst()
            conversations[dropped] = nil
            taskSettings[dropped] = nil
            composerStates[dropped] = nil
            outputs[dropped] = nil
            subscribedDetail[dropped] = nil
            send(.unsubscribeTask(taskID: dropped))
        }
        requestPage(taskID, then: then)
    }

    private func requestPage(_ taskID: String, then: ((RemoteResponse) -> Void)? = nil) {
        guard isConnected else {
            then?(.failure("", RemoteError(.unavailable)))
            return
        }
        let detail: RemoteConversationDetail = fullConversation ? .full : .basic
        subscribedDetail[taskID] = detail
        request(.subscribeTask(taskID: taskID, detail: detail)) { [weak self] response in
            defer { then?(response) }
            guard let conversation = self?.conversations[taskID] else { return }
            if response.ok {
                conversation.load(response.items ?? [], cursor: response.cursor, hasOlder: response.hasOlder == true)
                Task {
                    await self?.readTaskSettings(taskID)
                    await self?.readComposerState(taskID)
                }
            } else if response.error?.code == .notFound {
                conversation.markGone()
            }
        }
    }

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

    func loadDetail(_ taskID: String, itemID: String) {
        guard let conversation = conversations[taskID], conversation.beginLoadingDetail(itemID) else { return }
        request(.itemDetail(taskID: taskID, itemID: itemID)) { [weak self] response in
            if response.error?.code == .unavailable {
                self?.conversations[taskID]?.cancelLoadingDetail(itemID)
                return
            }
            let detail = response.ok
                ? RemoteItemDetail(output: response.output, outputTruncated: response.outputTruncated == true,
                                   diffs: response.diffs ?? [])
                : RemoteItemDetail()
            self?.conversations[taskID]?.setDetail(detail, for: itemID)
        }
    }

    func readTaskSettings(_ taskID: String, prepare: Bool = false) async {
        guard taskControls else { return }
        let response = await response(to: .taskSettings(taskID: taskID, prepare: prepare))
        if response.ok, let settings = response.settings { taskSettings[taskID] = settings }
    }

    func setTaskSetting(_ taskID: String, setting: String, value: String, confirmed: Bool = false) async -> String? {
        let response = await response(to: .setTaskSetting(taskID: taskID, setting: setting, value: value,
                                                           confirmed: confirmed))
        guard response.ok else { return Self.message(for: response.error, host: name) }
        if let settings = response.settings { taskSettings[taskID] = settings }
        return nil
    }

    @discardableResult
    func readComposerState(_ taskID: String) async -> RemoteComposerState? {
        guard composerExtensions || harnessSwitch else { return nil }
        let response = await response(to: .composerState(taskID: taskID))
        guard response.ok, let state = response.composerState else { return nil }
        if conversations[taskID] != nil { composerStates[taskID] = state }
        return state
    }

    @discardableResult
    func switchHarness(_ taskID: String, _ action: RemoteHarnessSwitchAction) async -> RemoteResponse {
        let reply = await response(to: .harnessSwitch(taskID: taskID, action))
        guard reply.ok else {
            commandError = Self.message(for: reply.error, host: name, otherwise: [
                .requestNotFound: String(localized: "The task has changed, so this can't be done now.")
            ])
            if isConnected { await readComposerState(taskID) }
            return reply
        }
        commandError = nil
        if let state = reply.composerState, conversations[taskID] != nil { composerStates[taskID] = state }
        return reply
    }

    func readSwitchPreview(_ taskID: String, switchID: String, mode: String?) async -> RemoteHarnessSwitchPreview? {
        await readSwitchPreview(taskID, .readPreview(switchID: switchID)) { $0.id == switchID && $0.mode == mode }
    }

    func readSwitchPreview(_ taskID: String, markID: String) async -> RemoteHarnessSwitchPreview? {
        await readSwitchPreview(taskID, .readMark(markID: markID)) { $0.id == markID }
    }

    private func readSwitchPreview(_ taskID: String, _ action: RemoteHarnessSwitchAction,
                                   answers: (RemoteHarnessSwitchPreview) -> Bool) async -> RemoteHarnessSwitchPreview? {
        guard isConnected, harnessSwitch else { return nil }
        let reply = await response(to: .harnessSwitch(taskID: taskID, action))
        guard reply.ok, let preview = reply.switchPreview, answers(preview) else { return nil }
        return preview
    }

    func mayRepeat(_ message: MobileQueuedMessage) async -> Bool {
        guard MobileHarnessSwitchRules.asksBeforeRepeating(message, hostSwitches: harnessSwitch) else { return true }
        return MobileHarnessSwitchRules.mayRepeat(after: isConnected ? await readComposerState(message.taskID) : nil)
    }

    private func rereadOpenTasks(taskControls: (was: Bool, now: Bool), composer: (was: Bool, now: Bool)) {
        for taskID in subscribed where conversations[taskID]?.isLoaded == true {
            let rereads = MobileHarnessSwitchRules.rereads(taskControls: taskControls, composer: composer,
                                                           hostSwitches: harnessSwitch,
                                                           hasSwitchState: composerStates[taskID]?.harnessSwitch != nil)
            guard rereads.settings || rereads.composer else { continue }
            Task {
                if rereads.settings { await readTaskSettings(taskID) }
                if rereads.composer { await readComposerState(taskID) }
            }
        }
    }

    private func letGoOfHarnessSwitches() {
        for taskID in composerStates.keys where composerStates[taskID]?.harnessSwitch != nil {
            composerStates[taskID]?.harnessSwitch = nil
        }
    }

    @discardableResult
    func composerAction(_ taskID: String, action: String, itemID: String? = nil, value: String? = nil) async -> Bool {
        let response = await response(to: .composerAction(taskID: taskID, action: action, itemID: itemID, value: value))
        if response.ok {
            if let state = response.composerState, conversations[taskID] != nil { composerStates[taskID] = state }
        } else {
            commandError = Self.message(for: response.error, host: name)
        }
        return response.ok
    }

    func nextStep(_ taskID: String, turnID: String, action: RemoteNextStep) {
        Task { await nextStep(taskID, turnID: turnID, action: action, text: nil) }
    }

    struct Refusal: Error {
        let message: String
    }

    func readSubtask(_ taskID: String, activityID: String) async -> Result<RemoteSubtaskTranscript, Refusal> {
        let response = await response(to: .subtask(taskID: taskID, activityID: activityID, stop: false))
        if response.ok { return .success(response.subtask ?? RemoteSubtaskTranscript()) }
        return .failure(Refusal(message: subtaskRefusal(response.error)
            ?? String(localized: "Couldn't load the subagent's conversation.")))
    }

    func stopSubtask(_ taskID: String, activityID: String) async -> String? {
        let response = await response(to: .subtask(taskID: taskID, activityID: activityID, stop: true))
        guard !response.ok else { return nil }
        return subtaskRefusal(response.error) ?? Self.message(for: response.error, host: name)
    }

    private func subtaskRefusal(_ error: RemoteError?) -> String? {
        switch error?.code {
        case .notFound?: String(localized: "\(name) no longer has this subagent.")
        case .unavailable? where error?.reason == nil: String(localized: "Can't reach \(name) right now.")
        default: nil
        }
    }

    struct LinkRequest: Identifiable, Equatable {
        let id: String
        let name: String?
        let code: String
    }

    func answerLink(_ requestID: String, approve: Bool) {
        linkRequests.removeAll { $0.id == requestID }
        send(.answerLink(requestID: requestID, approve: approve))
    }

    func composerCommands(_ taskID: String) async -> [RemoteComposerCommand]? {
        guard taskControls, isConnected else { return nil }
        let response = await response(to: .composerCommands(taskID: taskID))
        return response.ok ? response.commands ?? [] : nil
    }

    func runComposerCommand(_ taskID: String, name: String, arguments: String? = nil) async -> (ok: Bool, started: String?) {
        let response = await response(to: .runComposerCommand(taskID: taskID, command: name, arguments: arguments))
        guard response.ok else {
            var words = [RemoteErrorCode.notAllowed: String(localized: "This command can't run now.")]
            if task(taskID)?.running == true { words[.busy] = String(localized: "Available once this turn ends.") }
            commandError = Self.message(for: response.error, host: self.name, otherwise: words)
            return (false, nil)
        }
        return (true, response.taskId.flatMap { $0 == taskID ? nil : $0 })
    }

    func editMessage(_ taskID: String, turnID: String, text: String) async -> Bool {
        let response = await response(to: .editMessage(taskID: taskID, turnID: turnID, text: text))
        if !response.ok {
            commandError = Self.message(for: response.error, host: name,
                                        otherwise: [.notAllowed: String(localized: "This message can't be edited now.")])
        }
        return response.ok
    }

    func fork(_ taskID: String, turnID: String) async -> String? {
        let response = await response(to: .forkTask(taskID: taskID, turnID: turnID))
        guard response.ok else {
            commandError = Self.message(for: response.error, host: name, otherwise: [
                .notAllowed: String(localized: "You can't fork from this turn now."),
                .internal: String(localized: "The fork didn't start.")
            ])
            return nil
        }
        return response.taskId
    }

    static func message(for error: RemoteError?, host: String, otherwise: [RemoteErrorCode: String]) -> String {
        if let error, error.reason == nil, let words = otherwise[error.code] { return words }
        return message(for: error, host: host)
    }

    @discardableResult
    func nextStep(_ taskID: String, turnID: String, action: RemoteNextStep, text: String?) async -> Bool {
        let response = await response(to: .nextStep(taskID: taskID, turnID: turnID, action: action, text: text))
        if !response.ok {
            let moved = String(localized: "The task has changed, so this can't be done now.")
            commandError = Self.message(for: response.error, host: name, otherwise: [.notFound: moved, .notAllowed: moved])
        }
        return response.ok
    }

    func upload(_ url: URL, mediaType: String) async -> String? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let result = await RemoteFileUpload.send(url, mediaType: mediaType) { [weak self] part in
            await self?.response(to: .uploadFile(part)) ?? .failure("", RemoteError(.unavailable))
        }
        switch result {
        case let .success(uploadID):
            return uploadID
        case .failure(.tooLarge):
            commandError = String(localized: "The file is too large to send.")
        case let .failure(.refused(error)) where error?.code == .tooLarge:
            commandError = String(localized: "\(name) doesn't have enough free disk space for this file.")
        case let .failure(.refused(error)):
            commandError = Self.message(for: error, host: name)
        case .failure(.unreadable):
            commandError = String(localized: "The file can't be read any more. Remove it from the message.")
        case .failure(.cancelled):
            break
        }
        return nil
    }

    func loadOutputs(_ taskID: String) async {
        guard taskFiles, isConnected else { return }
        let response = await response(to: .taskOutputs(taskID: taskID))
        guard response.ok, conversations[taskID] != nil else { return }
        let listed = response.outputs ?? []
        if outputs[taskID] != listed { outputs[taskID] = listed }
    }

    func readFile(_ path: String, of taskID: String, into folder: URL,
                  progress: @escaping @MainActor @Sendable (RemoteFileDownload.Progress) -> Void)
        async -> Result<RemoteFileDownload.File, RemoteFileDownload.Failure> {
        await RemoteFileDownload.read(into: folder) { [weak self] offset in
            await self?.response(to: .readFile(taskID: taskID, path: path, offset: offset)) ?? .failure("", RemoteError(.unavailable))
        } reconnected: { [weak self] in
            await self?.waitForConnection() ?? false
        } progress: { part in
            await progress(part)
        }
    }

    private struct OutboxConnectionID: Hashable, Sendable {
        let session: UUID
        let number: Int
    }

    var outboxConnection: MobileOutboxConnection? {
        guard isConnected, snapshotConnection == connectionNumber, snapshotSocket != nil else { return nil }
        return MobileOutboxConnection(id: AnyHashableSendable(OutboxConnectionID(session: instanceID, number: connectionNumber)),
                                      resendsSafely: clientMessageIDs)
    }

    func sendQueued(_ message: MobileQueuedMessage, on connection: MobileOutboxConnection) async
        -> MobileOutboxSendOutcome {
        guard outboxConnection?.id == connection.id, let connector, let socket = snapshotSocket else { return .notSent }
        let number = connectionNumber
        nextRequest += 1
        let id = "p\(nextRequest)"
        let attempt = QueuedAttempt()
        let request = message.request
        return await withCheckedContinuation { continuation in
            attempt.continuation = continuation
            pending[id] = { [weak self] response in
                guard self?.connectionNumber == number else {
                    attempt.connectionEnded = true
                    if let sent = attempt.sent { attempt.finish(sent ? .unknown : .notSent) }
                    return
                }
                attempt.finish(MobileOutboxRules.outcome(of: response, connectionEnded: false, wentOut: true))
            }
            Task { [weak self] in
                let sent = await connector.send(id: id, request, onSocket: socket) != nil
                attempt.sent = sent
                if !sent {
                    self?.pending.removeValue(forKey: id)
                    attempt.finish(.notSent)
                } else if attempt.connectionEnded {
                    attempt.finish(.unknown)
                }
            }
            attempt.timeout = Task { [weak self] in
                try? await Task.sleep(for: Self.queuedSendTimeout)
                guard !Task.isCancelled else { return }
                self?.pending.removeValue(forKey: id)
                attempt.finish(attempt.sent == false ? .notSent : .unknown)
            }
        }
    }

    static let queuedSendTimeout: Duration = .seconds(30)

    private func waitForConnection(within limit: Duration = .seconds(30)) async -> Bool {
        let end = ContinuousClock.now + limit
        while !isConnected {
            guard ContinuousClock.now < end, !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return true
    }

    func request(_ request: RemoteRequest, onResponse: ((RemoteResponse) -> Void)? = nil) {
        self.request(request, onSent: nil, onResponse: onResponse)
    }

    private func request(_ request: RemoteRequest, onSent: ((Int) -> Void)?,
                         onResponse: ((RemoteResponse) -> Void)?) {
        nextRequest += 1
        let id = "p\(nextRequest)"
        pending[id] = { onResponse?($0) }
        guard let connector else { return fail(id) }
        Task {
            if let socket = await connector.send(id: id, request, onSocket: nil) {
                onSent?(socket)
            } else {
                self.fail(id)
            }
        }
    }

    func response(to request: RemoteRequest) async -> RemoteResponse {
        await withCheckedContinuation { continuation in
            self.request(request) { continuation.resume(returning: $0) }
        }
    }

    func send(_ request: RemoteRequest) {
        self.request(request) { [weak self] response in
            guard let self, !response.ok else { return }
            commandError = Self.message(for: response.error, host: name)
        }
    }

    @discardableResult
    func perform(_ request: RemoteRequest) async -> Bool {
        await refusal(of: request) == nil
    }

    func refusal(of request: RemoteRequest) async -> RemoteError? {
        let response = await response(to: request)
        guard !response.ok else { return nil }
        commandError = Self.message(for: response.error, host: name)
        return response.error ?? RemoteError(.internal)
    }

    private func fail(_ id: String) {
        pending.removeValue(forKey: id)?(.failure(id, RemoteError(.unavailable, "Not connected")))
    }

    private func failPending() {
        connectionNumber += 1
        letGoOfHarnessSwitches()
        browser.connectionEnded()
        let waiting = pending
        pending = [:]
        for (id, handler) in waiting { handler(.failure(id, RemoteError(.unavailable, "Not connected"))) }
    }

    static func message(for error: RemoteError?, host: String) -> String {
        if let error, error.reason == .failed || error.reason == .form,
           !error.message.isEmpty, error.message != error.code.rawValue {
            return error.message
        }
        if let reason = error?.reason, let words = words(for: reason, host: host) { return words }
        switch error?.code {
        case .unavailable?: return String(localized: "Can't reach \(host) right now.")
        case .busy?: return String(localized: "\(host) is changing this task. Try again in a moment.")
        case .requestNotFound?: return String(localized: "This request was already answered.")
        case .notAllowed?: return String(localized: "That isn't offered for this task now.")
        case .unsupportedCommand?: return String(localized: "Slash commands run on \(host).")
        case .tooLarge?: return String(localized: "The message is too long.")
        case .emptyMessage?: return String(localized: "Write a message first.")
        case .rateLimited?: return String(localized: "Too many requests. Try again in a moment.")
        case .notRunning?: return String(localized: "Nothing is running.")
        case .notFound?: return String(localized: "\(host) no longer lists this task.")
        default: return String(localized: "\(host) couldn't do that.")
        }
    }

    static func words(for reason: RemoteRefusal, host: String) -> String? {
        switch reason {
        case .harness: String(localized: "\(host) can't use this harness now.")
        case .setting: String(localized: "\(host) doesn't take this setting now.")
        case .confirmation: String(localized: "Confirm this choice on \(host).")
        case .terminal:
            String(localized: "To use this from here, allow full access for this device in Settings › Remote › Paired devices on \(host).")
        case .fileWrites:
            String(localized: "To change files from here, allow full access for this device in Settings › Remote › Paired devices on \(host).")
        case .fileChanged: String(localized: "The file changed on \(host). Open it again.")
        case .account: String(localized: "\(host) can't move this task to that account now.")
        case .worktree: String(localized: "This project isn't in a Git repository, so it can't start in a new worktree.")
        case .attachments: String(localized: "This task doesn't take pictures or files.")
        case .upload: String(localized: "\(host) no longer has this message's files. They are being uploaded again; then send the message again.")
        case .signIn: String(localized: "Sign in to the harness on \(host) first.")
        case .folderMissing: String(localized: "This task's folder is no longer on \(host).")
        case .notConnected: String(localized: "This task isn't connected to its harness on \(host).")
        case .otherApp: String(localized: "Another app is using this task's conversation.")
        case .editing: String(localized: "A message of this task is being edited on \(host).")
        case .changing: String(localized: "This task is changing on \(host). Try again in a moment.")
        case .queue: String(localized: "Messages are waiting in the queue, so this can't be done now.")
        case .running: String(localized: "This can be done once the turn ends.")
        case .hostOnly: String(localized: "Do this on \(host).")
        case .mailCalendar:
            String(localized: "To use Mail and Calendar from here, allow full access for this device in Settings › Remote › Paired devices on \(host).")
        case .failed, .form: nil
        }
    }
}

@MainActor
private final class SnapshotTag {
    var socket: Int?
    var clientMessageIDs: Bool?
}

@MainActor
private final class QueuedAttempt {
    var sent: Bool?
    var connectionEnded = false
    var continuation: CheckedContinuation<MobileOutboxSendOutcome, Never>?
    var timeout: Task<Void, Never>?

    func finish(_ outcome: MobileOutboxSendOutcome) {
        timeout?.cancel()
        timeout = nil
        continuation?.resume(returning: outcome)
        continuation = nil
    }
}

@MainActor
private final class SentFlag {
    var value = false
}
