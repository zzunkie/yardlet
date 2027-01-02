import Foundation

actor CodexAdapter: HarnessAdapter, CodexCapabilityProviding, CodexPresentationProviding, CodexThreadReading, CodexProgramEnding, CodexComposerProviding, CodexConversationEditing, CodexTurnRecovering, CodexPendingServerRequestValidating, HarnessWorkspaceRootsConfiguring, HarnessInstructionSourceReporting, HarnessAgentToolConfiguring, HarnessYardletInstructionsConfiguring, HarnessBotSessionConfiguring, HarnessMCPServerStatusReading, HarnessInterruptedTurnContinuing, HarnessHistoryFreeSessionConfiguring, HarnessLaunchOptionConfiguring, CodexBackgroundTerminalControlling, HarnessTaskSightReceiving, HarnessSkillSwitching {
    private struct ApprovalContext: Sendable {
        let localSessionID: UUID
        let rpcID: CodexRPCID
        let method: String
        let requestedPermissions: JSONValue?
    }

    nonisolated let kind = HarnessKind.codex

    private let executableURL: URL
    private let runtimeCompatibility: CodexRuntimeCompatibility
    private let clientVersion: String
    private var transport: any CodexTransport
    private let makeTransport: @Sendable () -> any CodexTransport
    private var transportStopped = false
    private var sessionsStarting = 0
    private var unsubscribing: [String: Task<Void, Never>] = [:]
    private var accountResumes = Set<UUID>()
    private var checkingResumeWorkspaces: Set<UUID> = []

    func resumeTransferredThread(for id: UUID) {
        accountResumes.insert(id)
    }

    func releaseWriter(_ session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        guard resolvedActiveTurnID(for: session.localSessionID) == nil else { throw CodexAccountRollout.Failure.busy }
        _ = try await transport.request(CodexThreadTitle.unsubscribe(id: takeRequestID(), threadID: session.providerSessionID))
    }

    func requireWorkspaceConfirmation(onNextResumeOf id: UUID) {
        checkingResumeWorkspaces.insert(id)
    }
    private let projector = CodexEventProjector()
    private let activityProjector = CodexActivityProjector()
    private let capabilityProjector = CodexCapabilityProjector()
    private let taskDecoder = CodexTaskDecoder()
    private let taskReducer = CodexTaskReducer()

    private var transportEnded = false
    private var initialized = false
    private var initialization: Task<Void, Error>?
    private var initializationGeneration = 0
    private var reviewTurnIDByLocalSessionID: [UUID: String] = [:]
    private var notificationTask: Task<Void, Never>?
    private var nextRequestID: Int64 = 1
    private var handles: [UUID: HarnessSessionHandle] = [:]
    private var localSessionIDByThreadID: [String: UUID] = [:]
    private var activeTurnIDByLocalSessionID: [UUID: String] = [:]
    private var stoppingTurnIDs: [UUID: String] = [:]
    private var retryingSessionIDs = Set<UUID>()
    private var collaborationPresetByLocalSessionID: [UUID: CodexCollaborationPreset] = [:]
    private var modelOptions: [CodexModelOption]?
    private var modelOptionsFetchedAt: Date?
    private var modelOptionsLoad: Task<[CodexModelOption], Error>?
    private let modelCatalogTTL: TimeInterval
    private let now: @Sendable () -> Date
    private var modelSelectionByLocalSessionID: [UUID: CodexModelSelection] = [:]
    private var runLocationByLocalSessionID: [UUID: CodexRunLocation] = [:]
    private var additionalRootsByLocalSessionID: [UUID: [URL]] = [:]
    private let visualizationFolders: CodexVisualizationFolders?
    private var visualizationFoldersMadeByLocalSessionID: [UUID: [URL]] = [:]
    private var agentToolServerByLocalSessionID: [UUID: AgentToolServerLaunch] = [:]
    private var yardletInstructionsByLocalSessionID: [UUID: String] = [:]
    private var historyFreeSessionIDs = Set<UUID>()
    private var botPolicyByLocalSessionID: [UUID: HarnessBotSessionPolicy] = [:]
    private var instructionSourcesByLocalSessionID: [UUID: [String]] = [:]
    private var serverRequestContexts: [String: ApprovalContext] = [:]
    private var answeringRequestIDs: Set<String> = []
    private var eventChannel = HarnessEventChannel()
    private var presentationStateByLocalSessionID: [UUID: CodexTaskState] = [:]
    private var runtimeNoticesAwaitingTask: [(method: String, params: JSONValue)] = []
    private var presentationContinuations: [
        UUID: AsyncStream<CodexTaskState>.Continuation
    ] = [:]
    private var presentationSequenceByLocalSessionID: [UUID: UInt64] = [:]
    private var pendingPresentationPublicationByLocalSessionID: [UUID: CodexTaskState] = [:]
    private var presentationFlushes: [UUID: (due: ContinuousClock.Instant, task: Task<Void, Never>)] = [:]
    private var heldAnswerText: [UUID: (text: String, rawData: Data?, send: Task<Void, Never>)] = [:]

    private let namesNewThreads: Bool
    private var unnamedNewThreadSessionIDs = Set<UUID>()
    private var givenThreadTitles: [UUID: String] = [:]
    private var threadNamingTasks: [UUID: Task<Void, Never>] = [:]
    private var titleTurns: [String: TitleTurn] = [:]

    private struct TitleTurn {
        var finalMessage: String?
        var result: String??
        var continuation: CheckedContinuation<String?, Never>?
        var timeoutTask: Task<Void, Never>?
    }

    private let saysSkippedHooks: Bool
    private let toldNotices: ToldNotices
    private var sessionsAskedForHooks = Set<UUID>()
    private var skippedHooksToNote: [UUID: String] = [:]

    private let predictsNextMessages: Bool
    private let asksForNextMessageSuggestions: @Sendable () -> Bool
    private var appServerVersion: String?
    private var predictionRequestUnavailable = false
    private var modelProviderByLocalSessionID: [UUID: String] = [:]
    private var predictionBySessionID: [UUID: PendingPrediction] = [:]
    private var unseenSinceBySessionID: [UUID: Date] = [:]
    private var predictionTurns: [String: PredictionTurn] = [:]

    private struct PendingPrediction: Equatable {
        let id = UUID()
        let sourceTurnID: String
    }

    private struct PredictionTurn {
        let localSessionID: UUID
        var turnID: String?
        var streamedText = ""
        var finalMessage: String?
        var ended = false
        var result: String??
        var continuation: CheckedContinuation<String?, Never>?
        var timeoutTask: Task<Void, Never>?
    }

    init(
        executableURL: URL,
        runtimeCompatibility: CodexRuntimeCompatibility = .restorationBaseline,
        clientVersion: String = "0.0.1",
        transport: (any CodexTransport)? = nil,
        transportFactory: (@Sendable () -> any CodexTransport)? = nil,
        environmentManager: CodexEnvironmentManager? = nil,
        environmentScope: SessionEnvironmentScope = .native,
        modelCatalogTTL: TimeInterval = 300,
        now: @escaping @Sendable () -> Date = Date.init,
        namesNewThreads: Bool = false,
        predictsNextMessages: Bool = false,
        saysSkippedHooks: Bool = false,
        toldNotices: ToldNotices = ToldNotices(),
        asksForNextMessageSuggestions: @escaping @Sendable () -> Bool = { NextMessageSuggestionPreference.isOn() },
        resourceOwner: TaskResourceOwner? = nil,
        visualizationFolders: CodexVisualizationFolders? = nil
    ) {
        let executableURL = executableURL.standardizedFileURL
        self.visualizationFolders = visualizationFolders
        self.executableURL = executableURL
        self.runtimeCompatibility = runtimeCompatibility
        self.clientVersion = clientVersion
        self.modelCatalogTTL = modelCatalogTTL
        self.now = now
        self.namesNewThreads = namesNewThreads
        self.predictsNextMessages = predictsNextMessages
        self.saysSkippedHooks = saysSkippedHooks
        self.toldNotices = toldNotices
        self.asksForNextMessageSuggestions = asksForNextMessageSuggestions
        if let transportFactory {
            makeTransport = transportFactory
        } else if let transport {
            makeTransport = { transport }
        } else {
            makeTransport = {
                CodexProcessTransport(
                    executableURL: executableURL,
                    environmentManager: environmentManager,
                    environmentScope: environmentScope,
                    resourceOwner: resourceOwner
                )
            }
        }
        self.transport = makeTransport()
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        guard ExecutableLookup.current.isProgram(executableURL) else {
            throw HarnessAdapterError.runtimeNotFound(executableURL)
        }

        let versionOutput = try await readVersion()
        guard runtimeCompatibility.accepts(versionOutput: versionOutput) else {
            throw HarnessAdapterError.unsupportedRuntime(version: versionOutput)
        }

        let attributes = try FileManager.default.attributesOfItem(
            atPath: executableURL.path(percentEncoded: false)
        )
        let size = attributes[.size] as? NSNumber
        let modifiedAt = attributes[.modificationDate] as? Date
        let fingerprint = [
            executableURL.path(percentEncoded: false),
            versionOutput,
            size?.stringValue ?? "unknown-size",
            modifiedAt.map { String($0.timeIntervalSince1970) } ?? "unknown-mtime"
        ].joined(separator: "|")

        return HarnessRuntimeDescriptor(
            harness: .codex,
            executableURL: executableURL,
            version: versionOutput,
            capabilities: HarnessCapabilities(
                canResume: true,
                canInterrupt: true,
                hasStructuredPermissions: true,
                hasStructuredActivities: true,
                hasPlans: true,
                acceptsImages: true,
                hasSubagents: true
            ),
            fingerprint: fingerprint
        )
    }

    func setLaunchOptions(_ options: [String: String], for localSessionID: UUID) {
        let location = CodexRunLocation.restored(from: options)
        if location == .askForApproval {
            runLocationByLocalSessionID.removeValue(forKey: localSessionID)
        } else {
            runLocationByLocalSessionID[localSessionID] = location
        }
        collaborationPresetByLocalSessionID[localSessionID] = CodexCollaborationPreset.restored(from: options)
    }

    func setAdditionalWorkspaceRoots(_ roots: [URL], for localSessionID: UUID) {
        if roots.isEmpty {
            additionalRootsByLocalSessionID.removeValue(forKey: localSessionID)
        } else {
            additionalRootsByLocalSessionID[localSessionID] = roots.map(\.standardizedFileURL)
        }
    }

    func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) {
        agentToolServerByLocalSessionID[localSessionID] = server
    }

    func setYardletInstructions(_ instructions: YardletInstructionsDelivery?, for localSessionID: UUID) {
        yardletInstructionsByLocalSessionID[localSessionID] = instructions?.text
    }

    private func threadOverrides(for localSessionID: UUID, workspaceURL: URL) async throws
        -> (config: JSONValue?, developerInstructions: String?) {
        let server = agentToolServerByLocalSessionID[localSessionID]?.codexConfig
        let text = yardletInstructionsByLocalSessionID[localSessionID]
        let policy = botPolicyByLocalSessionID[localSessionID]
        let needsPlanDefault = appServerVersion.flatMap(HarnessRuntimeVersion.init).map {
            ($0.major, $0.minor, $0.patch) >= (0, 152, 0)
        } ?? false
        guard text != nil || needsPlanDefault || policy != nil,
              let response = try? await transport.request(
                CodexProtocol.readConfig(id: takeRequestID(), workspaceURL: workspaceURL, includeLayers: false)),
              response.error == nil, let configuration = response.result?["config"]?.objectValue else {
            if policy != nil { throw HarnessAdapterError.invalidProviderEvent("Codex did not report its settings for a bot session") }
            return (Self.applying(policy, mcpServers: [], to: server), nil)
        }
        let instructions = text.map {
            YardletInstructionsLaunch.codexDeveloperInstructions(
                configured: configuration["developer_instructions"]?.stringValue, yardlet: $0)
        }
        let key = "tools.update_plan.enabled"
        var config = server
        if needsPlanDefault, let origins = response.result?["origins"]?.objectValue,
           origins[key] == nil, origins["tools.update_plan"] == nil {
            var object = config?.objectValue ?? [:]
            object[key] = .bool(true)
            config = .object(object)
        }
        let ownServers = Set(server?["mcp_servers"]?.objectValue?.keys.map { $0 } ?? [])
        let servers = CodexThreadTitle.mcpServerNames(fromConfig: response.result).filter { !ownServers.contains($0) }
        return (Self.applying(policy, mcpServers: servers, to: config), instructions)
    }

    private static func applying(_ policy: HarnessBotSessionPolicy?, mcpServers: [String], to config: JSONValue?) -> JSONValue? {
        guard let policy else { return config }
        var object = config?.objectValue ?? [:]
        HarnessBotLaunch.codexConfig(policy, mcpServers: mcpServers, into: &object)
        return .object(object)
    }

    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) -> Bool {
        guard handles[localSessionID] == nil else { return false }
        botPolicyByLocalSessionID[localSessionID] = policy
        if policy.readsOnly || policy.withoutTools { runLocationByLocalSessionID[localSessionID] = .readOnly }
        return true
    }

    func keepNoHistory(for localSessionID: UUID) -> Bool {
        guard handles[localSessionID] == nil else { return false }
        historyFreeSessionIDs.insert(localSessionID)
        return true
    }

    func instructionSources(for localSessionID: UUID) -> [String]? {
        instructionSourcesByLocalSessionID[localSessionID]
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        try await startingSession { try await createThread(request) }
    }

    func resumeSession(
        providerSessionID: String,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> HarnessSessionHandle {
        try await startingSession {
            try await resumeThread(providerSessionID, localSessionID: localSessionID, workspaceURL: workspaceURL)
        }
    }

    private func startingSession(
        _ start: () async throws -> HarnessSessionHandle
    ) async throws -> HarnessSessionHandle {
        sessionsStarting += 1
        defer { sessionsStarting -= 1 }
        return try await start()
    }

    private func createThread(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        try await ensureInitialized()
        let overrides = try await threadOverrides(for: request.localSessionID, workspaceURL: request.workspaceURL)
        let response = try await transport.request(
            CodexProtocol.startThread(
                id: takeRequestID(),
                workspaceURL: request.workspaceURL,
                additionalRoots: additionalRootsByLocalSessionID[request.localSessionID] ?? [],
                config: overrides.config,
                ephemeral: historyFreeSessionIDs.contains(request.localSessionID),
                developerInstructions: overrides.developerInstructions,
                runLocation: runLocationByLocalSessionID[request.localSessionID] ?? .askForApproval
            )
        )
        let threadID = try threadID(from: response)
        captureInstructionSources(response.result, for: request.localSessionID)
        let handle = HarnessSessionHandle(
            harness: .codex,
            localSessionID: request.localSessionID,
            providerSessionID: threadID,
            workspaceURL: request.workspaceURL.standardizedFileURL
        )
        register(handle)
        captureModelSelection(response.result, for: request.localSessionID)
        applySnapshot(response.result?["thread"], for: request.localSessionID)
        emit(.sessionStarted(handle), for: request.localSessionID)
        emit(.sessionStatusChanged(.ready), for: request.localSessionID)
        if namesNewThreads, !historyFreeSessionIDs.contains(request.localSessionID) {
            unnamedNewThreadSessionIDs.insert(request.localSessionID)
            if let title = request.title { giveThreadTitle(title, for: request.localSessionID) }
        }

        if let prompt = request.initialPrompt, !prompt.isEmpty {
            try await send(prompt, to: handle)
        }
        return handle
    }

    private func resumeThread(
        _ providerSessionID: String,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> HarnessSessionHandle {
        let transferred = accountResumes.remove(localSessionID) != nil
        let checksWorkspace = checkingResumeWorkspaces.remove(localSessionID) != nil
        if let closing = unsubscribing[providerSessionID] { await closing.value }
        try await ensureInitialized()
        let additionalRoots = additionalRootsByLocalSessionID[localSessionID] ?? []
        let overrides = try await threadOverrides(for: localSessionID, workspaceURL: workspaceURL)
        let runLocation = runLocationByLocalSessionID[localSessionID] ?? .askForApproval
        let response: CodexRPCIncomingMessage
        do {
            response = try await resumeWithPaging(
                providerSessionID, workspaceURL: workspaceURL, additionalRoots: additionalRoots,
                config: overrides.config, developerInstructions: overrides.developerInstructions, runLocation: runLocation)
        } catch let failure as CodexRPCRequestFailure where failure.isThreadWriterConflict {
            throw CodexThreadHeldElsewhere(providerMessage: failure.localizedDescription)
        } catch let failure as CodexRPCRequestFailure where failure.isArchivedThread {
            throw CodexThreadArchived(providerMessage: failure.localizedDescription)
        }
        let resumedThreadID = try threadID(from: response)
        if transferred || checksWorkspace {
            let reported = response.result?["cwd"]?.stringValue
            let matchesWorkspace = !checksWorkspace || reported.map {
                PathRules.current.isAbsolute($0)
                    && Project.isSamePath(URL(filePath: $0).resolvingSymlinksInPath(), workspaceURL.resolvingSymlinksInPath())
            } == true
            guard resumedThreadID == providerSessionID, matchesWorkspace else {
                if !handles.values.contains(where: { $0.providerSessionID == resumedThreadID }) {
                    _ = try? await transport.request(CodexThreadTitle.unsubscribe(id: takeRequestID(), threadID: resumedThreadID))
                }
                if transferred { throw CodexAccountRollout.Failure.unsafe }
                throw CancellationError()
            }
        }
        captureInstructionSources(response.result, for: localSessionID)
        let handle = HarnessSessionHandle(
            harness: .codex,
            localSessionID: localSessionID,
            providerSessionID: resumedThreadID,
            workspaceURL: workspaceURL.standardizedFileURL
        )
        register(handle)
        captureModelSelection(response.result, for: localSessionID)
        applyResumeResult(response.result, for: localSessionID)
        await hydrateResumeItemHistory(for: handle)
        emit(.sessionStarted(handle), for: localSessionID)
        emit(
            .sessionStatusChanged(
                activeTurnIDByLocalSessionID[localSessionID] == nil ? .ready : .running
            ),
            for: localSessionID
        )
        return handle
    }

    private func resumeWithPaging(_ threadID: String, workspaceURL: URL, additionalRoots: [URL],
                                  config: JSONValue?, developerInstructions: String?,
                                  runLocation: CodexRunLocation) async throws -> CodexRPCIncomingMessage {
        func request(page: JSONValue?) -> CodexRPCRequest {
            CodexProtocol.resumeThread(id: takeRequestID(), threadID: threadID, workspaceURL: workspaceURL,
                excludeTurns: page != nil, initialTurnsPage: page, additionalRoots: additionalRoots,
                config: config, developerInstructions: developerInstructions, runLocation: runLocation)
        }
        do {
            return try await transport.request(request(page: .object([
                "sortDirection": .string("desc"), "itemsView": .string("full"), "limit": .integer(3)
            ])))
        } catch let failure as CodexRPCRequestFailure where !failure.isThreadWriterConflict && !failure.isArchivedThread {
            return try await transport.request(request(page: nil))
        }
    }

    private func hydrateResumeItemHistory(for session: HarnessSessionHandle) async {
        do {
            let response = try await transport.request(
                CodexProtocol.listItems(
                    id: takeRequestID(),
                    threadID: session.providerSessionID,
                    limit: 100
                )
            )
            let page = taskDecoder.itemPage(from: response.result)
            guard !page.entries.isEmpty else { return }
            var state = presentationStateByLocalSessionID[session.localSessionID] ?? .empty
            let loadedTurnIDs = Set(state.thread?.turns.map(\.id) ?? [])
            let loadedPage = CodexItemPage(
                entries: page.entries.filter { loadedTurnIDs.contains($0.turnID) },
                nextCursor: page.nextCursor,
                backwardsCursor: page.backwardsCursor
            )
            guard !loadedPage.entries.isEmpty else { return }
            taskReducer.mergeItemPage(loadedPage, into: &state)
            publish(state, for: session.localSessionID)
        } catch {
        }
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        try await submit(
            CodexComposerDraft(inputs: [.text(prompt)]),
            submission: .start,
            to: session
        )
    }

    func submit(
        _ draft: CodexComposerDraft,
        submission: CodexTurnSubmission,
        to session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        guard !draft.isEmpty else { return }
        switch submission {
        case .start:
            let response = try await startTurn(in: session, input: draft.inputs)
            guard let turnID = response.result?["turn"]?["id"]?.stringValue else {
                throw HarnessAdapterError.invalidProviderEvent("turn/start response is missing turn.id")
            }
            activeTurnIDByLocalSessionID[session.localSessionID] = turnID
            let given = givenThreadTitles.removeValue(forKey: session.localSessionID)
            if unnamedNewThreadSessionIDs.remove(session.localSessionID) != nil {
                let request = CodexThreadTitle.request(from: draft.inputs)
                if given != nil || request != nil {
                    threadNamingTasks[session.localSessionID] = Task { [weak self] in
                        await self?.nameThread(given, from: request ?? "", for: session)
                    }
                }
            }
        case let .steer(expectedTurnID):
            guard resolvedActiveTurnID(for: session.localSessionID) == expectedTurnID else {
                throw HarnessAdapterError.invalidProviderEvent("Codex active turn changed before steer")
            }
            _ = try await transport.request(
                CodexProtocol.steerTurn(
                    id: takeRequestID(),
                    threadID: session.providerSessionID,
                    expectedTurnID: expectedTurnID,
                    input: draft.inputs
                )
            )
        }
        emitPostServerResponseStatus(for: session.localSessionID)
    }

    private func startTurn(
        in session: HarnessSessionHandle,
        input: [CodexUserInput],
        turnTrigger: String? = nil
    ) async throws -> CodexRPCIncomingMessage {
        let localSessionID = session.localSessionID
        let runLocation = runLocationByLocalSessionID[localSessionID] ?? .askForApproval
        finishVisualizationFolders(for: localSessionID)
        let visualization = runLocation.writesWorkspace
            ? visualizationFolders?.prepare(threadID: session.providerSessionID) : nil
        if let visualization { visualizationFoldersMadeByLocalSessionID[localSessionID] = visualization.made }
        do {
            let response = try await transport.request(CodexProtocol.startTurn(
                id: takeRequestID(), threadID: session.providerSessionID, input: input,
                collaborationPreset: collaborationPresetByLocalSessionID[localSessionID],
                runLocation: runLocation,
                modelSelection: modelSelectionByLocalSessionID[localSessionID],
                turnTrigger: turnTrigger,
                runtimeWorkspaceRoots: visualization.map {
                    [session.workspaceURL] + (additionalRootsByLocalSessionID[localSessionID] ?? []) + [$0.folder]
                }))
            askForSkippedHooks(in: session)
            return response
        } catch {
            finishVisualizationFolders(for: localSessionID)
            throw error
        }
    }

    private func askForSkippedHooks(in session: HarnessSessionHandle) {
        let localSessionID = session.localSessionID
        guard saysSkippedHooks, botPolicyByLocalSessionID[localSessionID] == nil,
              !historyFreeSessionIDs.contains(localSessionID),
              sessionsAskedForHooks.insert(localSessionID).inserted else { return }
        Task { [weak self] in await self?.saySkippedHooks(in: session) }
    }

    private func saySkippedHooks(in session: HarnessSessionHandle) async {
        let localSessionID = session.localSessionID
        let response = try? await transport.request(
            CodexProtocol.listHooks(id: takeRequestID(), workspaceURL: session.workspaceURL))
        guard handles[localSessionID] == session, let skipped = CodexSkippedHooks(response?.result),
              toldNotices.state(of: .skippedHooks, for: localSessionID) != skipped.mark else { return }
        skippedHooksToNote[localSessionID] = skipped.mark
        applyRuntimeNotice(method: "configWarning", params: skipped.notice, to: session)
    }

    private func noteSkippedHooks(shownIn state: CodexTaskState, for localSessionID: UUID) {
        guard state.thread != nil, state.pendingNotices.isEmpty,
              let mark = skippedHooksToNote.removeValue(forKey: localSessionID) else { return }
        toldNotices.note(mark, of: .skippedHooks, for: localSessionID)
    }

    private func finishVisualizationFolders(for localSessionID: UUID) {
        guard let made = visualizationFoldersMadeByLocalSessionID.removeValue(forKey: localSessionID) else { return }
        visualizationFolders?.finish(made: made)
    }

    func activeTurnID(for session: HarnessSessionHandle) -> String? {
        resolvedActiveTurnID(for: session.localSessionID)
    }

    func answerablePendingServerRequestIDs(
        _ requests: [CodexPendingServerRequest],
        for session: HarnessSessionHandle
    ) -> Set<String> {
        Set(requests.compactMap { request in
            guard let context = serverRequestContexts[request.id],
                  context.localSessionID == session.localSessionID,
                  context.method == request.method,
                  let liveRequest = presentationStateByLocalSessionID[session.localSessionID]?
                    .serverRequestsByID[request.id],
                  liveRequest.method == request.method,
                  liveRequest.threadID == request.threadID,
                  liveRequest.turnID == request.turnID,
                  liveRequest.itemID == request.itemID,
                  case .pending = liveRequest.resolution else { return nil }
            return request.id
        })
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        stoppingTurnIDs[session.localSessionID] = resolvedActiveTurnID(for: session.localSessionID)
        let declined = await declinePendingServerRequests(for: session.localSessionID)
        guard let turnID = resolvedActiveTurnID(for: session.localSessionID) else {
            if declined { emitPostServerResponseStatus(for: session.localSessionID) }
            return
        }
        stoppingTurnIDs[session.localSessionID] = turnID
        do {
            _ = try await transport.request(
                CodexProtocol.interruptTurn(
                    id: takeRequestID(),
                    threadID: session.providerSessionID,
                    turnID: turnID
                )
            )
        } catch let failure as CodexRPCRequestFailure where failure.isNoActiveTurn {
            return
        } catch HarnessAdapterError.processExited {
            return
        } catch {
            if stoppingTurnIDs[session.localSessionID] == turnID {
                stoppingTurnIDs.removeValue(forKey: session.localSessionID)
            }
            throw error
        }
    }

    private func isAnswered(_ requestID: String, in localSessionID: UUID) -> Bool {
        if answeringRequestIDs.contains(requestID) { return true }
        guard serverRequestContexts[requestID] == nil,
              let request = presentationStateByLocalSessionID[localSessionID]?.serverRequestsByID[requestID]
        else { return false }
        return request.resolution != .pending
    }

    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        guard let context = serverRequestContexts[permissionRequestID],
              context.localSessionID == session.localSessionID else {
            if isAnswered(permissionRequestID, in: session.localSessionID) { throw HarnessRequestAlreadyAnswered() }
            throw HarnessAdapterError.invalidProviderEvent(
                "Unknown or already-resolved permission request"
            )
        }

        let result: JSONValue
        switch context.method {
        case "item/permissions/requestApproval":
            result = .object([
                "permissions": decision == .allow
                    ? (context.requestedPermissions ?? .object([:]))
                    : .object([:]),
                "scope": .string("turn")
            ])
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
             "applyPatchApproval", "execCommandApproval":
            result = .object([
                "decision": .string(decision == .allow ? "accept" : "decline")
            ])
        default:
            throw HarnessAdapterError.capabilityUnavailable(
                "Codex request cannot be answered by the permission control"
            )
        }

        try await answer(permissionRequestID, with: result, context: context)
        var state = presentationStateByLocalSessionID[session.localSessionID] ?? .empty
        if taskReducer.resolveServerRequest(
            id: permissionRequestID,
            response: result,
            in: &state
        ) {
            publish(state, for: session.localSessionID)
        }
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
    }

    func respond(
        to serverRequestID: String,
        response: CodexServerRequestResponse,
        in session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        guard let context = serverRequestContexts[serverRequestID],
              context.localSessionID == session.localSessionID else {
            if isAnswered(serverRequestID, in: session.localSessionID) { throw HarnessRequestAlreadyAnswered() }
            throw HarnessAdapterError.invalidProviderEvent(
                "Unknown or already-resolved Codex server request"
            )
        }
        guard let result = response.result(for: context.method) else {
            throw HarnessAdapterError.capabilityUnavailable(
                "Response does not match Codex server request method (context.method)"
            )
        }
        try await answer(serverRequestID, with: result, context: context)
        var state = presentationStateByLocalSessionID[session.localSessionID] ?? .empty
        if taskReducer.resolveServerRequest(
            id: serverRequestID,
            response: result,
            in: &state
        ) {
            publish(state, for: session.localSessionID)
        }
        emitPostServerResponseStatus(for: session.localSessionID)
    }

    private func answer(_ requestID: String, with result: JSONValue, context: ApprovalContext) async throws {
        serverRequestContexts.removeValue(forKey: requestID)
        answeringRequestIDs.insert(requestID)
        defer { answeringRequestIDs.remove(requestID) }
        do {
            try await transport.sendResponse(CodexRPCResponse(id: context.rpcID, result: result))
        } catch {
            if !transportEnded, handles[context.localSessionID] != nil, serverRequestContexts[requestID] == nil {
                serverRequestContexts[requestID] = context
            }
            throw error
        }
    }

    static func stopAnswer(for method: String) -> CodexServerRequestResponse? {
        switch method {
        case "item/commandExecution/requestApproval": .command(.decline)
        case "item/fileChange/requestApproval": .fileChange(.decline)
        case "item/permissions/requestApproval":
            .permissions(permissions: .object([:]), scope: .turn, strictAutoReview: nil)
        case "item/tool/requestUserInput": .toolUserInput(answers: [:])
        case "mcpServer/elicitation/request": .mcpElicitation(action: .decline)
        default: nil
        }
    }

    private func dropSettledRequests(in state: CodexTaskState, for localSessionID: UUID) {
        serverRequestContexts = serverRequestContexts.filter { id, context in
            guard context.localSessionID == localSessionID, let request = state.serverRequestsByID[id] else { return true }
            return request.resolution == .pending
        }
    }

    private func declinePendingServerRequests(for localSessionID: UUID) async -> Bool {
        let pending = serverRequestContexts
            .filter { $0.value.localSessionID == localSessionID }
            .sorted { $0.key < $1.key }
        var declined = false
        for (requestID, context) in pending {
            guard serverRequestContexts[requestID] != nil,
                  let result = Self.stopAnswer(for: context.method)?.result(for: context.method),
                  (try? await answer(requestID, with: result, context: context)) != nil else { continue }
            var state = presentationStateByLocalSessionID[localSessionID] ?? .empty
            if taskReducer.resolveServerRequest(id: requestID, response: result, in: &state) {
                publish(state, for: localSessionID)
            }
            declined = true
        }
        return declined
    }

    private func emitPostServerResponseStatus(for localSessionID: UUID) {
        emit(
            .sessionStatusChanged(
                resolvedActiveTurnID(for: localSessionID) == nil ? .ready : .running
            ),
            for: localSessionID
        )
    }

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        let stream = eventChannel.subscribe(to: session.localSessionID)
        if transportEnded { eventChannel.finish(session.localSessionID) }
        return stream
    }

    func presentationState(for session: HarnessSessionHandle) throws -> CodexTaskState {
        try requireRegistered(session)
        return presentationStateByLocalSessionID[session.localSessionID] ?? .empty
    }

    func refreshPresentationState(
        for session: HarnessSessionHandle
    ) async throws -> CodexTaskState {
        try requireRegistered(session)
        let response = try await transport.request(
            CodexProtocol.readThread(
                id: takeRequestID(),
                threadID: session.providerSessionID,
                includeTurns: true
            )
        )
        guard let thread = response.result?["thread"] else {
            throw HarnessAdapterError.invalidProviderEvent(
                "thread/read response is missing thread"
            )
        }
        applySnapshot(thread, for: session.localSessionID)
        return presentationStateByLocalSessionID[session.localSessionID] ?? .empty
    }

    func readThreadPresentation(threadID: String, newestTurns: Int64?) async throws -> CodexTaskState {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.readThread(id: takeRequestID(), threadID: threadID, includeTurns: newestTurns == nil)
        )
        var state = CodexTaskState.empty
        guard let thread = response.result?["thread"], thread["id"]?.stringValue == threadID,
              taskReducer.applySnapshot(thread, to: &state) else {
            throw HarnessAdapterError.invalidProviderEvent("thread/read response is missing thread")
        }
        guard let newestTurns else { return state }
        let page = try await readThreadTurns(threadID: threadID, cursor: nil, limit: newestTurns)
        taskReducer.mergeTurnPage(page, into: &state)
        return state
    }

    func readThreadTurns(threadID: String, cursor: String?, limit: Int64) async throws -> CodexTurnPage {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.listTurns(id: takeRequestID(), threadID: threadID, cursor: cursor, limit: limit,
                                    sortDirection: "desc")
        )
        return chronologicalPage(fromDescending: taskDecoder.turnPage(from: response.result))
    }

    func loadTurns(
        for session: HarnessSessionHandle,
        cursor: String?,
        limit: Int64?
    ) async throws -> CodexTurnPage {
        try requireRegistered(session)
        let response = try await transport.request(
            CodexProtocol.listTurns(
                id: takeRequestID(),
                threadID: session.providerSessionID,
                cursor: cursor,
                limit: limit,
                sortDirection: "desc"
            )
        )
        let page = chronologicalPage(fromDescending: taskDecoder.turnPage(from: response.result))
        var state = presentationStateByLocalSessionID[session.localSessionID] ?? .empty
        taskReducer.mergeTurnPage(page, prepending: cursor != nil, into: &state)
        syncActiveTurnID(from: state, for: session.localSessionID)
        publish(state, for: session.localSessionID)
        return page
    }

    func loadItems(
        for session: HarnessSessionHandle,
        turnID: String?,
        cursor: String?,
        limit: Int64?
    ) async throws -> CodexItemPage {
        try requireRegistered(session)
        let response = try await transport.request(
            CodexProtocol.listItems(
                id: takeRequestID(),
                threadID: session.providerSessionID,
                turnID: turnID,
                cursor: cursor,
                limit: limit
            )
        )
        let page = taskDecoder.itemPage(from: response.result)
        var state = presentationStateByLocalSessionID[session.localSessionID] ?? .empty
        taskReducer.mergeItemPage(page, into: &state)
        publish(state, for: session.localSessionID)
        return page
    }

    func presentationStates(
        for session: HarnessSessionHandle
    ) async throws -> AsyncStream<CodexTaskState> {
        try requireRegistered(session)
        let pair = AsyncStream<CodexTaskState>.makeStream(bufferingPolicy: .bufferingNewest(1))
        pair.continuation.yield(
            presentationStateByLocalSessionID[session.localSessionID] ?? .empty
        )
        presentationContinuations[session.localSessionID]?.finish()
        presentationContinuations[session.localSessionID] = pair.continuation
        if transportEnded { pair.continuation.finish() }
        return pair.stream
    }

    private func captureModelSelection(_ result: JSONValue?, for sessionID: UUID) {
        if let provider = result?["modelProvider"]?.stringValue {
            modelProviderByLocalSessionID[sessionID] = provider
        }
        guard let model = result?["model"]?.stringValue else { return }
        modelSelectionByLocalSessionID[sessionID] = CodexModelSelection(
            model: model, reasoningEffort: result?["reasoningEffort"]?.stringValue,
            serviceTier: result?["serviceTier"]?.stringValue
        )
    }

    private func captureInstructionSources(_ result: JSONValue?, for sessionID: UUID) {
        guard let values = result?["instructionSources"]?.arrayValue else { return }
        instructionSourcesByLocalSessionID[sessionID] = values.compactMap(\.stringValue)
    }

    func modelCatalog(for session: HarnessSessionHandle) async throws -> CodexModelCatalog {
        try requireRegistered(session)
        return CodexModelCatalog(
            models: try await loadModelOptions(),
            selection: modelSelectionByLocalSessionID[session.localSessionID]
        )
    }

    func modelsIfRunning() async throws -> [CodexModelOption]? {
        guard initialized, !transportStopped, !transportEnded else { return nil }
        return try await loadModelOptions(forceRefresh: true)
    }

    private var currentModelOptions: [CodexModelOption]? {
        guard let fetched = modelOptionsFetchedAt, now().timeIntervalSince(fetched) < modelCatalogTTL else { return nil }
        return modelOptions
    }

    private func loadModelOptions(forceRefresh: Bool = false) async throws -> [CodexModelOption] {
        if let modelOptionsLoad { return try await modelOptionsLoad.value }
        if !forceRefresh, let currentModelOptions { return currentModelOptions }
        let generation = initializationGeneration
        let load = Task { try await fetchModelOptions(generation: generation) }
        modelOptionsLoad = load
        return try await load.value
    }

    private func fetchModelOptions(generation: Int) async throws -> [CodexModelOption] {
        defer { if generation == initializationGeneration { modelOptionsLoad = nil } }
        var options: [CodexModelOption] = []
        var cursor: String?
        var seenCursors = Set<String>()
        repeat {
            try requireCurrentInitialization(generation)
            var params: [String: JSONValue] = ["includeHidden": .bool(false), "limit": .integer(100)]
            if let cursor { params["cursor"] = .string(cursor) }
            let response = try await transport.request(CodexRPCRequest(
                id: takeRequestID(), method: "model/list", params: .object(params)
            ))
            CodexModelList.append(page: response.result, to: &options)
            cursor = response.result?["nextCursor"]?.stringValue
            if let cursor, !seenCursors.insert(cursor).inserted {
                throw HarnessAdapterError.invalidProviderEvent("Repeated Codex model catalog cursor")
            }
        } while cursor != nil
        try requireCurrentInitialization(generation)
        modelOptionsFetchedAt = now()
        modelOptions = options
        return options
    }

    func selectModel(_ selection: CodexModelSelection, for session: HarnessSessionHandle) async throws -> CodexModelCatalog {
        try requireRegistered(session)
        func supports(_ models: [CodexModelOption]) -> Bool {
            guard let model = models.first(where: { $0.model == selection.model }) else { return false }
            if let effort = selection.reasoningEffort, !model.supportedReasoningEfforts.contains(effort) { return false }
            guard let tier = selection.serviceTier, tier != "default" else { return true }
            return model.serviceTiers?.contains { $0.id == tier } == true
        }
        let models: [CodexModelOption]
        if modelOptionsLoad == nil, let cached = currentModelOptions, supports(cached) {
            models = cached
        } else {
            models = try await loadModelOptions(forceRefresh: true)
            try requireRegistered(session)
            guard supports(models) else {
                throw HarnessAdapterError.invalidProviderEvent("Unsupported Codex model or reasoning effort")
            }
        }
        modelSelectionByLocalSessionID[session.localSessionID] = selection
        return CodexModelCatalog(models: models, selection: selection)
    }

    func collaborationModes() async throws -> [CodexCollaborationPreset] {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.collaborationModes(id: takeRequestID())
        )
        return capabilityProjector.modes(from: response.result)
    }

    func mcpServers(for session: HarnessSessionHandle) async throws -> [HarnessMCPServerStatus] {
        try requireRegistered(session)
        try await ensureInitialized()
        var servers: [HarnessMCPServerStatus] = []
        var cursor: String?
        var seenCursors = Set<String>()
        repeat {
            let response = try await transport.request(CodexRPCRequest(
                id: takeRequestID(), method: "mcpServerStatus/list",
                params: CodexMCPServers.listParams(threadID: session.providerSessionID, cursor: cursor)
            ))
            let page = CodexMCPServers.decode(response.result ?? .null)
            servers += page.servers
            cursor = page.nextCursor
        } while cursor.map { seenCursors.insert($0).inserted } == true
        return servers
    }

    func reportedMCPServers(for localSessionID: UUID) async -> [HarnessMCPServerStatus]? { nil }

    func skills(in workspaceURL: URL) async throws -> [CodexSkillSummary] {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.skills(id: takeRequestID(), workspaceURL: workspaceURL)
        )
        return capabilityProjector.skills(from: response.result)
    }

    func setSkill(at path: String, enabled: Bool) async throws {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.writeSkillConfig(id: takeRequestID(), path: path, enabled: enabled)
        )
        if let effective = response.result?["effectiveEnabled"]?.boolValue, effective != enabled {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Codex settings keep this skill as it was"))
        }
    }

    func accountRateLimits() async throws -> CodexAccountRateLimits {
        try await ensureInitialized()
        let response = try await transport.request(CodexProtocol.accountRateLimits(id: takeRequestID()))
        return CodexAccountRateLimits(response: response.result)
    }

    func plugins(in workspaceURL: URL) async throws -> [CodexPluginSummary] {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.plugins(id: takeRequestID(), workspaceURL: workspaceURL)
        )
        return capabilityProjector.plugins(from: response.result)
    }

    func recentThreads(in workspaceURL: URL) async throws -> [CodexThreadSummary] {
        try await recentThreadsPage(in: workspaceURL, cursor: nil, limit: 30).threads
    }

    func recentThreadsPage(
        in workspaceURL: URL,
        cursor: String?,
        limit: Int64
    ) async throws -> CodexRecentThreadsPage {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.recentThreads(
                id: takeRequestID(),
                workspaceURL: workspaceURL,
                cursor: cursor,
                limit: limit
            )
        )
        let page = capabilityProjector.recentThreadsPage(from: response.result)
        return CodexRecentThreadsPage(threads: page.threads.filter { $0.isIn(workspaceURL) }, nextCursor: page.nextCursor)
    }

    func interactiveThreadsPage(cursor: String?, limit: Int64) async throws -> CodexRecentThreadsPage {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.interactiveThreads(id: takeRequestID(), cursor: cursor, limit: limit)
        )
        return capabilityProjector.interactiveThreadsPage(from: response.result)
    }

    func archivedInteractiveThreadsPage(cursor: String?, limit: Int64) async throws -> CodexRecentThreadsPage {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.interactiveThreads(id: takeRequestID(), cursor: cursor, limit: limit, archived: true)
        )
        return capabilityProjector.interactiveThreadsPage(from: response.result)
    }

    func searchThreads(
        in workspaceURL: URL,
        searchTerm: String,
        cursor: String?,
        limit: Int64
    ) async throws -> CodexThreadSearchPage {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.searchThreads(
                id: takeRequestID(),
                searchTerm: searchTerm,
                cursor: cursor,
                limit: limit
            )
        )
        let page = capabilityProjector.searchPage(from: response.result)
        return CodexThreadSearchPage(matches: page.matches.filter { $0.thread.isIn(workspaceURL) }, nextCursor: page.nextCursor)
    }

    func searchOccurrences(
        threadID: String,
        searchTerm: String,
        cursor: String?,
        limit: Int64
    ) async throws -> CodexThreadSearchOccurrencesPage {
        try await ensureInitialized()
        let response = try await transport.request(
            CodexProtocol.searchOccurrences(
                id: takeRequestID(),
                threadID: threadID,
                searchTerm: searchTerm,
                cursor: cursor,
                limit: limit
            )
        )
        return capabilityProjector.searchOccurrencesPage(from: response.result)
    }

    func setThreadName(_ name: String, for session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("Task title cannot be empty")
            )
        }
        unnamedNewThreadSessionIDs.remove(session.localSessionID)
        givenThreadTitles.removeValue(forKey: session.localSessionID)
        threadNamingTasks.removeValue(forKey: session.localSessionID)?.cancel()
        try await ensureInitialized()
        _ = try await transport.request(
            CodexProtocol.setThreadName(
                id: takeRequestID(),
                threadID: session.providerSessionID,
                name: trimmed
            )
        )
    }

    func giveThreadTitle(_ title: String?, for localSessionID: UUID) {
        givenThreadTitles[localSessionID] = title
    }

    private func nameThread(_ given: String?, from request: String, for session: HarnessSessionHandle) async {
        defer { threadNamingTasks.removeValue(forKey: session.localSessionID) }
        var title = given
        if title == nil { title = await generateThreadTitle(from: request, workspaceURL: session.workspaceURL) }
        guard let title, !Task.isCancelled, handles[session.localSessionID] == session,
              (presentationStateByLocalSessionID[session.localSessionID]?.thread?.name ?? "").isEmpty else { return }
        let rename = CodexProtocol.setThreadName(id: takeRequestID(), threadID: session.providerSessionID, name: title)
        guard (try? await transport.request(rename)) != nil else { return }
        var state = presentationStateByLocalSessionID[session.localSessionID] ?? .empty
        if taskReducer.applyNotification(
            method: "thread/name/updated",
            params: .object(["threadId": .string(session.providerSessionID), "threadName": .string(title)]),
            sequence: nextPresentationSequence(for: session.localSessionID),
            to: &state
        ) {
            publish(state, for: session.localSessionID)
        }
    }

    private func generateThreadTitle(from request: String, workspaceURL: URL) async -> String? {
        let offersPreferredModel = (try? await loadModelOptions())?
            .contains { $0.model == CodexThreadTitle.preferredModel } == true
        guard !Task.isCancelled else { return nil }
        return await runTitleTurn(CodexThreadTitle.startThread(
            id: takeRequestID(),
            workspaceURL: workspaceURL,
            model: offersPreferredModel ? CodexThreadTitle.preferredModel : nil
        ), prompt: CodexThreadTitle.prompt(for: request), timeout: CodexThreadTitle.timeout)
    }

    func suggestTaskTitle(fromRecentConversation excerpt: String) async throws -> String {
        try await ensureInitialized()
        let folder = try RecentConversationTitle.makeFolder()
        defer { TemporaryItem.remove(folder) }
        let model = RecentConversationTitle.codexModel(from: (try? await loadModelOptions()) ?? [])
        let config = try? await transport.request(CodexThreadTitle.readConfig(id: takeRequestID(), folder: folder))
        let start = CodexThreadTitle.startRecentConversationThread(
            id: takeRequestID(), folder: folder, model: model,
            mcpServers: CodexThreadTitle.mcpServerNames(fromConfig: config?.result))
        guard let title = await runTitleTurn(start, prompt: RecentConversationTitle.prompt(for: excerpt, structured: true),
                                             timeout: RecentConversationTitle.timeout) else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.format("%@ did not suggest a name.", HarnessKind.codex.displayName))
        }
        return title
    }

    private func runTitleTurn(_ start: CodexRPCRequest, prompt: String, timeout: Duration) async -> String? {
        guard let response = try? await transport.request(start),
              let sideThreadID = try? threadID(from: response) else { return nil }
        titleTurns[sideThreadID] = TitleTurn()
        var finalMessage: String?
        if (try? await transport.request(CodexThreadTitle.startTurn(
            id: takeRequestID(), threadID: sideThreadID, prompt: prompt
        ))) != nil {
            finalMessage = await titleTurnResult(sideThreadID, timeout: timeout)
        }
        finishTitleTurn(sideThreadID, result: nil)
        titleTurns.removeValue(forKey: sideThreadID)
        _ = try? await transport.request(CodexThreadTitle.unsubscribe(id: takeRequestID(), threadID: sideThreadID))
        return CodexThreadTitle.title(fromFinalMessage: finalMessage)
    }

    private func titleTurnResult(_ threadID: String, timeout: Duration) async -> String? {
        if let result = titleTurns[threadID]?.result { return result }
        return await withCheckedContinuation { continuation in
            guard titleTurns[threadID] != nil else {
                continuation.resume(returning: nil)
                return
            }
            titleTurns[threadID]?.continuation = continuation
            titleTurns[threadID]?.timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                await self?.finishTitleTurn(threadID, result: nil)
            }
        }
    }

    private func acceptTitleTurnNotification(_ message: CodexRPCIncomingMessage, threadID: String) {
        switch message.method {
        case "item/completed":
            guard let item = message.params?["item"], item["type"]?.stringValue == "agentMessage" else { return }
            titleTurns[threadID]?.finalMessage = item["text"]?.stringValue
        case "turn/completed":
            let status = message.params?["turn"]?["status"]?.stringValue ?? "completed"
            finishTitleTurn(threadID, result: status == "completed" ? titleTurns[threadID]?.finalMessage : nil)
        default:
            return
        }
    }

    private func finishTitleTurn(_ threadID: String, result: String?) {
        guard var turn = titleTurns[threadID], turn.result == nil else { return }
        let continuation = turn.continuation
        turn.timeoutTask?.cancel()
        turn.result = .some(result)
        turn.continuation = nil
        turn.timeoutTask = nil
        titleTurns[threadID] = turn
        continuation?.resume(returning: result)
    }

    func setUnseen(since date: Date?, for localSessionID: UUID) {
        unseenSinceBySessionID[localSessionID] = date
    }

    private func schedulePrediction(after sourceTurnID: String, for localSessionID: UUID) {
        cancelPrediction(for: localSessionID)
        guard predictsNextMessages, asksForNextMessageSuggestions(),
              NextMessageSuggestionPreference.isSeen(unseenSince: unseenSinceBySessionID[localSessionID]),
              let session = handles[localSessionID],
              !historyFreeSessionIDs.contains(localSessionID),
              collaborationPresetByLocalSessionID[localSessionID]?.mode != "plan",
              (modelProviderByLocalSessionID[localSessionID] ?? "openai") == "openai" else { return }
        let prediction = PendingPrediction(sourceTurnID: sourceTurnID)
        predictionBySessionID[localSessionID] = prediction
        Task { [weak self] in await self?.predictNextMessage(prediction, for: session) }
    }

    private func isCurrent(_ prediction: PendingPrediction, for localSessionID: UUID) -> Bool {
        predictionBySessionID[localSessionID] == prediction
    }

    private func cancelPrediction(for localSessionID: UUID) {
        predictionBySessionID.removeValue(forKey: localSessionID)
        for (threadID, turn) in predictionTurns where turn.localSessionID == localSessionID {
            finishPredictionTurn(threadID, result: nil)
        }
    }

    private func predictNextMessage(_ prediction: PendingPrediction, for session: HarnessSessionHandle) async {
        let localSessionID = session.localSessionID
        if !predictionRequestUnavailable {
            do {
                _ = try await transport.request(CodexMessagePrediction.request(
                    id: takeRequestID(), threadID: session.providerSessionID, sourceTurnID: prediction.sourceTurnID))
                return
            } catch let failure as CodexRPCRequestFailure where CodexMessagePrediction.isUnimplemented(failure) {
                predictionRequestUnavailable = true
            } catch {
                if isCurrent(prediction, for: localSessionID) { predictionBySessionID.removeValue(forKey: localSessionID) }
                return
            }
        }
        guard isCurrent(prediction, for: localSessionID),
              CodexMessagePrediction.supportsForkMode(appServerVersion: appServerVersion),
              let forked = try? await transport.request(CodexMessagePrediction.forkThread(
                  id: takeRequestID(), threadID: session.providerSessionID)),
              let forkThreadID = try? threadID(from: forked) else {
            if isCurrent(prediction, for: localSessionID) { predictionBySessionID.removeValue(forKey: localSessionID) }
            return
        }
        predictionTurns[forkThreadID] = PredictionTurn(localSessionID: localSessionID)
        var finalMessage: String?
        if isCurrent(prediction, for: localSessionID) {
            let effort = await predictionEffort(for: localSessionID)
            if isCurrent(prediction, for: localSessionID),
               let started = try? await transport.request(CodexMessagePrediction.startTurn(
                   id: takeRequestID(), forkThreadID: forkThreadID, sourceThreadID: session.providerSessionID,
                   sourceTurnID: prediction.sourceTurnID, effort: effort)) {
                if predictionTurns[forkThreadID]?.turnID == nil {
                    predictionTurns[forkThreadID]?.turnID = started.result?["turn"]?["id"]?.stringValue
                }
                finalMessage = await predictionTurnResult(forkThreadID)
            }
        }
        finishPredictionTurn(forkThreadID, result: nil)
        let turn = predictionTurns.removeValue(forKey: forkThreadID)
        if turn?.ended != true, let turnID = turn?.turnID {
            _ = try? await transport.request(CodexProtocol.interruptTurn(
                id: takeRequestID(), threadID: forkThreadID, turnID: turnID))
        }
        _ = try? await transport.request(CodexThreadTitle.unsubscribe(id: takeRequestID(), threadID: forkThreadID))
        guard isCurrent(prediction, for: localSessionID) else { return }
        predictionBySessionID.removeValue(forKey: localSessionID)
        deliverPrediction(CodexMessagePrediction.suggestion(fromFinalMessage: finalMessage), for: localSessionID)
    }

    private func deliverPrediction(_ suggestion: String?, for localSessionID: UUID) {
        guard let suggestion, handles[localSessionID] != nil, asksForNextMessageSuggestions(),
              resolvedActiveTurnID(for: localSessionID) == nil else { return }
        emit(.nextMessageSuggestion(suggestion), for: localSessionID)
    }

    private func predictionEffort(for localSessionID: UUID) async -> String? {
        guard let model = modelSelectionByLocalSessionID[localSessionID]?.model,
              let options = try? await loadModelOptions() else { return nil }
        return CodexMessagePrediction.effort(for: options.first { $0.model == model })
    }

    private func acceptPredictionUpdate(_ params: JSONValue?, for localSessionID: UUID) {
        guard let update = CodexMessagePrediction.update(from: params),
              update.threadID == handles[localSessionID]?.providerSessionID,
              predictionBySessionID[localSessionID]?.sourceTurnID == update.sourceTurnID else { return }
        predictionBySessionID.removeValue(forKey: localSessionID)
        guard case let .completed(text) = update.result else { return }
        deliverPrediction(NextMessageSuggestionText.normalized(text), for: localSessionID)
    }

    private func predictionTurnResult(_ threadID: String) async -> String? {
        if let result = predictionTurns[threadID]?.result { return result }
        return await withCheckedContinuation { continuation in
            guard predictionTurns[threadID] != nil else {
                continuation.resume(returning: nil)
                return
            }
            predictionTurns[threadID]?.continuation = continuation
            predictionTurns[threadID]?.timeoutTask = Task { [weak self] in
                try? await Task.sleep(for: CodexMessagePrediction.timeout)
                guard !Task.isCancelled else { return }
                await self?.finishPredictionTurn(threadID, result: nil)
            }
        }
    }

    private func acceptPredictionTurnNotification(_ message: CodexRPCIncomingMessage, threadID: String) {
        let params = message.params
        switch message.method {
        case "turn/started":
            predictionTurns[threadID]?.turnID = params?["turn"]?["id"]?.stringValue
        case "item/agentMessage/delta":
            predictionTurns[threadID]?.streamedText += params?["delta"]?.stringValue ?? ""
        case "item/started", "item/completed":
            guard let item = params?["item"], let type = item["type"]?.stringValue else { return }
            guard CodexMessagePrediction.quietItemTypes.contains(type) else {
                finishPredictionTurn(threadID, result: nil)
                return
            }
            if message.method == "item/completed", type == "agentMessage" {
                predictionTurns[threadID]?.finalMessage = item["text"]?.stringValue
            }
        case "turn/completed":
            predictionTurns[threadID]?.ended = true
            let status = params?["turn"]?["status"]?.stringValue ?? "completed"
            let turn = predictionTurns[threadID]
            finishPredictionTurn(threadID, result: status == "completed" ? turn?.finalMessage ?? turn?.streamedText : nil)
        default:
            return
        }
    }

    private func finishPredictionTurn(_ threadID: String, result: String?) {
        guard var turn = predictionTurns[threadID], turn.result == nil else { return }
        let continuation = turn.continuation
        turn.timeoutTask?.cancel()
        turn.result = .some(result)
        turn.continuation = nil
        turn.timeoutTask = nil
        predictionTurns[threadID] = turn
        continuation?.resume(returning: result)
    }

    func archiveThread(threadID: String) async throws {
        try await ensureInitialized()
        do {
            _ = try await transport.request(
                CodexProtocol.archiveThread(id: takeRequestID(), threadID: threadID)
            )
        } catch let failure as CodexRPCRequestFailure where failure.isNoOpenThread {}
    }

    func backgroundTerminals(in session: HarnessSessionHandle) async throws -> [CodexBackgroundTerminal] {
        try requireRegistered(session)
        try await ensureInitialized()
        var terminals: [CodexBackgroundTerminal] = []
        var cursor: String?
        for _ in 0..<4 {
            let response = try await transport.request(CodexProtocol.listBackgroundTerminals(
                id: takeRequestID(), threadID: session.providerSessionID, cursor: cursor))
            terminals += (response.result?["data"]?.arrayValue ?? []).compactMap(CodexBackgroundTerminal.init(json:))
            cursor = response.result?["nextCursor"]?.stringValue
            if cursor == nil { break }
        }
        return terminals
    }

    func terminateBackgroundTerminal(processID: String, in session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        try await ensureInitialized()
        _ = try await transport.request(CodexProtocol.terminateBackgroundTerminal(
            id: takeRequestID(), threadID: session.providerSessionID, processID: processID))
    }

    func cleanBackgroundTerminals(in session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        try await ensureInitialized()
        _ = try await transport.request(CodexProtocol.cleanBackgroundTerminals(
            id: takeRequestID(), threadID: session.providerSessionID))
    }

    func unarchiveThread(threadID: String) async throws {
        try await ensureInitialized()
        do {
            _ = try await transport.request(
                CodexProtocol.unarchiveThread(id: takeRequestID(), threadID: threadID)
            )
        } catch let failure as CodexRPCRequestFailure where failure.isNoArchivedThread {}
    }

    func deleteThread(_ session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        try await ensureInitialized()
        _ = try await transport.request(
            CodexProtocol.deleteThread(
                id: takeRequestID(),
                threadID: session.providerSessionID
            )
        )
        visualizationFolders?.remove(threadID: session.providerSessionID)
    }

    func selectCollaborationMode(
        _ preset: CodexCollaborationPreset?,
        for session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        if let preset {
            guard preset.mode == "default" || preset.mode == "plan" else {
                throw HarnessAdapterError.capabilityUnavailable(
                    "Unsupported Codex collaboration mode: \(preset.mode)"
                )
            }
            guard preset.model != nil || modelSelectionByLocalSessionID[session.localSessionID] != nil else {
                throw HarnessAdapterError.capabilityUnavailable(
                    "Codex has not reported this chat's model yet"
                )
            }
            collaborationPresetByLocalSessionID[session.localSessionID] = preset
        } else {
            collaborationPresetByLocalSessionID.removeValue(forKey: session.localSessionID)
        }
    }

    func selectRunLocation(
        _ location: CodexRunLocation,
        for session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        if location == .askForApproval {
            runLocationByLocalSessionID.removeValue(forKey: session.localSessionID)
        } else {
            runLocationByLocalSessionID[session.localSessionID] = location
        }
    }

    func fork(
        _ session: HarnessSessionHandle,
        newLocalSessionID: UUID
    ) async throws -> HarnessSessionHandle {
        try await fork(session, newLocalSessionID: newLocalSessionID, throughTurnID: nil)
    }

    func fork(
        _ session: HarnessSessionHandle,
        newLocalSessionID: UUID,
        throughTurnID: String?
    ) async throws -> HarnessSessionHandle {
        try requireRegistered(session)
        guard handles[newLocalSessionID] == nil,
              throughTurnID == nil || (throughTurnID?.isEmpty == false
                && throughTurnID != activeTurnIDByLocalSessionID[session.localSessionID]) else {
            throw HarnessAdapterError.invalidProviderEvent("Invalid fork identity or active turn")
        }
        let overrides = try await threadOverrides(for: newLocalSessionID, workspaceURL: session.workspaceURL)
        let response = try await transport.request(
            CodexProtocol.forkThread(
                id: takeRequestID(),
                threadID: session.providerSessionID,
                workspaceURL: session.workspaceURL,
                config: overrides.config,
                throughTurnID: throughTurnID,
                developerInstructions: overrides.developerInstructions,
                ephemeral: historyFreeSessionIDs.contains(newLocalSessionID)
            )
        )
        let threadID = try threadID(from: response)
        guard threadID != session.providerSessionID,
              localSessionIDByThreadID[threadID] == nil else {
            throw HarnessAdapterError.invalidProviderEvent("Fork did not create a distinct thread")
        }
        let handle = HarnessSessionHandle(
            harness: .codex,
            localSessionID: newLocalSessionID,
            providerSessionID: threadID,
            workspaceURL: session.workspaceURL
        )
        register(handle)
        if let preset = collaborationPresetByLocalSessionID[session.localSessionID] {
            collaborationPresetByLocalSessionID[newLocalSessionID] = preset
        }
        if let location = runLocationByLocalSessionID[session.localSessionID] {
            runLocationByLocalSessionID[newLocalSessionID] = location
        }
        captureModelSelection(response.result, for: newLocalSessionID)
        if let selection = modelSelectionByLocalSessionID[session.localSessionID] {
            modelSelectionByLocalSessionID[newLocalSessionID] = selection
        }
        applySnapshot(response.result?["thread"], for: newLocalSessionID)
        emit(.sessionStarted(handle), for: newLocalSessionID)
        emit(.sessionStatusChanged(.ready), for: newLocalSessionID)
        return handle
    }

    func prepareConversationEdit(_ edit: ConversationEditState, in session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        guard edit.harness == .codex, edit.originalProviderSessionID == session.providerSessionID,
              resolvedActiveTurnID(for: session.localSessionID) == nil else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This message can no longer be edited."))
        }
        let page = try await loadTurns(for: session, cursor: nil, limit: 50)
        guard page.turns.allSatisfy({ $0.status.isTerminal }) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Stop the current turn before editing a message."))
        }
        let users = page.turns.filter(\.hasNativeUserMessage)
        guard users.last?.id == edit.targetID else {
            guard users.last?.id == edit.previousID, !page.turns.contains(where: { $0.id == edit.targetID }),
                  users.last != nil || (edit.previousID == nil && page.turns.isEmpty) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("This message can no longer be edited."))
            }
            return
        }
        let response: CodexRPCIncomingMessage
        if presentationStateByLocalSessionID[session.localSessionID]?.thread?.raw["historyMode"]?.stringValue == "legacy" {
            guard let index = page.turns.firstIndex(where: { $0.id == edit.targetID }) else {
                throw HarnessAdapterError.invalidProviderEvent("Missing native edit boundary")
            }
            do {
                response = try await transport.request(.init(id: takeRequestID(), method: "thread/rollback", params: .object([
                    "threadId": .string(session.providerSessionID), "numTurns": .integer(Int64(page.turns.count - index))
                ])))
            } catch let failure as CodexRPCRequestFailure {
                let code = failure.payload["code"]
                let message = failure.payload["message"]?.stringValue ?? ""
                if code == .integer(-32601)
                    || (code == .integer(-32600) && message.contains("unknown variant `thread/rollback`")) {
                    throw HarnessAdapterError.capabilityUnavailable(L10n.string(
                        "This Codex runtime cannot edit legacy conversations. Your draft and conversation are preserved."))
                }
                throw failure
            }
        } else {
            response = try await transport.request(CodexProtocol.revertConversation(
                id: takeRequestID(), threadID: session.providerSessionID, beforeTurnID: edit.targetID))
        }
        guard response.result?["thread"]?["id"]?.stringValue == session.providerSessionID else {
            throw HarnessAdapterError.invalidProviderEvent("Revert returned another thread identity")
        }
        var fresh = CodexTaskState.empty
        guard taskReducer.applySnapshot(response.result?["thread"] ?? .null, to: &fresh) else {
            throw HarnessAdapterError.invalidProviderEvent("Invalid reverted conversation")
        }
        syncActiveTurnID(from: fresh, for: session.localSessionID)
        publish(fresh, for: session.localSessionID)
        _ = try? await loadTurns(for: session, cursor: nil, limit: 50)
    }

    func retryFailedTurn(_ turnID: String, in session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        guard resolvedActiveTurnID(for: session.localSessionID) == nil,
              retryingSessionIDs.insert(session.localSessionID).inserted else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This turn can no longer be retried."))
        }
        defer { retryingSessionIDs.remove(session.localSessionID) }

        let response = try await transport.request(CodexProtocol.readThread(
            id: takeRequestID(), threadID: session.providerSessionID, includeTurns: false))
        try requireRegistered(session)
        guard response.result?["thread"]?["id"]?.stringValue == session.providerSessionID,
              let status = taskDecoder.thread(from: response.result?["thread"] ?? .null)?.status,
              status.isSettled else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This turn can no longer be retried."))
        }
        if var state = presentationStateByLocalSessionID[session.localSessionID] {
            state.thread?.status = status
            publish(state, for: session.localSessionID)
        }
        let page = try await loadTurns(for: session, cursor: nil, limit: 1)
        try requireRegistered(session)
        guard let latest = page.turns.last, latest.id == turnID, latest.status == .failed,
              let trigger = CodexTurnRecoveryProjection.retryTrigger(latest.error),
              let state = presentationStateByLocalSessionID[session.localSessionID],
              resolvedActiveTurnID(for: session.localSessionID) == nil else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This turn can no longer be retried."))
        }
        guard CodexTurnRecoveryProjection.canRetryNatively(turnID, in: state) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This turn can no longer be retried."))
        }
        let started = try await startTurn(in: session, input: [], turnTrigger: trigger)
        try requireRegistered(session)
        guard let newTurnID = started.result?["turn"]?["id"]?.stringValue, !newTurnID.isEmpty else {
            throw HarnessAdapterError.invalidProviderEvent("turn/start response is missing turn.id")
        }
        if presentationStateByLocalSessionID[session.localSessionID]?.thread?.turns
            .first(where: { $0.id == newTurnID })?.status.isTerminal == true { return }
        activeTurnIDByLocalSessionID[session.localSessionID] = newTurnID
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
    }

    func continueInterruptedTurn(in session: HarnessSessionHandle, after cut: TurnCut) async throws -> Bool {
        try requireRegistered(session)
        guard retryingSessionIDs.insert(session.localSessionID).inserted else { return false }
        defer { retryingSessionIDs.remove(session.localSessionID) }
        let response = try await transport.request(CodexProtocol.readThread(
            id: takeRequestID(), threadID: session.providerSessionID, includeTurns: false))
        try requireRegistered(session)
        guard response.result?["thread"]?["id"]?.stringValue == session.providerSessionID,
              taskDecoder.thread(from: response.result?["thread"] ?? .null)?.status.isSettled == true else { return false }
        let page = try await loadTurns(for: session, cursor: nil, limit: 1)
        try requireRegistered(session)
        guard let latest = page.turns.last else { return false }
        switch cut {
        case .quit:
            guard latest.status == .interrupted || latest.status == .inProgress else { return false }
        case .connection, .sleep:
            guard latest.status == .failed, CodexTurnErrorPresentation.isConnectionCut(latest.error) else { return false }
        }
        let started = try await startTurn(
            in: session, input: [],
            turnTrigger: cut == .quit ? RestartContinuation.codexTurnTrigger : RestartContinuation.codexResumeTrigger)
        try requireRegistered(session)
        guard let newTurnID = started.result?["turn"]?["id"]?.stringValue, !newTurnID.isEmpty else {
            throw HarnessAdapterError.invalidProviderEvent("turn/start response is missing turn.id")
        }
        if presentationStateByLocalSessionID[session.localSessionID]?.thread?.turns
            .first(where: { $0.id == newTurnID })?.status.isTerminal == true { return true }
        activeTurnIDByLocalSessionID[session.localSessionID] = newTurnID
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
        return true
    }

    func compactConversation(in session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        guard resolvedActiveTurnID(for: session.localSessionID) == nil else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Stop active work before compacting this chat."))
        }
        let response = try await transport.request(CodexProtocol.readThread(id: takeRequestID(), threadID: session.providerSessionID, includeTurns: false))
        let state = presentationStateByLocalSessionID[session.localSessionID] ?? .empty
        try requireRegistered(session)
        guard taskDecoder.thread(from: response.result?["thread"] ?? .null)?.status.isSettled == true, state.activeTurnID == nil,
              !state.serverRequestsByID.values.contains(where: { $0.resolution == .pending }) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Stop active work before compacting this chat."))
        }
        _ = try await transport.request(CodexProtocol.compactConversation(id: takeRequestID(), threadID: session.providerSessionID))
        try requireRegistered(session)
        let updated = presentationStateByLocalSessionID[session.localSessionID]
        if updated?.lastAppliedSequence != state.lastAppliedSequence, updated?.thread?.status.isSettled == true,
           updated?.activeTurnID == nil { return }
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
    }

    func startWorkingTreeReview(in session: HarnessSessionHandle) async throws {
        try await startReview(.uncommittedChanges, in: session)
    }

    func startReview(_ target: CodexReviewTarget, in session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        guard resolvedActiveTurnID(for: session.localSessionID) == nil else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Stop active work before starting a review."))
        }
        if case let .baseBranch(branch) = target, branch.isEmpty || branch.hasPrefix("-") || branch.contains("\0") {
            throw HarnessAdapterError.invalidProviderEvent("Invalid review branch")
        }
        let response = try await transport.request(
            CodexProtocol.reviewWorkingTree(
                id: takeRequestID(),
                threadID: session.providerSessionID, target: target
            )
        )
        guard let turnID = response.result?["turn"]?["id"]?.stringValue else {
            throw HarnessAdapterError.invalidProviderEvent(
                "review/start response is missing turn.id"
            )
        }
        if presentationStateByLocalSessionID[session.localSessionID]?.thread?.turns.contains(where: { $0.id == turnID && $0.status.isTerminal }) == true { return }
        reviewTurnIDByLocalSessionID[session.localSessionID] = turnID
        activeTurnIDByLocalSessionID[session.localSessionID] = turnID
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
    }

    func close(_ session: HarnessSessionHandle) async {
        reviewTurnIDByLocalSessionID.removeValue(forKey: session.localSessionID)
        modelSelectionByLocalSessionID.removeValue(forKey: session.localSessionID)
        modelProviderByLocalSessionID.removeValue(forKey: session.localSessionID)
        cancelPrediction(for: session.localSessionID)
        unnamedNewThreadSessionIDs.remove(session.localSessionID)
        givenThreadTitles.removeValue(forKey: session.localSessionID)
        threadNamingTasks.removeValue(forKey: session.localSessionID)?.cancel()
        handles.removeValue(forKey: session.localSessionID)
        if localSessionIDByThreadID[session.providerSessionID] == session.localSessionID {
            localSessionIDByThreadID.removeValue(forKey: session.providerSessionID)
        }
        activeTurnIDByLocalSessionID.removeValue(forKey: session.localSessionID)
        stoppingTurnIDs.removeValue(forKey: session.localSessionID)
        collaborationPresetByLocalSessionID.removeValue(forKey: session.localSessionID)
        runLocationByLocalSessionID.removeValue(forKey: session.localSessionID)
        additionalRootsByLocalSessionID.removeValue(forKey: session.localSessionID)
        finishVisualizationFolders(for: session.localSessionID)
        agentToolServerByLocalSessionID.removeValue(forKey: session.localSessionID)
        yardletInstructionsByLocalSessionID.removeValue(forKey: session.localSessionID)
        historyFreeSessionIDs.remove(session.localSessionID)
        sessionsAskedForHooks.remove(session.localSessionID)
        skippedHooksToNote.removeValue(forKey: session.localSessionID)
        botPolicyByLocalSessionID.removeValue(forKey: session.localSessionID)
        unseenSinceBySessionID.removeValue(forKey: session.localSessionID)
        instructionSourcesByLocalSessionID.removeValue(forKey: session.localSessionID)
        serverRequestContexts = serverRequestContexts.filter {
            $0.value.localSessionID != session.localSessionID
        }
        heldAnswerText.removeValue(forKey: session.localSessionID)?.send.cancel()
        eventChannel.close(session.localSessionID)
        presentationStateByLocalSessionID.removeValue(forKey: session.localSessionID)
        presentationSequenceByLocalSessionID.removeValue(forKey: session.localSessionID)
        pendingPresentationPublicationByLocalSessionID.removeValue(forKey: session.localSessionID)
        presentationFlushes.removeValue(forKey: session.localSessionID)?.task.cancel()
        presentationContinuations.removeValue(forKey: session.localSessionID)?.finish()

        if !handles.isEmpty || sessionsStarting > 0, initialized, !transportEnded,
           !handles.values.contains(where: { $0.providerSessionID == session.providerSessionID }) {
            let request = CodexThreadTitle.unsubscribe(id: takeRequestID(), threadID: session.providerSessionID)
            let threadID = session.providerSessionID
            unsubscribing[threadID] = Task { [transport] in
                _ = try? await transport.request(request)
                unsubscribing[threadID] = nil
            }
        }
        if handles.isEmpty, sessionsStarting == 0, !transportStopped {
            for threadID in titleTurns.keys { finishTitleTurn(threadID, result: nil) }
            for threadID in predictionTurns.keys { finishPredictionTurn(threadID, result: nil) }
            notificationTask?.cancel()
            notificationTask = nil
            endInitialization()
            initialized = false
            modelOptions = nil
            modelOptionsFetchedAt = nil
            transportStopped = true
            await transport.stop()
        }
    }

    private func notificationStreamEnded(_ ended: any CodexTransport) async {
        let ending = await ended.ending()
        guard !Task.isCancelled, transport === ended, !transportStopped, !transportEnded else { return }
        let words = ending?.localizedDescription ?? CodexTaskReducer.connectionEnded
        modelOptions = nil
        modelOptionsFetchedAt = nil
        transportEnded = true
        initialized = false
        endInitialization()
        notificationTask = nil
        for id in handles.keys {
            var state = presentationStateByLocalSessionID[id] ?? .empty
            let interrupted = activeTurnIDByLocalSessionID[id] != nil || state.activeTurnID != nil
                || state.serverRequestsByID.values.contains { $0.resolution == .pending }
            let turnID = activeTurnIDByLocalSessionID.removeValue(forKey: id) ?? state.activeTurnID
            let stoppedTurnID = stoppingTurnIDs.removeValue(forKey: id).flatMap { $0 == turnID ? $0 : nil }
            taskReducer.endRuntime(in: &state, saying: words, stoppedTurnID: stoppedTurnID)
            publish(state, for: id)
            if stoppedTurnID != nil { emit(.turnStopped, for: id) } else if interrupted { emit(.error(message: words, recoverable: true), for: id) }
            sendHeldAnswerText(for: id)
            eventChannel.finish(id)
            presentationContinuations[id]?.finish()
        }
        serverRequestContexts.removeAll()
        for threadID in titleTurns.keys { finishTitleTurn(threadID, result: nil) }
        predictionBySessionID.removeAll()
        for threadID in predictionTurns.keys { finishPredictionTurn(threadID, result: nil) }
    }

    var programHasEnded: Bool { transportEnded }

    private func ensureInitialized() async throws {
        guard !transportEnded else {
            throw HarnessAdapterError.invalidProviderEvent(L10n.format("Connection to %@ ended.", "Codex"))
        }
        if transportStopped {
            modelOptions = nil
            modelOptionsFetchedAt = nil
            transport = makeTransport()
            transportStopped = false
        }
        guard !initialized else { return }
        if let initialization { return try await initialization.value }
        let generation = initializationGeneration
        let task = Task { try await initializeTransport(generation: generation) }
        initialization = task
        defer { if initialization == task { initialization = nil } }
        try await task.value
    }

    private func initializeTransport(generation: Int) async throws {
        try await transport.start()
        try requireCurrentInitialization(generation)

        if notificationTask == nil {
            let current = transport
            let stream = await current.notifications()
            try requireCurrentInitialization(generation)
            notificationTask = Task { [weak self] in
                for await frame in stream {
                    guard !Task.isCancelled else { break }
                    await self?.accept(frame)
                }
                guard !Task.isCancelled else { return }
                await self?.notificationStreamEnded(current)
            }
        }

        let response = try await transport.request(
            CodexProtocol.initialize(
                id: takeRequestID(),
                clientVersion: clientVersion
            )
        )
        try requireCurrentInitialization(generation)
        guard response.result?["platformOs"]?.stringValue != nil else {
            throw HarnessAdapterError.invalidProviderEvent(
                "initialize response is missing platformOs"
            )
        }
        appServerVersion = CodexMessagePrediction.appServerVersion(
            fromUserAgent: response.result?["userAgent"]?.stringValue)
        predictionRequestUnavailable = false
        initialized = true
    }

    private func requireCurrentInitialization(_ generation: Int) throws {
        guard generation == initializationGeneration, !transportEnded else {
            throw HarnessAdapterError.invalidProviderEvent(L10n.format("Connection to %@ ended.", "Codex"))
        }
    }

    private func endInitialization() {
        modelOptionsLoad?.cancel()
        modelOptionsLoad = nil
        initialization?.cancel()
        initialization = nil
        initializationGeneration += 1
    }

    private func accept(_ frame: CodexRawFrame) async {
        let message = frame.message

        if let rpcID = message.id, let method = message.method {
            let threadID = message.params?["threadId"]?.stringValue
            let localSessionID = threadID.flatMap { localSessionIDByThreadID[$0] }
            if let localSessionID {
                serverRequestContexts[rpcID.externalValue] = ApprovalContext(
                    localSessionID: localSessionID,
                    rpcID: rpcID,
                    method: method,
                    requestedPermissions: message.params?["permissions"]
                )
                var state = presentationStateByLocalSessionID[localSessionID] ?? .empty
                if taskReducer.applyServerRequest(
                    id: rpcID,
                    method: method,
                    params: message.params,
                    sequence: nextPresentationSequence(for: localSessionID),
                    to: &state
                ) {
                    publish(state, for: localSessionID)
                }
            }

            if isApprovalMethod(method) {
                guard let localSessionID else {
                    await failClosed(
                        rpcID: rpcID,
                        method: method,
                        localSessionID: nil,
                        rawData: frame.data,
                        detail: "The request is not attached to a registered local thread"
                    )
                    return
                }
                acceptPermissionRequest(
                    rpcID: rpcID,
                    method: method,
                    params: message.params,
                    localSessionID: localSessionID,
                    rawData: frame.data
                )
                return
            }

            if method == "currentTime/read" {
                let result: JSONValue = .object([
                    "currentTimeAt": .integer(Int64(Date().timeIntervalSince1970))
                ])
                do {
                    try await transport.sendResponse(
                        CodexRPCResponse(id: rpcID, result: result)
                    )
                    if let localSessionID {
                        var state = presentationStateByLocalSessionID[localSessionID] ?? .empty
                        if taskReducer.resolveServerRequest(
                            id: rpcID.externalValue,
                            response: result,
                            in: &state
                        ) {
                            publish(state, for: localSessionID)
                        }
                        serverRequestContexts.removeValue(forKey: rpcID.externalValue)
                    }
                } catch {
                    await failClosed(
                        rpcID: rpcID,
                        method: method,
                        localSessionID: localSessionID,
                        rawData: frame.data,
                        detail: error.localizedDescription
                    )
                }
                return
            }

            if supportsTypedResponse(method) {
                guard let localSessionID else {
                    await failClosed(
                        rpcID: rpcID,
                        method: method,
                        localSessionID: nil,
                        rawData: frame.data,
                        detail: "The request is not attached to a registered local thread"
                    )
                    return
                }
                if botPolicyByLocalSessionID[localSessionID] != nil {
                    serverRequestContexts.removeValue(forKey: rpcID.externalValue)
                    try? await transport.sendErrorResponse(CodexRPCErrorResponse(
                        id: rpcID, code: -32001, message: "A bot session has no one to answer \(method)"))
                }
                return
            }

            await failClosed(
                rpcID: rpcID,
                method: method,
                localSessionID: localSessionID,
                rawData: frame.data,
                detail: "No native response implementation is registered"
            )
            return
        }

        if let threadID = message.params?["threadId"]?.stringValue, titleTurns[threadID] != nil {
            acceptTitleTurnNotification(message, threadID: threadID)
            return
        }

        if let threadID = message.params?["threadId"]?.stringValue, predictionTurns[threadID] != nil {
            acceptPredictionTurnNotification(message, threadID: threadID)
            return
        }

        if let method = message.method, CodexTaskReducer.noticeMethods.contains(method),
           message.params?["threadId"]?.stringValue == nil, let params = message.params {
            acceptRuntimeNotice(method: method, params: params)
            return
        }

        guard let threadID = message.params?["threadId"]?.stringValue,
              let localSessionID = localSessionIDByThreadID[threadID] else {
            return
        }

        if message.method == CodexMessagePrediction.updatedMethod {
            acceptPredictionUpdate(message.params, for: localSessionID)
            return
        }

        if (message.method == "item/started" || message.method == "item/completed"),
           message.params?["item"]?["type"]?.stringValue == "enteredReviewMode",
           let reviewID = message.params?["turnId"]?.stringValue {
            reviewTurnIDByLocalSessionID[localSessionID] = reviewID
        }

        if let method = message.method, let params = message.params {
            var state = presentationStateByLocalSessionID[localSessionID] ?? .empty
            if taskReducer.applyNotification(
                method: method,
                params: params,
                sequence: nextPresentationSequence(for: localSessionID),
                to: &state
            ) {
                syncActiveTurnID(from: state, for: localSessionID)
                publish(state, for: localSessionID, within: Self.publicationDelay(for: method))
            }
            if method == "turn/completed" || method == "serverRequest/resolved" {
                dropSettledRequests(in: state, for: localSessionID)
            }
        }

        if message.method == "turn/started",
           let turnID = message.params?["turn"]?["id"]?.stringValue {
            activeTurnIDByLocalSessionID[localSessionID] = turnID
            cancelPrediction(for: localSessionID)
            emit(.sessionStatusChanged(.running), for: localSessionID, rawData: frame.data)
            return
        }

        if message.method == "turn/completed" {
            activeTurnIDByLocalSessionID.removeValue(forKey: localSessionID)
            finishVisualizationFolders(for: localSessionID)
            if let reviewID = reviewTurnIDByLocalSessionID[localSessionID],
               message.params?["turn"]?["id"]?.stringValue == reviewID {
                reviewTurnIDByLocalSessionID.removeValue(forKey: localSessionID)
                Task { [weak self] in await self?.refreshCompletedReview(reviewID, threadID: threadID, localSessionID: localSessionID) }
            }
            if let turnID = message.params?["turn"]?["id"]?.stringValue {
                schedulePrediction(after: turnID, for: localSessionID)
            }
            if message.params?["turn"]?["status"]?.stringValue == "failed",
               CodexTurnErrorPresentation.isConnectionCut(message.params?["turn"]?["error"]) {
                emit(.turnCutOff(.connection), for: localSessionID, rawData: frame.data)
            }
        }

        if message.method == "item/agentMessage/delta", let delta = message.params?["delta"]?.stringValue {
            eventChannel.emit(for: localSessionID, projecting: { _ in nil })
            holdAnswerText(delta, for: localSessionID, rawData: frame.data)
            return
        }
        if !CodexTaskReducer.streamingTextMethods.contains(message.method ?? "") { sendHeldAnswerText(for: localSessionID) }
        if eventChannel.emit(for: localSessionID, projecting: { sequence in
            projector.project(message, rawData: frame.data, localSessionID: localSessionID, sequence: sequence)
        }) != nil {
            if message.method == "turn/completed" {
                emit(.sessionStatusChanged(.ready), for: localSessionID, rawData: frame.data)
            }
            return
        }

        if message.method == "item/started" || message.method == "item/completed",
           let activity = activityProjector.project(message.params?["item"]) {
            emit(
                message.method == "item/started"
                    ? .activityStarted(activity)
                    : .activityCompleted(activity),
                for: localSessionID,
                rawData: frame.data
            )
        }
    }

    private func refreshCompletedReview(_ reviewID: String, threadID: String, localSessionID: UUID) async {
        guard handles[localSessionID]?.providerSessionID == threadID else { return }
        let knownIDs = Set(presentationStateByLocalSessionID[localSessionID]?.thread?.turns.map(\.id) ?? [])
        do {
            let response = try await transport.request(CodexProtocol.listTurns(id: takeRequestID(), threadID: threadID,
                limit: 12, sortDirection: "desc"))
            let page = chronologicalPage(fromDescending: taskDecoder.turnPage(from: response.result))
            guard page.turns.last?.id == reviewID, page.turns.last?.status.isTerminal == true,
                  handles[localSessionID]?.providerSessionID == threadID,
                  var state = presentationStateByLocalSessionID[localSessionID],
                  state.thread?.turns.allSatisfy({ knownIDs.contains($0.id) }) == true else { return }
            let cursor = state.thread?.turnsNextCursor
            taskReducer.mergeTurnPage(page, into: &state)
            state.thread?.turnsNextCursor = cursor
            syncActiveTurnID(from: state, for: localSessionID)
            publish(state, for: localSessionID)
        } catch {  }
    }

    private func isApprovalMethod(_ method: String) -> Bool {
        switch method {
        case "item/commandExecution/requestApproval", "item/fileChange/requestApproval",
             "item/permissions/requestApproval", "applyPatchApproval", "execCommandApproval":
            true
        default:
            false
        }
    }

    private func supportsTypedResponse(_ method: String) -> Bool {
        switch method {
        case "item/tool/requestUserInput", "mcpServer/elicitation/request", "item/tool/call":
            true
        default:
            false
        }
    }

    private func failClosed(
        rpcID: CodexRPCID,
        method: String,
        localSessionID: UUID?,
        rawData: Data,
        detail: String
    ) async {
        let message = "Unsupported Codex server request \(method): \(detail)"
        try? await transport.sendErrorResponse(
            CodexRPCErrorResponse(id: rpcID, code: -32001, message: message)
        )

        guard let localSessionID else { return }
        var state = presentationStateByLocalSessionID[localSessionID] ?? .empty
        if taskReducer.rejectServerRequest(
            id: rpcID.externalValue,
            code: -32001,
            message: message,
            in: &state
        ) {
            publish(state, for: localSessionID)
        }
        serverRequestContexts.removeValue(forKey: rpcID.externalValue)
        emit(.error(message: message, recoverable: false), for: localSessionID, rawData: rawData)
    }

    private func acceptPermissionRequest(
        rpcID: CodexRPCID,
        method: String,
        params: JSONValue?,
        localSessionID: UUID,
        rawData: Data
    ) {
        guard params?["threadId"]?.stringValue != nil else { return }
        let requestID = rpcID.externalValue
        serverRequestContexts[requestID] = ApprovalContext(
            localSessionID: localSessionID,
            rpcID: rpcID,
            method: method,
            requestedPermissions: params?["permissions"]
        )
        let title: String
        switch method {
        case "item/commandExecution/requestApproval":
            title = "Run command"
        case "item/fileChange/requestApproval":
            title = "Change files"
        default:
            title = "Grant additional permissions"
        }
        emit(
            .permissionRequested(
                PermissionRequest(
                    id: requestID,
                    title: title,
                    detail: params?["reason"]?.stringValue,
                    command: params?["command"]?.stringValue
                )
            ),
            for: localSessionID,
            rawData: rawData
        )
        emit(.sessionStatusChanged(.waitingForApproval), for: localSessionID)
    }

    private func register(_ handle: HarnessSessionHandle) {
        handles[handle.localSessionID] = handle
        sessionsAskedForHooks.remove(handle.localSessionID)
        localSessionIDByThreadID[handle.providerSessionID] = handle.localSessionID
        let notices = runtimeNoticesAwaitingTask
        runtimeNoticesAwaitingTask = []
        for notice in notices {
            applyRuntimeNotice(method: notice.method, params: notice.params, to: handle)
        }
    }

    private func acceptRuntimeNotice(method: String, params: JSONValue) {
        guard !handles.isEmpty else {
            runtimeNoticesAwaitingTask.append((method, params))
            return
        }
        for handle in handles.values {
            applyRuntimeNotice(method: method, params: params, to: handle)
        }
    }

    private func applyRuntimeNotice(method: String, params: JSONValue, to handle: HarnessSessionHandle) {
        var routed = params.objectValue ?? [:]
        routed["threadId"] = .string(handle.providerSessionID)
        var state = presentationStateByLocalSessionID[handle.localSessionID] ?? .empty
        guard taskReducer.applyNotification(
            method: method,
            params: .object(routed),
            sequence: nextPresentationSequence(for: handle.localSessionID),
            to: &state
        ) else { return }
        if state.thread == nil {
            presentationStateByLocalSessionID[handle.localSessionID] = state
        } else {
            publish(state, for: handle.localSessionID)
        }
    }

    private func applySnapshot(_ value: JSONValue?, for localSessionID: UUID) {
        guard let value else {
            activeTurnIDByLocalSessionID.removeValue(forKey: localSessionID)
            publish(.empty, for: localSessionID)
            return
        }
        var state = presentationStateByLocalSessionID[localSessionID] ?? .empty
        if taskReducer.applySnapshot(value, to: &state) {
            syncActiveTurnID(from: state, for: localSessionID)
            publish(state, for: localSessionID)
        } else {
            activeTurnIDByLocalSessionID.removeValue(forKey: localSessionID)
            publish(.empty, for: localSessionID)
        }
    }

    private func applyResumeResult(_ result: JSONValue?, for localSessionID: UUID) {
        guard let result,
              let thread = result["thread"] else {
            applySnapshot(nil, for: localSessionID)
            return
        }
        var state = presentationStateByLocalSessionID[localSessionID] ?? .empty
        guard taskReducer.applySnapshot(thread, to: &state) else {
            activeTurnIDByLocalSessionID.removeValue(forKey: localSessionID)
            publish(.empty, for: localSessionID)
            return
        }
        let initialPage = result["initialTurnsPage"]
            .map(taskDecoder.turnPage(from:))
            .map(chronologicalPage(fromDescending:))
        if let initialPage {
            let pageTurnIDs = Set(initialPage.turns.map(\.id))
            state.thread?.turns.removeAll { !pageTurnIDs.contains($0.id) }
        }
        let threadIsSettled = state.thread?.status.isSettled == true
        let newestInitialTimestamp = initialPage?.turns
            .compactMap { $0.completedAt ?? $0.startedAt }
            .max()
        state.thread?.turns.removeAll { turn in
            guard turn.status == .inProgress else { return false }
            if threadIsSettled { return true }
            guard let newestInitialTimestamp else { return false }
            guard let startedAt = turn.startedAt else { return true }
            return startedAt < newestInitialTimestamp
        }
        taskReducer.mergeResumePage(
            initialPage,
            turnsBackwardsCursor: result["turnsBackwardsCursor"]?.stringValue,
            itemsBackwardsCursor: result["itemsBackwardsCursor"]?.stringValue,
            into: &state
        )
        if let turns = state.thread?.turns,
           let newestTerminalIndex = turns.lastIndex(where: { $0.status.isTerminal }),
           newestTerminalIndex > turns.startIndex {
            let supersededTurnIDs = Set(
                turns[..<newestTerminalIndex]
                    .filter { $0.status == .inProgress }
                    .map(\.id)
            )
            state.thread?.turns.removeAll { supersededTurnIDs.contains($0.id) }
        }
        syncActiveTurnID(from: state, for: localSessionID)
        publish(state, for: localSessionID)
    }

    private func chronologicalPage(fromDescending page: CodexTurnPage) -> CodexTurnPage {
        CodexTurnPage(
            turns: Array(page.turns.reversed()),
            nextCursor: page.nextCursor,
            backwardsCursor: page.backwardsCursor
        )
    }

    private func resolvedActiveTurnID(for localSessionID: UUID) -> String? {
        if let activeTurnID = activeTurnIDByLocalSessionID[localSessionID] {
            return activeTurnID
        }
        let projected = presentationStateByLocalSessionID[localSessionID]?.activeTurnID
        if let projected {
            activeTurnIDByLocalSessionID[localSessionID] = projected
        }
        return projected
    }

    private func syncActiveTurnID(from state: CodexTaskState, for localSessionID: UUID) {
        guard state.knowsActiveTurn(activeTurnIDByLocalSessionID[localSessionID]) else { return }
        if let activeTurnID = state.activeTurnID {
            activeTurnIDByLocalSessionID[localSessionID] = activeTurnID
        } else {
            activeTurnIDByLocalSessionID.removeValue(forKey: localSessionID)
        }
    }

    static func publicationDelay(for method: String) -> Duration? {
        if CodexTaskReducer.streamingTextMethods.contains(method) { return .milliseconds(100) }
        if method == "item/started" || method == "item/completed" { return .milliseconds(16) }
        return nil
    }

    private func publish(
        _ state: CodexTaskState,
        for localSessionID: UUID,
        within delay: Duration? = nil
    ) {
        presentationStateByLocalSessionID[localSessionID] = state
        noteSkippedHooks(shownIn: state, for: localSessionID)
        guard let delay else {
            pendingPresentationPublicationByLocalSessionID.removeValue(forKey: localSessionID)
            presentationFlushes.removeValue(forKey: localSessionID)?.task.cancel()
            presentationContinuations[localSessionID]?.yield(state)
            return
        }

        pendingPresentationPublicationByLocalSessionID[localSessionID] = state
        let due = ContinuousClock.now + delay
        if let flush = presentationFlushes[localSessionID], flush.due <= due { return }
        presentationFlushes[localSessionID]?.task.cancel()
        presentationFlushes[localSessionID] = (due, Task { [weak self] in
            try? await Task.sleep(until: due)
            guard !Task.isCancelled else { return }
            await self?.flushPresentationPublication(for: localSessionID, due: due)
        })
    }

    private func flushPresentationPublication(for localSessionID: UUID, due: ContinuousClock.Instant) {
        guard presentationFlushes[localSessionID]?.due == due else { return }
        presentationFlushes.removeValue(forKey: localSessionID)
        guard let state = pendingPresentationPublicationByLocalSessionID.removeValue(
            forKey: localSessionID
        ) else { return }
        presentationContinuations[localSessionID]?.yield(state)
    }

    private func requireRegistered(_ session: HarnessSessionHandle) throws {
        guard handles[session.localSessionID] == session else {
            throw HarnessAdapterError.invalidProviderEvent(L10n.string("Codex session is not attached"))
        }
    }

    private func threadID(from response: CodexRPCIncomingMessage) throws -> String {
        guard let threadID = response.result?["thread"]?["id"]?.stringValue else {
            throw HarnessAdapterError.invalidProviderEvent(
                "thread response is missing thread.id"
            )
        }
        return threadID
    }

    private func takeRequestID() -> Int64 {
        defer { nextRequestID += 1 }
        return nextRequestID
    }

    private func emit(
        _ payload: HarnessEventPayload,
        for localSessionID: UUID,
        rawData: Data? = nil
    ) {
        sendHeldAnswerText(for: localSessionID)
        eventChannel.emit(payload, for: localSessionID, rawProviderEvent: rawData)
    }

    private func holdAnswerText(_ text: String, for localSessionID: UUID, rawData: Data) {
        if var held = heldAnswerText[localSessionID] {
            held.text += text
            held.rawData = rawData
            heldAnswerText[localSessionID] = held
            return
        }
        let delay = Self.publicationDelay(for: "item/agentMessage/delta") ?? .zero
        heldAnswerText[localSessionID] = (text, rawData, Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.sendHeldAnswerText(for: localSessionID)
        })
    }

    private func sendHeldAnswerText(for localSessionID: UUID) {
        guard let held = heldAnswerText.removeValue(forKey: localSessionID) else { return }
        held.send.cancel()
        eventChannel.emit(.assistantDelta(held.text), for: localSessionID, rawProviderEvent: held.rawData)
    }

    private func nextPresentationSequence(for localSessionID: UUID) -> UInt64 {
        let sequence = presentationSequenceByLocalSessionID[localSessionID] ?? 0
        presentationSequenceByLocalSessionID[localSessionID] = sequence + 1
        return sequence
    }

    private nonisolated func readVersion() async throws -> String {
        try await HarnessRuntimeVersionProbe.outputInBackground(executableURL: executableURL)
    }
}

extension CodexAdapter: HarnessSessionBranching {
    nonisolated var sessionBranchMethod: HarnessSessionBranchMethod? { .attachedSession }
}

extension CodexAdapter: HarnessSessionLifecycleProviding {
    func archiveProviderSession(providerSessionID: String) async throws {
        try await archiveThread(threadID: providerSessionID)
    }

    func unarchiveProviderSession(providerSessionID: String) async throws {
        try await unarchiveThread(threadID: providerSessionID)
    }

    func deleteProviderSession(_ session: HarnessSessionHandle) async throws {
        try await deleteThread(session)
    }

    func renameProviderSession(_ session: HarnessSessionHandle, to title: String) async throws {
        try await setThreadName(title, for: session)
    }
}

extension CodexAdapter: HarnessTaskTitleSuggesting {}

private extension CodexRPCID {
    var externalValue: String {
        switch self {
        case let .integer(value):
            "i:\(value)"
        case let .string(value):
            "s:\(value)"
        }
    }
}
