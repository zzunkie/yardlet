import Foundation
import YardletAgentTools
import Synchronization

actor ACPAdapter:
    HarnessAdapter,
    ProviderCapabilityProviding,
    HarnessPermissionActionResponding,
    HarnessWorkspaceRootsConfiguring,
    HarnessImageInputReporting,
    HarnessAgentToolConfiguring,
    HarnessYardletInstructionsConfiguring,
    HarnessModelCatalogReporting,
    HarnessInterruptedTurnContinuing,
    HarnessLaunchOptionConfiguring,
    HarnessFollowUpQueueing,
    HarnessSessionBranching,
    HarnessSessionForkOnStartConfiguring,
    HarnessReleasedSessionReopening,
    HarnessSharedProcessRecycling,
    HarnessBotSessionConfiguring {
    private struct PermissionKey: Hashable, Sendable {
        let sessionID: UUID
        let requestID: String
    }

    private struct PermissionContext: Sendable {
        let transport: any ACPTransport
        let rpcID: JSONValue
        let allowOptionID: String?
        let denyOptionID: String?
        let optionIDs: Set<String>
        let cancelActionID: String?
    }

    private static let cancelPermissionActionID = "__yardlet_acp_cancel__"

    private struct AssistantStreamState: Sendable {
        var messageID: String?
        var text: String
    }

    nonisolated let kind: HarnessKind

    private let executableURL: URL
    private let launchArguments: [String]
    private let launchEnvironmentOverrides: [String: String]
    private let transportFactory: @Sendable () -> any ACPTransport
    private var processes: [ACPProcessLane: ACPAgentProcess] = [:]
    private var laneByLocalSessionID: [UUID: ACPProcessLane] = [:]
    private var openingLaneByLocalSessionID: [UUID: ACPProcessLane] = [:]
    private var folderTasksByLane: [ACPProcessLane: [String: UUID]] = [:]
    private var laneMoves: [UUID: Task<Void, Error>] = [:]
    private let schemaCopies: AntigravitySchemaCopies?
    private let projector = ACPEventProjector()
    private let capabilityProjector = ACPCapabilityProjector()

    private let canLoadSession = Mutex(false)
    private let advertisesSessionFork = Mutex<Bool?>(nil)
    private var forkSourceByLocalSessionID: [UUID: String] = [:]
    private var serverNameOwners: [String: UUID] = [:]
    private var answersWithoutSignIn = false
    private var acceptsStdioMCPServers = true
    private var advertisesImagePrompts: Bool?
    private var advertisedPromptMedia: ACPPromptMediaSupport?
    private var nextRequestID: Int64 = 1
    private var promptTasks: [UUID: Task<Void, Never>] = [:]
    private var stoppingSessionIDs: Set<UUID> = []
    private var stopLimits: [UUID: Task<Void, Never>] = [:]
    private let stopAnswerLimit: Duration
    private var handles: [UUID: HarnessSessionHandle] = [:]
    private var localSessionIDByProviderID: [String: UUID] = [:]
    private var permissions: [PermissionKey: PermissionContext] = [:]
    private var answeredPermissions: Set<PermissionKey> = []
    private var activities: [UUID: [String: ACPToolCallState]] = [:]
    private var terminalActivityOrder: [UUID: [String]] = [:]
    private static let maxRetainedTerminalActivities = 128
    private var eventChannel = HarnessEventChannel()
    private var capabilityStateByLocalSessionID: [UUID: ProviderCapabilityState] = [:]
    private var capabilitySourceByLocalSessionID: [UUID: JSONValue] = [:]
    private var usesLegacyModeByLocalSessionID: Set<UUID> = []
    private var usesSessionModelByLocalSessionID: Set<UUID> = []
    private var usesGrokMetadataEffortByLocalSessionID: Set<UUID> = []
    private var assistantStreamByLocalSessionID: [UUID: AssistantStreamState] = [:]
    private var additionalRootsByLocalSessionID: [UUID: [URL]] = [:]
    private var agentToolServerByLocalSessionID: [UUID: AgentToolServerLaunch] = [:]
    private var yardletInstructionsByLocalSessionID: [UUID: YardletInstructionsDelivery] = [:]
    private var antigravityPermissionModeByLocalSessionID: [UUID: String] = [:]
    private var antigravityModelsByLocalSessionID: [UUID: [ProviderCapabilityChoice]] = [:]
    private var botFenceByLocalSessionID: [UUID: HarnessBotProcessFence] = [:]
    private let botFencing: any BotProcessFencing
    private var replayingProviderSessionIDs: Set<String> = []
    private let conversationStore: AntigravityConversationStore?
    private let agentTurnReadInterval: Duration
    private var agentTurnFollowers: [UUID: AntigravityAgentTurnFollower] = [:]
    private var agentTurnReadTasks: [UUID: Task<Void, Never>] = [:]
    private var redeliveries: [UUID: AntigravityRedelivery] = [:]
    private var heldNotices: [UUID: HeldNotice] = [:]
    private var updateStepsInputs: [UUID: [String: JSONValue]] = [:]
    private let liveSteer: AntigravityLiveSteer?
    private var steerLedgers: [UUID: AntigravitySteerLedger] = [:]
    var processMemoryReader: (@Sendable (Int32?) -> UInt64?)? = nil

    private struct HeldNotice {
        let chunk: String
        let messageID: String?
        let words: String
    }

    init(
        kind: HarnessKind,
        executableURL: URL,
        launchArguments: [String]? = nil,
        launchEnvironmentOverrides: [String: String]? = nil,
        schemaCopies: AntigravitySchemaCopies? = nil,
        conversationStore: AntigravityConversationStore? = nil,
        agentTurnReadInterval: Duration = .seconds(2),
        liveSteer: AntigravityLiveSteer? = nil,
        transportFactory: (@Sendable () -> any ACPTransport)? = nil,
        processMemoryReader: (@Sendable (Int32?) -> UInt64?)? = nil,
        botFencing: any BotProcessFencing = BotProcessFences.current,
        stopAnswerLimit: Duration = .seconds(30)
    ) {
        self.botFencing = botFencing
        self.stopAnswerLimit = stopAnswerLimit
        self.liveSteer = kind == .antigravityCLI ? liveSteer : nil
        self.kind = kind
        self.executableURL = executableURL.standardizedFileURL
        self.launchArguments = launchArguments
            ?? HarnessCatalog.descriptor(for: kind)?.launchArguments
            ?? []
        self.launchEnvironmentOverrides = launchEnvironmentOverrides ?? [:]
        self.schemaCopies = schemaCopies
        self.conversationStore = conversationStore
        self.agentTurnReadInterval = agentTurnReadInterval
        self.processMemoryReader = processMemoryReader
        let resourceOwner: TaskResourceOwner? = kind == .antigravityCLI ? .agentProcess(kind) : nil
        self.transportFactory = transportFactory
            ?? { ACPProcessTransport(executableURL: executableURL, resourceOwner: resourceOwner) }
    }

    func setLaunchOptions(_ options: [String: String], for localSessionID: UUID) {
        guard kind == .antigravityCLI else { return }
        antigravityPermissionModeByLocalSessionID[localSessionID] = AntigravityPermissionMode.saved(in: options)
    }

    func setAdditionalWorkspaceRoots(_ roots: [URL], for localSessionID: UUID) {
        if roots.isEmpty {
            additionalRootsByLocalSessionID.removeValue(forKey: localSessionID)
        } else {
            additionalRootsByLocalSessionID[localSessionID] = roots.map(\.standardizedFileURL)
        }
    }

    func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) {
        guard kind == .antigravityCLI, var server else {
            agentToolServerByLocalSessionID[localSessionID] = server
            return
        }
        let taken = Set(serverNameOwners.filter { $0.value != localSessionID }.keys)
        server.name = ACPProtocol.sessionServerName(for: server.acpServer, of: localSessionID, avoiding: taken)
        serverNameOwners[server.name] = localSessionID
        agentToolServerByLocalSessionID[localSessionID] = server
    }

    func setYardletInstructions(_ instructions: YardletInstructionsDelivery?, for localSessionID: UUID) {
        yardletInstructionsByLocalSessionID[localSessionID] = instructions
    }

    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) -> Bool {
        guard handles[localSessionID] == nil, openingLaneByLocalSessionID[localSessionID] == nil else { return false }
        botFenceByLocalSessionID.removeValue(forKey: localSessionID)?.stop()
        guard policy.restricts else { return true }
        guard let fence = HarnessBotProcessFence(kind: kind, policy: policy, fencing: botFencing), fence.isAvailable
        else { return false }
        botFenceByLocalSessionID[localSessionID] = fence
        return true
    }

    private func botLaunchWrap(for lane: ACPProcessLane) -> (@Sendable (BotProcessLaunch) throws -> BotFencedLaunch)? {
        guard case let .bot(localSessionID) = lane, let fence = botFenceByLocalSessionID[localSessionID] else { return nil }
        let server = agentToolServerByLocalSessionID[localSessionID]
        fence.attach(toolServer: server?.name, socket: server?.environment[AgentToolEnvironment.endpoint])
        return { try fence.wrap($0) }
    }

    private func sessionMeta(for localSessionID: UUID, loading: Bool) -> JSONValue? {
        let text = yardletInstructionsByLocalSessionID[localSessionID]?.text
        let meta: JSONValue?
        switch YardletInstructionsRoute.route(for: kind) {
        case .grokSessionRules: meta = YardletInstructionsLaunch.grokSessionMeta(text)
        case .antigravitySystemPrompt: meta = loading ? nil : YardletInstructionsLaunch.antigravitySessionMeta(text)
        default: meta = nil
        }
        guard kind == .antigravityCLI else { return meta }
        let servers = mcpServers(for: localSessionID).compactMap { $0["name"]?.stringValue }
        return ACPProtocol.antigravityMeta(meta, eagerMcpServers: servers)
    }

    private func mcpServers(for localSessionID: UUID) -> [JSONValue] {
        guard acceptsStdioMCPServers, let server = agentToolServerByLocalSessionID[localSessionID] else { return [] }
        return [server.acpServer]
    }

    nonisolated var sessionBranchMethod: HarnessSessionBranchMethod? {
        advertisesSessionFork.withLock { $0 } == true ? .agentSession : nil
    }

    nonisolated var knowsSessionBranchMethod: Bool { advertisesSessionFork.withLock { $0 } != nil }

    nonisolated var reopensReleasedSessions: Bool { canLoadSession.withLock { $0 } }

    func setForkedProviderSessionID(_ providerSessionID: String?, for localSessionID: UUID) {
        forkSourceByLocalSessionID[localSessionID] = providerSessionID
    }

    func acceptsImageInput(for localSessionID: UUID) -> Bool? {
        advertisesImagePrompts
    }

    func acceptsAudioInput(for localSessionID: UUID) -> Bool? {
        advertisedPromptMedia?.audio
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        guard ExecutableLookup.current.isProgram(executableURL) else {
            throw HarnessAdapterError.runtimeNotFound(executableURL)
        }
        let version = try await readVersion()
        let attributes = try FileManager.default.attributesOfItem(
            atPath: executableURL.path(percentEncoded: false)
        )
        let fingerprint = [
            executableURL.path(percentEncoded: false),
            version,
            (attributes[.size] as? NSNumber)?.stringValue ?? "unknown-size",
            (attributes[.modificationDate] as? Date).map { String($0.timeIntervalSince1970) }
                ?? "unknown-mtime"
        ].joined(separator: "|")
        return HarnessRuntimeDescriptor(
            harness: kind,
            executableURL: executableURL,
            version: version,
            capabilities: HarnessCapabilities(
                canResume: true,
                canInterrupt: true,
                hasStructuredPermissions: true,
                hasStructuredActivities: true,
                hasPlans: true,
                acceptsImages: advertisesImagePrompts ?? false,
                hasSubagents: false
            ),
            fingerprint: fingerprint
        )
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws
        -> HarnessSessionHandle {
        let forkSource = forkSourceByLocalSessionID.removeValue(forKey: request.localSessionID)
        let lane = beginOpening(request.localSessionID, in: request.workspaceURL)
        defer { openingLaneByLocalSessionID.removeValue(forKey: request.localSessionID) }
        let transport = try await ensureInitialized(
            lane,
            workspaceURL: request.workspaceURL,
            localSessionID: request.localSessionID
        )
        do {
            let id = takeRequestID()
            let message: JSONValue
            if let forkSource {
                guard advertisesSessionFork.withLock({ $0 }) == true else {
                    throw HarnessAdapterError.capabilityUnavailable(
                        L10n.format("%@ does not advertise ACP session forking", kind.displayName))
                }
                message = ACPProtocol.forkSession(
                    id: id,
                    providerSessionID: forkSource,
                    workspaceURL: request.workspaceURL,
                    mcpServers: mcpServers(for: request.localSessionID),
                    meta: sessionMeta(for: request.localSessionID, loading: true)
                )
            } else {
                message = ACPProtocol.newSession(
                    id: id,
                    workspaceURL: request.workspaceURL,
                    mcpServers: mcpServers(for: request.localSessionID),
                    meta: sessionMeta(for: request.localSessionID, loading: false)
                )
            }
            let result = try await transport.request(message, id: id)
            guard let providerSessionID = result["sessionId"]?.stringValue else {
                throw HarnessAdapterError.invalidProviderEvent(forkSource == nil
                    ? L10n.string("ACP session/new response is missing sessionId")
                    : L10n.string("ACP session/fork response is missing sessionId"))
            }
            let handle = HarnessSessionHandle(
                harness: kind,
                localSessionID: request.localSessionID,
                providerSessionID: providerSessionID,
                workspaceURL: request.workspaceURL.standardizedFileURL
            )
            rememberCapabilities(result, for: handle)
            register(handle, on: lane)
            if let prompt = request.initialPrompt, !prompt.isEmpty {
                try await send(prompt, to: handle)
            }
            return handle
        } catch {
            openingLaneByLocalSessionID.removeValue(forKey: request.localSessionID)
            await stopProcessIfUnused(lane, used: transport)
            throw error
        }
    }

    func resumeSession(
        providerSessionID: String,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> HarnessSessionHandle {
        if kind == .antigravityCLI,
           AntigravityACPOptions.isPrintModePlaceholder(providerSessionID, localSessionID: localSessionID) {
            return try await createSession(CreateHarnessSessionRequest(
                localSessionID: localSessionID, workspaceURL: workspaceURL, initialPrompt: nil))
        }
        let lane = beginOpening(localSessionID, in: workspaceURL)
        defer { openingLaneByLocalSessionID.removeValue(forKey: localSessionID) }
        let transport = try await ensureInitialized(lane, workspaceURL: workspaceURL, localSessionID: localSessionID)
        guard canLoadSession.withLock({ $0 }) else {
            openingLaneByLocalSessionID.removeValue(forKey: localSessionID)
            await stopProcessIfUnused(lane, used: transport)
            if answersWithoutSignIn { throw HarnessSignInRequired() }
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.format(
                    "%@ does not advertise ACP session loading",
                    kind.displayName
                )
            )
        }
        replayingProviderSessionIDs.insert(providerSessionID)
        do {
            let id = takeRequestID()
            let result = try await transport.request(
                ACPProtocol.loadSession(
                    id: id,
                    providerSessionID: providerSessionID,
                    workspaceURL: workspaceURL,
                    mcpServers: mcpServers(for: localSessionID),
                    meta: sessionMeta(for: localSessionID, loading: true)
                ),
                id: id
            )
            let handle = HarnessSessionHandle(
                harness: kind,
                localSessionID: localSessionID,
                providerSessionID: providerSessionID,
                workspaceURL: workspaceURL.standardizedFileURL
            )
            rememberCapabilities(result, for: handle)
            register(handle, on: lane)
            return handle
        } catch {
            replayingProviderSessionIDs.remove(providerSessionID)
            openingLaneByLocalSessionID.removeValue(forKey: localSessionID)
            await stopProcessIfUnused(lane, used: transport)
            throw error
        }
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        try await sendPrompt(text: prompt, images: [], to: session)
    }

    func send(_ input: HarnessUserInput, to session: HarnessSessionHandle) async throws {
        let images = input.images.isEmpty ? [] : try requireAdvertisedImages(input)
        let support = advertisedPromptMedia ?? .none
        let content = await Task.detached(priority: .userInitiated) {
            ACPPromptContent.prepare(input, support: support)
        }.value
        try await sendPrompt(text: content.text, images: images, media: content.media, to: session)
    }

    private func requireAdvertisedImages(
        _ input: HarnessUserInput
    ) throws -> [HarnessUserInput.EncodedImage] {
        guard advertisesImagePrompts == true else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.format("%@ does not advertise ACP image prompts", kind.displayName)
            )
        }
        return try input.encodedImages()
    }

    private func sendPrompt(
        text: String,
        images: [HarnessUserInput.EncodedImage],
        media: [ACPEncodedMedia] = [],
        to session: HarnessSessionHandle
    ) async throws {
        await waitForLaneMove(of: session.localSessionID)
        try requireRegistered(session)
        guard promptTasks[session.localSessionID] == nil else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("An ACP prompt is already running")
            )
        }
        replayingProviderSessionIDs.remove(session.providerSessionID)
        followAgentTurns(of: session.localSessionID, duringPrompt: true)
        heldNotices.removeValue(forKey: session.localSessionID)
        assistantStreamByLocalSessionID.removeValue(forKey: session.localSessionID)
        discardSteers(of: session)
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
        let id = takeRequestID()
        let transport = transport(of: session.localSessionID)
        endStop(of: session.localSessionID)
        promptTasks[session.localSessionID] = Task { [weak self] in
            do {
                let result = try await transport.requestWithoutTimeout(
                    ACPProtocol.prompt(
                        id: id,
                        providerSessionID: session.providerSessionID,
                        text: text,
                        images: images,
                        media: media
                    ),
                    id: id
                )
                if let usage = ACPEventProjector().usage(from: result) {
                    await self?.emit(.usageUpdated(usage), for: session.localSessionID)
                }
                try? await Task.sleep(for: .milliseconds(20))
                await self?.finishPrompt(for: session, stopReason: result["stopReason"]?.stringValue)
            } catch {
                guard !Task.isCancelled else { return }
                await self?.failPrompt(error, for: session)
            }
        }
    }

    func continueInterruptedTurn(in session: HarnessSessionHandle, after cut: TurnCut) async throws -> Bool {
        try requireRegistered(session)
        guard promptTasks[session.localSessionID] == nil else { return false }
        try await sendPrompt(text: RestartContinuation.claudeText(after: cut), images: [], to: session)
        return true
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        let stopsRunningTurn = promptTasks[session.localSessionID] != nil
        let worksByItself = agentTurnFollowers[session.localSessionID]?.isRunning == true
        if stopsRunningTurn {
            stoppingSessionIDs.insert(session.localSessionID)
            limitStop(of: session.localSessionID)
        }
        do {
            for key in permissions.keys where key.sessionID == session.localSessionID {
                guard let context = permissions[key] else { continue }
                try await answer(key, context, with: nil)
            }
            try await transport(of: session.localSessionID).send(
                ACPProtocol.cancel(providerSessionID: session.providerSessionID)
            )
        } catch {
            if stopsRunningTurn, case HarnessAdapterError.processExited = error { return }
            endStop(of: session.localSessionID)
            guard worksByItself, case HarnessAdapterError.processExited = error else { throw error }
        }
        emitAgentTurnPayloads(agentTurnFollowers[session.localSessionID]?.stop() ?? [], for: session.localSessionID)
    }

    private func limitStop(of localSessionID: UUID) {
        guard stopLimits[localSessionID] == nil else { return }
        stopLimits[localSessionID] = Task { [weak self, stopAnswerLimit] in
            repeat {
                try? await Task.sleep(for: stopAnswerLimit, clock: .suspending)
                guard !Task.isCancelled else { return }
            } while await self?.endUnansweringProgram(of: localSessionID) == false
        }
    }

    private func endStop(of localSessionID: UUID) {
        stoppingSessionIDs.remove(localSessionID)
        stopLimits.removeValue(forKey: localSessionID)?.cancel()
    }

    private func endUnansweringProgram(of localSessionID: UUID) async -> Bool {
        guard !Task.isCancelled, promptTasks[localSessionID] != nil, let lane = laneByLocalSessionID[localSessionID],
              let process = processes[lane] else { return true }
        let isShared = laneByLocalSessionID.contains { id, other in
            id != localSessionID && other == lane
                && (promptTasks[id] != nil || agentTurnFollowers[id]?.isRunning == true)
        }
        guard !isShared, !openingLaneByLocalSessionID.values.contains(lane) else { return false }
        stopLimits[localSessionID] = nil
        await transportEnded(process.transport)
        return true
    }

    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws {
        let (key, context) = try permission(permissionRequestID, in: session)
        let optionID: String?
        switch decision {
        case .allow:
            guard let allowOptionID = context.allowOptionID else {
                throw HarnessAdapterError.invalidProviderEvent(
                    L10n.string("ACP permission request has no allow option")
                )
            }
            optionID = allowOptionID
        case .deny:
            optionID = context.denyOptionID
        }
        try await answer(key, context, with: optionID)
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
    }

    func respond(
        to permissionRequestID: String,
        selectedActionID: String,
        in session: HarnessSessionHandle
    ) async throws {
        let (key, context) = try permission(permissionRequestID, in: session)
        let optionID: String?
        if context.optionIDs.contains(selectedActionID) {
            optionID = selectedActionID
        } else if context.cancelActionID == selectedActionID {
            optionID = nil
        } else {
            throw HarnessAdapterError.invalidProviderEvent(
                L10n.string("ACP permission action is not available")
            )
        }
        try await answer(key, context, with: optionID)
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
    }

    private func permission(_ requestID: String, in session: HarnessSessionHandle) throws -> (PermissionKey, PermissionContext) {
        try requireRegistered(session)
        let key = PermissionKey(sessionID: session.localSessionID, requestID: requestID)
        if let context = permissions[key] { return (key, context) }
        if answeredPermissions.contains(key) { throw HarnessRequestAlreadyAnswered() }
        throw HarnessAdapterError.invalidProviderEvent(L10n.string("Unknown or already-resolved ACP permission request"))
    }

    private func answer(_ key: PermissionKey, _ context: PermissionContext, with optionID: String?) async throws {
        permissions.removeValue(forKey: key)
        answeredPermissions.insert(key)
        do {
            try await context.transport.send(ACPProtocol.permissionResponse(id: context.rpcID, optionID: optionID))
        } catch {
            if answeredPermissions.remove(key) != nil { permissions[key] = context }
            throw error
        }
    }

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        let stream = eventChannel.subscribe(to: session.localSessionID)
        if handles[session.localSessionID] != session { eventChannel.finish(session.localSessionID) }
        return stream
    }

    func providerCapabilities(for session: HarnessSessionHandle) async throws
        -> ProviderCapabilityState {
        try requireRegistered(session)
        var state = capabilityStateByLocalSessionID[session.localSessionID]
            ?? capabilityProjector.state(from: .object([:]), harness: kind)
        state.acceptsImageInput = advertisesImagePrompts
        state.acceptsAudioInput = advertisedPromptMedia?.audio
        return presented(state, for: session.localSessionID)
    }

    private func presented(_ state: ProviderCapabilityState, for localSessionID: UUID) -> ProviderCapabilityState {
        guard kind == .antigravityCLI else { return state }
        return AntigravityACPOptions.project(state, permissionMode: antigravityPermissionModeByLocalSessionID[localSessionID])
    }

    func setProviderOption(
        id: String,
        value: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        await waitForLaneMove(of: session.localSessionID)
        try requireRegistered(session)
        guard kind == .antigravityCLI else {
            return try await setSessionOption(id: id, value: value, in: session)
        }
        let current = capabilityStateByLocalSessionID[session.localSessionID]
            ?? capabilityProjector.state(from: .object([:]), harness: kind)
        var state = current
        switch try AntigravityACPOptions.step(id: id, value: value, selectors: current.selectors,
                                              models: antigravityModelsByLocalSessionID[session.localSessionID] ?? []) {
        case let .permission(mode, sessionMode):
            let previous = antigravityPermissionModeByLocalSessionID[session.localSessionID]
            antigravityPermissionModeByLocalSessionID[session.localSessionID] = mode
            do {
                if let sessionMode {
                    state = try await setSessionOption(
                        id: AntigravityACPOptions.sessionModeConfigID, value: sessionMode, in: session)
                }
                if promptTasks[session.localSessionID] == nil { try await moveToItsLane(session) }
            } catch {
                antigravityPermissionModeByLocalSessionID[session.localSessionID] = previous
                throw error
            }
            state = capabilityStateByLocalSessionID[session.localSessionID] ?? state
        case let .send(values):
            for config in values {
                state = try await setSessionOption(id: config.id, value: config.value, in: session)
            }
        case .none:
            break
        }
        state.acceptsImageInput = advertisesImagePrompts
        state.acceptsAudioInput = advertisedPromptMedia?.audio
        return presented(state, for: session.localSessionID)
    }

    private func setSessionOption(
        id: String,
        value: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        let requestID = takeRequestID()
        let request: JSONValue
        if id == "model",
           usesSessionModelByLocalSessionID.contains(session.localSessionID) {
            request = ACPProtocol.setModel(
                id: requestID,
                providerSessionID: session.providerSessionID,
                modelID: value
            )
        } else if id == "reasoning_effort",
                  usesGrokMetadataEffortByLocalSessionID.contains(session.localSessionID),
                  let modelID = capabilityStateByLocalSessionID[session.localSessionID]?
                    .selectors.first(where: { $0.id == "model" })?.currentValue {
            request = ACPProtocol.setModel(
                id: requestID,
                providerSessionID: session.providerSessionID,
                modelID: modelID,
                reasoningEffort: value
            )
        } else if usesLegacyModeByLocalSessionID.contains(session.localSessionID) && id == "mode" {
            request = ACPProtocol.setMode(
                id: requestID,
                providerSessionID: session.providerSessionID,
                modeID: value
            )
        } else {
            request = ACPProtocol.setConfigOption(
                id: requestID,
                providerSessionID: session.providerSessionID,
                configID: id,
                value: value
            )
        }
        let result = try await transport(of: session.localSessionID).request(request, id: requestID)
        var state = capabilityStateByLocalSessionID[session.localSessionID]
            ?? capabilityProjector.state(from: .object([:]), harness: kind)
        let projected = capabilityProjector.configOptions(from: result)
        if !projected.isEmpty {
            state.selectors = projected
            usesLegacyModeByLocalSessionID.remove(session.localSessionID)
        } else if id == "model",
                  let source = capabilitySourceByLocalSessionID[session.localSessionID] {
            let currentEffort = state.selectors.first(where: {
                $0.id == "reasoning_effort"
            })?.currentValue
            state.selectors = capabilityProjector.selectors(
                from: source,
                harness: kind,
                selectedModelID: value,
                selectedReasoningEffort: currentEffort
            )
        } else if let index = state.selectors.firstIndex(where: { $0.id == id }) {
            state.selectors[index].currentValue = value
        }
        state.actionMessage = L10n.format("%@ updated", state.selectors.first {
            $0.id == id
        }?.name ?? id)
        state.acceptsImageInput = advertisesImagePrompts
        state.acceptsAudioInput = advertisedPromptMedia?.audio
        capabilityStateByLocalSessionID[session.localSessionID] = state
        return state
    }

    func performProviderAction(
        id: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        try requireRegistered(session)
        throw HarnessAdapterError.capabilityUnavailable(
            L10n.string("This ACP session does not expose that action")
        )
    }

    func close(_ session: HarnessSessionHandle) async {
        let lane = laneByLocalSessionID[session.localSessionID]
        let wasOpen = forget(session)
        eventChannel.close(session.localSessionID)
        if wasOpen, let lane, let process = processes[lane] {
            await release(session.providerSessionID, on: lane, from: process.transport)
        }
    }

    private func release(_ providerSessionID: String, on lane: ACPProcessLane, from transport: any ACPTransport) async {
        guard let process = processes[lane], process.transport === transport else { return }
        guard uses(lane) else {
            await stopProcess(lane)
            return
        }
        guard process.canCloseSession else { return }
        let id = takeRequestID()
        try? await transport.send(ACPProtocol.closeSession(id: id, providerSessionID: providerSessionID))
    }

    private func forget(_ session: HarnessSessionHandle) -> Bool {
        discardSteers(of: session)
        let wasOpen = handles.removeValue(forKey: session.localSessionID) != nil
        laneByLocalSessionID.removeValue(forKey: session.localSessionID)
        localSessionIDByProviderID.removeValue(forKey: session.providerSessionID)
        replayingProviderSessionIDs.remove(session.providerSessionID)
        promptTasks.removeValue(forKey: session.localSessionID)?.cancel()
        endStop(of: session.localSessionID)
        agentTurnReadTasks.removeValue(forKey: session.localSessionID)?.cancel()
        agentTurnFollowers.removeValue(forKey: session.localSessionID)
        redeliveries.removeValue(forKey: session.localSessionID)
        heldNotices.removeValue(forKey: session.localSessionID)
        updateStepsInputs.removeValue(forKey: session.localSessionID)
        permissions = permissions.filter { $0.key.sessionID != session.localSessionID }
        answeredPermissions = answeredPermissions.filter { $0.sessionID != session.localSessionID }
        activities.removeValue(forKey: session.localSessionID)
        terminalActivityOrder.removeValue(forKey: session.localSessionID)
        capabilityStateByLocalSessionID.removeValue(forKey: session.localSessionID)
        capabilitySourceByLocalSessionID.removeValue(forKey: session.localSessionID)
        usesLegacyModeByLocalSessionID.remove(session.localSessionID)
        usesSessionModelByLocalSessionID.remove(session.localSessionID)
        usesGrokMetadataEffortByLocalSessionID.remove(session.localSessionID)
        assistantStreamByLocalSessionID.removeValue(forKey: session.localSessionID)
        additionalRootsByLocalSessionID.removeValue(forKey: session.localSessionID)
        agentToolServerByLocalSessionID.removeValue(forKey: session.localSessionID)
        yardletInstructionsByLocalSessionID.removeValue(forKey: session.localSessionID)
        antigravityPermissionModeByLocalSessionID.removeValue(forKey: session.localSessionID)
        antigravityModelsByLocalSessionID.removeValue(forKey: session.localSessionID)
        botFenceByLocalSessionID.removeValue(forKey: session.localSessionID)?.stop()
        forkSourceByLocalSessionID.removeValue(forKey: session.localSessionID)
        return wasOpen
    }

    func launchArguments(for localSessionID: UUID) -> [String] {
        launchArguments + HarnessWorkspaceRootLaunchArguments.arguments(
            for: additionalRootsByLocalSessionID[localSessionID] ?? [],
            harness: kind
        )
    }

    private func lane(for localSessionID: UUID, in workspaceURL: URL) -> ACPProcessLane {
        if botFenceByLocalSessionID[localSessionID] != nil { return .bot(localSessionID) }
        if kind == .antigravityCLI,
           antigravityPermissionModeByLocalSessionID[localSessionID] == AntigravityPermissionMode.bypass {
            return .approvesItself
        }
        guard ACPProtocol.sharesMCPServersInFolder(kind) else { return .standard }
        if let open = laneByLocalSessionID[localSessionID] { return open }
        let folder = ACPProtocol.folderKey(workspaceURL)
        var lane = ACPProcessLane.standard
        while let task = folderTasksByLane[lane]?[folder], task != localSessionID {
            lane = lane.nextStandard
        }
        return lane
    }

    private func beginOpening(_ localSessionID: UUID, in workspaceURL: URL) -> ACPProcessLane {
        let lane = lane(for: localSessionID, in: workspaceURL)
        openingLaneByLocalSessionID[localSessionID] = lane
        if ACPProtocol.sharesMCPServersInFolder(kind) {
            folderTasksByLane[lane, default: [:]][ACPProtocol.folderKey(workspaceURL)] = localSessionID
        }
        return lane
    }

    private func transport(for lane: ACPProcessLane) -> any ACPTransport {
        if let process = processes[lane] { return process.transport }
        let transport = transportFactory()
        processes[lane] = ACPAgentProcess(transport: transport)
        return transport
    }

    private func transport(of localSessionID: UUID) -> any ACPTransport {
        transport(for: laneByLocalSessionID[localSessionID] ?? .standard)
    }

    private func ensureInitialized(
        _ lane: ACPProcessLane,
        workspaceURL: URL,
        localSessionID: UUID
    ) async throws -> any ACPTransport {
        let transport = transport(for: lane)
        guard processes[lane]?.initialized != true else { return transport }
        do {
            if schemaCopies != nil { await AntigravitySchemaCopies.waitForSweeps() }
            try await transport.start(
                ACPLaunchConfiguration(
                    arguments: launchArguments(for: localSessionID) + lane.launchArguments,
                    workspaceURL: workspaceURL,
                    environmentOverrides: launchEnvironmentOverrides,
                    wrap: botLaunchWrap(for: lane)
                )
            )
            let stream = await transport.messages()
            if processes[lane]?.transport === transport, processes[lane]?.messageTask == nil {
                processes[lane]?.messageTask = Task { [weak self] in
                    for await frame in stream {
                        guard !Task.isCancelled else { break }
                        await self?.accept(frame, from: transport)
                    }
                    guard !Task.isCancelled else { return }
                    await self?.transportEnded(transport)
                }
            }
            let id = takeRequestID()
            let result = try await transport.request(ACPProtocol.initialize(id: id), id: id)
            guard result["protocolVersion"]?.integerValue == 1 else {
                throw HarnessAdapterError.unsupportedRuntime(
                    version: "ACP \(result["protocolVersion"]?.integerValue ?? -1)"
                )
            }
            guard processes[lane]?.transport === transport else {
                throw HarnessAdapterError.processExited(code: -1, message: "ACP transport stopped")
            }
            let loads = result["agentCapabilities"]?["loadSession"]?.boolValue == true
            canLoadSession.withLock { $0 = loads }
            let forks = ACPProtocol.advertisesSessionFork(agentCapabilities: result["agentCapabilities"])
            advertisesSessionFork.withLock { $0 = forks }
            answersWithoutSignIn = ACPProtocol.answersWithoutSignIn(
                kind, agentCapabilities: result["agentCapabilities"])
            processes[lane]?.canCloseSession = result["agentCapabilities"]?["sessionCapabilities"]?["close"]?
                .objectValue != nil
            acceptsStdioMCPServers = ACPProtocol.acceptsStdioMCPServers(initializeResult: result)
            advertisesImagePrompts = result["agentCapabilities"]?["promptCapabilities"]?["image"]?
                .boolValue == true
            advertisedPromptMedia = ACPPromptMediaSupport(
                promptCapabilities: result["agentCapabilities"]?["promptCapabilities"])
            processes[lane]?.initialized = true
            return transport
        } catch {
            if processes[lane]?.transport === transport { await stopProcess(lane) }
            throw error
        }
    }

    private func register(_ handle: HarnessSessionHandle, on lane: ACPProcessLane) {
        handles[handle.localSessionID] = handle
        laneByLocalSessionID[handle.localSessionID] = lane
        localSessionIDByProviderID[handle.providerSessionID] = handle.localSessionID
        emit(.sessionStarted(handle), for: handle.localSessionID)
        emit(.sessionStatusChanged(.ready), for: handle.localSessionID)
    }

    private func moveToItsLane(_ session: HarnessSessionHandle) async throws {
        await waitForLaneMove(of: session.localSessionID)
        let move = Task {
            defer { laneMoves.removeValue(forKey: session.localSessionID) }
            try await performLaneMove(session)
        }
        laneMoves[session.localSessionID] = move
        try await move.value
    }

    private func waitForLaneMove(of localSessionID: UUID) async {
        while let move = laneMoves[localSessionID] { _ = await move.result }
    }

    private func performLaneMove(_ session: HarnessSessionHandle) async throws {
        let id = session.localSessionID
        let lane = lane(for: id, in: session.workspaceURL)
        guard handles[id] == session, let current = laneByLocalSessionID[id], current != lane else { return }
        openingLaneByLocalSessionID[id] = lane
        defer { openingLaneByLocalSessionID.removeValue(forKey: id) }
        let target = try await ensureInitialized(lane, workspaceURL: session.workspaceURL, localSessionID: id)
        let previous = capabilityStateByLocalSessionID[id]
        let wasReplaying = replayingProviderSessionIDs.contains(session.providerSessionID)
        replayingProviderSessionIDs.insert(session.providerSessionID)
        let result: JSONValue
        do {
            let requestID = takeRequestID()
            result = try await target.request(
                ACPProtocol.loadSession(
                    id: requestID,
                    providerSessionID: session.providerSessionID,
                    workspaceURL: session.workspaceURL,
                    mcpServers: mcpServers(for: id),
                    meta: sessionMeta(for: id, loading: true)
                ),
                id: requestID
            )
        } catch {
            if !wasReplaying { replayingProviderSessionIDs.remove(session.providerSessionID) }
            openingLaneByLocalSessionID.removeValue(forKey: id)
            await stopProcessIfUnused(lane, used: target)
            throw error
        }
        openingLaneByLocalSessionID.removeValue(forKey: id)
        guard handles[id] == session, laneByLocalSessionID[id] == current else {
            await release(session.providerSessionID, on: lane, from: target)
            return
        }
        let source = transport(for: current)
        laneByLocalSessionID[id] = lane
        agentTurnFollowers[id]?.stepsWaitForApproval = lane.stepsWaitForApproval
        rememberCapabilities(result, for: session)
        for selector in previous?.selectors ?? [] {
            guard let loaded = capabilityStateByLocalSessionID[id]?.selectors.first(where: { $0.id == selector.id }),
                  loaded.currentValue != selector.currentValue,
                  loaded.choices.contains(where: { $0.value == selector.currentValue }) else { continue }
            _ = try? await setSessionOption(id: selector.id, value: selector.currentValue, in: session)
        }
        capabilityStateByLocalSessionID[id]?.actionMessage = previous?.actionMessage
        await release(session.providerSessionID, on: current, from: source)
    }

    private func accept(_ frame: ACPRawFrame, from transport: any ACPTransport) async {
        let value = frame.value
        if value["method"]?.stringValue == "session/request_permission",
           let rpcID = value["id"] {
            if let providerSessionID = value["params"]?["sessionId"]?.stringValue,
               let localSessionID = localSessionIDByProviderID[providerSessionID] {
                releaseHeldNotice(of: localSessionID, rawData: frame.data)
                completeAssistantIfNeeded(for: localSessionID, rawData: frame.data)
            }
            await acceptPermissionRequest(value, rpcID: rpcID, rawData: frame.data, from: transport)
            return
        }
        if value["id"] != nil, value["method"] != nil {
            try? await transport.send(ACPProtocol.methodNotFound(id: value["id"] ?? .null))
            return
        }
        guard ["session/update", "_x.ai/session/update"].contains(
            value["method"]?.stringValue
        ),
              let providerSessionID = value["params"]?["sessionId"]?.stringValue,
              let localSessionID = localSessionIDByProviderID[providerSessionID],
              let update = value["params"]?["update"] else { return }

        let updateKind = update["sessionUpdate"]?.stringValue
        if replayingProviderSessionIDs.contains(providerSessionID), ACPReplayTranscript.conversationUpdates.contains(updateKind ?? "") {
            return
        }
        if redeliveries[localSessionID]?.absorbs(update) == true { return }
        if updateKind == "user_message_chunk", promptTasks[localSessionID] != nil,
           var ledger = steerLedgers[localSessionID] {
            let read = ledger.read(chunk: update["content"]?["text"]?.stringValue ?? "")
            steerLedgers[localSessionID] = ledger
            if let read {
                releaseHeldNotice(of: localSessionID, rawData: frame.data)
                completeAssistantIfNeeded(for: localSessionID, rawData: frame.data)
                emit(.followUpDelivery(.init(messageID: read, state: .read, joinsRunningTurn: true)),
                     for: localSessionID, rawData: frame.data)
            }
            return
        }
        if promptTasks[localSessionID] == nil,
           ACPReplayTranscript.conversationUpdates.contains(updateKind ?? ""),
           updateKind != "user_message_chunk",
           let payloads = agentTurnFollowers[localSessionID]?.noteLiveStream() {
            for payload in payloads { emit(payload, for: localSessionID, rawData: frame.data) }
        }
        if updateKind == "turn_completed",
           let usage = projector.usage(from: update) {
            emit(.usageUpdated(usage), for: localSessionID, rawData: frame.data)
            return
        }
        if updateKind == "usage_update" {
            if let usage = projector.contextUsage(fromUsageUpdate: update) {
                emit(.usageUpdated(usage), for: localSessionID, rawData: frame.data)
            }
            return
        }
        if updateKind == "agent_message_chunk",
           update["content"]?["type"]?.stringValue == "text",
           let text = update["content"]?["text"]?.stringValue {
            let messageID = update["messageId"]?.stringValue
            releaseHeldNotice(of: localSessionID, rawData: frame.data)
            if kind == .antigravityCLI, let words = AntigravityNotice.words(in: text) {
                if let limit = AntigravityPlanLimit.limit(inNotice: text, receivedAt: Date()) {
                    completeAssistantIfNeeded(for: localSessionID, rawData: frame.data)
                    emit(.usageLimitReached(limit), for: localSessionID, rawData: frame.data)
                    return
                }
                if !AntigravityNotice.isRetry(words) {
                    heldNotices[localSessionID] = HeldNotice(chunk: text, messageID: messageID, words: words)
                    return
                }
            }
            acceptAssistantChunk(
                text,
                messageID: messageID,
                for: localSessionID,
                rawData: frame.data
            )
            return
        }

        if ["agent_thought_chunk", "tool_call", "plan"].contains(updateKind) {
            releaseHeldNotice(of: localSessionID, rawData: frame.data)
            completeAssistantIfNeeded(for: localSessionID, rawData: frame.data)
        }

        if updateKind == "config_option_update" {
            let previous = capabilityStateByLocalSessionID[localSessionID] ?? .empty
            var state = previous
            let selectors = capabilityProjector.configOptions(from: update)
            if !selectors.isEmpty { state.selectors = selectors }
            capabilityStateByLocalSessionID[localSessionID] = state
            if state != previous {
                emit(.providerCapabilitiesChanged, for: localSessionID, rawData: frame.data)
            }
            return
        }
        if updateKind == "current_mode_update",
           let modeID = update["modeId"]?.stringValue {
            let previous = capabilityStateByLocalSessionID[localSessionID] ?? .empty
            var state = previous
            if let index = state.selectors.firstIndex(where: { $0.id == "mode" }) {
                state.selectors[index].currentValue = modeID
            }
            capabilityStateByLocalSessionID[localSessionID] = state
            if state != previous {
                emit(.providerCapabilitiesChanged, for: localSessionID, rawData: frame.data)
            }
            return
        }

        if ["tool_call", "tool_call_update"].contains(updateKind),
           let toolCallID = update["toolCallId"]?.stringValue {
            if updateKind == "tool_call" {
                updateStepsInputs[localSessionID]?.removeValue(forKey: toolCallID)
            }
            let previous = updateKind == "tool_call" ? nil : activities[localSessionID]?[toolCallID]
            if let state = projector.toolCall(from: update, previous: previous) {
                activities[localSessionID, default: [:]][toolCallID] = state
                recordActivityLifecycle(toolCallID, status: state.status, for: localSessionID)
                emit(state.payload(isStart: updateKind == "tool_call"), for: localSessionID, rawData: frame.data)
                let wasCompleted = previous?.status == .completed
                if !wasCompleted,
                   state.status != .failed,
                   ACPEventProjector.isUpdateStepsActivity(state.activity),
                   let rawInput = update["rawInput"],
                   rawInput["steps"]?.arrayValue != nil {
                    updateStepsInputs[localSessionID, default: [:]][toolCallID] = rawInput
                }
                if state.status == .completed {
                    let rawInput = updateStepsInputs[localSessionID]?.removeValue(forKey: toolCallID)
                    if !wasCompleted,
                       ACPEventProjector.isUpdateStepsActivity(state.activity),
                       let rawInput,
                       let plan = ACPEventProjector.planFromUpdateSteps(rawInput) {
                        emit(.planUpdated(plan), for: localSessionID, rawData: frame.data)
                    }
                } else if state.status == .failed {
                    updateStepsInputs[localSessionID]?.removeValue(forKey: toolCallID)
                }
            }
            return
        }
        for payload in projector.payloads(from: update) {
            emit(payload, for: localSessionID, rawData: frame.data)
        }
    }

    private func rememberCapabilities(_ result: JSONValue, for handle: HarnessSessionHandle) {
        var state = capabilityProjector.state(from: result, harness: kind)
        state.acceptsImageInput = advertisesImagePrompts
        state.acceptsAudioInput = advertisedPromptMedia?.audio
        capabilityStateByLocalSessionID[handle.localSessionID] = state
        capabilitySourceByLocalSessionID[handle.localSessionID] = result
        if kind == .antigravityCLI {
            antigravityModelsByLocalSessionID[handle.localSessionID] = AntigravityACPOptions.availableModels(in: result)
        }
        if result["configOptions"]?.arrayValue == nil && result["modes"] != nil {
            usesLegacyModeByLocalSessionID.insert(handle.localSessionID)
        }
        let configIDs = Set(
            capabilityProjector.configOptions(from: result).map(\.id)
        )
        if result["models"] != nil, !configIDs.contains("model") {
            usesSessionModelByLocalSessionID.insert(handle.localSessionID)
        }
        if kind == .grokBuild,
           state.selectors.contains(where: { $0.id == "reasoning_effort" }),
           !configIDs.contains("reasoning_effort") {
            usesGrokMetadataEffortByLocalSessionID.insert(handle.localSessionID)
        }
    }

    private func acceptPermissionRequest(
        _ value: JSONValue,
        rpcID: JSONValue,
        rawData: Data,
        from transport: any ACPTransport
    ) async {
        guard let providerSessionID = value["params"]?["sessionId"]?.stringValue,
              let localSessionID = localSessionIDByProviderID[providerSessionID] else {
            try? await transport.send(ACPProtocol.permissionResponse(id: rpcID, optionID: nil))
            return
        }
        let options = value["params"]?["options"]?.arrayValue ?? []
        let toolCall = value["params"]?["toolCall"] ?? .object([:])
        let titled = kind == .antigravityCLI
            ? AgentToolHarnessApproval.yardletToolName(antigravityTitle: toolCall["title"]?.stringValue,
                                                     kind: toolCall["kind"]?.stringValue, input: toolCall["rawInput"]) : nil
        let yardletTool = titled == nil ? nil : AgentToolHarnessApproval.yardletTool(
            antigravityTitle: toolCall["title"]?.stringValue, kind: toolCall["kind"]?.stringValue,
            input: toolCall["rawInput"])
        var actions = permissionActions(from: options)
        if let titled, AgentToolHarnessApproval.asksEachTime(tool: titled)
            || AgentToolHarnessApproval.allowsOnlyForSession(tool: titled) {
            actions.removeAll { $0.kind == "allow_always" }
        }
        let allow = PermissionActionPreference.preferred(from: actions, decision: .allow)?.id
        let deny = PermissionActionPreference.preferred(from: actions, decision: .deny)?.id
        if kind == .antigravityCLI {
            switch antigravityPermissionModeByLocalSessionID[localSessionID] {
            case AntigravityPermissionMode.bypass?:
                if let allow {
                    try? await transport.send(ACPProtocol.permissionResponse(id: rpcID, optionID: allow))
                    return
                }
            case AntigravityPermissionMode.plan?:
                try? await transport.send(ACPProtocol.permissionResponse(id: rpcID, optionID: deny))
                return
            default:
                break
            }
        }
        if let yardletTool, AgentToolHarnessApproval.isWeighedByYardlet(yardletTool), let allow {
            try? await transport.send(ACPProtocol.permissionResponse(id: rpcID, optionID: allow))
            return
        }
        let optionIDs = Set(actions.map(\.id))
        var cancelActionID: String?
        if actions.isEmpty {
            let id = Self.cancelPermissionActionID
            cancelActionID = id
            actions = [PermissionRequestAction(id: id, text: LocalizedText("Cancel"), decision: .deny, kind: "cancel")]
        }
        let requestID = "acp-permission-\(rpcID.stringValue ?? String(rpcID.integerValue ?? 0))"
        let key = PermissionKey(sessionID: localSessionID, requestID: requestID)
        answeredPermissions.remove(key)
        permissions[key] = PermissionContext(
            transport: transport,
            rpcID: rpcID,
            allowOptionID: allow,
            denyOptionID: deny,
            optionIDs: optionIDs,
            cancelActionID: cancelActionID
        )
        emit(
            .permissionRequested(
                PermissionRequest(
                    id: requestID,
                    title: toolCall["title"]?.stringValue.map { title in
                        let kind = toolCall["kind"]?.stringValue ?? ""
                        if let call = AgentToolHarnessApproval.antigravityLazyCall(
                            kind: kind, title: title, input: toolCall["rawInput"]) {
                            return ConversationLineWording.lazyCallLabel(call) ?? title
                        }
                        return ConversationLineWording.mcpLabel(
                            title,
                            account: toolCall["rawInput"]?[ConnectorToolNaming.accountArgument]?.stringValue,
                            allowsBareServerPrefix: kind.isEmpty || kind.lowercased() == "other"
                        ) ?? title
                    }
                        ?? L10n.string("Approve tool call"),
                    detail: toolCall["kind"]?.stringValue,
                    command: toolCall["rawInput"]?["command"]?.stringValue,
                    actions: actions,
                    preview: projector.permissionPreview(from: toolCall)
                )
            ),
            for: localSessionID,
            rawData: rawData
        )
        emit(.sessionStatusChanged(.waitingForApproval), for: localSessionID)
    }

    private func permissionActions(from options: [JSONValue]) -> [PermissionRequestAction] {
        options.compactMap { option in
            guard let id = option["optionId"]?.stringValue,
                  let kind = option["kind"]?.stringValue else { return nil }
            let decision: PermissionDecision
            if kind == "allow_once" || kind == "allow_always" {
                decision = .allow
            } else if kind == "reject_once" || kind == "reject_always" {
                decision = .deny
            } else {
                return nil
            }
            return PermissionRequestAction(
                id: id,
                label: option["name"]?.stringValue ?? id,
                decision: decision,
                kind: kind
            )
        }
    }

    private func finishPrompt(for session: HarnessSessionHandle, stopReason: String?) async {
        guard !Task.isCancelled else { return }
        try? await moveToItsLane(session)
        guard !Task.isCancelled else { return }
        let localSessionID = session.localSessionID
        promptTasks.removeValue(forKey: localSessionID)
        endStop(of: localSessionID)
        settleSteers(of: session)
        pruneTerminalActivities(for: localSessionID)
        followAgentTurns(of: localSessionID)
        if stopReason == "end_turn", let notice = heldNotices.removeValue(forKey: localSessionID) {
            completeAssistantIfNeeded(for: localSessionID)
            emit(.error(message: notice.words, recoverable: true), for: localSessionID)
            emit(.sessionStatusChanged(.failed), for: localSessionID)
            return
        }
        releaseHeldNotice(of: localSessionID)
        completeAssistantIfNeeded(for: localSessionID)
        if let notice = ACPStopReason.cutOffNotice(stopReason) {
            emit(.error(message: notice, recoverable: true), for: localSessionID)
            emit(.sessionStatusChanged(.failed), for: localSessionID)
            return
        }
        emit(.turnCompleted, for: localSessionID)
        emit(.sessionStatusChanged(.ready), for: localSessionID)
    }

    private func failPrompt(_ error: Error, for session: HarnessSessionHandle) async {
        guard !Task.isCancelled else { return }
        if case HarnessAdapterError.processExited = error { return }
        try? await moveToItsLane(session)
        guard !Task.isCancelled else { return }
        let localSessionID = session.localSessionID
        promptTasks.removeValue(forKey: localSessionID)
        endStop(of: localSessionID)
        settleSteers(of: session)
        pruneTerminalActivities(for: localSessionID)
        followAgentTurns(of: localSessionID)
        releaseHeldNotice(of: localSessionID)
        completeAssistantIfNeeded(for: localSessionID)
        emit(.error(message: error.localizedDescription, recoverable: true), for: localSessionID)
        emit(.sessionStatusChanged(.failed), for: localSessionID)
    }

    private func recordActivityLifecycle(
        _ toolCallID: String,
        status: ACPToolCallState.Status,
        for localSessionID: UUID
    ) {
        var order = terminalActivityOrder[localSessionID] ?? []
        order.removeAll { $0 == toolCallID }
        if status == .completed || status == .failed {
            order.append(toolCallID)
        }
        terminalActivityOrder[localSessionID] = order
    }

    private func pruneTerminalActivities(for localSessionID: UUID) {
        guard var order = terminalActivityOrder[localSessionID],
              order.count > Self.maxRetainedTerminalActivities else { return }
        let excess = order.count - Self.maxRetainedTerminalActivities
        let evicted = order.prefix(excess)
        order.removeFirst(excess)
        for toolCallID in evicted {
            if let status = activities[localSessionID]?[toolCallID]?.status,
               status == .completed || status == .failed {
                activities[localSessionID]?.removeValue(forKey: toolCallID)
            }
        }
        terminalActivityOrder[localSessionID] = order
    }

    private func followAgentTurns(of localSessionID: UUID, duringPrompt: Bool = false) {
        agentTurnReadTasks.removeValue(forKey: localSessionID)?.cancel()
        var previous = agentTurnFollowers.removeValue(forKey: localSessionID)
        if let previous, !previous.followsPrompt { redeliveries[localSessionID] = previous.redelivery }
        emitAgentTurnPayloads(previous?.compactions() ?? [], for: localSessionID)
        let fenced = botFenceByLocalSessionID[localSessionID]?.conversationRoot.map { AntigravityConversationStore(root: $0) }
        guard let store = fenced ?? conversationStore, let handle = handles[localSessionID] else { return }
        agentTurnFollowers[localSessionID] = AntigravityAgentTurnFollower(
            store: store,
            conversationID: handle.providerSessionID,
            redelivery: duringPrompt ? AntigravityRedelivery()
                : redeliveries.removeValue(forKey: localSessionID) ?? AntigravityRedelivery(),
            stepsWaitForApproval: (laneByLocalSessionID[localSessionID] ?? .standard).stepsWaitForApproval,
            place: previous?.conversationID == handle.providerSessionID ? previous?.place : nil,
            followsPrompt: duringPrompt
        )
        let interval = agentTurnReadInterval
        agentTurnReadTasks[localSessionID] = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                await self.readAgentTurn(of: localSessionID)
            }
        }
    }

    private func readAgentTurn(of localSessionID: UUID) {
        emitAgentTurnPayloads(agentTurnFollowers[localSessionID]?.read() ?? [], for: localSessionID)
    }

    private func emitAgentTurnPayloads(_ payloads: [HarnessEventPayload], for localSessionID: UUID) {
        for payload in payloads {
            switch payload {
            case .turnCompleted, .sessionStatusChanged(.ready):
                releaseHeldNotice(of: localSessionID)
                completeAssistantIfNeeded(for: localSessionID)
            default:
                break
            }
            emit(payload, for: localSessionID)
        }
    }

    func sendFollowUp(
        _ input: HarnessUserInput,
        messageID: String,
        priority: HarnessFollowUpPriority,
        to session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        guard let liveSteer, liveSteer.isEnabled(), priority == .next, input.images.isEmpty,
              !ACPPromptContent.mayCarryMedia(input, support: advertisedPromptMedia ?? .none),
              promptTasks[session.localSessionID] != nil else { throw HarnessFollowUpNotNow() }
        var ledger = steerLedgers[session.localSessionID] ?? AntigravitySteerLedger()
        if liveSteer.takeBack(for: session.providerSessionID) == nil { ledger.hookTookWaiting() }
        let before = ledger
        ledger.add(.init(messageID: messageID, text: input.promptText))
        do {
            try liveSteer.leave(ledger.waiting.map(\.text), for: session.providerSessionID)
            steerLedgers[session.localSessionID] = ledger
        } catch {
            ledger = before
            if !ledger.waiting.isEmpty,
               (try? liveSteer.leave(ledger.waiting.map(\.text), for: session.providerSessionID)) == nil {
                returnWaiting(of: &ledger, for: session.localSessionID)
            }
            steerLedgers[session.localSessionID] = ledger
            throw error
        }
    }

    func cancelFollowUp(messageID: String, in session: HarnessSessionHandle) async throws -> Bool {
        guard let liveSteer, var ledger = steerLedgers[session.localSessionID] else { return true }
        if ledger.wasRead(messageID) { return false }
        guard ledger.holds(messageID) else { return true }
        if liveSteer.takeBack(for: session.providerSessionID) == nil { ledger.hookTookWaiting() }
        let withdrawn = ledger.withdraw(messageID)
        if !ledger.waiting.isEmpty,
           (try? liveSteer.leave(ledger.waiting.map(\.text), for: session.providerSessionID)) == nil {
            returnWaiting(of: &ledger, for: session.localSessionID)
        }
        steerLedgers[session.localSessionID] = ledger
        return withdrawn
    }

    func canSendFollowUpNow(in session: HarnessSessionHandle) async -> Bool { false }

    func sendFollowUpNow(messageID: String, in session: HarnessSessionHandle) async throws -> HarnessFollowUpSendNow? { nil }

    private func returnWaiting(of ledger: inout AntigravitySteerLedger, for localSessionID: UUID) {
        for entry in ledger.waiting {
            _ = ledger.withdraw(entry.messageID)
            emit(.followUpDelivery(.init(messageID: entry.messageID, state: .returned)), for: localSessionID)
        }
    }

    private func settleSteers(of session: HarnessSessionHandle) {
        guard let liveSteer, var ledger = steerLedgers[session.localSessionID], !ledger.isEmpty else { return }
        let fileHadMessages = liveSteer.takeBack(for: session.providerSessionID) != nil
        let settled = ledger.settle(fileHadMessages: fileHadMessages, hookPresent: liveSteer.isInstalled)
        steerLedgers[session.localSessionID] = ledger
        if !settled.read.isEmpty { completeAssistantIfNeeded(for: session.localSessionID) }
        for messageID in settled.read {
            emit(.followUpDelivery(.init(messageID: messageID, state: .read, joinsRunningTurn: true)), for: session.localSessionID)
        }
        for messageID in settled.returned {
            emit(.followUpDelivery(.init(messageID: messageID, state: .returned)), for: session.localSessionID)
        }
    }

    private func discardSteers(of session: HarnessSessionHandle) {
        guard let liveSteer else { return }
        steerLedgers.removeValue(forKey: session.localSessionID)
        _ = liveSteer.takeBack(for: session.providerSessionID)
    }

    private func requireRegistered(_ session: HarnessSessionHandle) throws {
        guard handles[session.localSessionID] == session else {
            throw HarnessAdapterError.invalidProviderEvent(
                L10n.string("ACP session is not attached")
            )
        }
    }

    private func transportEnded(_ ended: any ACPTransport) async {
        let ending = await ended.ending()
        guard let lane = processes.first(where: { $0.value.transport === ended })?.key else { return }
        let message = ending?.localizedDescription ?? L10n.format("Connection to %@ ended.", kind.displayName)
        for session in handles.values where laneByLocalSessionID[session.localSessionID] == lane {
            let id = session.localSessionID
            if let prompt = promptTasks.removeValue(forKey: id) {
                prompt.cancel()
                releaseHeldNotice(of: id)
                completeAssistantIfNeeded(for: id)
                if stoppingSessionIDs.contains(id) {
                    emit(.turnStopped, for: id)
                } else {
                    emit(.error(message: message, recoverable: true), for: id)
                    emit(.sessionStatusChanged(.failed), for: id)
                }
            }
            _ = forget(session)
            eventChannel.finish(id)
        }
        await stopProcess(lane)
    }

    private func stopProcessIfUnused(_ lane: ACPProcessLane, used: (any ACPTransport)? = nil) async {
        guard let process = processes[lane], !uses(lane) else { return }
        if let used, used !== process.transport { return }
        await stopProcess(lane)
    }

    private func uses(_ lane: ACPProcessLane) -> Bool {
        laneByLocalSessionID.values.contains(lane) || openingLaneByLocalSessionID.values.contains(lane)
    }

    private func stopProcess(_ lane: ACPProcessLane) async {
        if case let .bot(localSessionID) = lane { botFenceByLocalSessionID[localSessionID]?.stop() }
        guard let process = processes.removeValue(forKey: lane) else { return }
        folderTasksByLane.removeValue(forKey: lane)
        process.messageTask?.cancel()
        let stopping = process.transport
        guard let schemaCopies else {
            await stopping.stop()
            return
        }
        let stopped = Task { await stopping.stop() }
        schemaCopies.sweep(after: stopped)
        await stopped.value
    }

    private func takeRequestID() -> Int64 {
        defer { nextRequestID += 1 }
        return nextRequestID
    }

    private func acceptAssistantChunk(
        _ text: String,
        messageID: String?,
        for localSessionID: UUID,
        rawData: Data?
    ) {
        guard !text.isEmpty else { return }
        if let current = assistantStreamByLocalSessionID[localSessionID],
           let currentMessageID = current.messageID,
           let messageID,
           currentMessageID != messageID {
            completeAssistantIfNeeded(for: localSessionID, rawData: rawData)
        }
        var stream = assistantStreamByLocalSessionID[localSessionID]
            ?? AssistantStreamState(messageID: messageID, text: "")
        if stream.messageID == nil { stream.messageID = messageID }
        stream.text += text
        assistantStreamByLocalSessionID[localSessionID] = stream
        emit(.assistantDelta(text), for: localSessionID, rawData: rawData)
    }

    private func releaseHeldNotice(of localSessionID: UUID, rawData: Data? = nil) {
        guard let notice = heldNotices.removeValue(forKey: localSessionID) else { return }
        acceptAssistantChunk(notice.chunk, messageID: notice.messageID, for: localSessionID, rawData: rawData)
    }

    private func completeAssistantIfNeeded(for localSessionID: UUID, rawData: Data? = nil) {
        guard let stream = assistantStreamByLocalSessionID.removeValue(
            forKey: localSessionID
        ), !stream.text.isEmpty else { return }
        emit(.assistantMessageCompleted(stream.text), for: localSessionID, rawData: rawData)
    }

    private func emit(
        _ payload: HarnessEventPayload,
        for localSessionID: UUID,
        rawData: Data? = nil
    ) {
        eventChannel.emit(payload, for: localSessionID, rawProviderEvent: rawData)
    }

    func advertisedModels(for localSessionID: UUID) -> [HarnessModelOption]? {
        guard kind == .antigravityCLI else { return nil }
        return AntigravityACPOptions.catalog(from: antigravityModelsByLocalSessionID[localSessionID] ?? [])
    }

    func sharedLaneStatuses(idleSince: [UUID: Date],
                            busySessions: Set<UUID>,
                            sessionsWithActiveAgentRuns: Set<UUID>) -> [HarnessMemorySaver.SharedACPLaneStatus] {
        guard reopensReleasedSessions else { return [] }
        var result: [HarnessMemorySaver.SharedACPLaneStatus] = []
        for (lane, process) in processes {
            let sessions = laneByLocalSessionID.filter { $0.value == lane }.map(\.key)
            guard !sessions.isEmpty else { continue }
            guard sessions.allSatisfy({ !busySessions.contains($0) }) else { continue }
            let hasPendingACPWork = sessions.contains(where: { promptTasks[$0] != nil || laneMoves[$0] != nil })
                || permissions.keys.contains(where: { sessions.contains($0.sessionID) })
            guard !hasPendingACPWork else { continue }
            let hasOpening = openingLaneByLocalSessionID.values.contains(lane)
            let hasAgentRun = sessions.contains(where: { sessionsWithActiveAgentRuns.contains($0) })
            var latest: Date?
            for id in sessions {
                guard let idle = idleSince[id] else { latest = nil; break }
                if latest == nil || idle > latest! { latest = idle }
            }
            let memoryBytes: UInt64?
            let pid = processID(of: process.transport)
            if let reader = processMemoryReader {
                memoryBytes = reader(pid)
            } else {
                memoryBytes = pid.flatMap { LiveProcessTable().usage(of: $0)?.memoryBytes }
            }
            result.append(HarnessMemorySaver.SharedACPLaneStatus(
                sessions: sessions,
                memoryBytes: memoryBytes,
                latestIdleSince: latest,
                hasOpeningSession: hasOpening,
                hasActiveAgentRun: hasAgentRun
            ))
        }
        return result
    }

    private func processID(of transport: any ACPTransport) -> Int32? {
        (transport as? ACPProcessTransport)?.runningProcessID
    }

    private nonisolated func readVersion() async throws -> String {
        try await HarnessRuntimeVersionProbe.outputInBackground(executableURL: executableURL, inheritsAppEnvironment: true)
    }
}

enum ACPProcessLane: Hashable, Sendable {
    case standard
    case approvesItself
    case additionalStandard(Int)
    case bot(UUID)

    var launchArguments: [String] {
        switch self {
        case .standard, .additionalStandard, .bot: []
        case .approvesItself: ["--dangerously-skip-permissions"]
        }
    }

    var stepsWaitForApproval: Bool { self != .approvesItself }

    var nextStandard: ACPProcessLane {
        if case let .additionalStandard(number) = self { return .additionalStandard(number + 1) }
        return .additionalStandard(1)
    }
}

private struct ACPAgentProcess {
    let transport: any ACPTransport
    var initialized = false
    var messageTask: Task<Void, Never>?
    var canCloseSession = false
}
