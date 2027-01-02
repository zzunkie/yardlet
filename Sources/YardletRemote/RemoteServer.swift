import Foundation

public protocol RemoteChannel: AnyObject, Sendable {
    func send(_ text: String)
    func close(_ code: RemoteCloseCode)
    func becameDevice()
}

extension RemoteChannel {
    public func becameDevice() {}
}

public enum RemoteBridgeChange: Equatable, Sendable {
    case tasks
    case conversation(String)
    case schedules
    case taskRail(String)
    case taskSettings(String)
    case composerState(String)
    case browserTabs(String)
    case tabPainted(taskID: String, tabID: String)
    case tabCopied(taskID: String, tabID: String, text: String, permit: UUID)
    case hostSettings
    case hostAccounts
    case mailCalendar
    case mailFiles
}

public enum RemoteCommand: Equatable, Sendable {
    case sendMessage(taskID: String, text: String, images: [RemoteImage] = [], followUp: RemoteFollowUpMode? = nil,
                     files: [RemoteFile] = [])
    case answerApproval(taskID: String, requestID: String, answer: RemoteApprovalAnswer, note: String? = nil)
    case cancelAccountMove(taskID: String)
    case stopTurn(taskID: String)
    case markRead(taskID: String)
    case answerQuestion(taskID: String, requestID: String, answers: [RemoteQuestionAnswer])
    case reviewPlan(taskID: String, requestID: String, decision: RemotePlanDecision, reason: String?)
    case actOnSuggestion(taskID: String, suggestionID: String, action: RemoteSuggestionAction, start: RemoteSuggestionStart? = nil)
    case setPinned(taskID: String, pinned: Bool)
    case projectAction(projectID: String, pinned: Bool?, archive: Bool)
    case taskAction(taskID: String, action: RemoteTaskAction)
    case archiveTask(taskID: String)
    case continueWithAccount(taskID: String, accountID: String)
    case nextStep(taskID: String, turnID: String, action: RemoteNextStep, text: String?)
    case setAutoContinue(taskID: String, enabled: Bool)
    case actOnQueued(taskID: String, itemID: String, action: RemoteQueuedAction)
    case answerHandoff(taskID: String, requestID: String, answer: RemoteHandoffAnswer)
    case chooseAnswer(taskID: String, requestID: String, choice: String, note: String? = nil,
                      values: [String: RemoteFormValue] = [:], mayElevate: Bool = false)
    case runScheduledTask(scheduleID: String, mayElevate: Bool = false)
    case setScheduledTaskEnabled(scheduleID: String, enabled: Bool, mayElevate: Bool = false)
    case editMessage(taskID: String, turnID: String, text: String)
}

public enum RemotePath: String, Equatable, Sendable {
    case local
    case tailscale
    case relay
    case loopback
}

public struct RemotePushRequest: Equatable, Sendable {
    public var provider: String
    public var token: String
    public var keyID: String
    public var sealed: String
    public var urgent: Bool
    public var collapse: String
}

public enum RemotePushResult: Equatable, Sendable {
    case sent
    case unregistered
    case failed
}

public struct RemoteLinkRequest: Equatable, Sendable {
    public var id: String
    public var name: String
    public var platform: String?
    public var code: String
    public var expiresAt: Date

    public var spacedCode: String {
        guard code.count == 6 else { return code }
        return String(code.prefix(3)) + " " + String(code.suffix(3))
    }
}

public enum RemoteHandshakeOutcome: Sendable {
    case accepted(UUID, RemoteHandshakeReply)
    case pending(UUID, RemoteHandshakeReply)
    case refused(RemoteHandshakeReply, RemoteCloseCode)
}

public protocol RemoteBridge: AnyObject, Sendable {
    func setChangeHandler(_ handler: @escaping @Sendable (RemoteBridgeChange) -> Void) async
    func openOriginalConversation(taskID: String) async -> Result<String, RemoteError>
    func taskAccounts(taskID: String, refresh: Bool) async -> Result<[RemoteAccount], RemoteError>
    func archivedTasks(cursor: String?) async -> Result<RemoteArchivePage, RemoteError>
    func snapshot() async -> RemoteSnapshot
    func conversation(of taskID: String) async -> RemoteConversation?
    func conversation(of taskID: String, detail: RemoteConversationDetail) async -> RemoteConversation?
    func conversation(of taskID: String, detail: RemoteConversationDetail, reach: RemoteConversationReach) async -> RemoteConversation?
    func prepareConversation(of taskID: String) async
    func loadEarlierConversation(of taskID: String) async
    func perform(_ command: RemoteCommand) async -> RemoteError?
    func setWatchedRailTasks(_ taskIDs: Set<String>) async
    func setWatchedTasks(_ taskIDs: Set<String>) async
    func createTask(_ start: RemoteTaskStart) async -> Result<String, RemoteError>
    func itemDetail(taskID: String, itemID: String) async -> Result<RemoteItemDetail, RemoteError>
    func newTaskOptions(projectID: String?, harness: String?, settings: [String: String]) async -> Result<RemoteNewTaskOptions, RemoteError>
    func newTaskComposerOptions(projectID: String?, harness: String?, settings: [String: String], accountID: String?, readCommands: Bool) async -> Result<RemoteNewTaskOptions, RemoteError>
    func suggestionOptions(taskID: String, suggestionID: String, harness: String?, settings: [String: String],
                           projectID: String?, accountID: String?, composer: Bool) async -> Result<RemoteNewTaskOptions, RemoteError>
    func usageReset(taskID: String, token: String?, confirmed: Bool) async -> Result<RemoteUsageReset, RemoteError>
    func limitAccounts(taskID: String) async -> Result<[RemoteAccount], RemoteError>
    func scheduledTasks() async -> Result<[RemoteSchedule], RemoteError>
    func sessionSchedules() async -> [RemoteSessionSchedule]
    func scheduledTaskOptions(projectID: String?, harness: String?, settings: [String: String], scheduleID: String?, accountID: String?) async -> Result<RemoteNewTaskOptions, RemoteError>
    func saveScheduledTask(scheduleID: String?, definition: Data, settings: [String: String], confirmed: Bool) async -> Result<String, RemoteError>
    func deleteScheduledTasks(scheduleIDs: [String], completedOnly: Bool, confirmed: Bool) async -> RemoteError?

    func taskOutputs(taskID: String) async -> Result<[RemoteOutput], RemoteError>
    func readReview(taskID: String, query: RemoteReviewQuery) async -> Result<RemoteReviewResult, RemoteError>
    func writeReview(taskID: String, change: RemoteReviewChange, confirmed: Bool, permit: RemoteFileWritePermit) async -> RemoteError?
    func projectFileScope(projectID: String) async -> Result<RemoteFileScope, RemoteError>
    func fileScope(taskID: String) async -> Result<RemoteFileScope, RemoteError>
    func writeFile(taskID: String, path: String, data: Data, sha256: String, permit: RemoteFileWritePermit) async -> RemoteError?
    func taskRail(taskID: String) async -> Result<RemoteRailFacts, RemoteError>
    func railDraft(taskID: String, confirmed: Bool) async -> Result<String, RemoteError>
    func railAction(taskID: String, action: String, targetID: String?, confirmed: Bool) async -> RemoteError?
    func subtask(taskID: String, activityID: String, stop: Bool) async -> Result<RemoteSubtaskTranscript, RemoteError>
    func fileRewind(taskID: String, action: RemoteFileRewindAction, pointID: String?, receipt: String?, confirmed: Bool, permit: RemoteFileWritePermit?) async -> Result<RemoteFileRewind, RemoteError>
    func taskSettings(taskID: String, prepare: Bool) async -> Result<[RemoteSetting], RemoteError>
    func taskModelSettings(taskID: String, hasChoices: Bool) async -> Result<[RemoteSetting], RemoteError>
    func setTaskSetting(taskID: String, setting: String, value: String, confirmed: Bool) async -> Result<[RemoteSetting], RemoteError>
    func composerState(taskID: String) async -> Result<RemoteComposerState, RemoteError>
    func composerAction(taskID: String, action: String, itemID: String?, value: String?) async -> Result<RemoteComposerState, RemoteError>
    func harnessSwitch(taskID: String, _ action: RemoteHarnessSwitchAction, permit: RemoteHarnessSwitchPermit) async -> Result<RemoteHarnessSwitchAnswer, RemoteError>
    func composerCommands(taskID: String) async -> Result<[RemoteComposerCommand], RemoteError>
    func runComposerCommand(taskID: String, command: String, arguments: String?) async -> Result<String?, RemoteError>
    func forkTask(taskID: String, turnID: String?) async -> Result<String, RemoteError>
    func browserTabs(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError>
    func browserTabList(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError>
    func setWatchedTabs(_ watches: Set<RemoteTabWatch>) async
    func captureTab(taskID: String, tabID: String, maxWidth: Int, maxHeight: Int) async -> Result<RemoteTabFrame, RemoteError>
    func openTab(taskID: String, tabID: String?, address: String, permit: RemoteTabPermit) async -> Result<String, RemoteError>
    func closeTab(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError?
    func takeTabControl(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError?
    func cancelTabPrint(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError?
    func answerTabPermission(taskID: String, tabID: String, prompt: Int, answer: RemoteTabPermissionAnswer,
                             permit: RemoteTabPermit) async -> Result<RemoteTabPermission, RemoteError>
    func tabInput(taskID: String, tabID: String, input: RemoteTabInput, permit: RemoteTabPermit) async -> RemoteError?
    func fillCode(taskID: String, requestID: String, tabID: String, code: String) async -> Result<String, RemoteError>
    func announcesFinish(of taskID: String) async -> Bool
    func shownTaskIDs(among taskIDs: Set<String>) async -> Set<String>
    func taskSeenElsewhere(_ taskID: String) async
    func openTerminal(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit,
                      output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) async -> RemoteError?
    func terminalInput(taskID: String, terminalID: String, data: Data, permit: RemoteTerminalPermit) async -> RemoteError?
    func terminalResize(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit) async -> RemoteError?
    func terminalStatus(taskID: String, terminalID: String, permit: RemoteTerminalPermit) async -> Result<RemoteTerminalStatus, RemoteError>
    func closeTerminal(taskID: String, terminalID: String) async
    func detachTerminal(taskID: String, terminalID: String, permit: RemoteTerminalPermit,
                        ended: @escaping @Sendable () async -> Void) async
    func attachTerminal(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit,
                        output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) async -> RemoteError?
    func hostSettings() async -> Result<RemoteHostSettings, RemoteError>
    func setWatchesHostSettings(_ watching: Bool) async
    func setHostSetting(setting: String, value: String, confirmed: Bool) async -> Result<RemoteHostSettings, RemoteError>
    func saveHostInstructions(text: String) async -> Result<RemoteHostSettings, RemoteError>
    func hostCLIUpdate(action: String, harness: String?) async -> Result<RemoteHostSettings, RemoteError>
    func setWatchingHostAccounts(_ watching: Bool) async
    func hostAccounts(refreshHarnesses: [String]) async -> Result<RemoteAccountsState, RemoteError>
    func setHostAccount(harness: String?, accountID: String?, automaticAssignment: Bool?, settingID: String?,
                        enabled: Bool?) async -> Result<RemoteAccountsState, RemoteError>
    func setHostHarnessRuntime(harness: String, choiceID: String) async -> Result<RemoteAccountsState, RemoteError>
    func setHostConnector(id: String, enabled: Bool) async -> Result<RemoteAccountsState, RemoteError>
    func hostConnectorAction(id: String, action: RemoteConnectorAction, confirmed: Bool) async -> Result<RemoteAccountsState, RemoteError>
    func connectorSetup(_ request: RemoteConnectorSetupRequest, owner: String) async -> Result<RemoteConnectorSetupState, RemoteError>
    func cancelConnectorSetups(owner: String) async
    func mailCalendarState() async -> RemoteMailCalendarState
    func setWatchingMailCalendar(_ watching: Bool) async
    func calendar(action: String, data: Data?) async -> Result<Data, RemoteError>
    func mail(action: String, data: Data?, files: [RemoteFile]) async -> Result<Data, RemoteError>
    func mailAttachment(data: Data?) async -> Result<RemoteMailFile, RemoteError>
    func mailFileGeneration(data: Data?) async -> Int?
    func mailCalendarV2State(permitted: Bool) async -> RemoteMailCalendarV2State
    func mailCalendarV2(_ request: RemoteMailCalendarV2Request) async -> Result<RemoteMailCalendarV2Response, RemoteError>
}

extension RemoteBridge {
    public func fillCode(taskID: String, requestID: String, tabID: String, code: String) async -> Result<String, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func hostSettings() async -> Result<RemoteHostSettings, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func setWatchesHostSettings(_ watching: Bool) async {}
    public func setHostSetting(setting: String, value: String, confirmed: Bool) async -> Result<RemoteHostSettings, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func saveHostInstructions(text: String) async -> Result<RemoteHostSettings, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func hostCLIUpdate(action: String, harness: String?) async -> Result<RemoteHostSettings, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func setWatchingHostAccounts(_ watching: Bool) async {}
    public func mailCalendarState() async -> RemoteMailCalendarState { RemoteMailCalendarState() }
    public func setWatchingMailCalendar(_ watching: Bool) async {}
    public func calendar(action: String, data: Data?) async -> Result<Data, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func mail(action: String, data: Data?, files: [RemoteFile]) async -> Result<Data, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func mailAttachment(data: Data?) async -> Result<RemoteMailFile, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func mailFileGeneration(data: Data?) async -> Int? { nil }
    public func mailCalendarV2State(permitted: Bool) async -> RemoteMailCalendarV2State { RemoteMailCalendarV2State() }
    public func mailCalendarV2(_ request: RemoteMailCalendarV2Request) async -> Result<RemoteMailCalendarV2Response, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func hostAccounts(refreshHarnesses: [String]) async -> Result<RemoteAccountsState, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func setHostAccount(harness: String?, accountID: String?, automaticAssignment: Bool?, settingID: String?,
                               enabled: Bool?) async -> Result<RemoteAccountsState, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func setHostHarnessRuntime(harness: String, choiceID: String) async -> Result<RemoteAccountsState, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func setHostConnector(id: String, enabled: Bool) async -> Result<RemoteAccountsState, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func hostConnectorAction(id: String, action: RemoteConnectorAction, confirmed: Bool) async -> Result<RemoteAccountsState, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func connectorSetup(_ request: RemoteConnectorSetupRequest, owner: String) async -> Result<RemoteConnectorSetupState, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func cancelConnectorSetups(owner: String) async {}
    public func conversation(of taskID: String, detail: RemoteConversationDetail,
                             reach: RemoteConversationReach) async -> RemoteConversation? {
        await conversation(of: taskID, detail: detail)
    }
    public func setWatchedRailTasks(_ taskIDs: Set<String>) async {}
    public func railDraft(taskID: String, confirmed: Bool) async -> Result<String, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func taskRail(taskID: String) async -> Result<RemoteRailFacts, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func railAction(taskID: String, action: String, targetID: String?, confirmed: Bool) async -> RemoteError? { RemoteError(.unavailable) }
    public func subtask(taskID: String, activityID: String, stop: Bool) async -> Result<RemoteSubtaskTranscript, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func fileRewind(taskID: String, action: RemoteFileRewindAction, pointID: String?, receipt: String?, confirmed: Bool, permit: RemoteFileWritePermit?) async -> Result<RemoteFileRewind, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func writeFile(taskID: String, path: String, data: Data, sha256: String, permit: RemoteFileWritePermit) async -> RemoteError? {
        RemoteError(.unavailable)
    }
    public func openOriginalConversation(taskID: String) async -> Result<String, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func taskAccounts(taskID: String, refresh: Bool) async -> Result<[RemoteAccount], RemoteError> { .failure(RemoteError(.unavailable)) }
    public func archivedTasks(cursor: String?) async -> Result<RemoteArchivePage, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func announcesFinish(of taskID: String) async -> Bool { true }
    public func shownTaskIDs(among taskIDs: Set<String>) async -> Set<String> { [] }
    public func taskSeenElsewhere(_ taskID: String) async {}
    public func openTerminal(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit,
                             output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) async -> RemoteError? { RemoteError(.unavailable) }
    public func terminalInput(taskID: String, terminalID: String, data: Data, permit: RemoteTerminalPermit) async -> RemoteError? {
        RemoteError(.unavailable)
    }
    public func terminalResize(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit) async -> RemoteError? {
        RemoteError(.unavailable)
    }
    public func terminalStatus(taskID: String, terminalID: String, permit: RemoteTerminalPermit) async -> Result<RemoteTerminalStatus, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func closeTerminal(taskID: String, terminalID: String) async {}
    public func detachTerminal(taskID: String, terminalID: String, permit: RemoteTerminalPermit,
                               ended: @escaping @Sendable () async -> Void) async {
        await closeTerminal(taskID: taskID, terminalID: terminalID)
        await ended()
    }
    public func attachTerminal(taskID: String, terminalID: String, columns: Int, rows: Int, permit: RemoteTerminalPermit,
                               output: @escaping @Sendable (RemoteTerminalUpdate) async -> Void) async -> RemoteError? {
        RemoteError(.notFound)
    }
    public func openTab(taskID: String, tabID: String?, address: String, permit: RemoteTabPermit) async -> Result<String, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func closeTab(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        RemoteError(.unavailable)
    }
    public func takeTabControl(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        RemoteError(.unavailable)
    }
    public func cancelTabPrint(taskID: String, tabID: String, permit: RemoteTabPermit) async -> RemoteError? {
        RemoteError(.unavailable)
    }
    public func answerTabPermission(taskID: String, tabID: String, prompt: Int, answer: RemoteTabPermissionAnswer,
                                    permit: RemoteTabPermit) async -> Result<RemoteTabPermission, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func readReview(taskID: String, query: RemoteReviewQuery) async -> Result<RemoteReviewResult, RemoteError> {
        .failure(RemoteError(.unavailable))
    }
    public func writeReview(taskID: String, change: RemoteReviewChange, confirmed: Bool,
                            permit: RemoteFileWritePermit) async -> RemoteError? {
        RemoteError(.unavailable)
    }
    public func newTaskOptions(projectID: String?, harness: String?, settings: [String: String]) async -> Result<RemoteNewTaskOptions, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func usageReset(taskID: String, token: String?, confirmed: Bool) async -> Result<RemoteUsageReset, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func newTaskComposerOptions(projectID: String?, harness: String?, settings: [String: String], accountID: String?, readCommands: Bool) async -> Result<RemoteNewTaskOptions, RemoteError> {
        await newTaskOptions(projectID: projectID, harness: harness, settings: settings)
    }

    public func limitAccounts(taskID: String) async -> Result<[RemoteAccount], RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func suggestionOptions(taskID: String, suggestionID: String, harness: String?, settings: [String: String],
                                  projectID: String?, accountID: String?, composer: Bool) async -> Result<RemoteNewTaskOptions, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func sessionSchedules() async -> [RemoteSessionSchedule] { [] }
    public func scheduledTaskOptions(projectID: String?, harness: String?, settings: [String: String], scheduleID: String?, accountID: String?) async -> Result<RemoteNewTaskOptions, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func saveScheduledTask(scheduleID: String?, definition: Data, settings: [String: String], confirmed: Bool) async -> Result<String, RemoteError> { .failure(RemoteError(.unavailable)) }
    public func deleteScheduledTasks(scheduleIDs: [String], completedOnly: Bool, confirmed: Bool) async -> RemoteError? { RemoteError(.unavailable) }

    public func scheduledTasks() async -> Result<[RemoteSchedule], RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func taskOutputs(taskID: String) async -> Result<[RemoteOutput], RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func projectFileScope(projectID: String) async -> Result<RemoteFileScope, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func fileScope(taskID: String) async -> Result<RemoteFileScope, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func taskModelSettings(taskID: String, hasChoices: Bool) async -> Result<[RemoteSetting], RemoteError> {
        await taskSettings(taskID: taskID, prepare: !hasChoices)
    }

    public func taskSettings(taskID: String, prepare: Bool) async -> Result<[RemoteSetting], RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func setTaskSetting(taskID: String, setting: String, value: String,
                               confirmed: Bool) async -> Result<[RemoteSetting], RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func composerState(taskID: String) async -> Result<RemoteComposerState, RemoteError> { .failure(RemoteError(.notAllowed)) }
    public func composerAction(taskID: String, action: String, itemID: String?, value: String?) async -> Result<RemoteComposerState, RemoteError> { .failure(RemoteError(.notAllowed)) }
    public func harnessSwitch(taskID: String, _ action: RemoteHarnessSwitchAction,
                              permit: RemoteHarnessSwitchPermit) async -> Result<RemoteHarnessSwitchAnswer, RemoteError> {
        .failure(RemoteError(.notAllowed))
    }

    public func composerCommands(taskID: String) async -> Result<[RemoteComposerCommand], RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func runComposerCommand(taskID: String, command: String, arguments: String?) async -> Result<String?, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func forkTask(taskID: String, turnID: String?) async -> Result<String, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func browserTabs(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func browserTabList(taskID: String) async -> Result<[RemoteBrowserTab], RemoteError> {
        await browserTabs(taskID: taskID)
    }

    public func setWatchedTabs(_ watches: Set<RemoteTabWatch>) async {}

    public func captureTab(taskID: String, tabID: String, maxWidth: Int, maxHeight: Int) async -> Result<RemoteTabFrame, RemoteError> {
        .failure(RemoteError(.unavailable))
    }

    public func tabInput(taskID: String, tabID: String, input: RemoteTabInput, permit: RemoteTabPermit) async -> RemoteError? {
        RemoteError(.unavailable)
    }
}

public actor RemoteServer {
    public struct Configuration: Sendable {
        public var server: RemoteServerInfo
        public var authTimeout: TimeInterval = 10
        public var proofTimeout: TimeInterval = 30
        public var idleTimeout: TimeInterval = 75
        public var maxConnections = 8
        public var maxWaitingConnections = 8
        public var maxSubscriptions = 8
        public var tasksInterval: Duration = .milliseconds(400)
        public var conversationInterval: Duration = .milliseconds(200)
        public var olderWait: TimeInterval = 15
        public var sweepInterval: Duration = .seconds(5)
        public var windowLimits = RemoteConversationWindow.Limits()
        public var macKey: Data?
        public var uploadDirectory = RemoteUploadStore.defaultDirectory
        public var sentMessagesFile: URL?
        public var tabFrameInterval: TimeInterval = 0.04
        public var tabFrameStillInterval: TimeInterval = 0.5
        public var tabFrameRetryInterval: TimeInterval = 0.1
        public var tabFrameIdleInterval: TimeInterval = 2
        public var tabFrameAckTimeout: TimeInterval = RemoteProtocol.tabFrameAckTimeout

        public init(server: RemoteServerInfo, macKey: Data? = nil) {
            self.server = server
            self.macKey = macKey
        }
    }

    public struct Status: Equatable, Sendable {
        public var connectedDeviceIDs: Set<String> = []
        public var pairing: RemotePairingTicket?
        public var pairedDeviceID: String?
        public var connectedPaths: [String: RemotePath] = [:]
        public var linkRequest: RemoteLinkRequest?
    }

    struct Connection {
        let channel: any RemoteChannel
        var deviceID: String?
        var path: RemotePath?
        var isProven = false
        var openedAt: Date
        var lastReceivedAt: Date
        var limiter: RemoteRateLimiter
        var seq = 0
        var receivesTaskEvents = false
        var receivesScheduleEvents = false
        var isPresent = false
        var platform: String?
        var desk: RemoteDeskPresence?
        var reportsPresence = false
        var shownTaskID: String?
        var followsRail: Set<String> = []
        var followsSettings: Set<String> = []
        var followsHostSettings = false
        var followsHostAccounts = false
        var followsMailCalendar = false
        var fileRead: FileRead?
        var mailFile: HeldMailFile?
        var subscriptions: [String: Subscription] = [:]
        var queue: [Data] = []
        var queuedBytes = 0
        var isDraining = false
        var lanes: [RemoteRequestLane: RemoteServerLane] = [:]
        var requestsBeside = 0
        var bytesBeside = 0

        var isEstablished: Bool { deviceID != nil && isProven }
        var isPhone: Bool {
            RemoteServer.phonePlatforms.contains(platform ?? "")
                || (!reportsPresence && !RemoteServer.desktopPlatforms.contains(platform ?? ""))
        }
    }

    struct FileRead: Equatable {
        var taskID: String
        var path: String
        var next: Int
    }

    struct Subscription {
        var window: RemoteConversationWindow
        var generation: Int
        var detail: RemoteConversationDetail = .basic
    }

    static let maxChangesBytes = 2 * 1024 * 1024

    private struct PendingLink {
        var connection: UUID
        var key: Data
        var name: String
        var platform: String?
        var commitment: Data
        var macNonce: Data
        var request: RemoteLinkRequest?
        var isAllowed = false
    }

    let configuration: Configuration
    let bridge: any RemoteBridge
    private let devices: RemoteDeviceStore
    let audit: RemoteAuditLog?
    let now: @Sendable () -> Date
    let steady: @Sendable () -> Date

    var connections: [UUID: Connection] = [:]
    var tabs = RemoteServerTabs()
    var terminals: [String: RemoteServerTerminal] = [:]
    var terminalOpens = 0
    var terminalInputAudits: [RemoteTerminalInputAuditKey: RemoteTerminalInputAudit] = [:]
    private var pairing: RemotePairingTicket?
    private let permissionSnapshot = RemotePermissionSnapshot()
    private(set) var desiredPermissions: [String: RemoteDevicePermissions] = [:]
    private var effectivePermissions: [String: RemoteDevicePermissions] = [:]
    private var permissionDeviceIDsByKey: [String: String] = [:]
    private var permissionIntents: [RemotePermissionKey: UUID] = [:]
    private var pendingPermissionRegistrations: Set<String> = []
    private var permissionsLoaded = false
    private var permissionRequestsEnabled = true
    private var recovery = RemotePermissionRecoveryState()
    private var permissionWriter: Task<RemotePermissionWriteResult, Never>?
    private var permissionObservers: [UUID: @Sendable (String, RemoteDevicePermissions) -> Void] = [:]
    private struct PermissionRefusalKey: Hashable {
        var device: String?
        var request: String
        var setting: String?
        var result: String
    }
    private var auditedPermissionRefusals: [PermissionRefusalKey: Date] = [:]
    private var nextPermissionAuditPrune = Date.distantPast
    private var pairedDeviceID: String?
    private(set) var published: RemoteSnapshot?
    var bridgeKeepsTerminals: Bool { published?.terminals == true && published?.terminalReattach == true }
    private var tasksDirty = true
    private var finishesTold: [String: Int64] = [:]
    private var requestsTold: [String: Set<String>] = [:]
    private var tasksRefresh: Task<Void, Never>?
    private var tasksTimer: Task<Void, Never>?
    private var conversationTimers: [String: Task<Void, Never>] = [:]
    private var tasksPace = RemoteSendPace()
    private var conversationPaces: [String: RemoteSendPace] = [:]
    private var publishedSchedules: [RemoteSchedule]?
    private var publishedSessionSchedules: [RemoteSessionSchedule] = []
    private var publishedScheduleRead = 0
    private var scheduleReads = 0
    private var schedulesTimer: Task<Void, Never>?
    private var fetchGeneration = 0
    private var watched: Set<String> = []
    private var sweeper: Task<Void, Never>?
    private var statusHandler: (@Sendable (Status) -> Void)?
    private var lastStatus = Status()
    private var spentPairing: RemotePairingTicket?
    private var registeringPairing: RemotePairingTicket?
    private var directory: (direct: [String], relay: RemoteHandshakeReply.Relay?) = ([], nil)
    public typealias RedeemAccountGrant = @Sendable (String, Data) async -> Bool
    private var redeemAccountGrant: RedeemAccountGrant?
    private var checkingGrant: UUID?
    private var acceptsLinks = false
    private var link: PendingLink?
    private var linkTimes: [Date] = []
    private var revokedDeviceIDs: Set<String> = []
    private var removingDeviceIDs: Set<String> = []
    private var pushSender: (@Sendable (RemotePushRequest) async -> RemotePushResult)?
    var heldPushes: [HeldPush] = []
    var hostPresence: (@Sendable () -> RemoteDeskPresence?)?
    var alertedTasks: [String: String] = [:]
    private(set) var waitingPushes: [HeldPush] = []
    private var isDelivering = false
    var laneNumber = 0
    var rungRequests = RemoteRungRequests()
    private var hasPushDevices = false
    private var macKey: Data?
    private var uploads: RemoteUploadStore
    var readBudgets: [String: RemoteRateBucket] = [:]
    var mailFileReads: [UUID: Task<(Int?, Result<RemoteMailFile, RemoteError>), Never>] = [:]
    var fileWritePermits: [UUID: [UUID: RemoteFileWritePermit]] = [:]
    private var auditedReads: [String: Date] = [:]
    private var sentMessages: RemoteSentMessages
    private var sendingMessages: [RemoteSentMessages.Key: Task<RemoteError?, Never>] = [:]
    private var makingTasks: [RemoteSentMessages.Key: Task<Result<String, RemoteError>, Never>] = [:]
    static let readAuditWindow: TimeInterval = 60

    public init(
        configuration: Configuration,
        bridge: any RemoteBridge,
        devices: RemoteDeviceStore,
        audit: RemoteAuditLog? = nil,
        now: (@Sendable () -> Date)? = nil
    ) {
        self.configuration = configuration
        macKey = configuration.macKey
        uploads = RemoteUploadStore(directory: configuration.uploadDirectory)
        sentMessages = RemoteSentMessages(fileURL: configuration.sentMessagesFile
            ?? devices.fileURL?.deletingLastPathComponent().appendingPathComponent("sent-messages.json"))
        self.bridge = bridge
        self.devices = devices
        self.audit = audit
        self.now = now ?? { Date() }
        steady = now ?? { SteadyTime.now }
    }

    public func start() async {
        await ensurePermissionsLoaded()
        permissionRequestsEnabled = true
        await bridge.setChangeHandler { [weak self] change in
            guard let self else { return }
            Task { await self.bridgeChanged(change) }
        }
        await reloadPushDevices()
    }

    public func setStatusHandler(_ handler: (@Sendable (Status) -> Void)?) {
        statusHandler = handler
        handler?(status)
    }

    public var status: Status {
        var paths: [String: RemotePath] = [:]
        let established = connections.values.filter(\.isEstablished)
        for connection in established.sorted(by: { $0.openedAt < $1.openedAt }) {
            if let device = connection.deviceID, let path = connection.path { paths[device] = path }
        }
        return Status(connectedDeviceIDs: Set(established.compactMap(\.deviceID)), pairing: livePairing,
                      pairedDeviceID: pairedDeviceID, connectedPaths: paths, linkRequest: link?.request)
    }

    public func setDirectory(direct: [String], relay: RemoteHandshakeReply.Relay?) {
        directory = (direct, relay)
    }

    public func setMacKey(_ key: Data?) {
        macKey = key
    }

    public func setAcceptsLinks(_ accepts: Bool, redeemGrant: RedeemAccountGrant? = nil) {
        redeemAccountGrant = accepts ? redeemGrant : nil
        if !accepts { checkingGrant = nil }
        acceptsLinks = accepts
        guard !accepts, let pending = link else { return }
        if let request = pending.request {
            resolveLink(request.id, approve: false, code: .unauthenticated)
        } else {
            close(pending.connection, .unauthenticated)
        }
    }

    public func setPushSender(_ sender: (@Sendable (RemotePushRequest) async -> RemotePushResult)?) async {
        pushSender = sender
        await reloadPushDevices()
    }

    public func receive(_ data: Data, on id: UUID) {
        guard let connection = connections[id] else { return }
        let limit = connection.deviceID != nil ? RemoteProtocol.maxSecureClientMessageBytes : RemoteProtocol.maxClientFrameBytes
        guard data.count <= limit else {
            close(id, .messageTooBig)
            return
        }
        let held = connections.values.reduce(0) { $0 + $1.queuedBytes }
        guard connection.queue.count < RemoteProtocol.maxQueuedMessages,
              connection.queuedBytes + data.count <= RemoteProtocol.maxQueuedBytes,
              held + data.count <= RemoteProtocol.maxQueuedBytesTotal else {
            close(id, .rateLimited)
            return
        }
        connections[id]?.lastReceivedAt = steady()
        if !connection.isProven {
            connections[id]?.isProven = true
            if connection.deviceID != nil { RemoteLog.notice("Remote: \(Self.describe(connection)) connected") }
            publishStatus()
        }
        if connection.isDraining, answersAtOnce(data, on: id) { return }
        connections[id]?.queue.append(data)
        connections[id]?.queuedBytes += data.count
        guard connections[id]?.isDraining == false else { return }
        connections[id]?.isDraining = true
        Task { await self.drain(id) }
    }

    public func closed(_ id: UUID) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        RemoteLog.notice("Remote: \(Self.describe(connection)) ended with its transport after \(lifetime(of: connection))")
        wrapUp(connection, id)
    }

    private func wrapUp(_ connection: Connection, _ id: UUID) {
        forgetLink(on: id)
        mailFileReads.removeValue(forKey: id)?.cancel()
        releaseHeldPushes()
        endTabWatch(on: id)
        endTerminals(on: id, reason: "disconnected")
        revokeFileWrites(on: id)
        Task { await bridge.cancelConnectorSetups(owner: id.uuidString) }
        Task { await self.updateWatched() }
        publishStatus()
    }

    public func acceptHandshake(
        _ hello: RemoteHandshakeHello, publicKey: Data, channel: any RemoteChannel, path: RemotePath
    ) async -> RemoteHandshakeOutcome {
        func refuse(_ code: RemoteErrorCode, _ message: String, _ close: RemoteCloseCode) -> RemoteHandshakeOutcome {
            let time = now()
            let key = PermissionRefusalKey(device: nil, request: "handshake", setting: path.rawValue, result: code.rawValue)
            if isFirstRefusalThisMinute(key, at: time) {
                audit?.record(device: nil, type: "handshake", task: nil, result: code.rawValue, at: time)
            }
            return .refused(RemoteHandshakeReply(ok: false, error: RemoteError(code, message)), close)
        }
        guard hello.v == RemoteProtocol.secureVersion else {
            return refuse(.unsupportedVersion, "This Mac speaks protocol \(RemoteProtocol.secureVersion)", .unsupportedVersion)
        }
        guard establishedCount < configuration.maxConnections else {
            return refuse(.unavailable, "Too many connections", .unavailable)
        }
        let name = String((hello.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        let platform = hello.platform.map { String($0.prefix(32)) }
        var paired = false
        let device: RemoteDevice
        if let typed = hello.pair {
            guard let secret = RemoteEncoding.data(base64url: typed) else { return refuse(.badRequest, "Unreadable secret", .unauthenticated) }
            var isRetry = false
            var pairingToSpend: RemotePairingTicket?
            if let pending = registeringPairing, pending.pairedKey == publicKey,
               Self.constantTimeEqual(pending.secret, secret) {
                return refuse(.unavailable, "Device registration is being saved", .unavailable)
            }
            if let spent = spentPairing, spent.expiresAt > now(), spent.pairedKey == publicKey,
               Self.constantTimeEqual(spent.secret, secret) {
                isRetry = true
            } else {
                guard var ticket = livePairing else {
                    pairing = nil
                    publishStatus()
                    return refuse(.pairingUnavailable, "No pairing is open on the Mac", .unauthenticated)
                }
                guard Self.constantTimeEqual(ticket.secret, secret) else {
                    return refuse(.pairingInvalid, "Wrong pairing secret", .unauthenticated)
                }
                ticket.pairedKey = publicKey
                pairingToSpend = ticket
                registeringPairing = ticket
                if ticket.isSingleUse { pairing = nil }
            }
            do {
                device = try await registerDevice(name: name, publicKey: publicKey, platform: platform, resetsPermissions: !isRetry)
            } catch {
                if registeringPairing.map({ $0.pairedKey == publicKey && Self.constantTimeEqual($0.secret, secret) }) == true {
                    registeringPairing = nil
                }
                publishStatus()
                return refuse(.internal, "The device registration could not be saved", .unavailable)
            }
            if let pairingToSpend, registeringPairing?.pairedKey == publicKey,
               registeringPairing.map({ Self.constantTimeEqual($0.secret, pairingToSpend.secret) }) == true {
                var spent = pairingToSpend
                spent.expiresAt = min(pairingToSpend.expiresAt, now().addingTimeInterval(Self.pairingRetryWindow))
                spentPairing = spent
                registeringPairing = nil
            }
            paired = true
            pairedDeviceID = device.id
            audit?.record(device: device.id, type: "pair", task: nil, result: "ok", at: now())
        } else if let known = await devices.authenticate(publicKey: publicKey, name: name, now: now()) {
            await ensurePermissionsLoaded()
            guard !removingDeviceIDs.contains(known.id) else {
                return refuse(.unavailable, "Device settings are being saved", .unavailable)
            }
            guard !revokedDeviceIDs.contains(known.id) else {
                return refuse(.unknownDevice, "This phone is not paired with this Mac", .revoked)
            }
            if effectivePermissions[known.id] == nil { effectivePermissions[known.id] = RemoteDevicePermissions() }
            permissionDeviceIDsByKey[known.publicKey] = known.id
            device = known
        } else if hello.link == true {
            guard acceptsLinks else { return refuse(.linkUnavailable, "This Mac takes no link requests", .unauthenticated) }
            guard let commitment = hello.linkCommit.flatMap(RemoteEncoding.data(base64url:)), commitment.count == 32 else {
                return refuse(.unsupportedVersion, "Update the app to link through an account", .unsupportedVersion)
            }
            guard link == nil, checkingGrant == nil else { return refuse(.busy, "Another link request is waiting", .unavailable) }
            let time = steady()
            linkTimes.removeAll { time.timeIntervalSince($0) >= Self.linkWindow }
            guard linkTimes.count < Self.linksPerWindow else {
                return refuse(.rateLimited, "Too many link requests; try again later", .rateLimited)
            }
            linkTimes.append(time)
            if let grant = hello.accountGrant {
                guard grant.utf8.count == 43, let redeemAccountGrant else {
                    return refuse(.notAllowed, "Account enrollment is unavailable", .unauthenticated)
                }
                let check = UUID()
                checkingGrant = check
                defer { if checkingGrant == check { checkingGrant = nil } }
                guard await redeemAccountGrant(grant, publicKey), checkingGrant == check, acceptsLinks else {
                    return refuse(.notAllowed, "Account enrollment was not authorized", .unauthenticated)
                }
                do {
                    device = try await registerDevice(name: name, publicKey: publicKey, platform: platform, resetsPermissions: true)
                } catch {
                    return refuse(.unavailable, "The device could not be saved", .unavailable)
                }
                paired = true
                audit?.record(device: device.id, type: "accountLink", task: nil, result: "ok", at: now())
            } else {
                makeRoomForWaiting()
                let id = UUID()
                connections[id] = Connection(channel: channel, path: path, openedAt: time, lastReceivedAt: time,
                                             limiter: RemoteRateLimiter(now: time))
                let nonce = Data(RemoteRandom.bytes(RemoteLinkCode.nonceLength))
                link = PendingLink(connection: id, key: publicKey, name: name.isEmpty ? "Phone" : name, platform: platform,
                                   commitment: commitment, macNonce: nonce)
                ensureSweeper()
                var reply = RemoteHandshakeReply(ok: false)
                reply.pending = true
                reply.linkNonce = RemoteEncoding.base64url(nonce)
                reply.server = configuration.server
                return .pending(id, reply)
            }
        } else {
            return refuse(.unknownDevice, "This phone is not paired with this Mac", .revoked)
        }
        guard !removingDeviceIDs.contains(device.id) else {
            return refuse(.unavailable, "Device settings are being saved", .unavailable)
        }
        guard !revokedDeviceIDs.contains(device.id) else {
            return refuse(.unknownDevice, "This phone is not paired with this Mac", .revoked)
        }
        makeRoomForWaiting()
        let id = UUID()
        let time = steady()
        connections[id] = Connection(channel: channel, deviceID: device.id, path: path, openedAt: time, lastReceivedAt: time,
                                     limiter: RemoteRateLimiter(now: time))
        connections[id]?.platform = device.platform
        ensureSweeper()
        var reply = RemoteHandshakeReply(ok: true)
        reply.deviceId = device.id
        reply.serverTime = RemoteJSON.milliseconds(now())
        reply.paired = paired ? true : nil
        reply.server = configuration.server
        reply.direct = directory.direct
        reply.relay = directory.relay
        if let request = link?.request { sendLinkRequest(request, to: id) }
        publishStatus()
        return .accepted(id, reply)
    }

    static let linkLifetime: TimeInterval = 120
    static let linksPerWindow = 5
    static let linkWindow: TimeInterval = 10 * 60
    static let pairingRetryWindow: TimeInterval = 60

    private func revealLink(_ nonce: Data, requestID: String, on id: UUID) {
        guard let pending = link, pending.connection == id, pending.request == nil,
              Self.constantTimeEqual(RemoteLinkCode.commitment(phoneKey: pending.key, nonce: nonce), pending.commitment) else {
            respond(.failure(requestID, RemoteError(.badRequest, "The nonce does not match")), to: id)
            close(id, .unauthenticated)
            return
        }
        let time = now()
        let request = RemoteLinkRequest(id: UUID().uuidString, name: pending.name, platform: pending.platform,
                                        code: RemoteLinkCode.code(macKey: macKey ?? Data(), phoneKey: pending.key,
                                                                  macNonce: pending.macNonce, phoneNonce: nonce),
                                        expiresAt: time.addingTimeInterval(Self.linkLifetime))
        link?.request = request
        respond(RemoteResponse(re: requestID), to: id)
        broadcastLinkRequest(request)
        pushLinkRequest(request)
        audit?.record(device: nil, type: "link", task: nil, result: "pending", at: time)
        publishStatus()
    }

    private func forgetLink(on id: UUID) {
        guard let pending = link, pending.connection == id else { return }
        link = nil
        if let request = pending.request { broadcastLinkResolved(request.id, approved: false) }
    }

    @discardableResult
    public func answerLink(_ requestID: String, approve: Bool) async -> Bool {
        guard let pending = link, let request = pending.request, request.id == requestID, !pending.isAllowed else { return false }
        if approve {
            guard connections[pending.connection] != nil else {
                link = nil
                publishStatus()
                return false
            }
            link?.isAllowed = true
            let device: RemoteDevice
            do {
                device = try await registerDevice(name: request.name, publicKey: pending.key, platform: request.platform,
                                                  resetsPermissions: true)
            } catch {
                resolveLink(requestID, approve: false, code: .unavailable)
                return false
            }
            guard connections[pending.connection] != nil, link?.request?.id == requestID else { return false }
            link = nil
            connections[pending.connection]?.deviceID = device.id
            connections[pending.connection]?.platform = device.platform
            connections[pending.connection]?.channel.becameDevice()
            var linked = RemoteEvent(.linked)
            linked.deviceId = device.id
            send(linked, to: pending.connection)
            broadcastLinkResolved(requestID, approved: true)
            audit?.record(device: device.id, type: "link", task: nil, result: "ok", at: now())
            publishStatus()
        } else {
            resolveLink(requestID, approve: false, code: .revoked)
        }
        return true
    }

    private func resolveLink(_ requestID: String, approve: Bool, code: RemoteCloseCode) {
        guard let pending = link, pending.request?.id == requestID else { return }
        link = nil
        send(RemoteEvent(.linkRefused), to: pending.connection)
        close(pending.connection, code)
        broadcastLinkResolved(requestID, approved: false)
        audit?.record(device: nil, type: "link", task: nil, result: "refused", at: now())
        publishStatus()
    }

    private func broadcastLinkRequest(_ request: RemoteLinkRequest) {
        for (id, connection) in connections where connection.deviceID != nil {
            sendLinkRequest(request, to: id)
        }
    }

    private func sendLinkRequest(_ request: RemoteLinkRequest, to id: UUID) {
        var event = RemoteEvent(.linkRequest)
        event.requestId = request.id
        event.name = request.name
        event.platform = request.platform
        event.code = request.code
        event.expiresAt = RemoteJSON.milliseconds(request.expiresAt)
        send(event, to: id)
    }

    private func broadcastLinkResolved(_ requestID: String, approved: Bool) {
        var event = RemoteEvent(.linkResolved)
        event.requestId = requestID
        event.approved = approved
        for (id, connection) in connections where connection.deviceID != nil {
            send(event, to: id)
        }
    }

    static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) { difference |= left ^ right }
        return difference == 0
    }

    private func ensurePermissionsLoaded() async {
        guard !permissionsLoaded else { return }
        let bootstrap = await devices.permissionBootstrap(permissionSnapshot)
        guard !permissionsLoaded else { return }
        for device in bootstrap.devices {
            effectivePermissions[device.id] = device.permissions ?? RemoteDevicePermissions()
            permissionDeviceIDsByKey[device.publicKey] = device.id
        }
        recovery = bootstrap.recovery
        for key in recovery.unsavedDeniedPermissions where effectivePermissions[key.deviceID] != nil {
            effectivePermissions[key.deviceID]?[key.permission] = false
        }
        desiredPermissions = effectivePermissions
        permissionSnapshot.replace(desiredPermissions)
        permissionsLoaded = true
        if !recovery.unsavedDeniedPermissions.isEmpty {
            _ = await enqueuePermissionWrite(.save).value
        }
    }

    private func enqueuePermissionWrite(_ operation: RemotePermissionWrite) -> Task<RemotePermissionWriteResult, Never> {
        let previous = permissionWriter
        let store = devices
        let next = Task { [weak self] in
            _ = await previous?.value
            let result = await store.persistPermissionWrite(operation)
            await self?.recordPermissionRecovery(result.recovery)
            return result
        }
        permissionWriter = next
        return next
    }

    private func recordPermissionRecovery(_ state: RemotePermissionRecoveryState) { recovery = state }

    public func permissionRecoveryState() -> RemotePermissionRecoveryState { recovery }

    public func devicesForSettings() async -> [RemoteDevice] {
        await ensurePermissionsLoaded()
        let stored = await devices.all()
        return stored.map { device in
            var shown = device
            shown.permissions = effectivePermissions[device.id] ?? RemoteDevicePermissions()
            return shown
        }
    }

    public func retryPermissionRecovery() async throws {
        await ensurePermissionsLoaded()
        let keys = recovery.unsavedDeniedPermissions.filter {
            effectivePermissions[$0.deviceID] != nil && !revokedDeviceIDs.contains($0.deviceID)
                && !removingDeviceIDs.contains($0.deviceID) && !isRegisteringDevice($0.deviceID)
        }
        guard !keys.isEmpty else { return }
        for key in keys {
            permissionIntents[key] = nil
            effectivePermissions[key.deviceID]?[key.permission] = false
            desiredPermissions[key.deviceID]?[key.permission] = false
        }
        permissionSnapshot.replace(desiredPermissions)
        for deviceID in Set(keys.map(\.deviceID)) {
            clearPermissionRefusals(deviceID)
            notifyPermissionsChanged(deviceID, permissions: effectivePermissions[deviceID] ?? RemoteDevicePermissions())
        }
        let saved = await enqueuePermissionWrite(.save).value
        for deviceID in Set(keys.map(\.deviceID)) {
            audit?.record(device: deviceID, type: "permissionRecovery", task: nil,
                          result: saved.succeeded ? "ok" : "failed", at: now())
        }
        guard saved.succeeded else { throw RemoteError(.unavailable, "The permission change could not be saved") }
    }

    public func setPermission(_ permission: RemoteDevicePermission, allowed: Bool, for deviceID: String) async throws {
        await ensurePermissionsLoaded()
        guard !isRegisteringDevice(deviceID) else { throw RemoteError(.notAllowed) }
        if effectivePermissions[deviceID] == nil, let device = await devices.device(deviceID),
           !revokedDeviceIDs.contains(deviceID), !removingDeviceIDs.contains(deviceID) {
            effectivePermissions[deviceID] = RemoteDevicePermissions()
            permissionDeviceIDsByKey[device.publicKey] = deviceID
        }
        guard effectivePermissions[deviceID] != nil, !revokedDeviceIDs.contains(deviceID),
              !removingDeviceIDs.contains(deviceID), !isRegisteringDevice(deviceID) else { throw RemoteError(.notAllowed) }
        let key = RemotePermissionKey(deviceID: deviceID, permission: permission)
        let intent = UUID()
        permissionIntents[key] = intent
        desiredPermissions[deviceID, default: RemoteDevicePermissions()][permission] = allowed
        if effectivePermissions[deviceID]?.fullAccess != true { desiredPermissions[deviceID]?.fullAccess = false }
        permissionSnapshot.replace(desiredPermissions)
        clearPermissionRefusals(deviceID)
        if !allowed {
            effectivePermissions[deviceID]?[permission] = false
            notifyPermissionsChanged(deviceID, permissions: effectivePermissions[deviceID] ?? RemoteDevicePermissions())
        }
        let saved = await enqueuePermissionWrite(.save).value
        guard permissionIntents[key] == intent, effectivePermissions[deviceID] != nil,
              !revokedDeviceIDs.contains(deviceID), !removingDeviceIDs.contains(deviceID),
              !isRegisteringDevice(deviceID) else {
            throw RemoteError(.notAllowed)
        }
        permissionIntents[key] = nil
        guard saved.succeeded else {
            if allowed {
                desiredPermissions[deviceID]?[permission] = false
                permissionSnapshot.replace(desiredPermissions)
                effectivePermissions[deviceID]?[permission] = false
                clearPermissionRefusals(deviceID)
                notifyPermissionsChanged(deviceID, permissions: effectivePermissions[deviceID] ?? RemoteDevicePermissions())
                _ = await enqueuePermissionWrite(.save).value
            }
            audit?.record(device: deviceID, type: "permission." + permission.rawValue, task: nil, result: "failed", at: now())
            throw RemoteError(.unavailable, "The device permission could not be saved")
        }
        if allowed {
            effectivePermissions[deviceID]?[permission] = true
            clearPermissionRefusals(deviceID)
            notifyPermissionsChanged(deviceID, permissions: effectivePermissions[deviceID] ?? RemoteDevicePermissions())
        }
        audit?.record(device: deviceID, type: "permission." + permission.rawValue, task: nil,
                      result: allowed ? "allowed" : "notAllowed", at: now())
    }

    public func setFullAccess(_ allowed: Bool, for deviceID: String) async throws {
        await ensurePermissionsLoaded()
        guard !isRegisteringDevice(deviceID) else { throw RemoteError(.notAllowed) }
        if effectivePermissions[deviceID] == nil, let device = await devices.device(deviceID),
           !revokedDeviceIDs.contains(deviceID), !removingDeviceIDs.contains(deviceID) {
            effectivePermissions[deviceID] = RemoteDevicePermissions()
            permissionDeviceIDsByKey[device.publicKey] = deviceID
        }
        guard effectivePermissions[deviceID] != nil, !revokedDeviceIDs.contains(deviceID),
              !removingDeviceIDs.contains(deviceID), !isRegisteringDevice(deviceID) else { throw RemoteError(.notAllowed) }
        let keys = RemoteDevicePermission.allCases.map { RemotePermissionKey(deviceID: deviceID, permission: $0) }
        let intent = UUID()
        for key in keys { permissionIntents[key] = intent }
        let requested = allowed ? RemoteDevicePermissions.full : RemoteDevicePermissions()
        desiredPermissions[deviceID] = requested
        permissionSnapshot.replace(desiredPermissions)
        clearPermissionRefusals(deviceID)
        if !allowed {
            effectivePermissions[deviceID] = requested
            notifyPermissionsChanged(deviceID, permissions: requested)
        }
        let saved = await enqueuePermissionWrite(.save).value
        let owned = keys.filter { permissionIntents[$0] == intent }
        for key in owned { permissionIntents[key] = nil }
        let whole = owned.count == keys.count
        if !whole, desiredPermissions[deviceID]?.fullAccess == true {
            desiredPermissions[deviceID]?.fullAccess = false
            permissionSnapshot.replace(desiredPermissions)
        }
        guard !owned.isEmpty, effectivePermissions[deviceID] != nil, !revokedDeviceIDs.contains(deviceID),
              !removingDeviceIDs.contains(deviceID), !isRegisteringDevice(deviceID) else {
            if !whole { _ = await enqueuePermissionWrite(.save).value }
            throw RemoteError(.notAllowed)
        }
        guard saved.succeeded else {
            if allowed {
                let kept = effectivePermissions[deviceID] ?? RemoteDevicePermissions()
                if whole {
                    desiredPermissions[deviceID] = kept
                } else {
                    for key in owned { desiredPermissions[deviceID]?[key.permission] = kept[key.permission] }
                    desiredPermissions[deviceID]?.fullAccess = false
                }
                permissionSnapshot.replace(desiredPermissions)
                clearPermissionRefusals(deviceID)
                notifyPermissionsChanged(deviceID, permissions: kept)
                _ = await enqueuePermissionWrite(.save).value
            }
            audit?.record(device: deviceID, type: "permission.fullAccess", task: nil, result: "failed", at: now())
            throw RemoteError(.unavailable, "The device permission could not be saved")
        }
        if allowed {
            if whole {
                effectivePermissions[deviceID] = requested
            } else {
                for key in owned { effectivePermissions[deviceID]?[key.permission] = true }
            }
            clearPermissionRefusals(deviceID)
            notifyPermissionsChanged(deviceID, permissions: effectivePermissions[deviceID] ?? RemoteDevicePermissions())
        }
        let result = allowed ? "allowed" : "notAllowed"
        if whole {
            audit?.record(device: deviceID, type: "permission.fullAccess", task: nil, result: result, at: now())
        } else {
            for key in owned {
                audit?.record(device: deviceID, type: "permission." + key.permission.rawValue, task: nil, result: result, at: now())
            }
            _ = await enqueuePermissionWrite(.save).value
        }
    }

    @discardableResult
    public func addPermissionsChangedHandler(_ handler: @escaping @Sendable (String, RemoteDevicePermissions) -> Void) -> UUID {
        let token = UUID()
        permissionObservers[token] = handler
        return token
    }

    public func removePermissionsChangedHandler(_ token: UUID) { permissionObservers[token] = nil }

    func notifyPermissionsChanged(_ deviceID: String, permissions: RemoteDevicePermissions) {
        let effective = permissionRequestsEnabled ? permissions : RemoteDevicePermissions()
        if !effective.fileWrites { revokeFileWrites(deviceID: deviceID) }
        if !effective.terminal { endTerminals(deviceID: deviceID, reason: "notAllowed") }
        if !effective.settings {
            for (id, connection) in connections where connection.deviceID == deviceID {
                Task { await bridge.cancelConnectorSetups(owner: id.uuidString) }
            }
        }
        for (id, connection) in connections where connection.deviceID == deviceID && connection.followsHostSettings {
            send(RemoteEvent(.hostSettingsChanged), to: id)
        }
        let accountsEvent = RemoteEvent(.hostAccountsChanged)
        for (id, connection) in connections where connection.deviceID == deviceID && connection.followsHostAccounts {
            send(accountsEvent, to: id)
        }
        for (id, connection) in connections where connection.deviceID == deviceID && connection.followsMailCalendar {
            send(RemoteEvent(.mailCalendarChanged), to: id)
        }
        tellHarnessSwitchPermission(of: deviceID)
        for handler in permissionObservers.values { handler(deviceID, effective) }
    }

    private func denyDevicePermissions(_ deviceID: String) {
        for permission in RemoteDevicePermission.allCases {
            permissionIntents[RemotePermissionKey(deviceID: deviceID, permission: permission)] = nil
        }
        desiredPermissions[deviceID] = RemoteDevicePermissions()
        permissionSnapshot.replace(desiredPermissions)
        effectivePermissions[deviceID] = RemoteDevicePermissions()
        clearPermissionRefusals(deviceID)
        notifyPermissionsChanged(deviceID, permissions: RemoteDevicePermissions())
    }

    private func clearPermissionRefusals(_ deviceID: String) {
        auditedPermissionRefusals = auditedPermissionRefusals.filter { $0.key.device != deviceID }
    }

    private func isRegisteringDevice(_ deviceID: String) -> Bool {
        permissionDeviceIDsByKey.contains { $0.value == deviceID && pendingPermissionRegistrations.contains($0.key) }
    }

    private func registerDevice(name: String, publicKey: Data, platform: String?, resetsPermissions: Bool) async throws -> RemoteDevice {
        await ensurePermissionsLoaded()
        let key = RemoteEncoding.base64url(publicKey)
        if !resetsPermissions {
            guard !pendingPermissionRegistrations.contains(key), let deviceID = permissionDeviceIDsByKey[key],
                  !revokedDeviceIDs.contains(deviceID), !removingDeviceIDs.contains(deviceID),
                  let device = await devices.authenticate(publicKey: publicKey, name: name, now: now()) else {
                throw RemoteError(.unavailable)
            }
            guard !revokedDeviceIDs.contains(deviceID), !removingDeviceIDs.contains(deviceID),
                  permissionDeviceIDsByKey[key] == deviceID else { throw RemoteError(.notAllowed) }
            return device
        }
        let knownID = permissionDeviceIDsByKey[key]
        if pendingPermissionRegistrations.contains(key) {
            if let knownID {
                denyDevicePermissions(knownID)
                _ = await enqueuePermissionWrite(.save).value
                audit?.record(device: knownID, type: "permissionReset", task: nil, result: "failed", at: now())
            }
            throw RemoteError(.unavailable)
        }
        let deviceID = knownID ?? UUID().uuidString
        guard !revokedDeviceIDs.contains(deviceID), !removingDeviceIDs.contains(deviceID) else { throw RemoteError(.notAllowed) }
        pendingPermissionRegistrations.insert(key)
        defer { pendingPermissionRegistrations.remove(key) }
        permissionDeviceIDsByKey[key] = deviceID
        denyDevicePermissions(deviceID)
        let device = RemoteDevice(id: deviceID, name: knownID == nil && name.isEmpty ? "Phone" : name,
                                  publicKey: key, platform: platform, createdAt: now(), lastSeenAt: now())
        let saved = await enqueuePermissionWrite(.register(device)).value
        guard saved.succeeded, let registered = saved.device, !revokedDeviceIDs.contains(deviceID),
              !removingDeviceIDs.contains(deviceID) else {
            if knownID == nil && !saved.succeeded {
                permissionDeviceIDsByKey[key] = nil
                effectivePermissions[deviceID] = nil
                desiredPermissions[deviceID] = nil
                permissionSnapshot.replace(desiredPermissions)
            }
            audit?.record(device: deviceID, type: "permissionReset", task: nil, result: "failed", at: now())
            throw RemoteError(.unavailable, "The device registration could not be saved")
        }
        audit?.record(device: deviceID, type: "permissionReset", task: nil, result: "ok", at: now())
        return registered
    }

    func harnessSwitchGrant(of deviceID: String) -> RemoteHarnessSwitchPermit.Grant {
        guard permissionsLoaded, permissionRequestsEnabled, !removingDeviceIDs.contains(deviceID),
              !revokedDeviceIDs.contains(deviceID), let permissions = effectivePermissions[deviceID] else { return .none }
        return permissions.terminal ? .elevated : .basic
    }

    func canContinueRequest(on id: UUID, deviceID: String?) -> Bool {
        guard let deviceID, let connection = connections[id], connection.isProven,
              connection.deviceID == deviceID, permissionRequestsEnabled,
              !removingDeviceIDs.contains(deviceID), !revokedDeviceIDs.contains(deviceID) else { return false }
        return true
    }

    func permissionError(_ permission: RemoteDevicePermission, on id: UUID) -> RemoteError? {
        guard permissionsLoaded, permissionRequestsEnabled, let connection = connections[id], connection.isProven,
              let deviceID = connection.deviceID, !revokedDeviceIDs.contains(deviceID),
              !removingDeviceIDs.contains(deviceID), effectivePermissions[deviceID]?[permission] == true else {
            let reason: RemoteRefusal? = switch permission {
            case .terminal: .terminal
            case .fileWrites: .fileWrites
            case .mailCalendar: .mailCalendar
            case .settings: nil
            }
            return RemoteError(.notAllowed, reason: reason)
        }
        return nil
    }

    func mayStillReadMailCalendar(_ requestID: String, request: RemoteRequest, on id: UUID) -> Bool {
        guard connections[id] != nil else { return false }
        guard let error = permissionError(.mailCalendar, on: id) else { return true }
        respond(.failure(requestID, error), to: id)
        auditPermissionRefusal(device: connections[id]?.deviceID, request: request)
        return false
    }

    func mayElevate(on id: UUID) -> Bool { permissionError(.terminal, on: id) == nil }

    static func elevationRefusal(_ error: RemoteError?, mayElevate: Bool) -> RemoteError? {
        guard let error, !mayElevate, error.reason == .confirmation else { return error }
        return RemoteError(.notAllowed, "The choice takes this device's Terminal permission", reason: .terminal,
                           setting: error.setting)
    }

    func auditPermissionRefusal(device: String?, request: RemoteRequest) {
        let time = now()
        let key = PermissionRefusalKey(device: device, request: request.type, setting: request.settingID, result: "notAllowed")
        guard isFirstRefusalThisMinute(key, at: time) else { return }
        audit?.record(device: device, type: request.type, task: request.taskID, setting: request.settingID, input: request.auditTarget, result: key.result, at: time)
    }

    private func isFirstRefusalThisMinute(_ key: PermissionRefusalKey, at time: Date) -> Bool {
        if time >= nextPermissionAuditPrune {
            auditedPermissionRefusals = auditedPermissionRefusals.filter { time.timeIntervalSince($0.value) < 60 }
            nextPermissionAuditPrune = time.addingTimeInterval(60)
        }
        if let last = auditedPermissionRefusals[key], time.timeIntervalSince(last) < 60 { return false }
        if auditedPermissionRefusals.count >= 1_024, let oldest = auditedPermissionRefusals.min(by: { $0.value < $1.value }) {
            auditedPermissionRefusals[oldest.key] = nil
        }
        auditedPermissionRefusals[key] = time
        return true
    }

    @discardableResult
    public func openPairing(
        secret: Data = Data(RemoteRandom.bytes(32)),
        lifetime: TimeInterval = RemotePairingTicket.lifetime,
        isSingleUse: Bool = true
    ) -> RemotePairingTicket {
        let ticket = RemotePairingTicket(secret: secret,
                                         expiresAt: now().addingTimeInterval(lifetime), isSingleUse: isSingleUse)
        pairing = ticket
        spentPairing = nil
        registeringPairing = nil
        pairedDeviceID = nil
        ensureSweeper()
        publishStatus()
        return ticket
    }

    public func cancelPairing() {
        pairing = nil
        spentPairing = nil
        registeringPairing = nil
        publishStatus()
    }

    public func revoke(_ deviceID: String) async throws {
        try await revoke(deviceID, reply: nil)
    }

    private func revoke(_ deviceID: String, reply: (request: String, connection: UUID)?) async throws {
        guard removingDeviceIDs.insert(deviceID).inserted else {
            let error = RemoteError(.unavailable, "Device settings are being saved")
            if let reply { respond(.failure(reply.request, error), to: reply.connection) }
            throw error
        }
        defer { removingDeviceIDs.remove(deviceID) }
        await ensurePermissionsLoaded()
        let alreadyRevoked = revokedDeviceIDs.contains(deviceID)
        revokedDeviceIDs.insert(deviceID)
        denyDevicePermissions(deviceID)
        spentPairing = nil
        for (id, connection) in connections where connection.deviceID == deviceID { endTabWatch(on: id) }
        do {
            let saved = await enqueuePermissionWrite(.remove(deviceID)).value
            guard saved.succeeded else { throw RemoteError(.unavailable) }
        } catch {
            if !alreadyRevoked { revokedDeviceIDs.remove(deviceID) }
            if let reply { respond(.failure(reply.request, RemoteError(.internal, "The device could not be removed")), to: reply.connection) }
            for (id, connection) in connections where connection.deviceID == deviceID { close(id, .unavailable) }
            audit?.record(device: deviceID, type: "revoke", task: nil, result: "failed", at: now())
            throw error
        }
        effectivePermissions[deviceID] = nil
        desiredPermissions[deviceID] = nil
        permissionSnapshot.replace(desiredPermissions)
        permissionDeviceIDsByKey = permissionDeviceIDsByKey.filter { $0.value != deviceID }
        if let reply { respond(RemoteResponse(re: reply.request), to: reply.connection) }
        for (id, connection) in connections where connection.deviceID == deviceID {
            send(RemoteEvent(.revoked), to: id)
            close(id, .revoked)
        }
        audit?.record(device: deviceID, type: "revoke", task: nil, result: "ok", at: now())
        await reloadPushDevices()
    }

    public func shutdown(reason: String) {
        checkingGrant = nil
        permissionRequestsEnabled = false
        let devicesToEnd = Set(effectivePermissions.keys).union(connections.values.compactMap(\.deviceID))
            .union(terminals.values.map(\.deviceID))
        for device in devicesToEnd { notifyPermissionsChanged(device, permissions: RemoteDevicePermissions()) }
        flushTerminalInputAudits()
        for id in connections.keys {
            var closing = RemoteEvent(.closing)
            closing.reason = reason
            send(closing, to: id)
            close(id, .unavailable)
        }
        pairing = nil
        spentPairing = nil
        registeringPairing = nil
        pairedDeviceID = nil
        link = nil
        sweeper?.cancel()
        sweeper = nil
        publishStatus()
    }

    private func answersAtOnce(_ data: Data, on id: UUID) -> Bool {
        guard data.count <= Self.maxBytesAtOnce, let connection = connections[id] else { return false }
        if let deviceID = connection.deviceID {
            guard !removingDeviceIDs.contains(deviceID), !revokedDeviceIDs.contains(deviceID) else { return false }
        } else if link?.connection == id, link?.request == nil {
            return false
        }
        guard case let .success(envelope) = RemoteRequestEnvelope.decode(data) else { return false }
        switch envelope.request {
        case .ping:
            if admits(envelope, on: id) { pong(envelope.id, to: id) }
            return true
        case .terminalOutputAck:
            return acknowledgesTerminalAtOnce(envelope.id, request: envelope.request, on: id)
        case let .tabFrameAck(taskID, tabID, frame):
            guard isExpectedTabFrameAcknowledgement(envelope.request, on: id) else { return false }
            acknowledgeTabFrame(envelope.id, taskID: taskID, tabID: tabID, frame: frame, on: id)
            return true
        default:
            return false
        }
    }

    static let maxBytesAtOnce = 512

    private func admits(_ envelope: RemoteRequestEnvelope, on id: UUID) -> Bool {
        let request = envelope.request
        guard isExpectedTerminalAcknowledgement(request, on: id)
                || isExpectedTabFrameAcknowledgement(request, on: id)
                || connections[id]?.limiter.admit(isCommand: request.isCommand, isTabTraffic: request.isTabTraffic,
                                                 isTerminalTraffic: request.isTerminalTraffic, now: steady()) == true else {
            respond(.failure(envelope.id, RemoteError(.rateLimited)), to: id)
            if let refused = connections[id]?.limiter.refusedInARow, refused >= RemoteRateLimiter.refusalsBeforeClosing {
                close(id, .rateLimited)
            }
            return false
        }
        return true
    }

    private func pong(_ requestID: String, to id: UUID) {
        var response = RemoteResponse(re: requestID)
        response.pong = true
        response.serverTime = RemoteJSON.milliseconds(now())
        respond(response, to: id)
    }

    private func drain(_ id: UUID) async {
        while let data = connections[id]?.queue.first {
            connections[id]?.queue.removeFirst()
            connections[id]?.queuedBytes -= data.count
            await handle(data, on: id)
        }
        connections[id]?.isDraining = false
    }

    private func handle(_ data: Data, on id: UUID) async {
        guard let connection = connections[id] else { return }
        let envelope: RemoteRequestEnvelope
        switch RemoteRequestEnvelope.decode(data) {
        case let .failure(failure):
            respond(.failure(failure.id ?? "", failure.error), to: id)
            if connection.deviceID == nil { close(id, .unauthenticated) }
            return
        case let .success(value):
            envelope = value
        }
        let request = envelope.request
        guard admits(envelope, on: id) else { return }
        if connection.deviceID == nil {
            if link?.connection == id, link?.request == nil {
                if case let .revealLink(nonce) = request {
                    revealLink(nonce, requestID: envelope.id, on: id)
                } else {
                    respond(.failure(envelope.id, RemoteError(.unauthenticated, "Reveal the link nonce first")), to: id)
                    close(id, .unauthenticated)
                }
            } else if case .ping = request {
                pong(envelope.id, to: id)
            } else {
                respond(.failure(envelope.id, RemoteError(.unauthenticated, "Waiting for approval")), to: id)
            }
            return
        }
        if let deviceID = connection.deviceID { await devices.seen(deviceID, now: now()) }
        guard !refuses(envelope, of: connection, on: id) else { return }
        if let lane = request.lane {
            await answer(envelope, of: connection, in: lane, bytes: data.count, on: id)
        } else {
            await answer(envelope, of: connection, on: id)
        }
    }

    func refuses(_ envelope: RemoteRequestEnvelope, of connection: Connection, on id: UUID) -> Bool {
        let deviceID = connection.deviceID
        if let deviceID, removingDeviceIDs.contains(deviceID) {
            respond(.failure(envelope.id, RemoteError(.unavailable)), to: id)
            return true
        }
        if let deviceID, revokedDeviceIDs.contains(deviceID) {
            respond(.failure(envelope.id, RemoteError(.unknownDevice)), to: id)
            return true
        }
        guard let permission = envelope.request.requiredPermission, let error = permissionError(permission, on: id) else { return false }
        respond(.failure(envelope.id, error), to: id)
        auditPermissionRefusal(device: deviceID, request: envelope.request)
        return true
    }

    func answer(_ envelope: RemoteRequestEnvelope, of connection: Connection, on id: UUID) async {
        let request = envelope.request
        switch request {
        case .revealLink:
            respond(.failure(envelope.id, RemoteError(.badRequest, "Already authenticated")), to: id)
        case let .answerQuestion(taskID, requestID, answers):
            await command(envelope.id, request: request, on: id) {
                if answers.contains(where: { ($0.text?.count ?? 0) > RemoteProtocol.maxAnswerCharacters }) {
                    return RemoteError(.tooLarge)
                }
                return await self.bridge.perform(.answerQuestion(taskID: taskID, requestID: requestID, answers: answers))
            }
        case let .reviewPlan(taskID, requestID, decision, reason):
            await command(envelope.id, request: request, on: id) {
                if (reason?.count ?? 0) > RemoteProtocol.maxAnswerCharacters { return RemoteError(.tooLarge) }
                return await self.bridge.perform(.reviewPlan(taskID: taskID, requestID: requestID, decision: decision,
                                                             reason: reason))
            }
        case let .createTask(start):
            let deviceID = connection.deviceID, mayElevate = mayElevate(on: id)
            let key = start.clientMessageID.flatMap { message in
                deviceID.map { RemoteSentMessages.Key.start(message, device: $0) }
            }
            await makeTaskOnce(envelope.id, request: request, key: key, on: id) {
                await self.createTask(start, mayElevate: mayElevate, from: deviceID)
            }
        case let .registerPush(provider, token):
            guard let deviceID = connection.deviceID,
                  let key = await devices.setPush(deviceID, provider: provider, token: String(token.prefix(4096))) else {
                respond(.failure(envelope.id, RemoteError(.internal)), to: id)
                return
            }
            var response = RemoteResponse(re: envelope.id)
            response.pushKey = RemoteEncoding.base64url(key)
            response.pushKeyId = RemotePushSeal.keyID(key)
            respond(response, to: id)
            await reloadPushDevices()
        case .unregisterPush:
            if let deviceID = connection.deviceID { await devices.clearPush(deviceID) }
            respond(RemoteResponse(re: envelope.id), to: id)
            await reloadPushDevices()
        case .forgetDevice:
            if let deviceID = connection.deviceID {
                try? await revoke(deviceID, reply: (envelope.id, id))
            }
        case let .itemDetail(taskID, itemID):
            switch await bridge.itemDetail(taskID: taskID, itemID: itemID) {
            case let .success(detail):
                var response = RemoteResponse(re: envelope.id)
                response.taskId = taskID
                response.itemId = itemID
                response.output = detail.output
                response.outputTruncated = detail.outputTruncated ? true : nil
                response.diffs = detail.diffs.isEmpty ? nil : detail.diffs
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
        case let .actOnSuggestion(taskID, suggestionID, action, start):
            let mayElevate = self.mayElevate(on: id)
            let checked = (start ?? (action == .start ? RemoteSuggestionStart(confirmed: true) : nil)).map { start in
                var checked = start
                checked.confirmed = start.confirmed && mayElevate
                return checked
            }
            await command(envelope.id, request: request, on: id) {
                Self.elevationRefusal(await self.bridge.perform(.actOnSuggestion(
                    taskID: taskID, suggestionID: suggestionID, action: action, start: checked)), mayElevate: mayElevate)
            }
        case let .suggestionOptions(taskID, suggestionID, harness, settings, projectID, accountID, composer):
            switch await bridge.suggestionOptions(taskID: taskID, suggestionID: suggestionID, harness: harness, settings: settings,
                                                  projectID: projectID, accountID: accountID, composer: composer) {
            case let .success(options):
                var response = RemoteResponse(re: envelope.id)
                response.harness = options.harness.harness
                response.harnessName = options.harness.harnessName
                response.harnesses = options.harnesses
                response.settings = options.settings
                response.worktree = options.worktree
                response.accounts = options.accounts
                response.projectId = options.projectID
                response.placeName = options.placeName
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
        case let .setPinned(taskID, pinned):
            await command(envelope.id, request: request, on: id) { await self.bridge.perform(.setPinned(taskID: taskID, pinned: pinned)) }
        case let .projectAction(projectID, pinned, archive):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.projectAction(projectID: projectID, pinned: pinned, archive: archive))
            }
        case let .openOriginalConversation(taskID):
            var opened: String?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.openOriginalConversation(taskID: taskID) {
                case let .success(id): opened = id; return nil
                case let .failure(error): return error
                }
            } answer: { $0.taskId = opened }
        case let .taskAccounts(taskID, refresh):
            var readResult = "ok"
            switch await bridge.taskAccounts(taskID: taskID, refresh: refresh) {
            case let .success(accounts):
                var response = RemoteResponse(re: envelope.id)
                response.taskAccounts = accounts
                respond(response, to: id)
            case let .failure(error): readResult = error.code.rawValue; respond(.failure(envelope.id, error), to: id)
            }
            audit?.record(device: connection.deviceID, type: request.type, task: taskID, result: readResult, at: now())
        case let .archivedTasks(cursor):
            var readResult = "ok"
            switch await bridge.archivedTasks(cursor: cursor) {
            case let .success(page):
                var response = RemoteResponse(re: envelope.id)
                response.archivedTasks = page.tasks
                response.cursor = page.cursor
                respond(response, to: id)
            case let .failure(error): readResult = error.code.rawValue; respond(.failure(envelope.id, error), to: id)
            }
            audit?.record(device: connection.deviceID, type: request.type, task: nil, result: readResult, at: now())
        case let .taskAction(taskID, action):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.taskAction(taskID: taskID, action: action))
            }
        case let .archiveTask(taskID):
            await command(envelope.id, request: request, on: id) { await self.bridge.perform(.archiveTask(taskID: taskID)) }
        case let .answerLink(requestID, approve):
            await command(envelope.id, request: request, on: id) {
                await self.answerLink(requestID, approve: approve) ? nil : RemoteError(.requestNotFound)
            }
        case let .newTaskOptions(projectID, harness, settings, accountID, composer, readCommands):
            let result = composer
                ? await bridge.newTaskComposerOptions(projectID: projectID, harness: harness, settings: settings, accountID: accountID, readCommands: readCommands)
                : await bridge.newTaskOptions(projectID: projectID, harness: harness, settings: settings)
            switch result {
            case let .success(options):
                var response = RemoteResponse(re: envelope.id)
                response.harness = options.harness.harness
                response.harnessName = options.harness.harnessName
                response.harnesses = options.harnesses
                response.settings = options.settings
                response.worktree = options.worktree
                response.accounts = options.accounts
                response.accountLine = options.accountLine
                response.commands = options.commands
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
        case let .usageReset(taskID):
            let requestingDevice = connections[id]?.deviceID
            let result = await bridge.usageReset(taskID: taskID, token: nil, confirmed: false)
            var response = RemoteResponse(re: envelope.id)
            switch result {
            case let .success(reset): response.usageReset = reset
            case let .failure(error): response = .failure(envelope.id, error)
            }
            audit?.record(device: requestingDevice, type: request.type, task: taskID,
                          result: response.error?.code.rawValue ?? "ok", at: now())
            respond(response, to: id)
        case let .useUsageReset(taskID, token, confirmed):
            var reset: RemoteUsageReset?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.usageReset(taskID: taskID, token: token, confirmed: confirmed) {
                case let .success(value): reset = value; return nil
                case let .failure(error): return error
                }
            } answer: { $0.usageReset = reset }
        case let .subtask(taskID, activityID, stop):
            let result = await bridge.subtask(taskID: taskID, activityID: activityID, stop: stop)
            var response = RemoteResponse(re: envelope.id)
            switch result {
            case let .success(value): response.subtask = value
            case let .failure(error): response = .failure(envelope.id, error)
            }
            audit?.record(device: connection.deviceID, type: stop ? "stopSubtask" : "readSubtask", task: taskID, result: response.error?.code.rawValue ?? "ok", at: now())
            respond(response, to: id)
        case let .cancelAccountMove(taskID):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.cancelAccountMove(taskID: taskID))
            }
        case let .fileRewind(taskID, action, pointID, receipt, confirmed):
            let requestingDevice = connections[id]?.deviceID
            let permitID = UUID()
            let permit = action == .restore ? fileWritePermit(on: id, requestID: permitID) : nil
            defer { fileWritePermits[id]?[permitID] = nil; permit?.revoke() }
            let result: Result<RemoteFileRewind, RemoteError>
            if action == .restore, permit == nil { result = .failure(RemoteError(.notAllowed, reason: .fileWrites)) }
            else { result = await bridge.fileRewind(taskID: taskID, action: action, pointID: pointID, receipt: receipt,
                                                    confirmed: confirmed, permit: permit) }
            var response = RemoteResponse(re: envelope.id)
            switch result {
            case let .success(value): response.rewind = value
            case let .failure(error): response = .failure(envelope.id, error)
            }
            audit?.record(device: requestingDevice, type: request.type + "." + action.rawValue, task: taskID, result: response.error?.code.rawValue ?? "ok", at: now())
            respond(response, to: id)
        case let .limitAccounts(taskID):
            switch await bridge.limitAccounts(taskID: taskID) {
            case let .success(accounts):
                var response = RemoteResponse(re: envelope.id)
                response.taskId = taskID
                response.accounts = accounts
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
        case let .continueWithAccount(taskID, accountID):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.continueWithAccount(taskID: taskID, accountID: accountID))
            }
        case let .nextStep(taskID, turnID, action, text):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.nextStep(taskID: taskID, turnID: turnID, action: action, text: text))
            }
        case let .setAutoContinue(taskID, enabled):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.setAutoContinue(taskID: taskID, enabled: enabled))
            }
        case let .actOnQueued(taskID, itemID, action):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.actOnQueued(taskID: taskID, itemID: itemID, action: action))
            }
        case let .answerHandoff(taskID, requestID, answer):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.answerHandoff(taskID: taskID, requestID: requestID, answer: answer))
            }
        case let .fillCode(taskID, requestID, tabID, code):
            let requestingDevice = connections[id]?.deviceID
            let result = await bridge.fillCode(taskID: taskID, requestID: requestID, tabID: tabID, code: code)
            switch result {
            case let .success(origin):
                tasksDirty = true
                await refreshTasks(force: true)
                respond(RemoteResponse(re: envelope.id), to: id)
                audit?.record(device: requestingDevice, type: request.type, task: taskID, result: "ok",
                              origin: origin, at: now())
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
                audit?.record(device: requestingDevice, type: request.type, task: taskID,
                              result: error.code.rawValue, at: now())
            }
        case let .chooseAnswer(taskID, requestID, choice, note, values):
            let mayElevate = self.mayElevate(on: id)
            await command(envelope.id, request: request, on: id) {
                if (note?.count ?? 0) > RemoteProtocol.maxAnswerCharacters { return RemoteError(.tooLarge) }
                if let note, Self.isSlashCommand(note) { return RemoteError(.unsupportedCommand, "Slash commands stay on the Mac") }
                return await self.bridge.perform(.chooseAnswer(taskID: taskID, requestID: requestID, choice: choice, note: note,
                                                               values: values, mayElevate: mayElevate))
            }
        case let .presence(active, state, idleSeconds, shownTaskID):
            takePresence(active: active, state: state, idleSeconds: idleSeconds, shownTaskID: shownTaskID, on: id)
            respond(RemoteResponse(re: envelope.id), to: id)
            await reviewAlerts()
        case let .scheduledTaskOptions(projectID, harness, settings, scheduleID, accountID):
            switch await bridge.scheduledTaskOptions(projectID: projectID, harness: harness, settings: settings, scheduleID: scheduleID, accountID: accountID) {
            case let .success(options):
                var response = RemoteResponse(re: envelope.id)
                response.harness = options.harness.harness
                response.harnessName = options.harness.harnessName
                response.harnesses = options.harnesses
                response.settings = options.settings
                response.worktree = options.worktree
                response.scheduleAccountName = options.scheduleAccountName
                response.accounts = options.scheduleAccounts
                response.accountId = options.scheduleAccountID
                response.scheduleTimeZone = (await bridge.snapshot()).scheduleTimeZone
                respond(response, to: id)
                audit?.record(device: connection.deviceID, type: request.type, task: nil,
                              schedule: scheduleID, result: "ok", at: now())
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
                audit?.record(device: connection.deviceID, type: request.type, task: nil,
                              schedule: scheduleID, result: error.code.rawValue, at: now())
            }
        case let .saveScheduledTask(scheduleID, definition, settings, confirmed):
            var savedID: String?
            let mayElevate = self.mayElevate(on: id)
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.saveScheduledTask(scheduleID: scheduleID, definition: definition, settings: settings,
                                                           confirmed: confirmed && mayElevate) {
                case let .success(id): savedID = id; return nil
                case let .failure(error): return Self.elevationRefusal(error, mayElevate: mayElevate)
                }
            } answer: { $0.scheduleId = savedID }
        case let .deleteScheduledTasks(ids, completedOnly, confirmed):
            await command(envelope.id, request: request, on: id) {
                await self.bridge.deleteScheduledTasks(scheduleIDs: ids, completedOnly: completedOnly, confirmed: confirmed)
            }
        case .scheduledTasks:
            let read = await readSchedules()
            switch read.result {
            case let .success(schedules):
                var response = RemoteResponse(re: envelope.id)
                response.schedules = schedules
                response.sessionSchedules = await bridge.sessionSchedules()
                let capabilities = await bridge.snapshot()
                response.scheduleEditing = capabilities.scheduleEditing ? true : nil
                response.scheduleTimeZone = capabilities.scheduleTimeZone
                guard RemoteJSON.string(response).utf8.count <= RemoteProtocol.maxServerMessageBytes else {
                    respond(.failure(envelope.id, RemoteError(.tooLarge, "The schedule list exceeds the response limit")), to: id)
                    return
                }
                respond(response, to: id)
                let othersFollow = connections.contains { $0.key != id && $0.value.receivesScheduleEvents }
                if publishedSchedules == nil || !othersFollow, read.number > publishedScheduleRead {
                    publishedSchedules = schedules
                    publishedScheduleRead = read.number
                }
                connections[id]?.receivesScheduleEvents = true
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
        case let .runScheduledTask(scheduleID):
            let mayElevate = self.mayElevate(on: id)
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.runScheduledTask(scheduleID: scheduleID, mayElevate: mayElevate))
            }
        case let .setScheduledTaskEnabled(scheduleID, enabled):
            let mayElevate = self.mayElevate(on: id)
            await command(envelope.id, request: request, on: id) {
                await self.bridge.perform(.setScheduledTaskEnabled(scheduleID: scheduleID, enabled: enabled, mayElevate: mayElevate))
            }
        case let .taskOutputs(taskID):
            switch await bridge.taskOutputs(taskID: taskID) {
            case let .success(outputs):
                let listed = Array(outputs.prefix(RemoteProtocol.maxOutputs))
                var response = RemoteResponse(re: envelope.id)
                response.outputs = await RemoteFileReader.perform(at: taskID) { RemoteFileReader.sized(listed) }
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
        case let .readReview(taskID, query):
            switch await bridge.readReview(taskID: taskID, query: query) {
            case let .success(review):
                var response = RemoteResponse(re: envelope.id)
                response.review = review
                if RemoteJSON.string(response).utf8.count > RemoteProtocol.maxServerMessageBytes {
                    respond(.failure(envelope.id, RemoteError(.tooLarge)), to: id)
                } else {
                    respond(response, to: id)
                }
            case let .failure(error): respond(.failure(envelope.id, error), to: id)
            }
        case let .writeReview(taskID, change, confirmed):
            let requestingDevice = connections[id]?.deviceID
            let permitID = UUID()
            let permit = fileWritePermit(on: id, requestID: permitID)
            defer { fileWritePermits[id]?[permitID] = nil; permit?.revoke() }
            let error: RemoteError? = if let permit {
                await bridge.writeReview(taskID: taskID, change: change, confirmed: confirmed, permit: permit)
            } else { RemoteError(.notAllowed, reason: .fileWrites) }
            respond(error.map { .failure(envelope.id, $0) } ?? RemoteResponse(re: envelope.id), to: id)
            audit?.record(device: requestingDevice, type: request.type + "." + change.action.rawValue, task: taskID,
                          result: error?.code.rawValue ?? "ok", reason: error?.reason?.rawValue, at: now())
        case let .projectWorkspaceFiles(projectID):
            switch await bridge.projectFileScope(projectID: projectID) {
            case let .success(scope):
                let result = await RemoteFileReader.perform(in: scope) { RemoteFileReader.index(in: scope) }
                switch result {
                case let .success(index):
                    var response = RemoteResponse(re: envelope.id)
                    response.workspaceRoot = PathRules.current.path(of: scope.folder)
                    response.filePaths = index.paths
                    response.filesLimited = index.isLimited
                    respond(response, to: id)
                case let .failure(error): respond(.failure(envelope.id, error), to: id)
                }
            case let .failure(error): respond(.failure(envelope.id, error), to: id)
            }
        case let .workspaceFiles(taskID):
            switch await bridge.fileScope(taskID: taskID) {
            case let .success(scope):
                let result = await RemoteFileReader.perform(in: scope) { RemoteFileReader.index(in: scope) }
                switch result {
                case let .success(index):
                    var response = RemoteResponse(re: envelope.id)
                    response.workspaceRoot = PathRules.current.path(of: scope.folder)
                    response.filePaths = index.paths
                    response.filesLimited = index.isLimited
                    respond(response, to: id)
                case let .failure(error): respond(.failure(envelope.id, error), to: id)
                }
            case let .failure(error): respond(.failure(envelope.id, error), to: id)
            }
        case let .readFile(taskID, path, offset):
            await readFile(envelope.id, taskID: taskID, path: path, offset: offset, on: id)
        case let .writeFile(taskID, path, data, sha256):
            let permitID = UUID()
            let permit = fileWritePermit(on: id, requestID: permitID)
            defer { fileWritePermits[id]?[permitID] = nil; permit?.revoke() }
            await command(envelope.id, request: request, on: id) {
                guard let permit else { return RemoteError(.notAllowed, reason: .fileWrites) }
                return await self.bridge.writeFile(taskID: taskID, path: path, data: data, sha256: sha256, permit: permit)
            }
        case let .taskRail(taskID, watching):
            if !watching {
                connections[id]?.followsRail.remove(taskID)
                await updateWatched()
                var response = RemoteResponse(re: envelope.id)
                response.taskId = taskID
                respond(response, to: id)
                audit?.record(device: connection.deviceID, type: request.type, task: taskID, result: "ok", at: now())
                return
            }
            if connections[id]?.subscriptions[taskID] != nil {
                connections[id]?.followsRail.insert(taskID)
                await updateWatched()
            }
            let result = await bridge.taskRail(taskID: taskID)
            switch result {
            case let .success(facts):
                var response = RemoteResponse(re: envelope.id)
                response.taskId = taskID; response.rail = facts
                guard let encoded = try? JSONEncoder().encode(response), encoded.count <= RemoteProtocol.maxServerMessageBytes else {
                    audit?.record(device: connection.deviceID, type: request.type, task: taskID, result: "tooLarge", at: now())
                    respond(.failure(envelope.id, RemoteError(.tooLarge)), to: id)
                    return
                }
                respond(response, to: id)
            case let .failure(error): respond(.failure(envelope.id, error), to: id)
            }
            audit?.record(device: connection.deviceID, type: request.type, task: taskID,
                          result: (try? result.get()) == nil ? "failed" : "ok", at: now())
        case let .railAction(taskID, action, targetID, confirmed):
            var draft: String?
            await command(envelope.id, request: request, on: id) {
                if action == "draftFix" {
                    switch await self.bridge.railDraft(taskID: taskID, confirmed: confirmed) {
                    case let .success(text): draft = text; return nil
                    case let .failure(error): return error
                    }
                }
                return await self.bridge.railAction(taskID: taskID, action: action, targetID: targetID, confirmed: confirmed)
            } answer: { response in response.output = draft }
        case let .taskSettings(taskID, prepare, modelsOnly):
            let result = if modelsOnly { await bridge.taskModelSettings(taskID: taskID, hasChoices: !prepare) }
                else { await bridge.taskSettings(taskID: taskID, prepare: prepare) }
            respondSettings(envelope.id, taskID: taskID, result, on: id)
        case let .setTaskSetting(taskID, setting, value, confirmed):
            var settings: [RemoteSetting]?
            let mayElevate = self.mayElevate(on: id)
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.setTaskSetting(taskID: taskID, setting: setting, value: value,
                                                        confirmed: confirmed && mayElevate) {
                case let .success(after):
                    settings = after
                    return nil
                case let .failure(error):
                    return Self.elevationRefusal(error, mayElevate: mayElevate)
                }
            } answer: { response in
                response.settings = settings
            }
            if settings != nil, connections[id]?.subscriptions[taskID] != nil { connections[id]?.followsSettings.insert(taskID) }
        case let .composerState(taskID):
            switch await bridge.composerState(taskID: taskID) {
            case let .success(state):
                if connections[id]?.subscriptions[taskID] != nil { connections[id]?.followsSettings.insert(taskID) }
                var response = RemoteResponse(re: envelope.id)
                response.composerState = shown(state, on: id)
                respond(response, to: id)
            case let .failure(error): respond(.failure(envelope.id, error), to: id)
            }
        case let .composerAction(taskID, action, itemID, value):
            var state: RemoteComposerState?
            await command(envelope.id, request: request, on: id) {
                if action == "edit", let error = Self.validateMessage(value ?? "") { return error }
                switch await self.bridge.composerAction(taskID: taskID, action: action, itemID: itemID, value: value) {
                case let .success(result): state = result; return nil
                case let .failure(error): return error
                }
            } answer: { response in response.composerState = state.map { self.shown($0, on: id) } }
        case let .harnessSwitch(taskID, action):
            await harnessSwitch(envelope.id, request: request, taskID: taskID, action, on: id)
        case let .composerCommands(taskID):
            switch await bridge.composerCommands(taskID: taskID) {
            case let .success(commands):
                var response = RemoteResponse(re: envelope.id)
                response.taskId = taskID
                response.commands = commands
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
        case let .runComposerCommand(taskID, name, arguments):
            var started: String?
            await command(envelope.id, request: request, on: id) {
                if (arguments?.count ?? 0) > RemoteProtocol.maxAnswerCharacters { return RemoteError(.tooLarge) }
                switch await self.bridge.runComposerCommand(taskID: taskID, command: name, arguments: arguments) {
                case let .success(taskID):
                    started = taskID
                    return nil
                case let .failure(error):
                    return error
                }
            } answer: { response in
                response.taskId = started
            }
        case let .editMessage(taskID, turnID, text):
            await command(envelope.id, request: request, on: id) {
                if let error = Self.validateMessage(text) { return error }
                return await self.bridge.perform(.editMessage(taskID: taskID, turnID: turnID,
                                                              text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        case let .forkTask(taskID, turnID, clientMessageID):
            let key = clientMessageID.flatMap { message in
                connection.deviceID.map { RemoteSentMessages.Key.fork(of: taskID, message, device: $0) }
            }
            await makeTaskOnce(envelope.id, request: request, key: key, on: id) {
                await self.bridge.forkTask(taskID: taskID, turnID: turnID)
            }
        case .openTerminal, .terminalInput, .terminalResize, .closeTerminal, .terminalOutputAck, .terminalStatus:
            await handleTerminal(envelope.id, request: request, on: id)
        case let .watchTab(taskID, tabID, maxWidth, maxHeight, viewport, listOnly, framesInFlight):
            await watchTab(envelope.id, taskID: taskID, tabID: tabID, maxWidth: maxWidth, maxHeight: maxHeight,
                           viewport: viewport, listOnly: listOnly, framesInFlight: framesInFlight ?? 1, on: id)
        case let .unwatchTab(taskID):
            unwatchTab(envelope.id, taskID: taskID, on: id)
        case let .tabFrameAck(taskID, tabID, frame):
            acknowledgeTabFrame(envelope.id, taskID: taskID, tabID: tabID, frame: frame, on: id)
        case .openTab, .closeTab, .answerTabPermission, .takeTabControl, .cancelTabPrint:
            tabControl(envelope.id, request: request, on: id)
        case let .tabInput(taskID, tabID, input):
            tabInput(envelope.id, taskID: taskID, tabID: tabID, input: input, on: id)
        case let .hostSettings(watching):
            if !watching {
                connections[id]?.followsHostSettings = false
                await updateWatched()
                respond(RemoteResponse(re: envelope.id), to: id)
                audit?.record(device: connection.deviceID, type: request.type, task: nil, result: "ok", at: now())
                return
            }
            connections[id]?.followsHostSettings = true
            await updateWatched()
            let result = await bridge.hostSettings()
            switch result {
            case var .success(page):
                page.writable = permissionError(.settings, on: id) == nil
                var response = RemoteResponse(re: envelope.id)
                response.settingsPage = page
                guard let encoded = try? JSONEncoder().encode(response), encoded.count <= RemoteProtocol.maxServerMessageBytes else {
                    audit?.record(device: connection.deviceID, type: request.type, task: nil, result: "tooLarge", at: now())
                    respond(.failure(envelope.id, RemoteError(.tooLarge)), to: id)
                    return
                }
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
            audit?.record(device: connection.deviceID, type: request.type, task: nil,
                          result: (try? result.get()) == nil ? "failed" : "ok", at: now())
        case let .setHostSetting(setting, value, confirmed):
            var settingsPage: RemoteHostSettings?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.setHostSetting(setting: setting, value: value, confirmed: confirmed) {
                case let .success(after):
                    settingsPage = after
                    return nil
                case let .failure(error):
                    return error
                }
            } answer: { response in
                settingsPage?.writable = self.permissionError(.settings, on: id) == nil
                response.settingsPage = settingsPage
            }
        case let .saveHostInstructions(text):
            var settingsPage: RemoteHostSettings?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.saveHostInstructions(text: text) {
                case let .success(after):
                    settingsPage = after
                    return nil
                case let .failure(error):
                    return error
                }
            } answer: { response in
                settingsPage?.writable = self.permissionError(.settings, on: id) == nil
                response.settingsPage = settingsPage
            }
        case let .hostCLIUpdate(action, harness):
            var settingsPage: RemoteHostSettings?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.hostCLIUpdate(action: action, harness: harness) {
                case let .success(after):
                    settingsPage = after
                    return nil
                case let .failure(error):
                    return error
                }
            } answer: { response in
                settingsPage?.writable = self.permissionError(.settings, on: id) == nil
                response.settingsPage = settingsPage
            }
        case let .hostAccounts(watching, refreshHarnesses):
            connections[id]?.followsHostAccounts = watching
            await updateWatched()
            if !watching {
                respond(RemoteResponse(re: envelope.id), to: id)
                audit?.record(device: connection.deviceID, type: request.type, task: nil, result: "ok", at: now())
                return
            }
            var readResult = "ok"
            switch await bridge.hostAccounts(refreshHarnesses: refreshHarnesses) {
            case var .success(state):
                state.editable = permissionError(.settings, on: id) == nil ? true : nil
                var response = RemoteResponse(re: envelope.id)
                response.hostAccountsState = state
                respond(response, to: id)
            case let .failure(error):
                readResult = error.code.rawValue
                respond(.failure(envelope.id, error), to: id)
            }
            audit?.record(device: connection.deviceID, type: request.type, task: nil, result: readResult, at: now())
        case let .setHostAccount(harness, accountID, automaticAssignment, settingID, enabled):
            var state: RemoteAccountsState?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.setHostAccount(harness: harness, accountID: accountID,
                                                        automaticAssignment: automaticAssignment,
                                                        settingID: settingID, enabled: enabled) {
                case var .success(after):
                    after.editable = true
                    state = after
                    return nil
                case let .failure(error): return error
                }
            } answer: { $0.hostAccountsState = state }
        case let .setHostHarnessRuntime(harness, choiceID):
            var state: RemoteAccountsState?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.setHostHarnessRuntime(harness: harness, choiceID: choiceID) {
                case var .success(after):
                    after.editable = true
                    state = after
                    return nil
                case let .failure(error): return error
                }
            } answer: { $0.hostAccountsState = state }
        case let .setHostConnector(connectorID, enabled):
            var state: RemoteAccountsState?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.setHostConnector(id: connectorID, enabled: enabled) {
                case var .success(after):
                    after.editable = true
                    state = after
                    return nil
                case let .failure(error): return error
                }
            } answer: { $0.hostAccountsState = state }
        case let .hostConnectorAction(connectorID, action, confirmed):
            var state: RemoteAccountsState?
            await command(envelope.id, request: request, on: id) {
                switch await self.bridge.hostConnectorAction(id: connectorID, action: action, confirmed: confirmed) {
                case var .success(after):
                    after.editable = true
                    state = after
                    return nil
                case let .failure(error): return error
                }
            } answer: { $0.hostAccountsState = state }
        case let .connectorSetup(setup):
            let owner = id.uuidString
            let result = await bridge.connectorSetup(setup, owner: owner)
            if let error = permissionError(.settings, on: id) {
                await bridge.cancelConnectorSetups(owner: owner)
                respond(.failure(envelope.id, error), to: id)
                return
            }
            var response = RemoteResponse(re: envelope.id)
            switch result {
            case let .success(state): response.connectorSetup = state
            case let .failure(error): response = .failure(envelope.id, error)
            }
            respond(response, to: id)
            if setup.action != .poll {
                audit?.record(device: connection.deviceID, type: request.type, task: nil,
                              input: setup.operationID, result: response.error?.code.rawValue ?? "ok", at: now())
            }
        case let .mailCalendarState(watching):
            connections[id]?.followsMailCalendar = watching
            await updateWatched()
            var response = RemoteResponse(re: envelope.id)
            if watching {
                var state = await bridge.mailCalendarState()
                state.permitted = permissionError(.mailCalendar, on: id) == nil
                response.mailCalendarState = state
            }
            respond(response, to: id)
        case let .mailCalendarV2State(watching):
            connections[id]?.followsMailCalendar = watching
            await updateWatched()
            var response = RemoteResponse(re: envelope.id)
            if watching {
                let permittedBefore = permissionError(.mailCalendar, on: id) == nil
                var state = await bridge.mailCalendarV2State(permitted: permittedBefore)
                guard connections[id] != nil else { return }
                let permittedAfter = permissionError(.mailCalendar, on: id) == nil
                state.permitted = permittedBefore && permittedAfter
                if !state.permitted {
                    state.mailAccounts = []
                    state.calendarAccounts = []
                }
                response.mailCalendarV2State = state
            }
            respond(response, to: id)
        case let .mailCalendarV2(v2Request):
            if request.isCommand {
                var resultPayload: RemoteMailCalendarV2Response?
                await command(envelope.id, request: request, on: id) {
                    switch await self.bridge.mailCalendarV2(v2Request) {
                    case let .success(payload): resultPayload = payload; return nil
                    case let .failure(error): return error
                    }
                } answer: { if self.permissionError(.mailCalendar, on: id) == nil { $0.mailCalendarV2Result = resultPayload } }
            } else {
                let result = await bridge.mailCalendarV2(v2Request)
                guard mayStillReadMailCalendar(envelope.id, request: request, on: id) else { return }
                switch result {
                case let .success(payload):
                    var response = RemoteResponse(re: envelope.id)
                    response.mailCalendarV2Result = payload
                    respond(response, to: id)
                case let .failure(error):
                    respond(.failure(envelope.id, error), to: id)
                }
            }
        case let .calendar(action, data):
            if request.isCommand {
                var answer: Data?
                await command(envelope.id, request: request, on: id) {
                    switch await self.bridge.calendar(action: action, data: data) {
                    case let .success(data): answer = data; return nil
                    case let .failure(error): return error
                    }
                } answer: { if self.permissionError(.mailCalendar, on: id) == nil { $0.data = answer } }
            } else {
                let result = await bridge.calendar(action: action, data: data)
                guard mayStillReadMailCalendar(envelope.id, request: request, on: id) else { return }
                switch result {
                case let .success(data):
                    var response = RemoteResponse(re: envelope.id)
                    response.data = data
                    respond(response, to: id)
                case let .failure(error):
                    respond(.failure(envelope.id, error), to: id)
                }
            }
        case let .mail("attachment", data, _):
            await readMailFile(envelope.id, data, request: request, on: id)
        case let .mail(action, data, ids):
            if request.isCommand {
                var answer: Data?
                await command(envelope.id, request: request, on: id) {
                    let files: [RemoteFile]
                    switch self.uploadedFiles(ids, on: id) {
                    case let .success(found): files = found
                    case let .failure(error): return error
                    }
                    let result = await self.bridge.mail(action: action, data: data, files: files)
                    self.uploads.unclaim(ids, now: self.steady())
                    switch result {
                    case let .success(data): answer = data; return nil
                    case let .failure(error): return error
                    }
                } answer: { if self.permissionError(.mailCalendar, on: id) == nil { $0.data = answer } }
            } else {
                let result = await bridge.mail(action: action, data: data, files: [])
                guard mayStillReadMailCalendar(envelope.id, request: request, on: id) else { return }
                switch result {
                case let .success(data):
                    var response = RemoteResponse(re: envelope.id)
                    response.data = data
                    respond(response, to: id)
                case let .failure(error):
                    respond(.failure(envelope.id, error), to: id)
                }
            }
        case let .uploadFile(part):
            guard let deviceID = connection.deviceID else { return }
            switch uploads.receive(part, from: deviceID, now: steady()) {
            case let .success(received):
                var response = RemoteResponse(re: envelope.id)
                response.uploadId = part.uploadID
                response.received = received
                respond(response, to: id)
            case let .failure(error):
                respond(.failure(envelope.id, error), to: id)
            }
        case .ping:
            pong(envelope.id, to: id)
        case .snapshot:
            await refreshTasks(force: true)
            var response = RemoteResponse(re: envelope.id)
            response.projects = published?.projects ?? []
            response.tasks = published?.tasks ?? []
            response.newTask = published?.newTask
            response.followUp = published?.followUp
            response.scheduledTasks = published?.scheduledTasks == true ? true : nil
            response.scheduleEditing = published?.scheduleEditing == true ? true : nil
            response.scheduleTimeZone = published?.scheduleTimeZone
            response.taskFiles = published?.taskFiles == true && RemoteFileReader.isSupported ? true : nil
            response.workspaceFiles = response.taskFiles
            response.workspaceFileWrites = response.workspaceFiles == true && published?.workspaceFileWrites == true ? true : nil
            response.presence = true
            response.presenceStates = true
            response.clientMessageIds = true
            response.clientTaskIds = true
            response.quickReadMarks = true
            response.composerExtensions = published?.composerExtensions == true ? true : nil
            response.taskControls = published?.taskControls == true ? true : nil
            response.conversationBodies = published?.conversationBodies == true ? true : nil
            response.nextSteps = published?.nextSteps == true ? true : nil
            response.bankedResets = published?.bankedResets == true ? true : nil
            response.fullConversation = published?.fullConversation == true ? true : nil
            response.reviewReading = published?.reviewReading == true ? true : nil
            response.reviewWriting = published?.reviewWriting == true ? true : nil
            response.browserTabs = published?.browserTabs == true ? true : nil
            response.terminals = published?.terminals == true ? true : nil
            response.terminalReattach = bridgeKeepsTerminals ? true : nil
            response.taskRail = published?.taskRail == true ? true : nil
            response.subtasks = published?.subtasks == true ? true : nil
            response.taskNotices = published?.taskNotices == true ? true : nil
            response.fileRewind = published?.fileRewind == true ? true : nil
            response.taskActions = published?.taskActions == true ? true : nil
            response.tabControls = published?.tabControls == true ? true : nil
            response.tabPermissions = published?.tabPermissions == true ? true : nil
            response.tabCopy = published?.tabCopy == true ? true : nil
            response.tabLists = published?.tabLists == true ? true : nil
            response.tabFramesInFlight = published?.browserTabs == true ? true : nil
            response.hostSettings = published?.hostSettings == true ? true : nil
            response.hostAccounts = published?.hostAccounts == true ? true : nil
            response.hostCalendar = published?.hostCalendar == true ? true : nil
            response.hostMail = published?.hostMail == true ? true : nil
            response.mailCalendarV2 = published?.mailCalendarV2 == true ? true : nil
            response.suggestionOptions = published?.suggestionOptions == true ? true : nil
            response.harnessSwitch = published?.harnessSwitch == true ? true : nil
            response.serverTime = RemoteJSON.milliseconds(now())
            respond(response, to: id)
            connections[id]?.receivesTaskEvents = true
        case let .subscribeTask(taskID, detail, have):
            await subscribe(envelope.id, taskID: taskID, detail: detail, have: have, on: id)
        case let .loadOlder(taskID, cursor):
            await loadOlder(envelope.id, taskID: taskID, cursor: cursor, on: id)
        case let .unsubscribeTask(taskID):
            connections[id]?.subscriptions[taskID] = nil
            connections[id]?.followsRail.remove(taskID)
            connections[id]?.followsSettings.remove(taskID)
            respond(RemoteResponse(re: envelope.id), to: id)
            await updateWatched()
        case let .sendMessage(taskID, text, images, followUp, ids, clientMessageID):
            let key = clientMessageID.flatMap { message in
                connection.deviceID.map { RemoteSentMessages.Key(device: $0, task: taskID, message: message) }
            }
            if let key, sentMessages.contains(key, now: now()) {
                return respondToResent(envelope.id, request: request, error: nil, on: id)
            }
            if let key, let sending = sendingMessages[key] {
                return respondToResent(envelope.id, request: request, error: await sending.value, on: id)
            }
            let deviceID = connection.deviceID
            let sending = Task {
                await self.sendMessage(taskID: taskID, text: text, images: images, followUp: followUp, ids: ids, key: key,
                                       from: deviceID)
            }
            if let key { sendingMessages[key] = sending }
            await command(envelope.id, request: request, on: id) { await sending.value }
        case let .answerApproval(taskID, requestID, answer, note):
            await command(envelope.id, request: request, on: id) {
                if (note?.count ?? 0) > RemoteProtocol.maxAnswerCharacters { return RemoteError(.tooLarge) }
                if let note, Self.isSlashCommand(note) { return RemoteError(.unsupportedCommand, "Slash commands stay on the Mac") }
                return await self.bridge.perform(.answerApproval(taskID: taskID, requestID: requestID, answer: answer,
                                                                 note: note))
            }
        case let .stopTurn(taskID):
            await command(envelope.id, request: request, on: id) { await self.bridge.perform(.stopTurn(taskID: taskID)) }
        case let .markRead(taskID):
            await command(envelope.id, request: request, on: id) { await self.bridge.perform(.markRead(taskID: taskID)) }
        }
    }

    private func sendMessage(taskID: String, text: String, images: [RemoteImage], followUp: RemoteFollowUpMode?,
                             ids: [String], key: RemoteSentMessages.Key?, from deviceID: String?) async -> RemoteError? {
        defer { if let key { sendingMessages[key] = nil } }
        if let error = Self.validateMessage(text, images: images, hasFiles: !ids.isEmpty) { return error }
        let files: [RemoteFile]
        switch uploadedFiles(ids, from: deviceID) {
        case let .success(found): files = found
        case let .failure(error): return error
        }
        let error = await bridge.perform(.sendMessage(taskID: taskID, text: text.trimmingCharacters(in: .whitespacesAndNewlines),
                                                      images: images, followUp: followUp, files: files))
        if error == nil { uploads.release(ids) } else { uploads.unclaim(ids, now: steady()) }
        if error == nil, let key { sentMessages.record(key, now: now()) }
        return error
    }

    private func createTask(_ start: RemoteTaskStart, mayElevate: Bool, from deviceID: String?) async -> Result<String, RemoteError> {
        if let error = Self.validateMessage(start.text, allowsCommand: true) ?? Self.validateImages(start.images) {
            return .failure(error)
        }
        var trimmed = start
        trimmed.text = start.text.trimmingCharacters(in: .whitespacesAndNewlines)
        trimmed.confirmed = start.confirmed && mayElevate
        switch uploadedFiles(start.files, from: deviceID) {
        case let .success(files): trimmed.attachedFiles = files
        case let .failure(error): return .failure(error)
        }
        switch await bridge.createTask(trimmed) {
        case let .success(taskID):
            uploads.release(start.files)
            return .success(taskID)
        case let .failure(error):
            uploads.unclaim(start.files, now: steady())
            return .failure(Self.elevationRefusal(error, mayElevate: mayElevate) ?? error)
        }
    }

    private func makeTaskOnce(_ requestID: String, request: RemoteRequest, key: RemoteSentMessages.Key?, on id: UUID,
                              make: @escaping @Sendable () async -> Result<String, RemoteError>) async {
        if let key, let known = sentMessages.made(by: key, now: now()) {
            await refreshTasks(force: true)
            if published?.tasks.contains(where: { $0.id == known }) == true {
                return respondToResent(requestID, request: request, error: nil, taskID: known, on: id)
            }
        }
        if let key, let making = makingTasks[key] {
            switch await making.value {
            case let .success(taskID):
                await refreshTasks(force: true)
                respondToResent(requestID, request: request, error: nil, taskID: taskID, on: id)
            case let .failure(error):
                respondToResent(requestID, request: request, error: error, on: id)
            }
            return
        }
        let making = Task {
            let result = await make()
            if let key {
                makingTasks[key] = nil
                if case let .success(taskID) = result { sentMessages.record(key, made: taskID, now: now()) }
            }
            return result
        }
        if let key { makingTasks[key] = making }
        var made: String?
        await command(requestID, request: request, on: id) {
            switch await making.value {
            case let .success(taskID):
                made = taskID
                return nil
            case let .failure(error):
                return error
            }
        } answer: { response in
            response.taskId = made
        }
    }

    private func respondToResent(_ requestID: String, request: RemoteRequest, error: RemoteError?, taskID: String? = nil,
                                 on id: UUID) {
        var response = error.map { RemoteResponse.failure(requestID, $0) } ?? RemoteResponse(re: requestID)
        response.taskId = taskID
        respond(response, to: id)
        audit?.record(device: connections[id]?.deviceID, type: request.type, task: request.taskID,
                      result: error?.code.rawValue ?? "resent", reason: error?.reason?.rawValue, at: now())
    }

    func command(
        _ requestID: String, request: RemoteRequest, on id: UUID,
        perform: () async -> RemoteError?, answer: (inout RemoteResponse) -> Void = { _ in }
    ) async {
        let deviceID = connections[id]?.deviceID
        let error = await perform()
        var response = RemoteResponse(re: requestID)
        if error == nil { answer(&response) }
        if error == nil, response.taskId != nil { tasksDirty = true; await refreshTasks(force: true) }
        respond(error.map { .failure(requestID, $0) } ?? response, to: id)
        audit?.record(device: deviceID, type: request.type, task: request.taskID,
                      schedule: request.scheduleID ?? response.scheduleId, project: request.projectID,
                      setting: request.settingID ?? error?.setting, input: request.auditTarget,
                      result: error?.code.rawValue ?? "ok", reason: error?.reason?.rawValue, at: now())
        if case let .deleteScheduledTasks(ids, _, _) = request {
            for scheduleID in ids.dropFirst() {
                audit?.record(device: deviceID, type: request.type, task: nil, schedule: scheduleID,
                              result: error?.code.rawValue ?? "ok", at: now())
            }
        }
    }

    private func readFile(_ requestID: String, taskID: String, path: String, offset: Int, on id: UUID) async {
        let device = connections[id]?.deviceID
        let budgetKey = device ?? id.uuidString
        var budget = readBudgets[budgetKey] ?? RemoteRateBucket(
            capacity: Double(RemoteProtocol.readFileBudgetBytes),
            perSecond: Double(RemoteProtocol.readFileBudgetBytes) / RemoteProtocol.readFileBudgetWindow, now: now())
        let hasRoom = budget.hasTokens(now: now())
        readBudgets[budgetKey] = budget
        guard hasRoom else {
            respond(.failure(requestID, RemoteError(.rateLimited, "Files: at most 32 MiB per 10 s")), to: id)
            return
        }
        let scope: RemoteFileScope
        switch await bridge.fileScope(taskID: taskID) {
        case let .success(found):
            scope = found
        case let .failure(error):
            respond(.failure(requestID, error), to: id)
            return
        }
        let result = await RemoteFileReader.perform(in: scope) { RemoteFileReader.read(path, offset: offset, in: scope) }
        switch result {
        case let .success(part):
            let goesOn = connections[id]?.fileRead == FileRead(taskID: taskID, path: part.path, next: offset)
            readBudgets[budgetKey]?.spend(Double(part.data.count), now: now())
            var response = RemoteResponse(re: requestID)
            response.path = part.path
            response.name = part.name
            response.mediaType = part.mediaType
            response.size = part.size
            response.offset = part.offset
            response.data = part.data
            response.modifiedAt = part.modifiedAt
            respond(response, to: id)
            connections[id]?.fileRead = FileRead(taskID: taskID, path: part.path, next: offset + part.data.count)
            if !goesOn { auditRead(device: device, task: taskID, file: part.name, result: "ok") }
        case let .failure(error):
            respond(.failure(requestID, error), to: id)
            connections[id]?.fileRead = nil
            auditRead(device: device, task: taskID, file: RemoteFileReader.auditName(path), result: error.code.rawValue)
        }
    }

    private func auditRead(device: String?, task: String, file: String, result: String) {
        let time = now()
        auditedReads = auditedReads.filter { time.timeIntervalSince($0.value) < Self.readAuditWindow }
        let key = [device ?? "", task, file, result].joined(separator: "\u{0}")
        guard auditedReads[key] == nil else { return }
        auditedReads[key] = time
        audit?.record(device: device, type: "readFile", task: task, file: file, result: result, at: time)
    }

    private func respondSettings(_ requestID: String, taskID: String, _ result: Result<[RemoteSetting], RemoteError>,
                                 on id: UUID) {
        switch result {
        case let .success(settings):
            var response = RemoteResponse(re: requestID)
            response.taskId = taskID
            response.settings = settings
            respond(response, to: id)
            if connections[id]?.subscriptions[taskID] != nil { connections[id]?.followsSettings.insert(taskID) }
        case let .failure(error):
            respond(.failure(requestID, error), to: id)
        }
    }

    private func uploadedFiles(_ ids: [String], on id: UUID) -> Result<[RemoteFile], RemoteError> {
        uploadedFiles(ids, from: connections[id]?.deviceID)
    }

    private func uploadedFiles(_ ids: [String], from deviceID: String?) -> Result<[RemoteFile], RemoteError> {
        guard !ids.isEmpty else { return .success([]) }
        guard let deviceID else { return .failure(RemoteError(.unauthenticated)) }
        guard Set(ids.map { $0.uppercased() }).count == ids.count else {
            return .failure(RemoteError(.badRequest, "A file is named twice"))
        }
        return uploads.claim(ids, from: deviceID)
    }

    static func validateMessage(_ text: String, images: [RemoteImage] = [], hasFiles: Bool = false,
                                allowsCommand: Bool = false) -> RemoteError? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, images.isEmpty, !hasFiles { return RemoteError(.emptyMessage) }
        if trimmed.count > RemoteProtocol.maxMessageCharacters { return RemoteError(.tooLarge) }
        if !allowsCommand, isSlashCommand(trimmed) { return RemoteError(.unsupportedCommand, "Slash commands stay on the Mac") }
        return validateImages(images)
    }

    static func validateImages(_ images: [RemoteImage]) -> RemoteError? {
        if images.count > RemoteProtocol.maxImages || images.contains(where: { $0.data.count > RemoteProtocol.maxImageBytes }) {
            return RemoteError(.tooLarge, "At most \(RemoteProtocol.maxImages) images of 3 MiB each")
        }
        if images.contains(where: { $0.format == nil }) { return RemoteError(.badRequest, "Images are JPEG or PNG") }
        return nil
    }

    public static func isSlashCommand(_ text: String) -> Bool {
        guard let first = text.split(whereSeparator: \.isWhitespace).first, first.first == "/" else { return false }
        let name = first.dropFirst()
        guard let initial = name.first, initial.isLetter else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || "-_:.".contains($0) }
    }

    private func subscribe(_ requestID: String, taskID: String, detail: RemoteConversationDetail, have: [String: String]?,
                           on id: UUID) async {
        guard let connection = connections[id] else { return }
        guard connection.subscriptions[taskID] != nil
                || connection.subscriptions.count < configuration.maxSubscriptions else {
            respond(.failure(requestID, RemoteError(.tooManySubscriptions)), to: id)
            return
        }
        let (generation, conversation) = await fetch(taskID, detail: detail, reach: .init(limits: configuration.windowLimits))
        guard connections[id] != nil else { return }
        guard let conversation else {
            respond(.failure(requestID, RemoteError(.notFound, "No task \(taskID)")), to: id)
            return
        }
        var window = RemoteConversationWindow(limits: configuration.windowLimits)
        let page = window.open(conversation)
        connections[id]?.subscriptions[taskID] = Subscription(window: window, generation: generation, detail: detail)
        let lighter = RemoteItemMark.lighter(page.items, have: have)
        var response = RemoteResponse(re: requestID)
        response.taskId = taskID
        response.items = lighter?.items ?? page.items
        response.order = lighter?.order
        response.cursor = page.cursor
        response.hasOlder = page.hasOlder
        respond(response, to: id)
        await updateWatched()
        let bridge = self.bridge
        Task { await bridge.prepareConversation(of: taskID) }
    }

    private func loadOlder(_ requestID: String, taskID: String, cursor: String, on id: UUID) async {
        guard connections[id]?.subscriptions[taskID] != nil else {
            respond(.failure(requestID, RemoteError(.notSubscribed)), to: id)
            return
        }
        var askedProvider = false
        while true {
            let detail = connections[id]?.subscriptions[taskID]?.detail ?? .basic
            let start = connections[id]?.subscriptions[taskID]?.window.startTurnID
            let (generation, conversation) = await fetch(taskID, detail: detail, reach: .init(
                limits: configuration.windowLimits, olderThan: start))
            guard var subscription = connections[id]?.subscriptions[taskID] else {
                respond(.failure(requestID, RemoteError(.notSubscribed)), to: id)
                return
            }
            guard subscription.detail == detail else { continue }
            guard let conversation else {
                respond(.failure(requestID, RemoteError(.notFound)), to: id)
                return
            }
            if conversation.leavesOutOlder, subscription.window.startTurnID != start { continue }
            switch subscription.window.older(cursor, in: conversation) {
            case .invalidCursor:
                respond(.failure(requestID, RemoteError(.invalidCursor, "Subscribe again")), to: id)
                return
            case .needsProvider where !askedProvider:
                askedProvider = true
                let bridge = self.bridge
                await Self.waitAtMost(configuration.olderWait) { await bridge.loadEarlierConversation(of: taskID) }
                continue
            case .needsProvider:
                var response = RemoteResponse(re: requestID)
                response.taskId = taskID
                response.items = []
                response.cursor = cursor
                response.hasOlder = true
                respond(response, to: id)
                return
            case let .page(page):
                let update = subscription.window.update(conversation)
                subscription.generation = max(subscription.generation, generation)
                connections[id]?.subscriptions[taskID] = subscription
                var response = RemoteResponse(re: requestID)
                response.taskId = taskID
                response.items = page.items
                response.cursor = page.cursor
                response.hasOlder = page.hasOlder
                respond(response, to: id)
                send(update, of: taskID, to: id)
                return
            }
        }
    }

    private func fetch(_ taskID: String, detail: RemoteConversationDetail,
                       reach: RemoteConversationReach) async -> (Int, RemoteConversation?) {
        fetchGeneration += 1
        let generation = fetchGeneration
        return (generation, await bridge.conversation(of: taskID, detail: detail, reach: reach))
    }

    private func fetchForEveryWindow(_ taskID: String, detail: RemoteConversationDetail) async -> (Int, RemoteConversation?) {
        var reach = RemoteConversationReach(limits: configuration.windowLimits)
        while true {
            reach.starts.formUnion(windowStarts(of: taskID, detail: detail))
            let (generation, conversation) = await fetch(taskID, detail: detail, reach: reach)
            guard conversation?.leavesOutOlder == true,
                  !windowStarts(of: taskID, detail: detail).isSubset(of: reach.starts) else { return (generation, conversation) }
        }
    }

    private func windowStarts(of taskID: String, detail: RemoteConversationDetail) -> Set<String> {
        Set(connections.values.compactMap { connection in
            connection.subscriptions[taskID].flatMap { $0.detail == detail ? $0.window.startTurnID : nil }
        })
    }

    private func refreshConversation(_ taskID: String) async {
        let details = Set(connections.values.compactMap { $0.subscriptions[taskID]?.detail })
        guard !details.isEmpty else { return }
        conversationPaces[taskID, default: RemoteSendPace()].begin()
        defer { conversationPaces[taskID]?.end() }
        var ended = false
        for detail in [RemoteConversationDetail.basic, .full] where details.contains(detail) {
            let (generation, conversation) = await fetchForEveryWindow(taskID, detail: detail)
            for (id, connection) in connections {
                guard var subscription = connection.subscriptions[taskID], subscription.detail == detail,
                      subscription.generation < generation else { continue }
                guard let conversation else {
                    connections[id]?.subscriptions[taskID] = nil
                    connections[id]?.followsRail.remove(taskID)
                    connections[id]?.followsSettings.remove(taskID)
                    var event = RemoteEvent(.conversationEnded)
                    event.taskId = taskID
                    event.reason = "removed"
                    send(event, to: id)
                    continue
                }
                subscription.generation = generation
                let update = subscription.window.update(conversation)
                connections[id]?.subscriptions[taskID] = subscription
                send(update, of: taskID, to: id)
            }
            if conversation == nil { ended = true }
        }
        if ended { await updateWatched() }
    }

    private func send(_ update: RemoteConversationWindow.Update, of taskID: String, to id: UUID) {
        switch update {
        case .unchanged:
            break
        case let .changes(changes):
            for part in RemoteConversationWindow.parts(of: changes, maxBytes: Self.maxChangesBytes) {
                var event = RemoteEvent(.conversation)
                event.taskId = taskID
                event.changes = part
                send(event, to: id)
            }
        case let .reset(page):
            var event = RemoteEvent(.conversationReset)
            event.taskId = taskID
            event.items = page.items
            event.cursor = page.cursor
            event.hasOlder = page.hasOlder
            send(event, to: id)
        }
    }

    private func updateWatched() async {
        let tasks = Set(connections.values.flatMap(\.subscriptions.keys))
        await bridge.setWatchedRailTasks(Set(connections.values.flatMap(\.followsRail)))
        await bridge.setWatchesHostSettings(connections.values.contains(where: \.followsHostSettings))
        await bridge.setWatchingHostAccounts(connections.values.contains(where: \.followsHostAccounts))
        await bridge.setWatchingMailCalendar(connections.values.contains(where: \.followsMailCalendar))
        guard tasks != watched else { return }
        watched = tasks
        conversationPaces = conversationPaces.filter { tasks.contains($0.key) }
        await bridge.setWatchedTasks(tasks)
    }

    private func takeTogether(for burst: Duration, rest: () -> Duration) async {
        var wait = max(burst, rest())
        while wait > .zero, !Task.isCancelled {
            try? await Task.sleep(for: wait)
            wait = rest()
        }
    }

    private func bridgeChanged(_ change: RemoteBridgeChange) {
        switch change {
        case .tasks:
            tasksDirty = true
            guard tasksTimer == nil, connections.values.contains(where: \.receivesTaskEvents) || pushesAttention else { return }
            let interval = configuration.tasksInterval
            tasksTimer = Task {
                await self.takeTogether(for: interval / 4) { self.tasksPace.wait(interval) }
                self.tasksTimer = nil
                await self.refreshTasks(force: false)
            }
        case let .conversation(taskID):
            guard conversationTimers[taskID] == nil,
                  connections.values.contains(where: { $0.subscriptions[taskID] != nil }) else { return }
            let interval = configuration.conversationInterval
            conversationTimers[taskID] = Task {
                await self.takeTogether(for: interval / 10) { self.conversationPaces[taskID]?.wait(interval) ?? .zero }
                self.conversationTimers[taskID] = nil
                await self.refreshConversation(taskID)
            }
        case let .browserTabs(taskID):
            browserTabsChanged(taskID)
        case let .tabPainted(taskID, tabID):
            tabPainted(taskID: taskID, tabID: tabID)
        case let .tabCopied(taskID, tabID, text, permit):
            tabCopied(taskID: taskID, tabID: tabID, text: text, permit: permit)
        case .schedules:
            guard connections.values.contains(where: \.receivesScheduleEvents) else {
                publishedSchedules = nil
                return
            }
            guard schedulesTimer == nil else { return }
            let interval = configuration.tasksInterval
            schedulesTimer = Task {
                try? await Task.sleep(for: interval)
                self.schedulesTimer = nil
                await self.refreshSchedules()
            }
        case let .taskRail(taskID):
            var event = RemoteEvent(.taskRailChanged)
            event.taskId = taskID
            for (id, connection) in connections where connection.followsRail.contains(taskID) {
                send(event, to: id)
            }
        case let .taskSettings(taskID), let .composerState(taskID):
            var event = RemoteEvent(.taskSettingsChanged)
            if case .composerState = change { event.composerChanged = true }
            event.taskId = taskID
            for (id, connection) in connections where connection.followsSettings.contains(taskID) {
                send(event, to: id)
            }
        case .hostSettings:
            for (id, connection) in connections where connection.followsHostSettings {
                send(RemoteEvent(.hostSettingsChanged), to: id)
            }
        case .hostAccounts:
            let event = RemoteEvent(.hostAccountsChanged)
            for (id, connection) in connections where connection.followsHostAccounts {
                send(event, to: id)
            }
        case .mailFiles:
            for id in connections.keys where connections[id]?.mailFile != nil { connections[id]?.mailFile = nil }
        case .mailCalendar:
            let event = RemoteEvent(.mailCalendarChanged)
            for (id, connection) in connections where connection.followsMailCalendar {
                send(event, to: id)
            }
        }
    }

    private func readSchedules() async -> (number: Int, result: Result<[RemoteSchedule], RemoteError>) {
        scheduleReads += 1
        let number = scheduleReads
        let result = await bridge.scheduledTasks().map { Array($0.prefix(RemoteProtocol.maxSchedules)) }
        return (number, result)
    }

    private func refreshSchedules() async {
        let read = await readSchedules()
        guard case let .success(schedules) = read.result, read.number > publishedScheduleRead else { return }
        let sessionSchedules = await bridge.sessionSchedules()
        let changed = schedules != publishedSchedules || sessionSchedules != publishedSessionSchedules
        publishedSessionSchedules = sessionSchedules
        publishedSchedules = schedules
        publishedScheduleRead = read.number
        guard changed else { return }
        for (id, connection) in connections where connection.receivesScheduleEvents {
            send(RemoteEvent(.schedulesChanged), to: id)
        }
    }

    private func refreshTasks(force: Bool) async {
        while true {
            if let running = tasksRefresh {
                await running.value
                continue
            }
            guard force || tasksDirty || published == nil else { return }
            tasksDirty = false
            let refresh = Task { await self.readTasks() }
            tasksRefresh = refresh
            await refresh.value
            return
        }
    }

    private func readTasks() async {
        tasksPace.begin()
        defer {
            tasksPace.end()
            tasksRefresh = nil
        }
        let snapshot = await bridge.snapshot()
        let previous = published
        published = snapshot
        guard let previous else { return }
        var changes = Self.taskChanges(from: previous, to: snapshot)
        let toldAgain = Self.finishesToldAgain(in: changes.attention, told: &finishesTold, tasks: snapshot.tasks)
            .union(Self.requestsToldAgain(in: changes.attention, told: &requestsTold))
        for index in changes.attention.indices {
            let event = changes.attention[index]
            if let taskID = event.taskId, toldAgain.contains(taskID) {
                changes.attention[index].announces = false
                continue
            }
            guard event.state == .unread, event.previousState == .active || event.previousState == .waiting,
                  let taskID = event.taskId, !(await bridge.announcesFinish(of: taskID)) else { continue }
            changes.attention[index].announces = false
        }
        let plan = noteAlerts(changes.attention)
        for (id, connection) in connections where connection.receivesTaskEvents {
            if let event = changes.tasks { send(event, to: id) }
            for event in changes.attention { send(Self.marked(event, plan: plan, for: id, connection), to: id) }
        }
        if pushesAttention || hasConnectedPhone { push(changes.attention, plan: plan) }
        for taskID in changes.tasks?.removedTaskIds ?? [] {
            rungRequests.forget(taskID)
            await refreshConversation(taskID)
        }
    }

    static func finishesToldAgain(in events: [RemoteEvent], told: inout [String: Int64], tasks: [RemoteTask]) -> Set<String> {
        guard !events.isEmpty else { return [] }
        var again = Set<String>()
        for event in events {
            guard let taskID = event.taskId else { continue }
            let turn = tasks.first { $0.id == taskID }?.latestTurnStartedAt ?? 0
            switch (event.previousState, event.state) {
            case (.unread?, .waiting?): told[taskID] = turn
            case (.waiting?, .waiting?): break
            case (.waiting?, .unread?):
                if told.removeValue(forKey: taskID) == turn { again.insert(taskID) }
            default: told[taskID] = nil
            }
        }
        return again
    }

    static func requestsToldAgain(in events: [RemoteEvent], told: inout [String: Set<String>]) -> Set<String> {
        var again = Set<String>()
        for event in events {
            guard let taskID = event.taskId else { continue }
            guard event.state == .waiting else {
                told[taskID] = nil
                continue
            }
            guard let request = event.requestId else { continue }
            if !told[taskID, default: []].insert(request).inserted { again.insert(taskID) }
        }
        return again
    }

    static func taskChanges(from old: RemoteSnapshot, to new: RemoteSnapshot) -> (tasks: RemoteEvent?, attention: [RemoteEvent]) {
        let oldTasks = Dictionary(old.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let newIDs = Set(new.tasks.map(\.id))
        let changed = new.tasks.filter { oldTasks[$0.id] != $0 }
        let removed = old.tasks.map(\.id).filter { !newIDs.contains($0) }
        let projectsChanged = old.projects != new.projects
        let newTask = new.newTask == old.newTask ? nil : new.newTask
        let followUp = new.followUp == old.followUp ? nil : new.followUp
        var tasksEvent: RemoteEvent?
        if !changed.isEmpty || !removed.isEmpty || projectsChanged || newTask != nil || followUp != nil {
            var event = RemoteEvent(.tasksChanged)
            event.tasks = changed
            event.removedTaskIds = removed
            if projectsChanged { event.projects = new.projects }
            event.newTask = newTask
            event.followUp = followUp
            tasksEvent = event
        }
        let projectNames = Dictionary(new.projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        var attention: [RemoteEvent] = []
        for task in new.tasks {
            guard let before = oldTasks[task.id] else { continue }
            let request = new.newestRequestIDs[task.id]
            let newRequest = task.attention == .waiting && request != nil && request != old.newestRequestIDs[task.id]
            guard before.attention != task.attention || newRequest else { continue }
            var event = RemoteEvent(.attention)
            event.taskId = task.id
            event.title = task.title
            event.projectName = task.projectId.flatMap { projectNames[$0] }
            event.harnessName = task.harnessName
            event.state = task.attention
            event.previousState = before.attention
            event.indicator = task.indicator
            event.pendingRequest = task.pendingRequest
            event.requestId = task.attention == .waiting ? request : nil
            event.summary = task.attention == .waiting ? new.requestSummaries[task.id] : nil
            event.pendingKind = task.attention == .waiting ? task.pendingKind : nil
            event.codeField = task.attention == .waiting ? task.codeField : nil
            attention.append(event)
        }
        return (tasksEvent, attention)
    }

    func respond(_ response: RemoteResponse, to id: UUID) {
        var text = RemoteJSON.string(response)
        if text.utf8.count > RemoteProtocol.maxServerMessageBytes {
            RemoteLog.notice("Remote: answered a request with tooLarge, its response took \(text.utf8.count) bytes")
            text = RemoteJSON.string(RemoteResponse.failure(response.re, RemoteError(.tooLarge)))
        }
        connections[id]?.channel.send(text)
    }

    func send(_ event: RemoteEvent, to id: UUID) {
        guard let connection = connections[id] else { return }
        connections[id]?.seq += 1
        var event = event
        event.seq = connection.seq + 1
        connection.channel.send(RemotePictureMessage.text(event) ?? RemoteJSON.string(event))
    }

    private func close(_ id: UUID, _ code: RemoteCloseCode) {
        guard let connection = connections.removeValue(forKey: id) else { return }
        RemoteLog.notice("Remote: closing \(Self.describe(connection)) with code \(code.rawValue) after \(lifetime(of: connection))")
        connection.channel.close(code)
        wrapUp(connection, id)
    }

    static func describe(_ connection: Connection) -> String {
        "device \(RemoteLog.device(connection.deviceID)) over \(connection.path?.rawValue ?? "an unknown path")"
    }

    private func lifetime(of connection: Connection) -> String {
        let time = steady()
        return "\(RemoteLog.seconds(time.timeIntervalSince(connection.openedAt))), "
            + "\(RemoteLog.seconds(time.timeIntervalSince(connection.lastReceivedAt))) after the phone's last message"
    }

    private var establishedCount: Int {
        connections.values.count(where: \.isEstablished)
    }

    private func makeRoomForWaiting() {
        let waiting = connections.filter { id, connection in
            !connection.isEstablished && !(link?.connection == id && link?.request != nil)
        }
        guard waiting.count >= configuration.maxWaitingConnections,
              let oldest = waiting.min(by: { $0.value.openedAt < $1.value.openedAt }) else { return }
        close(oldest.key, .unavailable)
    }

    private var livePairing: RemotePairingTicket? {
        guard let pairing, pairing.expiresAt > now() else { return nil }
        return pairing
    }

    private func publishStatus() {
        let current = status
        guard current != lastStatus else { return }
        lastStatus = current
        statusHandler?(current)
    }

    func ensureSweeper() {
        guard sweeper == nil else { return }
        let interval = configuration.sweepInterval
        sweeper = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                self.sweep()
            }
        }
    }

    func sweep() {
        let time = steady()
        for (id, connection) in connections {
            let age = time.timeIntervalSince(connection.openedAt)
            if connection.deviceID == nil {
                if link?.connection == id, link?.request != nil { continue }
                if age > configuration.authTimeout { close(id, .idle) }
            } else if !connection.isProven, age > configuration.proofTimeout {
                close(id, .idle)
            } else if time.timeIntervalSince(connection.lastReceivedAt) > configuration.idleTimeout {
                close(id, .idle)
            }
        }
        if pairing != nil, livePairing == nil { pairing = nil }
        if let spent = spentPairing, spent.expiresAt <= now() { spentPairing = nil }
        uploads.sweep(now: time)
        if let link, !link.isAllowed, let request = link.request, request.expiresAt <= now() {
            resolveLink(request.id, approve: false, code: .idle)
        }
        if !heldPushes.isEmpty || !alertedTasks.isEmpty { Task { await self.reviewAlerts() } }
        publishStatus()
    }

    var pushesAttention: Bool { pushSender != nil && hasPushDevices }

    private func reloadPushDevices() async {
        let had = pushesAttention
        let stored = await devices.all()
        hasPushDevices = stored.contains { $0.push != nil }
        if !hasPushDevices { rungRequests = RemoteRungRequests() }
        if pushesAttention, !had, published == nil { await refreshTasks(force: false) }
    }

    static func pushes(_ event: RemoteEvent) -> (push: Bool, urgent: Bool) {
        switch (event.previousState, event.state) {
        case (_, .waiting?) where event.announces == false: (true, false)
        case (_, .waiting?): (true, true)
        case (.active?, .unread?) where event.announces == false: (false, false)
        case (.waiting?, .unread?) where event.announces == false: (true, false)
        case (.active?, .unread?), (.waiting?, .unread?): (true, true)
        case (.waiting?, _): (true, false)
        case (.unread?, .active?), (.unread?, .idle?): (true, false)
        default: (false, false)
        }
    }

    private func push(_ events: [RemoteEvent], plan: RemoteAlertPlan?) {
        let worth = events.compactMap { event -> (RemoteEvent, Bool, Bool)? in
            let hadLive = event.taskId.map { rungRequests.hasLiveNotice($0) } ?? false
            guard let event = rungRequests.worthPushing(event) else {
                heldPushes.removeAll { $0.payload.taskId == event.taskId }
                return nil
            }
            let decision = Self.pushes(event)
            return decision.push ? (event, decision.urgent, hadLive) : nil
        }
        guard !worth.isEmpty else { return }
        for (event, urgent, hadLive) in worth {
            var payload = event
            payload.seq = nil
            payload.macName = configuration.server.name
            payload.sentAt = RemoteJSON.milliseconds(now())
            if let title = payload.title { payload.title = String(title.prefix(200)) }
            let collapse = RemotePushSeal.collapseKey(taskID: event.taskId ?? "")
            let held = heldPushes.first { $0.collapse == collapse }
            heldPushes.removeAll { $0.collapse == collapse }
            if held?.urgent == true, !urgent, !hadLive { continue }
            if !urgent, hadLive {
                if pushesAttention {
                    rungRequests.pushed(payload)
                    deliver(HeldPush(payload: payload, urgent: false, collapse: collapse))
                }
                continue
            }
            if !(plan ?? alertPlan()).phones {
                if pushesAttention || (urgent && hasConnectedPhone) {
                    heldPushes.append(HeldPush(payload: payload, urgent: urgent, collapse: collapse))
                    ensureSweeper()
                }
                continue
            }
            guard pushesAttention else { continue }
            rungRequests.pushed(payload)
            deliver(HeldPush(payload: payload, urgent: urgent, collapse: collapse))
        }
    }

    struct HeldPush {
        var payload: RemoteEvent
        var urgent: Bool
        var collapse: String
    }

    func releaseHeldPushes() {
        guard !heldPushes.isEmpty, alertPlan().phones else { return }
        let held = heldPushes
        heldPushes = []
        for push in held where push.urgent {
            var live = push.payload
            live.alert = true
            for (id, connection) in connections where connection.isEstablished && connection.isPhone && connection.receivesTaskEvents {
                if !connection.reportsPresence || connection.isPresent {
                    send(live, to: id)
                }
            }
        }
        guard pushesAttention else { return }
        for push in held { rungRequests.pushed(push.payload) }
        for push in held { deliver(push) }
    }

    private func pushLinkRequest(_ request: RemoteLinkRequest) {
        guard pushesAttention else { return }
        var payload = RemoteEvent(.linkRequest)
        payload.requestId = request.id
        payload.name = request.name
        payload.platform = request.platform
        payload.code = request.code
        payload.expiresAt = RemoteJSON.milliseconds(request.expiresAt)
        payload.macName = configuration.server.name
        payload.sentAt = RemoteJSON.milliseconds(now())
        deliver(HeldPush(payload: payload, urgent: true, collapse: "link"))
    }

    func deliver(_ push: HeldPush) {
        guard pushSender != nil else { return }
        if push.payload.event == .attention, push.payload.state != .waiting {
            waitingPushes.removeAll { $0.collapse == push.collapse }
        }
        if waitingPushes.count >= Self.maxWaitingPushes { waitingPushes.removeFirst() }
        waitingPushes.append(push)
        guard !isDelivering else { return }
        isDelivering = true
        Task { await self.deliverWaitingPushes() }
    }

    static let maxWaitingPushes = 64

    private func deliverWaitingPushes() async {
        while !waitingPushes.isEmpty {
            await send(waitingPushes.removeFirst())
        }
        isDelivering = false
    }

    private func send(_ push: HeldPush) async {
        guard let pushSender else { return }
        let connected = Set(connections.values.filter(\.isEstablished).compactMap(\.deviceID))
        let plaintext = Data(RemoteJSON.string(push.payload).utf8)
        for device in await devices.all() where !connected.contains(device.id) {
            guard let registration = device.push, let key = RemoteEncoding.data(base64url: registration.key),
                  let sealed = try? RemotePushSeal.seal(plaintext, key: key) else { continue }
            let request = RemotePushRequest(provider: registration.provider, token: registration.token,
                                            keyID: RemotePushSeal.keyID(key), sealed: sealed, urgent: push.urgent,
                                            collapse: push.collapse)
            if await pushSender(request) == .unregistered {
                await devices.dropPushToken(registration.token)
                await reloadPushDevices()
            }
        }
    }

    public static func waitAtMost(_ seconds: TimeInterval, _ operation: @escaping @Sendable () async -> Void) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let once = RemoteOnce(continuation)
            Task {
                await operation()
                once.resume()
            }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                once.resume()
            }
        }
    }
}

final class RemoteOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?

    init(_ continuation: CheckedContinuation<Void, Never>) {
        self.continuation = continuation
    }

    func resume() {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume()
    }
}
