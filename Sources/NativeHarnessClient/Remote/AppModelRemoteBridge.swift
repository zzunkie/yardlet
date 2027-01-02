import Foundation
import Observation
import YardletRemote

@MainActor
final class AppModelRemoteBridge: RemoteBridge {
    private struct ConversationKey: Hashable {
        let id: UUID
        let detail: RemoteConversationDetail
    }

    private(set) weak var model: AppModel?
    private(set) var changeHandler: (@Sendable (RemoteBridgeChange) -> Void)?
    private var cachedSnapshot: RemoteSnapshot?
    private struct MadeConversation {
        let conversation: RemoteConversation
        let asked: Set<String>
    }

    private var cachedConversations: [ConversationKey: MadeConversation] = [:]
    private var picturesAhead: [UUID: Set<String>] = [:]
    private var projectionCaches: [UUID: ConversationProjectionCache] = [:]
    private var turnMemos: [ConversationKey: [String: (turn: ConversationTurn, remote: RemoteTurn)]] = [:]
    private let previews: RemoteImagePreviews?
    let subtaskPreviewMaker: RemoteImagePreviews.Make?
    private(set) var projectedTurnCount = 0
    private(set) var watched: Set<UUID> = []
    private var cachedSchedules: [RemoteSchedule]?
    private var maskedSchedules: [UUID: MaskedSchedule] = [:]
    private(set) var scheduleMaskings = 0
    private let homeCommands = RemoteHomeCommands()
    private var cachedOutputs: [UUID: [SessionRailContent.Output]] = [:]
    private(set) var namedFileIndexes: [UUID: RemoteNamedFileIndex] = [:]
    private var watchesSchedules = false
    var watchedRails: Set<UUID> = []
    struct RailState {
        var timer: Task<Void, Never>?
        var debounce: Task<Void, Never>?
        var reread: Task<Void, Never>?
        var cache: (key: String, git: SessionRailGitInfo, sources: TaskInstructionSources)?
        var agentCalls: SessionRailAgents.Calls = .init()
        var lastFacts: RemoteRailFacts?
        var watching = false
        var hasTerminals = false
        var cacheGeneration: UInt64 = 0
        var terminalCache: (at: Date, stateKey: String, terminals: [CodexBackgroundTerminal])?
        var subagentCache: (at: Date, stateKey: String, subagents: [AntigravityConversationStore.Subagent])?
    }
    var railStates: [UUID: RailState] = [:]
    var railBurstPause: @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(500)) }
    var remoteFilePreviews: [String: FileRewindPreview] = [:]
    var answeredSettings: [UUID: [RemoteSetting]] = [:]
    var watchesSettings: Set<UUID> = []
    var watchesComposer: Set<UUID> = []
    var answeredComposer: [UUID: RemoteComposerState] = [:]
    var watchesHostSettings = false
    var trackingHostSettings = false
    var hostSettingsObservers: [any NSObjectProtocol] = []
    private let snapshotPreferences: RemoteSnapshotPreferences
    var answeredHostSettings: RemoteHostSettings?
    var builtHostUsageRows: (inputs: TokenUsageRowsInputs, rows: HostUsageRows)?
    var hostUsageRowBuilds = 0
    var watchesHostAccounts = false
    var isObservingHostAccounts = false
    var answeredHostAccounts: RemoteAccountsState?
    var hostAccountsDefaultsObserver: NSObjectProtocol?
    let connectorSetups = RemoteConnectorSetupCoordinator()
    var watchesMailCalendar = false
    var isObservingMailCalendar = false
    var answeredMailCalendar: MailCalendarSignature?
    var runtimeVersionNotes: [URL: (note: String, verified: Bool)] = [:]
    var hostAccountsRefreshedAt: [HarnessKind: Date] = [:]
    var resetOffers: [UUID: RemoteResetOffer] = [:]
    let terminals = RemoteTerminalBridge()
    let browser: RemoteTabBridge

    init(model: AppModel, makePreview: RemoteImagePreviews.Make? = nil,
         browser: RemoteTabBridge.Environment = .init(client: { nil })) {
        self.model = model
        snapshotPreferences = RemoteSnapshotPreferences(defaults: model.preferences)
        previews = makePreview.map(RemoteImagePreviews.init(make:))
        subtaskPreviewMaker = makePreview
        self.browser = RemoteTabBridge(model: model, environment: browser)
        previews?.onReady = { [weak self] askers in self?.previewsReady(askers) }
        self.browser.fileScope = { [weak self] taskID in try? await self?.fileScope(taskID: taskID).get() }
        snapshotPreferences.onChange = { [weak self] in self?.tasksChanged() }
    }

    func setChangeHandler(_ handler: @escaping @Sendable (RemoteBridgeChange) -> Void) {
        changeHandler = handler
        browser.changeHandler = handler
        model?.mailbox.fileReadsEnded = { handler(.mailFiles) }
    }

    func snapshot() -> RemoteSnapshot {
        guard let model else { return .empty }
        var snapshot = cachedSnapshot ?? withObservationTracking {
            Self.snapshot(of: model, antigravitySteers: snapshotPreferences.antigravitySteers)
        } onChange: { [weak self] in
            Task { @MainActor in self?.tasksChanged() }
        }
        cachedSnapshot = snapshot
        if snapshot.newTask == nil { snapshot.newTask = Self.newTask(in: model) }
        snapshot.followUp = model.followUpMode == .steer ? .steer : .queue
        snapshot.taskRail = true
        snapshot.reviewReading = RemoteFileReader.isSupported
        snapshot.reviewWriting = RemoteFileReader.isSupported
        snapshot.bankedResets = true
        snapshot.browserTabs = browser.isAvailable
        snapshot.terminals = RemoteTerminalBridge.isAvailable
        snapshot.terminalReattach = RemoteTerminalBridge.isAvailable
        snapshot.tabControls = browser.isAvailable
        snapshot.tabPermissions = browser.isAvailable
        snapshot.tabCopy = browser.isAvailable
        snapshot.tabLists = browser.isAvailable
        snapshot.hostSettings = true
        snapshot.hostAccounts = true
        snapshot.hostCalendar = true
        snapshot.hostMail = LiveMailSockets.isSupported
        snapshot.mailCalendarV2 = true
        snapshot.harnessSwitch = NewDesign.isOn
        return snapshot
    }

    private static func snapshot(of model: AppModel, antigravitySteers: Bool) -> RemoteSnapshot {
        let sessions = model.store.listedSessions
        let sidebar = model.sidebarLists
        var snapshot = RemoteTaskProjection.snapshot(
            groups: model.projects.visibleGroups(sessions: sessions),
            chats: model.projects.chats(sessions: sessions),
            pinnedIDs: sidebar.pinnedSessionIDs,
            nestingParents: sidebar.nestingParents,
            details: model.taskAttentionDetails,
            shellBusy: model.shellBusySessionIDs,
            newestRequestID: { model.newestPendingApproval(in: $0)?.id },
            requestSummary: { requestSummary(of: $0, in: model) }
        )
        snapshot.newTask = newTask(in: model)
        snapshot.scheduledTasks = true
        snapshot.scheduleEditing = true
        snapshot.scheduleTimeZone = model.scheduledTasks.calendar().timeZone.identifier
        snapshot.taskFiles = true
        snapshot.workspaceFileWrites = true
        Self.decorateProjectActions(&snapshot, model: model)
        snapshot.taskControls = true
        snapshot.conversationBodies = true
        snapshot.nextSteps = true
        snapshot.composerExtensions = true
        snapshot.suggestionOptions = true
        snapshot.fullConversation = true
        snapshot.fileRewind = true
        snapshot.taskNotices = true
        snapshot.subtasks = true
        snapshot.hostSettings = true
        snapshot.hostAccounts = true
        let listed = Dictionary(model.sidebarSessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for index in snapshot.tasks.indices {
            guard let id = UUID(uuidString: snapshot.tasks[index].id), let session = listed[id] else { continue }
            snapshot.tasks[index].answerLine = model.answerLineBySessionID[id]
            snapshot.tasks[index].latestTurnStartedAt = model.latestTurnBySessionID[id]?.startedAt.map(RemoteJSON.milliseconds)
            snapshot.tasks[index].completed = TaskAttentionProjection.endedWithResult(session, detail: model.taskAttentionDetails[id])
            snapshot.tasks[index].notices = Self.taskNotices(session, model: model)
            Self.decorateTaskActions(&snapshot.tasks[index], session: session, model: model)
            if acceptsImages(session, in: model) { snapshot.tasks[index].acceptsImages = true }
            if inputPolicy(session, in: model).showsMentionControl { snapshot.tasks[index].acceptsFiles = true }
            if FollowUpPolicy(harness: session.harness, antigravitySteers: antigravitySteers)?.steers == true { snapshot.tasks[index].steers = true }
            let waitsOnARequest = snapshot.tasks[index].pendingRequest != nil
            if !waitsOnARequest, let wait = model.browserHandoffWaits[id]?.last {
                let summary = RemoteSummary.line([model.browserHandoffSite(wait, in: id), wait.reason])
                snapshot.tasks[index].attention = .waiting
                snapshot.tasks[index].pendingRequest = .input
                snapshot.tasks[index].indicator = .needsInput
                snapshot.tasks[index].pendingKind = "browserHandoff"
                snapshot.tasks[index].codeField = wait.code?.remoteField
                snapshot.tasks[index].pendingSummary = summary
                snapshot.newestRequestIDs[snapshot.tasks[index].id] = wait.notice
                snapshot.requestSummaries[snapshot.tasks[index].id] = summary
            } else if !waitsOnARequest, let wait = model.browserWaits[id], wait.wait.kind != .handoff {
                let summary = RemoteSummary.line([BrowserPersonWaitText.describe(wait.wait, site: wait.site)])
                snapshot.tasks[index].pendingSummary = summary
                snapshot.newestRequestIDs[snapshot.tasks[index].id] = AppModel.notice(wait)
                snapshot.requestSummaries[snapshot.tasks[index].id] = summary
            }
        }
        return snapshot
    }

    func announcesFinish(of taskID: String) -> Bool {
        guard let model, let id = UUID(uuidString: taskID),
              let session = model.store.sessions.first(where: { $0.id == id }) else { return true }
        switch session.status {
        case .failed: return true
        case .completed: return model.announcesCompletion(of: session)
        case .ready:
            return session.completionState == .completed && !model.continuations.stoppedByPerson.contains(id)
                && model.announcesCompletion(of: session)
        case .running, .waitingForApproval: return false
        }
    }

    static func acceptsImages(_ session: SessionRecord, in model: AppModel) -> Bool {
        inputPolicy(session, in: model).carriesImages
    }

    static func inputPolicy(_ session: SessionRecord, in model: AppModel) -> HarnessComposerInputPolicy {
        let capabilities = model.providerCapabilitiesBySessionID[session.id]
        return HarnessComposerInputPolicy(harness: session.harness,
                                          negotiatedImageInput: capabilities?.acceptsImageInput,
                                          negotiatedAudioInput: capabilities?.acceptsAudioInput)
    }

    static func inputs(for files: [RemoteFile], policy: HarnessComposerInputPolicy) -> [CodexUserInput]? {
        guard !files.isEmpty else { return [] }
        let intake = ComposerAttachmentIntake.inputs(forFiles: files.map(\.url), policy: policy, isDirectory: { _ in false })
        return intake.notice == nil && intake.inputs.count == files.count ? intake.inputs : nil
    }

    private static func newTask(in model: AppModel) -> RemoteNewTask? {
        newTaskHarness(in: model).map { RemoteNewTask(harness: $0.rawValue, harnessName: $0.displayName) }
    }

    static func newTaskHarness(in model: AppModel) -> HarnessKind? {
        if let harness = model.composerDrafts.home.harness, model.runtimeSelections.knownURL(for: harness) != nil,
           HarnessCatalog.descriptor(for: harness)?.isPrimaryCodingHarness != false {
            return harness
        }
        return model.runtimeSelections.newTaskDescriptors.first?.id
    }

    static func requestSummary(of session: SessionRecord, in model: AppModel,
                               requestID: String? = nil) -> (summary: String?, kind: String)? {
        switch pendingRequest(requestID, of: session, in: model) {
        case let .held(request)?:
            (RemoteTaskProjection.requestSummary(request), RemoteTaskProjection.requestKind(request))
        case let .permission(request)?:
            (RemoteTaskProjection.requestSummary(request), RemoteTaskProjection.requestKind(request))
        case nil:
            nil
        }
    }

    static func requestLine(of session: SessionRecord, in model: AppModel) -> NewTaskHomeRequestLine? {
        switch pendingRequest(nil, of: session, in: model) {
        case let .held(request)?: requestLine(request)
        case let .permission(request)?: requestLine(request)
        case nil: nil
        }
    }

    static func requestLine(_ request: ConversationRequest) -> NewTaskHomeRequestLine? {
        switch request.form {
        case nil: approvalLine(command: request.command, reason: request.detail, other: request.detail ?? request.title)
        case .planReview: RemoteTaskProjection.requestSummary(request).map { .init(text: $0, kind: .approval) }
        case .choices, .freeText, .mcpForm: RemoteTaskProjection.requestSummary(request).map { .init(text: $0, kind: .question) }
        }
    }

    static func requestLine(_ request: PermissionRequest) -> NewTaskHomeRequestLine? {
        switch request.structured {
        case nil: approvalLine(command: request.command, reason: request.detail, other: request.detail ?? request.title)
        case .plan?: RemoteTaskProjection.requestSummary(request).map { .init(text: $0, kind: .approval) }
        case .questions?, .mcpForm?: RemoteTaskProjection.requestSummary(request).map { .init(text: $0, kind: .question) }
        }
    }

    private static func approvalLine(command: String?, reason: String?, other: String?) -> NewTaskHomeRequestLine? {
        if let text = RemoteSummary.line([command], limit: requestLineLimit) {
            return .init(text: text, kind: .command, reason: RemoteSummary.line([reason], limit: requestLineLimit))
        }
        return RemoteSummary.line([other], limit: requestLineLimit).map { .init(text: $0, kind: .approval) }
    }

    private static let requestLineLimit = 400

    private enum PendingRequest {
        case held(ConversationRequest)
        case permission(PermissionRequest)
    }

    private static func pendingRequest(_ requestID: String?, of session: SessionRecord, in model: AppModel) -> PendingRequest? {
        guard let requestID = requestID ?? model.newestPendingApproval(in: session)?.id else { return nil }
        if let request = model.heldRequests(in: session.id).first(where: { $0.id == requestID }) {
            return .held(request)
        }
        if let state = model.codexPresentationBySessionID[session.id]?.serverRequestsByID[requestID] {
            return .held(CodexRequestResponseProjection.request(state))
        }
        for entry in (model.transcriptBySessionID[session.id] ?? []).reversed() {
            if case let .permission(request, .pending) = entry.content, request.id == requestID {
                return .permission(request)
            }
        }
        return nil
    }

    func conversation(of taskID: String) -> RemoteConversation? {
        conversation(of: taskID, detail: .basic)
    }

    func conversation(of taskID: String, detail: RemoteConversationDetail) -> RemoteConversation? {
        conversation(of: taskID, detail: detail, within: nil)
    }

    func conversation(of taskID: String, detail: RemoteConversationDetail, reach: RemoteConversationReach) -> RemoteConversation? {
        conversation(of: taskID, detail: detail, within: reach)
    }

    private func conversation(of taskID: String, detail: RemoteConversationDetail,
                              within reach: RemoteConversationReach?) -> RemoteConversation? {
        guard let model, let id = UUID(uuidString: taskID) else { return nil }
        let key = ConversationKey(id: id, detail: detail)
        if let cached = cachedConversations[key],
           reach?.isHeld(by: cached.conversation, gone: cached.asked) ?? !cached.conversation.leavesOutOlder {
            return cached.conversation
        }
        let conversation = withObservationTracking {
            listedSession(id).map { session in
                let made = conversation(of: session, detail: detail, reach: reach, in: model)
                guard let reach, !reach.isHeld(by: made, gone: reach.turnIDs) else { return made }
                return conversation(of: session, detail: detail, reach: nil, in: model)
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.conversationChanged(id) }
        }
        if let conversation {
            cachedConversations[key] = MadeConversation(conversation: conversation, asked: reach?.turnIDs ?? [])
        }
        return conversation
    }

    private func conversation(of session: SessionRecord, detail: RemoteConversationDetail, reach: RemoteConversationReach?,
                              in model: AppModel) -> RemoteConversation {
        if projectionCaches[session.id] == nil { projectionCaches[session.id] = ConversationProjectionCache() }
        var presentation = presentation(of: session, in: model)
        if Self.codexState(of: session, in: model) == nil, model.hasEarlierClaudeHistory(session) {
            presentation.earlier = .providerFile
        }
        presentation.showProviderRetry(model.providerRetryBySessionID[session.id])
        presentation.appendHeldRequests(model.heldRequests(in: session.id))
        let key = ConversationKey(id: session.id, detail: detail)
        var memos = turnMemos[key] ?? [:]
        let project = { [self] (turn: ConversationTurn) -> RemoteTurn in
            if let memo = memos[turn.id], memo.turn == turn { return memo.remote }
            let remote = RemoteConversationProjection.turn(
                turn, harness: presentation.harness, workspaceURL: session.workspaceURL,
                full: detail == .full ? full(turn, of: session, in: model) : nil,
                childTasks: childTasks(of: turn, in: session, model: model))
            projectedTurnCount += 1
            memos[turn.id] = (turn, remote)
            return remote
        }
        let conversation = if let reach {
            RemoteConversationProjection.conversation(presentation, reach: reach, project: project)
        } else {
            RemoteConversationProjection.conversation(presentation, workspaceURL: session.workspaceURL, project: project)
        }
        if memos.count > presentation.turns.count {
            let ids = Set(presentation.turns.map(\.id))
            memos = memos.filter { ids.contains($0.key) }
        }
        turnMemos[key] = memos
        if detail == .full, let reach, conversation.leavesOutOlder {
            askForPicturesAhead(presentation.turns.dropLast(conversation.turns.count).suffix(reach.limits.maxTurns),
                                of: session, in: model)
        }
        var result = RemoteConversationProjection.queued(model.followUps.queue(for: session.id),
                                                         policy: FollowUpPolicy(harness: session.harness), into: conversation)
        for wait in model.browserHandoffWaits[session.id] ?? [] {
            result = RemoteConversationProjection.handoff(wait, site: model.browserHandoffSite(wait, in: session.id), into: result)
        }
        result = withTurnOptions(withLimitActions(withSuggestionStates(result, of: session, in: model), presentation: presentation,
                                                  of: session, in: model),
                                 presentation: presentation, of: session, in: model)
        return withSwitchMarks(result, presentation: presentation, of: session, in: model)
    }

    private func withLimitActions(_ conversation: RemoteConversation, presentation: ConversationPresentation,
                                  of session: SessionRecord, in model: AppModel) -> RemoteConversation {
        guard let card = Self.latestLimit(presentation, of: session, in: model),
              let turn = conversation.turns.firstIndex(where: { $0.id == card.turnID }),
              let index = conversation.turns[turn].items.lastIndex(where: { $0.errorKind == "usageLimit" }) else {
            return conversation
        }
        var options: [String] = []
        if !model.usageLimitAccounts(for: session).isEmpty { options.append("continueWithAccount") }
        if card.resetsAt != nil, HarnessPresentationPolicy(harness: session.harness).continuesAfterUsageReset {
            options.append("autoContinue")
        }
        if !HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline { options.append("resumeAfterReset") }
        guard !options.isEmpty else { return conversation }
        var conversation = conversation
        conversation.turns[turn].items[index].options = options
        if model.usageLimitAutoContinue[session.id]?.waits(for: card.resetsAt) == true {
            conversation.turns[turn].items[index].autoContinue = true
        }
        return conversation
    }

    private static func latestLimit(_ presentation: ConversationPresentation, of session: SessionRecord,
                                    in model: AppModel) -> (turnID: String, entryID: UUID, resetsAt: Date?)? {
        guard session.status != .running, session.status != .waitingForApproval,
              !model.isHeld(session, by: TaskBlocker.holdingOffActions) else { return nil }
        if HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline,
           let limit = lastTurnLimit(presentation, of: session, in: model) {
            return (limit.turnID, limit.entryID, nil)
        }
        guard session.harness == .claudeCode, let card = claudeLimitCard(of: session, in: model),
              case let .usageLimit(limit) = card.content,
              let turn = presentation.turns.last(where: { turn in
                  if case let .usageLimit(_, entryID)? = turn.outcome { return entryID == card.id }
                  return false
              }) else { return nil }
        return (turn.id, card.id, limit.resetsAt.flatMap { $0 > Date() ? $0 : nil })
    }

    static func lastTurnLimit(_ presentation: ConversationPresentation, of session: SessionRecord,
                              in model: AppModel) -> (turnID: String, entryID: UUID)? {
        guard let turn = presentation.turns.last, case let .usageLimit(_, entryID)? = turn.outcome else { return nil }
        guard let chain = session.sessionChain, chain.spansHarnesses else { return (turn.id, entryID) }
        let isOwn = HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline
            ? codexState(of: session, in: model)?.thread?.turns.last?.id == turn.id
            : chain.isSinceLastSwitch(turn.timing.startedAt ?? .distantPast)
        return isOwn ? (turn.id, entryID) : nil
    }

    static func claudeLimitCard(of session: SessionRecord, in model: AppModel) -> TranscriptEntry? {
        guard let card = UsageLimitContinuation.card(in: model.transcriptBySessionID[session.id] ?? []),
              session.sessionChain?.isSinceLastSwitch(card.createdAt) != false else { return nil }
        return card
    }

    private func withSuggestionStates(_ conversation: RemoteConversation, of session: SessionRecord,
                                      in model: AppModel) -> RemoteConversation {
        var conversation = conversation
        let canStopSubtasks = model.isAttached(session.id)
        for turn in conversation.turns.indices {
            for index in conversation.turns[turn].items.indices {
                if !canStopSubtasks, conversation.turns[turn].items[index].subagent?.canStop == true {
                    conversation.turns[turn].items[index].subagent?.canStop = nil
                }
                guard let id = conversation.turns[turn].items[index].suggestionId else { continue }
                var item = conversation.turns[turn].items[index]
                let resolution = model.taskSuggestions.resolution(of: id, in: session.id)
                let progress = model.taskSuggestions.progress(of: id, in: session.id)
                switch (resolution?.outcome, progress) {
                case (.started?, _):
                    item.suggestionState = "started"
                    item.startedTaskId = resolution?.startedTaskID?.uuidString
                    item.options = nil
                case (.dismissed?, _):
                    item.suggestionState = "dismissed"
                    item.options = nil
                case (.sentHere?, _):
                    item.suggestionState = "sentHere"
                    item.options = nil
                case (nil, .starting?), (nil, .sending?):
                    item.suggestionState = "starting"
                    item.options = nil
                case let (nil, .failed(reason)?):
                    item.suggestionState = "failed"
                    item.suggestionFailure = RemoteText.short(reason, RemoteText.errorLimit)
                    item.options = RemoteSuggestionAction.allCases.map(\.rawValue)
                case (nil, nil):
                    item.suggestionState = "open"
                    item.options = RemoteSuggestionAction.allCases.map(\.rawValue)
                }
                conversation.turns[turn].items[index] = item
            }
        }
        return conversation
    }

    func prepareConversation(of taskID: String) async {
        guard let model, let id = UUID(uuidString: taskID), let session = listedSession(id) else { return }
        await model.refreshConversationStatus(for: session)
    }

    func loadEarlierConversation(of taskID: String) async {
        guard let model, let id = UUID(uuidString: taskID), let session = listedSession(id) else { return }
        await model.readEarlierConversation(of: session)
    }

    private func full(_ turn: ConversationTurn, of session: SessionRecord,
                      in model: AppModel) -> RemoteConversationProjection.Full {
        var full = RemoteConversationProjection.Full()
        let asker = RemoteImagePreviews.Asker(taskID: session.id, turnID: turn.id)
        for item in turn.prompt + turn.notices + turn.work + turn.answers {
            switch item.kind {
            case let .userMessage(_, images):
                guard let previews else { continue }
                for picture in images.compactMap(\.url).map(RemotePicture.address) where full.previews[picture] == nil {
                    full.previews[picture] = previews.preview(picture, for: asker)
                }
            case .tool:
                guard let previews else { continue }
                for picture in RemoteConversationProjection.bodyPictures(item, workspaceURL: session.workspaceURL)
                    where full.previews[picture] == nil {
                    full.previews[picture] = previews.preview(picture, for: asker)
                }
            default:
                continue
            }
        }
        return full
    }

    private func askForPicturesAhead(_ turns: ArraySlice<ConversationTurn>, of session: SessionRecord, in model: AppModel) {
        for turn in turns where picturesAhead[session.id, default: []].insert(turn.id).inserted {
            _ = full(turn, of: session, in: model)
        }
    }

    private func childTasks(of turn: ConversationTurn, in session: SessionRecord, model: AppModel) -> [String: String] {
        var tasks: [String: String] = [:]
        for item in turn.prompt + turn.notices + turn.work + turn.answers {
            guard case let .subagent(subagent) = item.kind else { continue }
            for case let .codexThread(threadID) in subagent.routes {
                guard let child = TaskLineage.task(continuing: threadID, harness: .codex, among: model.store.sessions,
                                                   environmentScope: session.environmentScope, connection: session.connection),
                      listedSession(child) != nil else { continue }
                tasks[threadID] = child.uuidString
            }
        }
        return tasks
    }

    private func previewsReady(_ askers: Set<RemoteImagePreviews.Asker>) {
        for asker in askers {
            let key = ConversationKey(id: asker.taskID, detail: .full)
            turnMemos[key]?[asker.turnID] = nil
            cachedConversations[key] = nil
        }
        for id in Set(askers.map(\.taskID)) {
            changeHandler?(.conversation(id.uuidString))
        }
    }

    func setWatchedTasks(_ taskIDs: Set<String>) {
        watched = Set(taskIDs.compactMap(UUID.init(uuidString:)))
        model?.remoteWatchedTaskIDs = watched
        model?.noteMemorySaverScreen()
        for id in Array(namedFileIndexes.keys) where !watched.contains(id) { namedFileIndexes[id] = nil }
        for id in Array(projectionCaches.keys) where !watched.contains(id) {
            projectionCaches[id] = nil
            picturesAhead[id] = nil
            for detail in [RemoteConversationDetail.basic, .full] {
                turnMemos[ConversationKey(id: id, detail: detail)] = nil
                cachedConversations[ConversationKey(id: id, detail: detail)] = nil
            }
        }
        for id in Array(answeredSettings.keys) where !watched.contains(id) { answeredSettings[id] = nil }
        for id in Array(answeredComposer.keys) where !watched.contains(id) { answeredComposer[id] = nil }
        if watched.isEmpty { previews?.removeAll() }
    }

    private func tasksChanged() {
        cachedSnapshot = nil
        changeHandler?(.tasks)
        if cachedSchedules != nil {
            cachedSchedules = nil
            changeHandler?(.schedules)
        }
    }

    private func schedulesChanged() {
        watchesSchedules = false
        guard cachedSchedules != nil else { return }
        cachedSchedules = nil
        changeHandler?(.schedules)
    }

    private func conversationChanged(_ id: UUID) {
        cachedConversations[ConversationKey(id: id, detail: .basic)] = nil
        cachedConversations[ConversationKey(id: id, detail: .full)] = nil
        changeHandler?(.conversation(id.uuidString))
    }

    func listedSession(_ id: UUID) -> SessionRecord? {
        model?.sidebarSessions.first { $0.id == id }
    }

    func fillCode(taskID: String, requestID: String, tabID: String, code: String) async -> Result<String, RemoteError> {
        guard let model else { return .failure(RemoteError(.unavailable, "Yardlet is closing")) }
        guard let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        guard let tab = browser.tab(taskID: taskID, tabID: tabID) else {
            return .failure(BrowserHandoffCodeRefusal.ended.remote)
        }
        return await model.fillHandoffCode(requestID, tab: tab, code: code, in: session.id).mapError(\.remote)
    }

    func perform(_ command: RemoteCommand) async -> RemoteError? {
        guard let model else { return RemoteError(.unavailable, "Yardlet is closing") }
        switch command {
        case let .sendMessage(taskID, text, images, followUp, files):
            guard let asked = session(taskID) else { return RemoteError(.notFound) }
            let policy = Self.inputPolicy(asked, in: model)
            guard var fileInputs = Self.inputs(for: files, policy: policy) else {
                return RemoteError(.notAllowed, "This task takes no such files", reason: .attachments)
            }
            if !fileInputs.isEmpty {
                do {
                    fileInputs = try await AttachmentCheck.ready(fileInputs, for: policy)
                } catch {
                    return RemoteError(.notAllowed, error.localizedDescription, reason: .failed)
                }
            }
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            if let refusal = Self.composerRefusal(of: session, in: model) { return refusal }
            let action = Self.composerAction(followUp: followUp, status: session.status)
            if let limit = model.planLimit(for: session, action: action) {
                return RemoteError(.notAllowed, limit.message, reason: .failed)
            }
            var input = HarnessUserInput(text: text)
            if !images.isEmpty {
                guard Self.acceptsImages(session, in: model) else {
                    return RemoteError(.notAllowed, "This task takes no images", reason: .attachments)
                }
                guard let attached = Self.store(images) else { return RemoteError(.internal, "The images could not be saved") }
                input.images = attached
            }
            for file in fileInputs {
                switch file {
                case let .localImage(url, _): input.images += HarnessUserInput.ImageAttachment(url: url).map { [$0] } ?? []
                case let .mention(_, path): input.mentions.append(path)
                case let .localAudio(url): input.mentions.append(url)
                default: break
                }
            }
            Self.messageAccepted(by: session, in: model)
            Task { await model.sendPersonsMessage(input, action: action, to: session, fromRemote: true) }
            return nil
        case let .answerApproval(taskID, requestID, answer, note):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard let request = pendingRequest(requestID, in: session) else { return RemoteError(.requestNotFound) }
            guard let route = RemoteApprovalPolicy.route(for: answer, to: request) else {
                return RemoteError(.notAllowed, "Answer this request on the \(HostWords.kind)", reason: .hostOnly)
            }
            if let refusal = Self.answerRefusal(request, in: session, model: model) { return refusal }
            await model.store.markRead(id: session.id)
            if let note, case .transcript = request.source, model.readsDenialNote(request.id, in: session) {
                await model.respond(to: request.id, answer: .denial(reason: note), in: session)
                return nil
            }
            let isFirst: Bool
            switch route {
            case let .decision(decision): isFirst = await model.respond(to: request.id, decision: decision, in: session)
            case let .providerAction(action): isFirst = await model.respond(to: request.id, action: action, in: session)
            case let .codex(response): isFirst = await model.respondCodex(to: request.id, response: response, in: session)
            case .answer, .structured: return RemoteError(.notAllowed)
            }
            if isFirst, let note { Task { await model.send(HarnessUserInput(text: note), to: session, returning: .queue) } }
            return nil
        case let .stopTurn(taskID):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            if model.isShellCommandRunning(in: session) {
                model.stopShellCommand(in: session)
                return nil
            }
            guard session.status == .running || session.status == .waitingForApproval else {
                return RemoteError(.notRunning)
            }
            await model.interrupt(session)
            return nil
        case let .markRead(taskID):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            await model.store.markRead(id: session.id)
            model.withdrawTurnEndNotifications(for: session.id)
            return nil
        case let .answerQuestion(taskID, requestID, answers):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard let request = pendingRequest(requestID, in: session) else { return RemoteError(.requestNotFound) }
            let offered = RemoteApprovalPolicy.formAnswers(for: request)
            guard offered.contains(RemoteProtocol.answerOption) || offered.contains(RemoteProtocol.answerSecretOption),
                  let response = request.responses.first(where: { $0.route == .structured }),
                  let input = Self.formInput(answers, for: request.form?.questionSteps ?? []),
                  let route = request.route(for: response, input: input) else {
                return RemoteError(.notAllowed, "Those answers do not answer this request")
            }
            return await answer(request, in: session, by: route)
        case let .reviewPlan(taskID, requestID, decision, reason):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard let request = pendingRequest(requestID, in: session) else { return RemoteError(.requestNotFound) }
            guard !RemoteApprovalPolicy.formAnswers(for: request).isEmpty, case .planReview = request.form else {
                return RemoteError(.notAllowed, "Review this plan on the \(HostWords.kind)", reason: .hostOnly)
            }
            let route: ConversationRequestRoute?
            switch decision {
            case .approve:
                route = request.responses.first { $0.route == .decision(.allow) }?.route
            case .keepPlanning:
                var input = ConversationRequestFormInput()
                input.reason = reason ?? ""
                route = request.responses.first { $0.route == .structured }.flatMap { request.route(for: $0, input: input) }
            }
            guard let route else { return RemoteError(.notAllowed) }
            return await answer(request, in: session, by: route)
        case let .actOnSuggestion(taskID, suggestionID, action, start):
            if action == .start, let start { return await startSuggestion(taskID: taskID, suggestionID: suggestionID, with: start) }
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard let suggestion = suggestion(suggestionID, in: session) else { return RemoteError(.notFound) }
            guard model.taskSuggestions.resolution(of: suggestionID, in: session.id) == nil,
                  model.taskSuggestions.progress(of: suggestionID, in: session.id)?.isUnderWay != true else {
                return RemoteError(.notAllowed, "The suggestion was already acted on")
            }
            switch action {
            case .start: Task { await model.startTaskSuggestion(suggestion, from: session.id) }
            case .here: Task { await model.doTaskSuggestionHere(suggestion, in: session.id) }
            case .dismiss: model.dismissTaskSuggestion(suggestionID, in: session.id)
            }
            return nil
        case let .setPinned(taskID, pinned):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            if model.pinnedSidebarSessionIDs.contains(session.id) != pinned { await model.togglePinned(session) }
            return nil
        case let .projectAction(projectID, pinned, archive):
            return await performProjectAction(projectID, pinned: pinned, archive: archive)
        case let .taskAction(taskID, action):
            return await performTaskAction(taskID, action: action)
        case let .archiveTask(taskID):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            await model.archive(session)
            guard model.store.sessions.contains(where: { $0.id == session.id }) else { return nil }
            return Self.failure(of: model, "The task was not archived")
        case let .actOnQueued(taskID, itemID, action):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard itemID.hasPrefix("queued:"), let id = UUID(uuidString: String(itemID.dropFirst("queued:".count))),
                  let item = model.followUps.item(id, in: session.id) else { return RemoteError(.notFound) }
            guard !model.followUps.isClaimed(id) else { return RemoteError(.busy, "The message is on its way", reason: .changing) }
            let queue = model.followUps.queue(for: session.id)
            guard !item.isNotFromPerson, let policy = FollowUpPolicy(harness: session.harness),
                  let index = queue.firstIndex(where: { $0.id == id }) else { return RemoteError(.notAllowed) }
            let chip = ComposerQueueChip.make(policy: policy, queue: queue, at: index, canSend: true)
            if action != .remove, model.sendRefusal(for: session) != nil,
               let refusal = Self.composerRefusal(of: session, in: model) { return refusal }
            switch action {
            case .sendNow:
                guard chip.send != nil else { return RemoteError(.notAllowed) }
                Task { await model.sendQueuedNow(id, for: session) }
            case .stopAndSend:
                guard chip.stopAndSend != nil else { return RemoteError(.notAllowed) }
                Task { await model.stopAndSendQueued(id, for: session) }
            case .remove:
                Task { await model.removeQueued(id, for: session) }
            }
            return nil
        case let .cancelAccountMove(taskID):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            model.cancelAccountSwitchAfterTurn(for: session.id)
            return nil
        case let .continueWithAccount(taskID, accountID):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard Self.latestLimit(presentation(of: session, in: model), of: session, in: model) != nil else {
                return RemoteError(.notAllowed, "The task cannot continue now")
            }
            let mode = AccountListMode.continueAfterLimit(session)
            guard let choice = AccountListProjection.choices(mode, store: model.connections)
                    .first(where: { $0.id == accountID }),
                  AccountListProjection.canChoose(choice, mode: mode), let connection = choice.switchTarget else {
                return RemoteError(.notAllowed, "That account cannot take the task")
            }
            Task { await model.continueAfterUsageLimit(using: connection, for: session) }
            return nil
        case let .nextStep(taskID, turnID, action, text):
            return await nextStep(taskID: taskID, turnID: turnID, action: action, text: text)
        case let .setAutoContinue(taskID, enabled):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard let card = Self.latestLimit(presentation(of: session, in: model), of: session, in: model),
                  let resetsAt = card.resetsAt else { return RemoteError(.notAllowed) }
            model.setUsageLimitAutoContinue(enabled, resetsAt: resetsAt, for: session)
            return nil
        case let .answerHandoff(taskID, requestID, answer):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard model.answerBrowserHandoff(requestID, done: answer == .done, in: session.id) else {
                return RemoteError(.requestNotFound)
            }
            return nil
        case let .chooseAnswer(taskID, requestID, choice, note, values, mayElevate):
            guard let session = session(taskID) else { return RemoteError(.notFound) }
            guard let request = pendingRequest(requestID, in: session) else { return RemoteError(.requestNotFound) }
            guard RemoteApprovalPolicy.choices(for: request) != nil, let index = Int(choice),
                  request.responses.indices.contains(index) else { return RemoteError(.notAllowed, "No such answer") }
            let response = request.responses[index]
            guard note == nil || response.role == .destructive else {
                return RemoteError(.notAllowed, "A note goes with a denial only")
            }
            if let refusal = Self.answerRefusal(request, in: session, model: model) { return refusal }
            var route = response.route
            if route == .structured {
                guard case let .mcpForm(form) = request.form else { return RemoteError(.notAllowed) }
                var input = ConversationRequestFormInput()
                switch Self.fieldValues(values, for: form) {
                case let .success(fields): input.fields = fields
                case let .failure(error): return error
                }
                if let field = form.fields.first(where: { form.issue(of: $0, in: input.fields) != nil }),
                   let issue = form.issue(of: field, in: input.fields) {
                    return RemoteError(.notAllowed, "\(field.label): \(issue.message)", reason: .form)
                }
                guard let formed = request.route(for: response, input: input) else { return RemoteError(.notAllowed) }
                route = formed
            }
            guard mayElevate || !RemoteApprovalPolicy.allowsBeyondCall(route) else { return Self.needsTerminal }
            if let note, case .transcript = request.source, route.isPlainDenial,
               model.readsDenialNote(request.id, in: session) {
                await model.store.markRead(id: session.id)
                await model.respond(to: request.id, answer: .denial(reason: note), in: session)
                return nil
            }
            let isFirst: Bool
            switch await firstAnswer(request, in: session, by: route) {
            case let .success(first): isFirst = first
            case let .failure(error): return error
            }
            if isFirst, let note { Task { await model.send(HarnessUserInput(text: note), to: session, returning: .queue) } }
            return nil
        case let .runScheduledTask(scheduleID, mayElevate):
            let center = model.scheduledTasks
            guard let id = UUID(uuidString: scheduleID), let schedule = center.schedule(id: id) else { return RemoteError(.notFound) }
            guard mayElevate || !Self.startsElevated(schedule, in: model) else { return Self.needsTerminal }
            guard !center.startingIDs.contains(id) else { return RemoteError(.busy, "A run of it is starting", reason: .running) }
            Task { await center.runNow(id) }
            return nil
        case let .setScheduledTaskEnabled(scheduleID, enabled, mayElevate):
            let center = model.scheduledTasks
            guard let id = UUID(uuidString: scheduleID), let schedule = center.schedule(id: id) else {
                return RemoteError(.notFound)
            }
            if enabled, !schedule.isEnabled, !schedule.canResume {
                return RemoteError(.notAllowed, "A one-off that ran or whose time passed runs again once edited on the \(HostWords.kind)",
                                   reason: .hostOnly)
            }
            if enabled, !schedule.isEnabled, !mayElevate, Self.startsElevated(schedule, in: model) { return Self.needsTerminal }
            center.setEnabled(enabled, for: id)
            return nil
        case let .editMessage(taskID, turnID, text):
            return await editMessage(taskID: taskID, turnID: turnID, text: text)
        }
    }

    static func composerRefusal(of session: SessionRecord, in model: AppModel) -> RemoteError? {
        if model.composerDrafts.tasks.existingDraft(for: session.id)?.editState != nil {
            return RemoteError(.busy, "A message is being edited on the \(HostWords.kind)", reason: .editing)
        }
        if model.isHeld(session, by: TaskBlocker.holdingOffActions) {
            return RemoteError(.busy, "The task is changing on the \(HostWords.kind)", reason: .changing)
        }
        switch model.sendRefusal(for: session) {
        case .heldElsewhere?: return RemoteError(.busy, "Another app holds this conversation", reason: .otherApp)
        case .folderMissing?: return RemoteError(.unavailable, "The task's folder no longer exists", reason: .folderMissing)
        case .switchUnsettled?: return RemoteError(.busy, "The task's last message to another AI is being checked",
                                                   reason: .changing)
        case nil: return nil
        }
    }

    static func messageAccepted(by session: SessionRecord, in model: AppModel) {
        model.composerDrafts.tasks.existingDraft(for: session.id)?.notice = nil
    }

    static let needsTerminal = RemoteError(.notAllowed, "This takes the device's Terminal permission", reason: .terminal)

    private static func answerRefusal(_ request: ConversationRequest, in session: SessionRecord, model: AppModel) -> RemoteError? {
        guard !model.isAttached(session.id), !model.heldRequests(in: session.id).contains(where: { $0.id == request.id }) else {
            return nil
        }
        return RemoteError(.unavailable, "The task is not connected", reason: .notConnected)
    }

    static func fieldValues(_ values: [String: RemoteFormValue],
                            for form: CodexMCPElicitationForm) -> Result<[String: CodexMCPElicitationFieldValue], RemoteError> {
        if let unknown = values.keys.sorted().first(where: { id in !form.fields.contains { $0.id == id } }) {
            return .failure(RemoteError(.notAllowed, "\(unknown): no such field", reason: .form))
        }
        var fields: [String: CodexMCPElicitationFieldValue] = [:]
        for field in form.fields {
            guard let value = values[field.id] else { continue }
            switch (field.kind, value) {
            case let (.text, .text(text)): fields[field.id] = .text(text)
            case let (.number, .text(text)): fields[field.id] = .text(text)
            case let (.number, .number(number)):
                fields[field.id] = .text(number.rounded() == number && abs(number) < 9_007_199_254_740_992
                    ? String(Int64(number)) : String(number))
            case let (.boolean, .flag(flag)): fields[field.id] = .flag(flag)
            case let (.choice, .text(choice)): fields[field.id] = .picked([choice])
            case let (.choices, .list(list)): fields[field.id] = .picked(Set(list))
            default:
                return .failure(RemoteError(.notAllowed, "\(field.label): \(L10n.string("Wrong kind of value"))", reason: .form))
            }
        }
        return .success(fields)
    }

    private static func store(_ images: [RemoteImage]) -> [HarnessUserInput.ImageAttachment]? {
        var attached: [HarnessUserInput.ImageAttachment] = []
        for image in images {
            let format = image.format == "png" ? ("png", "image/png") : ("jpg", "image/jpeg")
            guard let url = try? ComposerAttachmentIntake.storePastedImage(image.data, fileExtension: format.0) else {
                discard(attached)
                return nil
            }
            attached.append(HarnessUserInput.ImageAttachment(url: url, mimeType: format.1))
        }
        return attached
    }

    private static func discard(_ images: [HarnessUserInput.ImageAttachment]) {
        for image in images where ComposerAttachmentIntake.isPastedImage(image.url) {
            try? FileManager.default.removeItem(at: image.url.deletingLastPathComponent())
        }
    }

    private func answer(_ request: ConversationRequest, in session: SessionRecord,
                        by route: ConversationRequestRoute) async -> RemoteError? {
        if case let .failure(error) = await firstAnswer(request, in: session, by: route) { return error }
        return nil
    }

    private func firstAnswer(_ request: ConversationRequest, in session: SessionRecord,
                             by route: ConversationRequestRoute) async -> Result<Bool, RemoteError> {
        guard let model else { return .failure(RemoteError(.unavailable)) }
        if let refusal = Self.answerRefusal(request, in: session, model: model) { return .failure(refusal) }
        await model.store.markRead(id: session.id)
        return switch route {
        case let .decision(decision): .success(await model.respond(to: request.id, decision: decision, in: session))
        case let .providerAction(action): .success(await model.respond(to: request.id, action: action, in: session))
        case let .answer(answer): .success(await model.respond(to: request.id, answer: answer, in: session))
        case let .codex(response): .success(await model.respondCodex(to: request.id, response: response, in: session))
        case .structured: .failure(RemoteError(.notAllowed))
        }
    }

    static func formInput(_ answers: [RemoteQuestionAnswer], for steps: [ConversationQuestionStep]) -> ConversationRequestFormInput? {
        var input = ConversationRequestFormInput()
        for answer in answers {
            guard let step = steps.first(where: { $0.id == answer.questionId }) else { return nil }
            if answer.skipped == true {
                guard step.canSkip else { return nil }
                input.skipped.insert(step.id)
                continue
            }
            let picked = answer.options ?? []
            guard picked.allSatisfy({ label in step.options.contains { $0.label == label } }),
                  step.allowsMultipleSelections || picked.count <= 1 else { return nil }
            if !picked.isEmpty { input.selections[step.id] = Set(picked) }
            if let text = answer.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                guard step.allowsCustomAnswer else { return nil }
                input.text[step.id] = text
            }
        }
        return input
    }

    func place(_ projectID: String, in model: AppModel) async -> Result<(folder: URL?, project: Project?), RemoteError> {
        guard projectID != RemoteTaskProjection.chatsProjectID else { return .success((nil, nil)) }
        guard let group = model.projects.visibleGroups(sessions: model.store.sessions)
            .first(where: { RemoteTaskProjection.projectID(for: $0) == projectID }) else { return .failure(RemoteError(.notFound)) }
        let folder = group.project?.primaryRoot ?? group.workspaceURL
        await RememberedFolders.shared.refresh(folder)
        guard RememberedFolders.shared.isFolder(folder) else {
            return .failure(RemoteError(.unavailable, "The project's folder no longer exists", reason: .folderMissing))
        }
        return .success((folder, group.project))
    }

    static func harness(_ named: String?, in model: AppModel) -> Result<HarnessKind, RemoteError> {
        let offered = model.runtimeSelections.newTaskDescriptors.map(\.id)
        if let named {
            guard let harness = offered.first(where: { $0.rawValue == named }) else {
                return .failure(RemoteError(.notAllowed, "The \(HostWords.kind) does not offer \(named)", reason: .harness))
            }
            return .success(harness)
        }
        guard let harness = newTaskHarness(in: model) else {
            return .failure(RemoteError(.unavailable, "No harness can start a task", reason: .harness))
        }
        return .success(harness)
    }

    static func settings(_ options: ComposerSessionOptions) -> [RemoteSetting] {
        var selectors: [(ProviderCapabilitySelector, Set<String>)] = [options.model?.menu.model, options.model?.menu.effort]
            .compactMap { $0.map { ($0, []) } }
        if let permission = options.permission, let selector = permission.selector {
            selectors.append((selector, Set(permission.confirmations.keys)))
        }
        return selectors.map { selector, asked in
            RemoteSetting(id: selector.id, name: selector.name, value: selector.currentValue,
                          choices: selector.choices.filter { !asked.contains($0.value) }.map {
                              RemoteSetting.Choice(value: $0.value, name: $0.name,
                                                   description: RemoteText.short($0.description, RemoteText.detailLimit))
                          })
        }
    }

    static func choosing(_ picks: [String: String], harness: HarnessKind, from start: NewTaskModelChoice?,
                                 model: AppModel, connection: ProviderConnection?,
                                 folder: URL?, allowsConfirmed: Bool = false) -> Result<NewTaskModelChoice?, RemoteError> {
        var choice = start
        var left = picks
        while !left.isEmpty {
            let projected = ComposerSessionOptionsProjection.newTask(
                harness: harness, choice: choice, catalogs: model.modelCatalogs, connection: connection, workspaceURL: folder)
            let settings = Self.taskSettings(projected)
            guard let setting = settings.first(where: { left[$0.id] != nil }), let value = left.removeValue(forKey: setting.id) else {
                return .failure(RemoteError(.notAllowed, "The new-task menus have no such setting now", reason: .setting,
                                            setting: left.keys.sorted().first))
            }
            let offered = setting.choices.first { $0.value == value }
            guard offered != nil || value == setting.value else {
                return .failure(RemoteError(.notAllowed, "\(setting.id) has no such choice now", reason: .setting,
                                            setting: setting.id))
            }
            guard allowsConfirmed || offered?.confirm == nil else {
                return .failure(RemoteError(.notAllowed, "\(setting.id) \(value) is confirmed first",
                                            reason: .confirmation, setting: setting.id))
            }
            if value == setting.value { continue }
            guard let chosen = NewTaskModelProjection.choosing(setting.id, value: value, harness: harness, choice: choice,
                                                               catalogs: model.modelCatalogs, connection: connection,
                                                               workspaceURL: folder) else {
                return .failure(RemoteError(.notAllowed, "\(setting.id) has no such choice now", reason: .setting,
                                            setting: setting.id))
            }
            choice = chosen
        }
        return .success(choice)
    }

    static func unconfirmed(_ choice: NewTaskModelChoice?, harness: HarnessKind, model: AppModel,
                            connection: ProviderConnection?, folder: URL?) -> NewTaskModelChoice? {
        let options = ComposerSessionOptionsProjection.newTask(harness: harness, choice: choice, catalogs: model.modelCatalogs,
                                                               connection: connection, workspaceURL: folder)
        guard var choice, newTaskRequiresConfirmation(options) else { return choice }
        choice.permissionMode = nil
        return choice
    }

    static func option(_ harness: HarnessKind) -> RemoteHarnessOption {
        let policy = HarnessComposerInputPolicy(harness: harness)
        return RemoteHarnessOption(harness: harness.rawValue, harnessName: harness.displayName,
                                   acceptsImages: policy.carriesImages ? true : nil,
                                   acceptsFiles: policy.showsMentionControl ? true : nil)
    }

    static func prepareModels(_ menu: ComposerModelMenu, in model: AppModel, harness: HarnessKind,
                              connection: ProviderConnection?, folder: URL?) async {
        guard let runtime = model.runtimeSelections.selectedURL(for: harness) else { return }
        let read = { @MainActor @Sendable in
            await model.refreshModelsIfStale(harness: harness, runtimeURL: runtime, connection: connection, workspaceURL: folder)
        }
        if menu.canChoose && !menu.isEmpty { Task { await read() } }
        else { await RemoteServer.waitAtMost(10, read) }
    }

    func newTaskOptions(projectID: String?, harness named: String?,
                        settings picked: [String: String]) async -> Result<RemoteNewTaskOptions, RemoteError> {
        await newTaskOptions(projectID: projectID, harness: named, settings: picked, accountID: nil, composer: false, readCommands: false)
    }

    func newTaskComposerOptions(projectID: String?, harness: String?, settings: [String: String],
                                accountID: String?, readCommands: Bool = false) async -> Result<RemoteNewTaskOptions, RemoteError> {
        await newTaskOptions(projectID: projectID, harness: harness, settings: settings, accountID: accountID, composer: true, readCommands: readCommands)
    }

    private func newTaskOptions(projectID: String?, harness named: String?, settings picked: [String: String],
                                accountID: String?, composer: Bool, readCommands: Bool) async -> Result<RemoteNewTaskOptions, RemoteError> {
        guard let model else { return .failure(RemoteError(.unavailable, "Yardlet is closing")) }
        let place: (folder: URL?, project: Project?)
        switch await self.place(projectID ?? RemoteTaskProjection.chatsProjectID, in: model) {
        case let .success(found): place = found
        case let .failure(error): return .failure(error)
        }
        let harness: HarnessKind
        switch Self.harness(named, in: model) {
        case let .success(found): harness = found
        case let .failure(error): return .failure(error)
        }
        if composer {
            await RemoteServer.waitAtMost(8) { @MainActor in
                await model.connections.checkNewTaskAccounts(for: harness, runtimeSelections: model.runtimeSelections)
            }
        }
        let accountChoices = model.connections.choices(for: [harness])
        if let accountID, accountID != "automatic", !accountChoices.contains(where: { $0.id == accountID && $0.canSelect }) {
            return .failure(RemoteError(.notAllowed, "The account is unavailable", reason: .account))
        }
        let connection = accountID.flatMap { id in accountChoices.first { $0.id == id } }?.connection
            ?? model.connections.selected(for: harness)
        let selectedConnection = accountID.flatMap { id in accountChoices.first { $0.id == id } }
        let binding = selectedConnection.map { $0.connection } ?? connection
        await model.modelCatalogs.refreshDefaults(for: harness, connection: binding, workspaceURL: place.folder)
        var choice = model.composerDrafts.home.modelChoices[harness]
        func options() -> ComposerSessionOptions {
            ComposerSessionOptionsProjection.newTask(harness: harness, choice: choice, catalogs: model.modelCatalogs,
                                                     connection: binding, workspaceURL: place.folder)
        }
        if let menu = options().model?.menu {
            await Self.prepareModels(menu, in: model, harness: harness, connection: binding, folder: place.folder)
        }
        switch Self.choosing(picked, harness: harness, from: choice, model: model, connection: binding, folder: place.folder, allowsConfirmed: composer) {
        case let .success(chosen): choice = chosen
        case let .failure(error): return .failure(error)
        }
        if !composer {
            choice = Self.unconfirmed(choice, harness: harness, model: model, connection: binding, folder: place.folder)
        }
        let worktree = place.project.flatMap { project in
            place.folder.map { RememberedFolders.shared.isInRepository($0) } == true
                ? model.composerDrafts.home.startsInNewWorktree(projectID: project.id) : nil
        }
        var result = RemoteNewTaskOptions(
            harness: Self.option(harness), harnesses: model.runtimeSelections.newTaskDescriptors.map { Self.option($0.id) },
            settings: composer ? Self.taskSettings(options()) : Self.settings(options()), worktree: worktree)
        if composer {
            let currentAccounts = model.connections.choices(for: [harness])
            result.accounts = currentAccounts.map { choice in
                var account = RemoteAccount(id: choice.id, name: ProviderConnectionDisplay(choice: choice).title, detail: choice.subtitle,
                              current: (accountID.map { $0 == choice.id } ?? (choice.connection == connection)) ? true : nil,
                              available: choice.canSelect ? true : nil)
                Self.addReading(of: choice, to: &account)
                return account
            }
            if model.connections.offersAutomaticNewTaskAccount(for: harness) {
                result.accounts?.insert(RemoteAccount(id: "automatic", name: L10n.string("Automatic"),
                    current: (accountID == "automatic" || (accountID == nil && model.connections.startsNewTasksAutomatically(for: harness))) ? true : nil,
                    available: true), at: 0)
            }
        }
        if composer {
            let modelName = AppModel.modelOption(choice?.providerOptions(for: harness) ?? [:], harness: harness)
            let assignment: AccountAssignment?
            if accountID == "automatic" {
                assignment = model.automaticStart(harness: harness, model: modelName, now: Date())?.assignment
            } else if accountID == nil {
                assignment = model.newTaskAccountPreview(harness: harness, model: modelName)
            } else {
                assignment = nil
            }
            result.accountLine = assignment.map {
                RemoteText.capped($0.accountName + " · " + $0.reasonLine(), RemoteText.detailLimit).text
            }
        }
        if composer, readCommands, harness == .claudeCode, let runtime = model.runtimeSelections.selectedURL(for: harness) {
            result.commands = await homeUserCommands(harness: harness, folder: place.folder, runtime: runtime, connection: binding,
                                                     atMost: 10)
        }
        return .success(result)
    }

    private static func commandsKey(folder: URL, runtime: URL, connection: ProviderConnection?) -> String {
        folder.path + "\n" + runtime.path + "\n" + (connection?.id ?? "native")
    }

    private func offersCommand(_ name: String, harness: HarnessKind, folder: URL?, runtime: URL,
                               connection: ProviderConnection?) async -> Bool {
        if let folder,
           homeCommands.offers(name, for: Self.commandsKey(folder: folder, runtime: runtime, connection: connection)) {
            return true
        }
        let offered = await homeUserCommands(harness: harness, folder: folder, runtime: runtime, connection: connection)
        return offered?.contains { $0.name == name } == true
    }

    private func homeUserCommands(harness: HarnessKind, folder: URL?, runtime: URL,
                                  connection: ProviderConnection?, atMost limit: TimeInterval? = nil) async -> [RemoteComposerCommand]? {
        guard let model, harness == .claudeCode, let folder else { return [] }
        let key = Self.commandsKey(folder: folder, runtime: runtime, connection: connection)
        return await homeCommands.commands(for: key, atMost: limit) {
            let rows = try? await model.readHomeComposerCommands(workspaceURL: folder, runtimeURL: runtime, connection: connection)
            return rows?.filter { $0.builtin == false }.map {
                RemoteComposerCommand(name: $0.name, description: RemoteText.short($0.description, RemoteText.detailLimit),
                                      argumentHint: RemoteText.short($0.argumentHint, RemoteText.detailLimit))
            }
        }
    }

    static func newTaskRequiresConfirmation(_ options: ComposerSessionOptions) -> Bool {
        guard let permission = options.permission, let selected = permission.selector?.currentValue else { return false }
        return permission.confirmations[selected] != nil
    }

    func createTask(_ start: RemoteTaskStart) async -> Result<String, RemoteError> {
        guard let model else { return .failure(RemoteError(.unavailable, "Yardlet is closing")) }
        let place: (folder: URL?, project: Project?)
        switch await self.place(start.projectID, in: model) {
        case let .success(found): place = found
        case let .failure(error): return .failure(error)
        }
        let (folder, project) = place
        let draft = model.composerDrafts.home
        let harness: HarnessKind
        switch Self.harness(start.harness, in: model) {
        case let .success(found): harness = found
        case let .failure(error): return .failure(error)
        }
        guard let runtime = model.runtimeSelections.selectedURL(for: harness) else {
            return .failure(RemoteError(.unavailable, "No harness can start a task", reason: .harness))
        }
        let accountChoices = model.connections.choices(for: [harness])
        let explicitAccount = start.accountID.flatMap { id in accountChoices.first { $0.id == id && $0.canSelect } }
        if let accountID = start.accountID, accountID != "automatic", explicitAccount == nil {
            return .failure(RemoteError(.notAllowed, "The account is unavailable", reason: .account))
        }
        let connection = explicitAccount.map { $0.connection } ?? model.connections.selected(for: harness)
        if let command = RemoteServer.isSlashCommand(start.text) ? start.text.split(whereSeparator: \.isWhitespace).first : nil {
            guard await offersCommand(String(command.dropFirst()), harness: harness, folder: folder, runtime: runtime,
                                      connection: connection) else {
                return .failure(RemoteError(.unsupportedCommand, "The new-task composer offers no such command here"))
            }
        }
        var choice: NewTaskModelChoice?
        switch Self.choosing(start.settings, harness: harness, from: draft.modelChoices[harness], model: model,
                             connection: connection, folder: folder, allowsConfirmed: start.confirmed) {
        case let .success(chosen): choice = chosen
        case let .failure(error): return .failure(error)
        }
        if !start.confirmed {
            choice = Self.unconfirmed(choice, harness: harness, model: model, connection: connection, folder: folder)
        }
        let chosenOptions = ComposerSessionOptionsProjection.newTask(harness: harness, choice: choice,
            catalogs: model.modelCatalogs, connection: connection, workspaceURL: folder)
        guard start.confirmed || !Self.newTaskRequiresConfirmation(chosenOptions) else {
            let setting = chosenOptions.permission?.selector?.id
            return .failure(RemoteError(.notAllowed, "\(setting ?? "The permission") is confirmed first",
                                        reason: .confirmation, setting: setting))
        }
        var worktree = folder != nil && draft.startsInNewWorktree(projectID: project?.id)
        if let asked = start.worktree {
            guard !asked || (project != nil && folder.map { RememberedFolders.shared.isInRepository($0) } == true) else {
                return .failure(RemoteError(.notAllowed, "The project is not in a Git repository", reason: .worktree))
            }
            worktree = asked
        }
        var stored: [HarnessUserInput.ImageAttachment] = []
        if !start.images.isEmpty {
            guard HarnessComposerInputPolicy(harness: harness).carriesImages else {
                return .failure(RemoteError(.notAllowed, "\(harness.displayName) takes no images", reason: .attachments))
            }
            guard let written = Self.store(start.images) else { return .failure(RemoteError(.internal, "The images could not be saved")) }
            stored = written
        }
        guard let fileInputs = Self.inputs(for: start.attachedFiles, policy: HarnessComposerInputPolicy(harness: harness)) else {
            Self.discard(stored)
            return .failure(RemoteError(.notAllowed, "\(harness.displayName) takes no such files", reason: .attachments))
        }
        let attachments = stored.compactMap { CodexUserInput.localAttachment(for: $0.url) } + fileInputs
        let text = start.text
        let providerOptions = choice?.providerOptions(for: harness) ?? [:]
        let account: AppModel.AccountStart?
        if explicitAccount != nil {
            account = nil
        } else if start.accountID == "automatic" {
            await model.refreshAccountReadings(of: harness)
            account = model.automaticStart(harness: harness, model: AppModel.modelOption(providerOptions, harness: harness), now: Date())
        } else {
            account = await model.newTaskAccount(harness: harness, model: AppModel.modelOption(providerOptions, harness: harness))
        }
        let submission = NewTaskDraft.Submission(
            originalText: text, attachments: attachments, harness: harness, workspaceURL: folder, projectID: project?.id,
            runtimeURL: runtime, connection: account.map(\.connection) ?? connection,
            accountAssignment: account?.assignment, startsInNewWorktree: worktree,
            providerOptions: providerOptions, selectsTask: false, sentByPerson: true,
            keepsFirstMessage: true)
        let previousError = model.bootstrapError
        do {
            guard let created = try await model.createTask(submission) else {
                if !model.store.sessions.contains(where: { $0.id == submission.taskID }) { Self.discard(stored) }
                let reason = model.bootstrapError != previousError ? model.bootstrapError : nil
                return .failure(RemoteError(.internal, reason ?? "The task did not start", reason: reason == nil ? nil : .failed))
            }
            return .success(created.id.uuidString)
        } catch let limit as PlanLimit {
            Self.discard(stored)
            return .failure(RemoteError(.notAllowed, limit.message, reason: .failed))
        } catch let signIn as HarnessSignInRequired {
            Self.discard(stored)
            return .failure(RemoteError(.notAllowed, signIn.localizedDescription, reason: .signIn))
        } catch {
            Self.discard(stored)
            return .failure(Self.startFailure(error))
        }
    }

    nonisolated static func startFailure(_ error: any Error) -> RemoteError {
        if let refusal = error as? GitDiffServiceError, case .anotherOwner = refusal { return RemoteReviewReader.failure(refusal) }
        return RemoteError(.internal, error.localizedDescription, reason: .failed)
    }

    func scheduledTasks() async -> Result<[RemoteSchedule], RemoteError> {
        guard self.model != nil else { return .failure(RemoteError(.unavailable, "Yardlet is closing")) }
        if let cachedSchedules { return .success(cachedSchedules) }
        await maskChangedSchedules()
        guard let model else { return .failure(RemoteError(.unavailable, "Yardlet is closing")) }
        if let cachedSchedules { return .success(cachedSchedules) }
        let snapshot = snapshot()
        let schedules: [RemoteSchedule]
        if watchesSchedules {
            schedules = self.schedules(in: model, snapshot: snapshot)
        } else {
            watchesSchedules = true
            schedules = withObservationTracking {
                self.schedules(in: model, snapshot: snapshot)
            } onChange: { [weak self] in
                Task { @MainActor in self?.schedulesChanged() }
            }
        }
        cachedSchedules = schedules
        return .success(schedules)
    }

    private func schedules(in model: AppModel, snapshot: RemoteSnapshot) -> [RemoteSchedule] {
        _ = model.scheduledSessionJobs
        let center = model.scheduledTasks
        let now = center.displayNow
        let calendar = center.calendar()
        let starting = center.startingIDs
        let projects = Dictionary(model.projects.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let tasks = Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let taskProjects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let entries = center.sections.all
        let listed = Set(entries.map(\.schedule.id))
        maskedSchedules = maskedSchedules.filter { listed.contains($0.key) }
        return entries.map { entry in
            let schedule = entry.schedule
            let destination = schedule.destination
            let projectName: String?
            switch destination.mode {
            case .newTask:
                if let project = destination.projectID.flatMap({ projects[$0] }) {
                    projectName = project.isHidden ? nil : project.name
                } else { projectName = destination.workspaceURL?.lastPathComponent }
            case .continueTask:
                let project = destination.targetTaskID.flatMap { tasks[$0.uuidString]?.projectId }.flatMap { taskProjects[$0] }
                projectName = project?.kind == .chats ? nil : project?.name
            }
            var remote = Self.schedule(schedule, nextRun: entry.nextRun, isStarting: starting.contains(schedule.id),
                                       now: now, calendar: calendar, projectName: projectName, tasks: tasks)
            let masked = maskedSchedule(schedule, model: model)
            let root = masked.root
            remote.definition = masked.definition
            remote.name = masked.name
            remote.status = remote.status.map { Self.scheduleText($0, root: root) }
            if let line = remote.lastRun?.line { remote.lastRun?.line = Self.scheduleText(line, root: root) }
            let accountID = destination.accountID ?? model.connections.selection[destination.harness]
                ?? AccountChoice.nativeID(for: destination.harness)
            remote.accountName = model.connections.choices(for: [destination.harness], includingMoving: true)
                .first { $0.id == accountID }.map { Self.scheduleText($0.title, root: nil) }
            return remote
        }
    }

    private func maskedSchedule(_ schedule: ScheduledTask, model: AppModel) -> MaskedSchedule {
        let projectID = Self.sharedProjectID(schedule.destination, model: model)
        let root = projectID.flatMap { model.projects.project(id: $0)?.primaryRoot }
        if let kept = maskedSchedules[schedule.id], kept.masks(schedule, projectID: projectID, root: root) { return kept }
        let masked = MaskedSchedule(schedule, projectID: projectID, root: root)
        maskedSchedules[schedule.id] = masked
        scheduleMaskings += 1
        return masked
    }

    private func maskChangedSchedules() async {
        guard let model else { return }
        let pending = model.scheduledTasks.schedules.compactMap { schedule -> (ScheduledTask, UUID?, URL?)? in
            let projectID = Self.sharedProjectID(schedule.destination, model: model)
            let root = projectID.flatMap { model.projects.project(id: $0)?.primaryRoot }
            let kept = maskedSchedules[schedule.id]?.masks(schedule, projectID: projectID, root: root) == true
            return kept ? nil : (schedule, projectID, root)
        }
        guard !pending.isEmpty else { return }
        let masked = await Task.detached(priority: .userInitiated) {
            pending.map { MaskedSchedule($0.0, projectID: $0.1, root: $0.2) }
        }.value
        for item in masked {
            maskedSchedules[item.schedule.id] = item
            scheduleMaskings += 1
        }
    }

    static func schedule(_ schedule: ScheduledTask, nextRun: Date?, isStarting: Bool, now: Date, calendar: Calendar,
                         projectName: String?, tasks: [String: RemoteTask]) -> RemoteSchedule {
        func listed(_ id: UUID?) -> RemoteTask? { id.flatMap { tasks[$0.uuidString] } }
        let attention = listed(schedule.latestStartedRun?.taskID)?.attention
        var remote = RemoteSchedule(
            id: schedule.id.uuidString,
            name: RemoteText.capped(schedule.name, RemoteText.titleLimit).text,
            when: RemoteText.capped(ScheduleText.summary(schedule.trigger, calendar: calendar, now: now), RemoteText.detailLimit).text,
            enabled: schedule.isEnabled,
            running: attention == .active || attention == .waiting,
            nextRunAt: nextRun.map(RemoteJSON.milliseconds),
            status: RemoteText.short(ScheduleText.status(schedule, nextRun: nextRun, isStarting: isStarting, now: now,
                                                         calendar: calendar), RemoteText.detailLimit),
            projectName: projectName,
            harnessName: schedule.destination.harness.displayName,
            canResume: schedule.canResume ? true : nil)
        if let run = schedule.state.runs.first {
            let outcome: RemoteSchedule.Run.Outcome = switch run.outcome {
            case .started: .started
            case .skipped: .skipped
            case .deferred: .deferred
            case .expired: .expired
            case .failed: .failed
            }
            remote.lastRun = RemoteSchedule.Run(
                at: RemoteJSON.milliseconds(run.at), outcome: outcome,
                taskId: run.outcome == .started ? listed(run.taskID)?.id : nil,
                line: RemoteText.capped(ScheduleText.latestRun(run, now: now, calendar: calendar), RemoteText.detailLimit).text)
        }
        return remote
    }

    func limitAccounts(taskID: String) async -> Result<[RemoteAccount], RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        guard Self.latestLimit(presentation(of: session, in: model), of: session, in: model) != nil else {
            return .failure(RemoteError(.unavailable, "The task's limit card offers no accounts now"))
        }
        await RemoteServer.waitAtMost(15) { @MainActor in await model.refreshUsageLimitAccounts(for: session) }
        let mode = AccountListMode.continueAfterLimit(session)
        return .success(AccountListProjection.choices(mode, store: model.connections).map {
            Self.remoteAccount($0, current: session, mode: mode)
        })
    }

    func readReview(taskID: String, query: RemoteReviewQuery) async -> Result<RemoteReviewResult, RemoteError> {
        if query.operation == .lastTurn {
            await prepareConversation(of: taskID)
            guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
            let last = Self.lastTurn(of: session, in: model)
            var result = RemoteReviewResult()
            result.lastTurnOffered = last.isOffered
            if let diff = last.diff {
                result.turnID = diff.turnID
                result.text = String(decoding: diff.text.utf8.prefix(2 * 1024 * 1024), as: UTF8.self)
                result.isRunning = diff.isRunning
                result.truncated = diff.text.utf8.count > 2 * 1024 * 1024
            }
            return .success(result)
        }
        guard case let .success(scope) = await fileScope(taskID: taskID) else { return .failure(RemoteError(.notFound)) }
        return await RemoteReviewReader.read(query, scope: scope)
    }

    func writeReview(taskID: String, change: RemoteReviewChange, confirmed: Bool,
                     permit: RemoteFileWritePermit) async -> RemoteError? {
        guard let session = session(taskID) else { return RemoteError(.notFound) }
        let scope = RemoteFileScope(folder: session.workspaceURL, otherFolders: session.additionalRootURLs)
        return await RemoteReviewWriter.write(change, confirmed: confirmed, scope: scope) {
            guard permit.isValid else { throw RemoteError(.notAllowed, reason: .fileWrites) }
        }
    }

    func taskOutputs(taskID: String) async -> Result<[RemoteOutput], RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        await refreshGeneratedFiles(of: session, in: model)
        return .success(outputs(of: session, in: model).map { output in
            RemoteOutput(path: PathRules.current.path(of: output.url), name: output.name,
                         writtenAt: output.writtenAt.map(RemoteJSON.milliseconds))
        })
    }

    func projectFileScope(projectID: String) async -> Result<RemoteFileScope, RemoteError> {
        guard let model else { return .failure(RemoteError(.unavailable)) }
        switch await place(projectID, in: model) {
        case let .success(place):
            guard let folder = place.folder else { return .failure(RemoteError(.notAllowed)) }
            return .success(RemoteFileScope(folder: folder, otherFolders: [], outputs: []))
        case let .failure(error): return .failure(error)
        }
    }

    func fileScope(taskID: String) async -> Result<RemoteFileScope, RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        await refreshGeneratedFiles(of: session, in: model)
        let named = await namedFiles(of: session, in: model)
        return .success(RemoteFileScope(folder: session.workspaceURL, otherFolders: session.additionalRootURLs,
                                        outputs: outputs(of: session, in: model).map(\.url), named: named))
    }

    private func namedFiles(of session: SessionRecord, in model: AppModel) async -> RemoteNamedFiles {
        if projectionCaches[session.id] == nil { projectionCaches[session.id] = ConversationProjectionCache() }
        let index = namedFileIndexes[session.id] ?? RemoteNamedFileIndex()
        namedFileIndexes[session.id] = index
        return await index.files(of: presentation(of: session, in: model), folder: session.workspaceURL,
                                 home: NSHomeDirectory())
    }

    private func refreshGeneratedFiles(of session: SessionRecord, in model: AppModel) async {
        if await model.refreshGeneratedFiles(for: session) { cachedOutputs[session.id] = nil }
    }

    private func outputs(of session: SessionRecord, in model: AppModel) -> [SessionRailContent.Output] {
        if let cached = cachedOutputs[session.id] { return cached }
        let id = session.id
        let outputs = withObservationTracking {
            Self.outputs(of: session, in: model)
        } onChange: { [weak self] in
            Task { @MainActor in self?.cachedOutputs[id] = nil }
        }
        cachedOutputs[id] = outputs
        return outputs
    }

    static func outputs(of session: SessionRecord, in model: AppModel) -> [SessionRailContent.Output] {
        var codexChanges: [CodexChangeHandoff] = []
        var generatedFiles = model.generatedFilesBySessionID[session.id] ?? []
        if HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline,
           let state = model.codexPresentationBySessionID[session.id] {
            codexChanges = CodexWorkSurfaceProjection.changes(from: state, workspaceURL: session.workspaceURL)
            generatedFiles += SessionRailContent.generatedImages(in: state)
        }
        return SessionRailContent.outputs(entries: model.transcriptBySessionID[session.id] ?? [], codexChanges: codexChanges,
                                          generatedFiles: generatedFiles, workspaceURL: session.workspaceURL)
    }

    func itemDetail(taskID: String, itemID: String) async -> Result<RemoteItemDetail, RemoteError> {
        guard let model, let session = session(taskID) else { return .failure(RemoteError(.notFound)) }
        guard let item = item(itemID, in: presentation(of: session, in: model)) else { return .failure(RemoteError(.notFound)) }
        var detail = RemoteItemDetail()
        switch item.kind {
        case let .command(command):
            (detail.output, detail.outputTruncated) = Self.tail(command.output)
        case let .tool(tool):
            (detail.output, detail.outputTruncated) = Self.tail(tool.output)
            if let diff = tool.diff, let patch = ConversationFileChangeProjection.unifiedDiff(for: diff, workspaceURL: session.workspaceURL) {
                detail.diffs = [Self.diff(path: diff.path, patch: patch, counts: nil)]
            }
        case let .fileChange(change):
            let rows = change.placesRowsInWorkspace ? change.rows.map { $0.placed(in: session.workspaceURL) } : change.rows
            detail.diffs = rows.prefix(RemoteItemDetail.diffCount).compactMap { row in
                let patch = CodexFileChangeDiff.unifiedDiff(for: row.change, workspaceURL: nil)
                    ?? Self.patch(from: row.previewLines)
                return patch.map { Self.diff(path: row.displayPath, patch: $0, counts: row.lineCounts) }
            }
        default:
            break
        }
        guard detail.output != nil || !detail.diffs.isEmpty else { return .failure(RemoteError(.unavailable)) }
        return .success(detail)
    }

    private func item(_ itemID: String, in presentation: ConversationPresentation) -> ConversationItem? {
        guard itemID.hasPrefix("i:") else { return nil }
        for turn in presentation.turns {
            let items: [ConversationItem] = turn.prompt + turn.notices + turn.work + turn.answers
            if let item = items.first(where: { "i:\($0.id)" == itemID }) { return item }
        }
        return nil
    }

    private static func tail(_ output: String?) -> (String?, Bool) {
        guard let output, !output.isEmpty else { return (nil, false) }
        guard output.count > RemoteItemDetail.outputLimit else { return (output, false) }
        return (String(output.suffix(RemoteItemDetail.outputLimit)), true)
    }

    private static func diff(path: String, patch: String, counts: CodexFileChangeCardProjection.LineCounts?) -> RemoteDiff {
        let capped = RemoteText.capped(patch, RemoteItemDetail.diffLimit)
        return RemoteDiff(path: path, patch: capped.text, additions: counts?.additions, deletions: counts?.deletions,
                          truncated: capped.truncated ? true : nil)
    }

    private static func patch(from preview: CodexFileChangeCardProjection.Preview) -> String? {
        guard !preview.lines.isEmpty else { return nil }
        return preview.lines.map { line in
            switch line.kind {
            case .addition: "+" + line.text
            case .deletion: "-" + line.text
            case .context: " " + line.text
            case .separator: "@@"
            }
        }.joined(separator: "\n")
    }

    func suggestion(_ id: String, in session: SessionRecord) -> ConversationTaskSuggestion? {
        guard let model else { return nil }
        for turn in presentation(of: session, in: model).turns {
            for item in turn.work + turn.answers {
                if case let .taskSuggestion(suggestion) = item.kind, suggestion.id == id { return suggestion }
            }
        }
        return nil
    }

    func session(_ taskID: String) -> SessionRecord? {
        UUID(uuidString: taskID).flatMap(listedSession)
    }

    private func pendingRequest(_ requestID: String, in session: SessionRecord) -> ConversationRequest? {
        guard let model else { return nil }
        if let request = model.heldRequests(in: session.id).first(where: { $0.id == requestID }) {
            return request
        }
        return presentation(of: session, in: model).turns.lazy.flatMap(\.requests)
            .first { $0.id == requestID && $0.state == .pending }
    }

    func presentation(of session: SessionRecord, in model: AppModel) -> ConversationPresentation {
        let cache: ConversationProjectionCache
        if let existing = projectionCaches[session.id] {
            cache = existing
        } else {
            let created = ConversationProjectionCache()
            if watched.contains(session.id) { projectionCaches[session.id] = created }
            cache = created
        }
        if let state = Self.codexState(of: session, in: model) {
            var presentation = cache.codex(state, workspaceURL: session.workspaceURL, historySelection: nil)
            if session.sessionChain?.spansHarnesses == true {
                presentation.join(ChainedConversationTurns.others(of: model.transcript(for: session.id), chain: session.sessionChain,
                                                                  codex: state), by: cache)
            }
            presentation.keepChanges(to: model.harnessSwitchOwnTurns(of: session), by: cache)
            return presentation
        }
        var presentation = cache.transcript(
            model.transcript(for: session.id), harness: session.harness, status: session.status,
            latestTurnIsComplete: session.completionState == .completed)
        presentation.keepChanges(to: model.harnessSwitchOwnTurns(of: session), by: cache)
        return presentation
    }

    static func lastTurn(of session: SessionRecord, in model: AppModel) -> ReviewLastTurn {
        if HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline {
            return .offered(codexState(of: session, in: model).flatMap {
                CodexWorkSurfaceProjection.lastTurnDiff(from: $0, workspaceURL: session.workspaceURL)
            })
        }
        return .transcript(model.transcriptBySessionID[session.id] ?? [], harness: session.harness,
                           isRunning: session.status == .running || session.status == .waitingForApproval,
                           workspaceURL: session.workspaceURL)
    }

    static func codexState(of session: SessionRecord, in model: AppModel) -> CodexTaskState? {
        guard HarnessPresentationPolicy(harness: session.harness).usesCodexTimeline,
              let state = model.codexPresentationBySessionID[session.id], state.thread?.turns.isEmpty == false else { return nil }
        return state
    }
}

extension AppModelRemoteBridge {
    static func composerAction(followUp: RemoteFollowUpMode?, status: SessionStatus) -> CodexComposerAction {
        guard let followUp, status == .running || status == .waitingForApproval else { return .automatic }
        return followUp == .steer ? .steer : .queue
    }
}
