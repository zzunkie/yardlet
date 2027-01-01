import Foundation

enum ClaudeLaunchOption {
    static let chromeIntegration = "chromeIntegration"
    static let permissionMode = "permissionMode"
    static let model = "model"
    static let effort = "effort"
    static let nextMessageSuggestions = "nextMessageSuggestions"
    static let sessionName = "sessionName"
    static let contextLimit = "contextLimit"
    static let contextLimits: [UInt64] = [200_000, 400_000, 600_000, 1_000_000]
    static let defaultContextLimit = "default"
    static let on = "on"
    static let off = "off"

    static func isEnabled(_ value: String?) -> Bool { value == on }

    static func launchModel(_ value: String?) -> String? {
        guard let value, value != "default", !value.isEmpty, !value.hasPrefix("-"),
              value.allSatisfy({ !$0.isWhitespace && !$0.isNewline }) else { return nil }
        return value
    }

    static func launchSessionName(_ value: String?) -> String? {
        guard let name = value?.split(whereSeparator: \.isWhitespace).joined(separator: " "),
              !name.isEmpty else { return nil }
        return name
    }

    static func contextLimitTokens(_ value: String?) -> UInt64? {
        value.flatMap(UInt64.init).flatMap { contextLimits.contains($0) ? $0 : nil }
    }
}

actor ClaudeAdapter:
    HarnessAdapter,
    ProviderCapabilityProviding,
    HarnessWorkspaceRootsConfiguring,
    HarnessPermissionActionResponding,
    HarnessStructuredPermissionResponding,
    HarnessLaunchOptionConfiguring,
    HarnessAgentToolConfiguring,
    HarnessYardletInstructionsConfiguring,
    HarnessBotSessionConfiguring,
    HarnessMCPServerStatusReading,
    HarnessSubtaskControlling,
    HarnessSessionForkConfiguring,
    HarnessNewSessionConfiguring,
    HarnessConversationQuiescing,
    HarnessFileRewinding,
    HarnessFollowUpQueueing,
    HarnessModelCatalogReporting,
    HarnessSessionBranching,
    HarnessInterruptedTurnContinuing,
    HarnessCleanLaunchConfiguring,
    HarnessHistoryFreeSessionConfiguring,
    HarnessIdleCompacting {
    private struct PermissionContext: Sendable {
        let localSessionID: UUID
        let originalInput: JSONValue
        let suggestionOffer: ClaudePermissionSuggestionOffer?
        var isElicitation = false
    }

    nonisolated let kind = HarnessKind.claudeCode
    nonisolated let sessionBranchMethod: HarnessSessionBranchMethod? = .savedConversation

    private let executableURL: URL
    private let runtimeCompatibility: ClaudeRuntimeCompatibility
    private let transportFactory: @Sendable (UUID) -> any ClaudeTransport
    private let asksForNextMessageSuggestions: @Sendable () -> Bool
    private let defaultContextLimit: @Sendable () -> UInt64?
    private let environmentOverrides: [String: String]
    private let toldNotices: ToldNotices
    private var sessionsWithoutNextMessageSuggestions = Set<UUID>()

    private var nextRequestNumber: UInt64 = 1
    private var handles: [UUID: HarnessSessionHandle] = [:]
    private var transports: [UUID: any ClaudeTransport] = [:]
    private var messageTasks: [UUID: Task<Void, Never>] = [:]
    private var permissions: [UUID: [String: PermissionContext]] = [:]
    private var answeredElicitations: [UUID: Set<String>] = [:]
    private var projections: [UUID: ClaudeSessionProjection] = [:]
    private var foregroundSessions: Set<UUID> = []
    private var eventChannel = HarnessEventChannel()
    private var providerStateByLocalSessionID: [UUID: ProviderCapabilityState] = [:]
    private var earlyPermissionModeByLocalSessionID: [UUID: String] = [:]
    private var earlyCommandInitByLocalSessionID: [UUID: JSONValue] = [:]
    private var additionalRootsByLocalSessionID: [UUID: [URL]] = [:]
    private var chromeIntegrationByLocalSessionID: [UUID: Bool] = [:]
    private var contextLimitByLocalSessionID: [UUID: UInt64] = [:]
    private var permissionModeByLocalSessionID: [UUID: String] = [:]
    private var launchModelByLocalSessionID: [UUID: String] = [:]
    private var sessionNameByLocalSessionID: [UUID: String] = [:]
    private var requestedModelByLocalSessionID: [UUID: String] = [:]
    private var unrestoredLaunchModels = Set<UUID>()
    private var contextUsageRequestIDs: [UUID: String] = [:]
    private var promptCaches: [UUID: ClaudePromptCacheState] = [:]
    private var modelChangedSinceRequest = Set<UUID>()
    private var agentToolServerByLocalSessionID: [UUID: AgentToolServerLaunch] = [:]
    private var yardletInstructionsByLocalSessionID: [UUID: String] = [:]
    private var historyFreeSessionIDs = Set<UUID>()
    private var botPolicyByLocalSessionID: [UUID: HarnessBotSessionPolicy] = [:]
    private var cleanLaunchIDs = Set<UUID>()
    private var forkSources: [UUID: HarnessSessionForkSource] = [:]
    private var newSessionIDs: [UUID: String] = [:]
    private var initialResponses: [UUID: JSONValue] = [:]
    private var flagSettings: [UUID: JSONValue] = [:]
    private var fileRewindsInFlight = Set<UUID>()
    private var uncertainFileRewinds = Set<UUID>()
    private var unreadFollowUps: [UUID: [String]] = [:]
    private var followUpsBeingCancelled = Set<String>()
    private var lifecycleReportingSessions = Set<UUID>()
    private var followUpsTakenAtTurnEnd = Set<UUID>()
    private var capabilitiesByLocalSessionID: [UUID: Set<String>] = [:]
    private var sessionsAskingForSuggestions = Set<UUID>()
    private var pausedSuggestionSessions = Set<UUID>()
    private var queuedFollowUps: [UUID: Set<String>] = [:]
    private var followUpLifecycleWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var turnStopRequests: [UUID: TurnStopRequest] = [:]
    private var startupResumeMissing: [UUID: String] = [:]
    private let stopAnswerLimit: Duration
    private var stopLimits: [UUID: Task<Void, Never>] = [:]
    private var endedPrograms = Set<UUID>()
    private var untrustedFolders = Set<UUID>()

    private enum CutTurn: Equatable {
        case stopped, failed(HarnessAdapterError?)
    }

    private enum TurnStopRequest: Equatable {
        case requested
        case possible
    }

    init(
        executableURL: URL,
        runtimeCompatibility: ClaudeRuntimeCompatibility = .restorationBaseline,
        environmentOverrides: [String: String] = [:],
        transportFactory: (@Sendable (UUID) -> any ClaudeTransport)? = nil,
        asksForNextMessageSuggestions: @escaping @Sendable () -> Bool = { NextMessageSuggestionPreference.isOn() },
        defaultContextLimit: @escaping @Sendable () -> UInt64? = { ClaudeContextLimitPreference.tokens() },
        stopAnswerLimit: Duration = .seconds(30),
        toldNotices: ToldNotices = ToldNotices()
    ) {
        let executableURL = executableURL.standardizedFileURL
        self.executableURL = executableURL
        self.runtimeCompatibility = runtimeCompatibility
        self.asksForNextMessageSuggestions = asksForNextMessageSuggestions
        self.defaultContextLimit = defaultContextLimit
        self.stopAnswerLimit = stopAnswerLimit
        self.toldNotices = toldNotices
        self.environmentOverrides = environmentOverrides
        self.transportFactory = transportFactory ?? { localSessionID in
            ClaudeProcessTransport(executableURL: executableURL, environmentOverrides: environmentOverrides,
                                   resourceOwner: .task(localSessionID))
        }
    }

    func setAdditionalWorkspaceRoots(_ roots: [URL], for localSessionID: UUID) {
        if roots.isEmpty {
            additionalRootsByLocalSessionID.removeValue(forKey: localSessionID)
        } else {
            additionalRootsByLocalSessionID[localSessionID] = roots.map(\.standardizedFileURL)
        }
    }

    func keepNoHistory(for localSessionID: UUID) -> Bool {
        guard handles[localSessionID] == nil else { return false }
        historyFreeSessionIDs.insert(localSessionID)
        return true
    }

    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) -> Bool {
        guard handles[localSessionID] == nil else { return false }
        botPolicyByLocalSessionID[localSessionID] = policy
        return true
    }

    func prepareCleanLaunch(for localSessionID: UUID) -> Bool {
        guard handles[localSessionID] == nil else { return false }
        cleanLaunchIDs.insert(localSessionID)
        return true
    }

    func setNewSessionID(_ providerSessionID: String?, for localSessionID: UUID) throws {
        guard handles[localSessionID] == nil else {
            throw HarnessAdapterError.invalidProviderEvent("Cannot change an attached session identity")
        }
        if let providerSessionID, UUID(uuidString: providerSessionID) == nil {
            throw HarnessAdapterError.invalidProviderEvent("Invalid new native session identity")
        }
        newSessionIDs[localSessionID] = providerSessionID
    }

    func setSessionForkSource(_ source: HarnessSessionForkSource?, for localSessionID: UUID) throws {
        guard handles[localSessionID] == nil else {
            throw HarnessAdapterError.invalidProviderEvent("Cannot change the origin of an attached session")
        }
        if let source {
            guard UUID(uuidString: source.providerSessionID) != nil,
                  UUID(uuidString: source.throughMessageID) != nil else {
                throw HarnessAdapterError.invalidProviderEvent("Invalid native fork boundary")
            }
        }
        forkSources[localSessionID] = source
    }

    func setLaunchOptions(_ options: [String: String], for localSessionID: UUID) {
        if ClaudeLaunchOption.isEnabled(options[ClaudeLaunchOption.chromeIntegration]) {
            chromeIntegrationByLocalSessionID[localSessionID] = true
        } else {
            chromeIntegrationByLocalSessionID.removeValue(forKey: localSessionID)
        }
        contextLimitByLocalSessionID[localSessionID] =
            ClaudeLaunchOption.contextLimitTokens(options[ClaudeLaunchOption.contextLimit])
        if let mode = options[ClaudeLaunchOption.permissionMode],
           ClaudePermissionMode.selectable.contains(mode) {
            permissionModeByLocalSessionID[localSessionID] = mode
        } else {
            permissionModeByLocalSessionID.removeValue(forKey: localSessionID)
        }
        launchModelByLocalSessionID[localSessionID] = ClaudeLaunchOption.launchModel(options[ClaudeLaunchOption.model])
        sessionNameByLocalSessionID[localSessionID] = ClaudeLaunchOption.launchSessionName(options[ClaudeLaunchOption.sessionName])
        if options[ClaudeLaunchOption.nextMessageSuggestions] == ClaudeLaunchOption.off {
            sessionsWithoutNextMessageSuggestions.insert(localSessionID)
        } else {
            sessionsWithoutNextMessageSuggestions.remove(localSessionID)
        }
    }

    func advertisedModels(for localSessionID: UUID) -> [HarnessModelOption]? {
        initialResponses[localSessionID].flatMap(Self.models(in:))
    }

    private static func models(in initializeResponse: JSONValue) -> [HarnessModelOption]? {
        initializeResponse["models"]?.arrayValue?.compactMap { model in
            guard let value = model["value"]?.stringValue ?? model["id"]?.stringValue, !value.isEmpty else { return nil }
            let levels = model["supportsEffort"]?.boolValue == true
                ? model["supportedEffortLevels"]?.arrayValue?.compactMap(\.stringValue) ?? [] : []
            return HarnessModelOption(value: value,
                name: model["displayName"]?.stringValue ?? model["name"]?.stringValue ?? value,
                description: model["description"]?.stringValue, effortLevels: levels,
                resolvedModel: model["resolvedModel"]?.stringValue)
        }
    }

    func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) {
        agentToolServerByLocalSessionID[localSessionID] = server
    }

    func setYardletInstructions(_ instructions: YardletInstructionsDelivery?, for localSessionID: UUID) {
        yardletInstructionsByLocalSessionID[localSessionID] = instructions?.text
    }

    private func agentToolConfigPath(for localSessionID: UUID) -> String? {
        guard let server = agentToolServerByLocalSessionID[localSessionID] else { return nil }
        return (try? server.writeClaudeConfig(for: localSessionID))?.nativePath
    }

    private func launchSettings(for localSessionID: UUID) -> String? {
        guard let settings = agentToolServerByLocalSessionID[localSessionID]?.claudeSettings else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(settings)).map { String(decoding: $0, as: UTF8.self) }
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
        let fingerprint = [
            executableURL.path(percentEncoded: false),
            versionOutput,
            (attributes[.size] as? NSNumber)?.stringValue ?? "unknown-size",
            (attributes[.modificationDate] as? Date).map { String($0.timeIntervalSince1970) }
                ?? "unknown-mtime"
        ].joined(separator: "|")

        return HarnessRuntimeDescriptor(
            harness: .claudeCode,
            executableURL: executableURL,
            version: versionOutput,
            capabilities: HarnessCapabilities(
                canResume: true,
                canInterrupt: true,
                hasStructuredPermissions: true,
                hasStructuredActivities: true,
                hasPlans: true,
                acceptsImages: true,
                hasSubagents: false
            ),
            fingerprint: fingerprint
        )
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        let providerSessionID = UUID().uuidString.lowercased()
        let handle = HarnessSessionHandle(
            harness: .claudeCode,
            localSessionID: request.localSessionID,
            providerSessionID: providerSessionID,
            workspaceURL: request.workspaceURL.standardizedFileURL
        )
        try await attach(handle, resumesExistingSession: false)
        if let prompt = request.initialPrompt, !prompt.isEmpty {
            try await send(prompt, to: handle)
        }
        return handle
    }

    func resumeSession(
        providerSessionID: String,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> HarnessSessionHandle {
        let handle = HarnessSessionHandle(
            harness: .claudeCode,
            localSessionID: localSessionID,
            providerSessionID: providerSessionID,
            workspaceURL: workspaceURL.standardizedFileURL
        )
        try await attach(handle, resumesExistingSession: true)
        return handle
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        guard !fileRewindsInFlight.contains(session.localSessionID), !uncertainFileRewinds.contains(session.localSessionID) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is still running."))
        }
        try ClaudeComposerCommands.validateSubmission(
            prompt, commands: providerStateByLocalSessionID[session.localSessionID]?.composerCommands ?? []
        )
        let transport = try transport(for: session)
        try await transport.send(
            ClaudeProtocol.userMessage(prompt, sessionID: session.providerSessionID)
        )
        foregroundSessions.insert(session.localSessionID)
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
        tellUntrustedFolder(for: session.localSessionID)
    }

    func send(_ input: HarnessUserInput, to session: HarnessSessionHandle) async throws {
        guard !fileRewindsInFlight.contains(session.localSessionID), !uncertainFileRewinds.contains(session.localSessionID) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is still running."))
        }
        try ClaudeComposerCommands.validateSubmission(
            input.promptText, commands: providerStateByLocalSessionID[session.localSessionID]?.composerCommands ?? []
        )
        let transport = try transport(for: session)
        try await transport.send(
            ClaudeProtocol.userMessage(
                text: input.promptText,
                images: try input.encodedImages(),
                sessionID: session.providerSessionID,
                uuid: input.clientMessageID
            )
        )
        foregroundSessions.insert(session.localSessionID)
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
        tellUntrustedFolder(for: session.localSessionID)
    }

    func continueInterruptedTurn(in session: HarnessSessionHandle, after cut: TurnCut) async throws -> Bool {
        guard !fileRewindsInFlight.contains(session.localSessionID), !uncertainFileRewinds.contains(session.localSessionID) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is still running."))
        }
        let transport = try transport(for: session)
        try await transport.send(ClaudeProtocol.restartContinuation(sessionID: session.providerSessionID, after: cut))
        foregroundSessions.insert(session.localSessionID)
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
        return true
    }

    func sendFollowUp(
        _ input: HarnessUserInput,
        messageID: String,
        priority: HarnessFollowUpPriority,
        to session: HarnessSessionHandle
    ) async throws {
        guard UUID(uuidString: messageID) != nil else {
            throw HarnessAdapterError.invalidProviderEvent("Invalid queued message identity")
        }
        guard !fileRewindsInFlight.contains(session.localSessionID), !uncertainFileRewinds.contains(session.localSessionID) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is still running."))
        }
        try ClaudeComposerCommands.validateSubmission(
            input.promptText, commands: providerStateByLocalSessionID[session.localSessionID]?.composerCommands ?? []
        )
        let transport = try transport(for: session)
        let message = ClaudeProtocol.userMessage(
            text: input.promptText,
            images: try input.encodedImages(),
            sessionID: session.providerSessionID,
            uuid: messageID,
            priority: priority
        )
        unreadFollowUps[session.localSessionID, default: []].append(messageID)
        let mayStopTurn = priority == .now && markPossibleTurnStop(in: session.localSessionID)
        do {
            try await transport.send(message)
        } catch {
            unreadFollowUps[session.localSessionID]?.removeAll { $0 == messageID }
            if mayStopTurn { withdrawPossibleTurnStop(in: session.localSessionID) }
            throw error
        }
    }

    func cancelFollowUp(messageID: String, in session: HarnessSessionHandle) async throws -> Bool {
        let transport = try transport(for: session)
        guard unreadFollowUps[session.localSessionID]?.contains(messageID) == true,
              followUpsBeingCancelled.insert(messageID).inserted else { return false }
        defer { followUpsBeingCancelled.remove(messageID) }
        let requestID = takeRequestID(prefix: "cancel-message")
        let response: JSONValue
        do {
            response = try await transport.request(
                ClaudeProtocol.cancelAsyncMessage(id: requestID, messageUUID: messageID), id: requestID
            )
        } catch {
            if endedPrograms.contains(session.localSessionID) { return false }
            throw error
        }
        guard response["cancelled"]?.boolValue == true else { return false }
        unreadFollowUps[session.localSessionID]?.removeAll { $0 == messageID }
        queuedFollowUps[session.localSessionID]?.remove(messageID)
        return true
    }

    func canSendFollowUpNow(in session: HarnessSessionHandle) -> Bool {
        handles[session.localSessionID] == session
            && capabilitiesByLocalSessionID[session.localSessionID]?.contains(ClaudeProtocol.sendNowCapability) == true
    }

    func sendFollowUpNow(messageID: String, in session: HarnessSessionHandle) async throws -> HarnessFollowUpSendNow? {
        let transport = try transport(for: session)
        guard canSendFollowUpNow(in: session) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Claude Code cannot send this message now."))
        }
        let localSessionID = session.localSessionID
        guard unreadFollowUps[localSessionID]?.contains(messageID) == true else { return .nothingWaiting }
        if queuedFollowUps[localSessionID]?.contains(messageID) != true {
            await waitForFollowUpLifecycle(messageID, timeout: .seconds(2))
            guard unreadFollowUps[localSessionID]?.contains(messageID) == true else { return .nothingWaiting }
        }
        let requestID = takeRequestID(prefix: "send-now")
        let mayStopTurn = markPossibleTurnStop(in: localSessionID)
        let response: JSONValue
        do {
            response = try await transport.request(
                ClaudeProtocol.sendNow(id: requestID, messageUUID: messageID), id: requestID
            )
        } catch {
            if mayStopTurn { withdrawPossibleTurnStop(in: localSessionID) }
            throw error
        }
        let answer = response["send_now"]?.stringValue.flatMap(HarnessFollowUpSendNow.init(rawValue:))
        switch answer {
        case .stopped?:
            if turnStopRequests[localSessionID] != nil { turnStopRequests[localSessionID] = .requested }
        case .nothingWaiting?:
            if mayStopTurn { withdrawPossibleTurnStop(in: localSessionID) }
        case .delivering?, nil:
            break
        }
        return answer
    }

    private func markPossibleTurnStop(in localSessionID: UUID) -> Bool {
        guard foregroundSessions.contains(localSessionID), turnStopRequests[localSessionID] == nil else { return false }
        turnStopRequests[localSessionID] = .possible
        return true
    }

    private func withdrawPossibleTurnStop(in localSessionID: UUID) {
        if turnStopRequests[localSessionID] == .possible { turnStopRequests.removeValue(forKey: localSessionID) }
    }

    private func waitForFollowUpLifecycle(_ messageID: String, timeout: Duration) async {
        let timer = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            await self?.resumeFollowUpLifecycleWaiters(for: messageID)
        }
        defer { timer.cancel() }
        await withCheckedContinuation { continuation in
            followUpLifecycleWaiters[messageID, default: []].append(continuation)
        }
    }

    private func resumeFollowUpLifecycleWaiters(for messageID: String) {
        for waiter in followUpLifecycleWaiters.removeValue(forKey: messageID) ?? [] { waiter.resume() }
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {
        let transport = try transport(for: session)
        let localSessionID = session.localSessionID
        await cancelElicitations(in: localSessionID, over: transport)
        let stopsRunningTurn = foregroundSessions.contains(localSessionID)
        let earlier = turnStopRequests[localSessionID]
        if stopsRunningTurn {
            turnStopRequests[localSessionID] = .requested
            limitStop(of: session, over: transport)
        }
        let requestID = takeRequestID(prefix: "interrupt")
        do {
            _ = try await transport.request(ClaudeProtocol.interrupt(id: requestID), id: requestID)
            if stopsRunningTurn { liftStopLimit(of: localSessionID) }
        } catch {
            if endedPrograms.contains(localSessionID) || transports[localSessionID] !== transport { return }
            if stopsRunningTurn, case HarnessAdapterError.processExited = error { return }
            if stopsRunningTurn { liftStopLimit(of: localSessionID) }
            if stopsRunningTurn, turnStopRequests[localSessionID] == .requested {
                turnStopRequests[localSessionID] = earlier
            }
            throw error
        }
    }

    private func limitStop(of session: HarnessSessionHandle, over transport: any ClaudeTransport) {
        guard stopLimits[session.localSessionID] == nil else { return }
        stopLimits[session.localSessionID] = Task { [weak self, stopAnswerLimit] in
            try? await Task.sleep(for: stopAnswerLimit, clock: .suspending)
            guard !Task.isCancelled else { return }
            await self?.endUnansweringProgram(of: session, over: transport)
        }
    }

    private func liftStopLimit(of localSessionID: UUID) {
        stopLimits.removeValue(forKey: localSessionID)?.cancel()
    }

    private func endUnansweringProgram(of session: HarnessSessionHandle, over transport: any ClaudeTransport) async {
        let localSessionID = session.localSessionID
        guard !Task.isCancelled, handles[localSessionID] == session, transports[localSessionID] === transport,
              foregroundSessions.remove(localSessionID) != nil else { return }
        messageTasks.removeValue(forKey: localSessionID)?.cancel()
        await endProgram(transport, of: localSessionID, cuttingTurn: .stopped)
    }

    private func endProgram(_ transport: any ClaudeTransport, of localSessionID: UUID, cuttingTurn cut: CutTurn?) async {
        endedPrograms.insert(localSessionID)
        foregroundSessions.remove(localSessionID)
        liftStopLimit(of: localSessionID)
        turnStopRequests.removeValue(forKey: localSessionID)
        for requestID in (permissions.removeValue(forKey: localSessionID) ?? [:]).keys.sorted() {
            emit(.permissionExpired(requestID), for: localSessionID)
        }
        answeredElicitations.removeValue(forKey: localSessionID)
        let endings = cut == .stopped ? projections[localSessionID]?.processStopped() : projections[localSessionID]?.processEnded()
        for payload in endings ?? [] { emit(payload, for: localSessionID) }
        switch cut {
        case .stopped:
            emit(.turnStopped, for: localSessionID)
            emit(.turnCompleted, for: localSessionID)
        case let .failed(ending):
            let words = ending?.localizedDescription ?? L10n.string("Claude Code transport ended unexpectedly")
            emit(.error(message: words, recoverable: true), for: localSessionID)
            emit(.sessionStatusChanged(.failed), for: localSessionID)
        case nil:
            break
        }
        eventChannel.finish(localSessionID)
        await transport.stop()
    }

    func requireReadyForRewind(in session: HarnessSessionHandle) throws {
        _ = try transport(for: session)
        guard !foregroundSessions.contains(session.localSessionID),
              !fileRewindsInFlight.contains(session.localSessionID),
              !uncertainFileRewinds.contains(session.localSessionID),
              projections[session.localSessionID]?.hasLiveTasks != true,
              permissions[session.localSessionID]?.isEmpty != false else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Stop active work before rewinding this conversation."))
        }
    }

    func previewFileRewind(userMessageID: String, in session: HarnessSessionHandle) async throws -> HarnessFileRewindResult {
        try requireReadyForRewind(in: session)
        return try await fileRewind(userMessageID: userMessageID, dryRun: true, in: session)
    }

    func restoreFiles(userMessageID: String, expecting preview: HarnessFileRewindResult,
        in session: HarnessSessionHandle, authorizing: HarnessFileRestoreAuthorization? = nil) async throws -> HarnessFileRewindResult {
        try requireReadyForRewind(in: session)
        guard preview.canRewind, preview.filesChanged != nil,
              fileRewindsInFlight.insert(session.localSessionID).inserted else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("File restore is unavailable."))
        }
        defer { fileRewindsInFlight.remove(session.localSessionID) }
        let fresh = try await fileRewind(userMessageID: userMessageID, dryRun: true, in: session)
        guard fresh == preview else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("The file changes have changed. Review them again."))
        }
        try authorizing?()
        do {
            let result = try await fileRewind(userMessageID: userMessageID, dryRun: false, in: session)
            if result.inFlight == true { uncertainFileRewinds.insert(session.localSessionID) }
            return result
        } catch HarnessAdapterError.requestRefused(let reason) {
            throw HarnessAdapterError.requestRefused(reason)
        } catch {
            uncertainFileRewinds.insert(session.localSessionID)
            throw error
        }
    }

    private func fileRewind(userMessageID: String, dryRun: Bool,
        in session: HarnessSessionHandle) async throws -> HarnessFileRewindResult {
        guard UUID(uuidString: userMessageID) != nil else {
            throw HarnessAdapterError.invalidProviderEvent("Invalid file checkpoint identity")
        }
        let transport = try transport(for: session)
        let id = takeRequestID(prefix: "rewind-files")
        let response = try await transport.request(ClaudeProtocol.rewindFiles(
            id: id, userMessageID: userMessageID, dryRun: dryRun), id: id)
        let decoded = try JSONDecoder().decode(HarnessFileRewindResult.self, from: JSONEncoder().encode(response))
        guard decoded.filesChanged?.allSatisfy({ !$0.isEmpty && !$0.contains("\0") }) != false,
              [decoded.insertions, decoded.deletions, decoded.skippedLinks].compactMap({ $0 }).allSatisfy({ $0 >= 0 }) else {
            throw HarnessAdapterError.invalidProviderEvent("Invalid file rewind result")
        }
        return decoded
    }

    func stopSubtask(activityID: String, in session: HarnessSessionHandle) async throws {
        guard handles[session.localSessionID] == session,
              let taskID = projections[session.localSessionID]?.activeTaskID(for: activityID) else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This task is no longer running."))
        }
        let transport = try transport(for: session)
        let requestID = takeRequestID(prefix: "stop-task")
        _ = try await transport.request(ClaudeProtocol.stopTask(id: requestID, taskID: taskID), id: requestID)
    }

    func backgroundSubtask(activityID: String, in session: HarnessSessionHandle) async throws {
        guard handles[session.localSessionID] == session,
              let toolUseID = projections[session.localSessionID]?.foregroundToolUseID(for: activityID),
              !toolUseID.isEmpty else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This task is no longer running."))
        }
        let transport = try transport(for: session)
        let requestID = takeRequestID(prefix: "background-tasks")
        let response = try await transport.request(
            ClaudeProtocol.backgroundTasks(id: requestID, toolUseID: toolUseID), id: requestID)
        guard response["backgrounded"]?.boolValue != false else {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("This task is no longer running."))
        }
    }

    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws {
        let context = try permissionContext(permissionRequestID, in: session)
        if context.isElicitation {
            guard decision == .deny else {
                throw HarnessAdapterError.invalidProviderEvent("An MCP form is answered with its fields")
            }
            try await send(ClaudeProtocol.elicitationResponse(requestID: permissionRequestID, action: .decline),
                           resolving: permissionRequestID, in: session)
            return
        }
        try await send(
            ClaudeProtocol.permissionResponse(
                requestID: permissionRequestID,
                decision: decision,
                originalInput: context.originalInput
            ),
            resolving: permissionRequestID,
            in: session
        )
    }

    func respond(
        to permissionRequestID: String,
        selectedActionID: String,
        in session: HarnessSessionHandle
    ) async throws {
        let context = try permissionContext(permissionRequestID, in: session)
        if context.isElicitation {
            switch selectedActionID {
            case ClaudePermissionSuggestions.ActionID.deny:
                try await respond(to: permissionRequestID, decision: .deny, in: session)
                return
            default:
                throw HarnessAdapterError.invalidProviderEvent(
                    "Claude MCP form \(permissionRequestID) has no action \(selectedActionID)"
                )
            }
        }
        switch selectedActionID {
        case ClaudePermissionSuggestions.ActionID.allow:
            try await respond(to: permissionRequestID, decision: .allow, in: session)
        case ClaudePermissionSuggestions.ActionID.deny:
            try await respond(to: permissionRequestID, decision: .deny, in: session)
        case let id where id == context.suggestionOffer?.action.id:
            try await send(
                ClaudeProtocol.permissionResponse(
                    requestID: permissionRequestID,
                    decision: .allow,
                    originalInput: context.originalInput,
                    updatedPermissions: context.suggestionOffer?.updates
                ),
                resolving: permissionRequestID,
                in: session
            )
        default:
            throw HarnessAdapterError.invalidProviderEvent(
                "Claude permission request \(permissionRequestID) has no action \(selectedActionID)"
            )
        }
    }

    func respond(
        to permissionRequestID: String,
        answer: PermissionStructuredAnswer,
        in session: HarnessSessionHandle
    ) async throws {
        let context = try permissionContext(permissionRequestID, in: session)
        if context.isElicitation {
            let value: JSONValue = switch answer {
            case let .form(action, content):
                ClaudeProtocol.elicitationResponse(requestID: permissionRequestID, action: action, content: content)
            case .denial:
                ClaudeProtocol.elicitationResponse(requestID: permissionRequestID, action: .decline)
            case .questions:
                throw HarnessAdapterError.invalidProviderEvent("An MCP form is not answered with questions")
            }
            try await send(value, resolving: permissionRequestID, in: session)
            return
        }
        let value: JSONValue = switch answer {
        case .form:
            throw HarnessAdapterError.invalidProviderEvent("Only an MCP form takes form answers")
        case let .questions(answers):
            ClaudeProtocol.permissionResponse(
                requestID: permissionRequestID,
                decision: .allow,
                originalInput: context.originalInput,
                answers: answers
            )
        case let .denial(reason):
            ClaudeProtocol.permissionResponse(
                requestID: permissionRequestID,
                decision: .deny,
                originalInput: context.originalInput,
                denialMessage: reason
            )
        }
        try await send(value, resolving: permissionRequestID, in: session)
    }

    private func permissionContext(
        _ permissionRequestID: String,
        in session: HarnessSessionHandle
    ) throws -> PermissionContext {
        _ = try transport(for: session)
        guard let context = permissions[session.localSessionID]?[permissionRequestID] else {
            throw HarnessAdapterError.invalidProviderEvent(
                "Unknown or already-resolved Claude permission request"
            )
        }
        return context
    }

    private func send(
        _ value: JSONValue,
        resolving permissionRequestID: String,
        in session: HarnessSessionHandle
    ) async throws {
        let transport = try transport(for: session)
        let localSessionID = session.localSessionID
        guard let context = permissions[localSessionID]?.removeValue(forKey: permissionRequestID) else {
            throw HarnessAdapterError.invalidProviderEvent("Unknown or already-resolved Claude permission request")
        }
        if context.isElicitation { answeredElicitations[localSessionID, default: []].insert(permissionRequestID) }
        do {
            try await transport.send(value)
        } catch {
            if handles[localSessionID] == session {
                permissions[localSessionID, default: [:]][permissionRequestID] = context
                answeredElicitations[localSessionID]?.remove(permissionRequestID)
            }
            throw error
        }
        emit(.sessionStatusChanged(permissions[localSessionID]?.isEmpty == false ? .waitingForApproval : .running),
             for: localSessionID)
    }

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        let stream = eventChannel.subscribe(to: session.localSessionID)
        if endedPrograms.contains(session.localSessionID) { eventChannel.finish(session.localSessionID) }
        return stream
    }

    func providerCapabilities(for session: HarnessSessionHandle) async throws
        -> ProviderCapabilityState {
        _ = try transport(for: session)
        await refreshFlagSelectors(in: session)
        return providerStateByLocalSessionID[session.localSessionID]
            ?? claudeCapabilityState(
                initializeResponse: .object([:]),
                chromeIntegration: chromeIntegrationByLocalSessionID[session.localSessionID] ?? false
            )
    }

    func setProviderOption(
        id: String,
        value: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        let transport = try transport(for: session)
        let requestID = takeRequestID(prefix: "config")
        var appliesAtNextStart = false
        switch id {
        case "effort", "fastMode":
            let selector = providerStateByLocalSessionID[session.localSessionID]?.selectors.first(where: { $0.id == id })
            if selector == nil, id == "effort", value == "default" {
                return providerStateByLocalSessionID[session.localSessionID]
                    ?? claudeCapabilityState(initializeResponse: .object([:]),
                        chromeIntegration: chromeIntegrationByLocalSessionID[session.localSessionID] ?? false)
            }
            guard let selector, selector.choices.contains(where: { $0.value == value }) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("Claude Code does not expose that setting"))
            }
            let settings: JSONValue = id == "effort"
                ? .object(["effortLevel": value == "default" ? .null : .string(value)])
                : .object(["fastMode": .bool(value == "on")])
            _ = try await transport.request(ClaudeProtocol.flagSettings(id: requestID, settings: settings), id: requestID)
            guard await refreshFlagSelectors(in: session) else {
                throw HarnessAdapterError.invalidProviderEvent(L10n.string("The setting was applied, but Claude Code didn't report its new value."))
            }
        case "model":
            let launchedOnIt = unrestoredLaunchModels.remove(session.localSessionID) != nil
                && requestedModelByLocalSessionID[session.localSessionID] == value
            if !launchedOnIt {
                _ = try await transport.request(
                    ClaudeProtocol.setModel(id: requestID, model: value), id: requestID
                )
                if requestedModelByLocalSessionID[session.localSessionID] != value {
                    modelChangedSinceRequest.insert(session.localSessionID)
                }
                requestedModelByLocalSessionID[session.localSessionID] = value
            }
        case ClaudeLaunchOption.permissionMode:
            guard ClaudePermissionMode.selectable.contains(value) else {
                throw HarnessAdapterError.capabilityUnavailable(L10n.string("Claude Code does not expose that setting"))
            }
            let current = providerStateByLocalSessionID[session.localSessionID]?.selectors
                .first { $0.id == id }?.currentValue
            if current != value {
                _ = try await transport.request(
                    ClaudeProtocol.setPermissionMode(id: requestID, mode: value), id: requestID
                )
            }
        case ClaudeLaunchOption.chromeIntegration:
            let requested = ClaudeLaunchOption.isEnabled(value)
            appliesAtNextStart =
                requested != (chromeIntegrationByLocalSessionID[session.localSessionID] ?? false)
            chromeIntegrationByLocalSessionID[session.localSessionID] = requested
        case ClaudeLaunchOption.contextLimit:
            return providerStateByLocalSessionID[session.localSessionID]
                ?? claudeCapabilityState(initializeResponse: .object([:]),
                    chromeIntegration: chromeIntegrationByLocalSessionID[session.localSessionID] ?? false)
        default:
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("Claude Code does not expose that setting")
            )
        }
        var state = providerStateByLocalSessionID[session.localSessionID]
            ?? claudeCapabilityState(
                initializeResponse: .object([:]),
                chromeIntegration: chromeIntegrationByLocalSessionID[session.localSessionID] ?? false
            )
        if id == "model" {
            showRequestedModel(value, in: &state, for: session.localSessionID)
        } else if let index = state.selectors.firstIndex(where: { $0.id == id }) {
            if id != "effort", id != "fastMode" { state.selectors[index].currentValue = value }
        }
        state.actionMessage = appliesAtNextStart
            ? L10n.string("Claude Code applies this setting the next time the task starts")
            : L10n.string("Claude Code session setting updated")
        providerStateByLocalSessionID[session.localSessionID] = state
        if id == "model" { await refreshFlagSelectors(in: session) }
        return providerStateByLocalSessionID[session.localSessionID] ?? state
    }

    func performProviderAction(
        id: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        _ = try transport(for: session)
        throw HarnessAdapterError.capabilityUnavailable(
            L10n.string("Claude Code does not expose that action in this session protocol")
        )
    }

    func mcpServers(for session: HarnessSessionHandle) async throws -> [HarnessMCPServerStatus] {
        let transport = try transport(for: session)
        let requestID = takeRequestID(prefix: "mcp")
        let response = try await transport.request(ClaudeMCPServers.mcpStatusRequest(id: requestID), id: requestID)
        guard let servers = ClaudeMCPServers.fromStatus(response) else {
            throw HarnessAdapterError.invalidProviderEvent("Claude mcp_status answered without servers")
        }
        acceptMCPServers(servers, for: session)
        return servers
    }

    func reportedMCPServers(for localSessionID: UUID) async -> [HarnessMCPServerStatus]? {
        providerStateByLocalSessionID[localSessionID]?.mcpServers
    }

    func close(_ session: HarnessSessionHandle) async {
        handles.removeValue(forKey: session.localSessionID)
        messageTasks.removeValue(forKey: session.localSessionID)?.cancel()
        let pending = permissions.removeValue(forKey: session.localSessionID) ?? [:]
        if let transport = transports.removeValue(forKey: session.localSessionID) {
            for requestID in pending.filter(\.value.isElicitation).keys.sorted() {
                try? await transport.send(ClaudeProtocol.elicitationResponse(requestID: requestID, action: .cancel))
            }
            await transport.stop()
        }
        answeredElicitations.removeValue(forKey: session.localSessionID)
        projections.removeValue(forKey: session.localSessionID)
        promptCaches.removeValue(forKey: session.localSessionID)
        modelChangedSinceRequest.remove(session.localSessionID)
        foregroundSessions.remove(session.localSessionID)
        providerStateByLocalSessionID.removeValue(forKey: session.localSessionID)
        earlyPermissionModeByLocalSessionID.removeValue(forKey: session.localSessionID)
        earlyCommandInitByLocalSessionID.removeValue(forKey: session.localSessionID)
        additionalRootsByLocalSessionID.removeValue(forKey: session.localSessionID)
        chromeIntegrationByLocalSessionID.removeValue(forKey: session.localSessionID)
        contextLimitByLocalSessionID.removeValue(forKey: session.localSessionID)
        permissionModeByLocalSessionID.removeValue(forKey: session.localSessionID)
        launchModelByLocalSessionID.removeValue(forKey: session.localSessionID)
        sessionNameByLocalSessionID.removeValue(forKey: session.localSessionID)
        requestedModelByLocalSessionID.removeValue(forKey: session.localSessionID)
        unrestoredLaunchModels.remove(session.localSessionID)
        contextUsageRequestIDs.removeValue(forKey: session.localSessionID)
        agentToolServerByLocalSessionID.removeValue(forKey: session.localSessionID)
        yardletInstructionsByLocalSessionID.removeValue(forKey: session.localSessionID)
        historyFreeSessionIDs.remove(session.localSessionID)
        botPolicyByLocalSessionID.removeValue(forKey: session.localSessionID)
        sessionsAskingForSuggestions.remove(session.localSessionID)
        pausedSuggestionSessions.remove(session.localSessionID)
        forkSources.removeValue(forKey: session.localSessionID)
        newSessionIDs.removeValue(forKey: session.localSessionID)
        initialResponses.removeValue(forKey: session.localSessionID)
        flagSettings.removeValue(forKey: session.localSessionID)
        fileRewindsInFlight.remove(session.localSessionID)
        uncertainFileRewinds.remove(session.localSessionID)
        for messageID in unreadFollowUps.removeValue(forKey: session.localSessionID) ?? [] {
            resumeFollowUpLifecycleWaiters(for: messageID)
        }
        lifecycleReportingSessions.remove(session.localSessionID)
        followUpsTakenAtTurnEnd.remove(session.localSessionID)
        capabilitiesByLocalSessionID.removeValue(forKey: session.localSessionID)
        queuedFollowUps.removeValue(forKey: session.localSessionID)
        turnStopRequests.removeValue(forKey: session.localSessionID)
        startupResumeMissing.removeValue(forKey: session.localSessionID)
        liftStopLimit(of: session.localSessionID)
        endedPrograms.remove(session.localSessionID)
        untrustedFolders.remove(session.localSessionID)
        eventChannel.close(session.localSessionID)
    }

    private func attach(
        _ handle: HarnessSessionHandle,
        resumesExistingSession: Bool
    ) async throws {
        guard handles[handle.localSessionID] == nil else {
            throw HarnessAdapterError.invalidProviderEvent("Claude session is already attached")
        }
        guard forkSources[handle.localSessionID]?.providerSessionID != handle.providerSessionID else {
            throw HarnessAdapterError.invalidProviderEvent("A native fork must have a new session identity")
        }
        if let planned = newSessionIDs[handle.localSessionID] {
            guard planned == handle.providerSessionID, forkSources[handle.localSessionID] == nil else {
                throw HarnessAdapterError.invalidProviderEvent("The new native session identity has changed")
            }
        }
        let resumingExisting = resumesExistingSession && newSessionIDs[handle.localSessionID] == nil
        let transport = transportFactory(handle.localSessionID)
        handles[handle.localSessionID] = handle
        transports[handle.localSessionID] = transport
        endedPrograms.remove(handle.localSessionID)
        startupResumeMissing.removeValue(forKey: handle.localSessionID)

        do {
            try await transport.start(
                ClaudeLaunchConfiguration(
                    providerSessionID: handle.providerSessionID,
                    workspaceURL: handle.workspaceURL,
                    resumesExistingSession: resumingExisting,
                    additionalRoots: additionalRootsByLocalSessionID[handle.localSessionID] ?? [],
                    chromeIntegration: chromeIntegrationByLocalSessionID[handle.localSessionID] ?? false,
                    contextLimit: contextLimitByLocalSessionID[handle.localSessionID] ?? defaultContextLimit(),
                    sessionName: sessionNameByLocalSessionID[handle.localSessionID],
                    agentToolConfigPath: agentToolConfigPath(for: handle.localSessionID),
                    additionalClaudeAllowedToolNames: agentToolServerByLocalSessionID[handle.localSessionID]?.additionalClaudeAllowedToolNames ?? [],
                    forkSource: forkSources[handle.localSessionID],
                    permissionMode: permissionModeByLocalSessionID[handle.localSessionID],
                    model: launchModelByLocalSessionID[handle.localSessionID],
                    clean: cleanLaunchIDs.remove(handle.localSessionID) != nil,
                    keepsNoHistory: historyFreeSessionIDs.contains(handle.localSessionID),
                    appendSystemPrompt: yardletInstructionsByLocalSessionID[handle.localSessionID],
                    appendSystemPromptPath: agentToolServerByLocalSessionID[handle.localSessionID]?.writeLongInstructions(
                        yardletInstructionsByLocalSessionID[handle.localSessionID], for: handle.localSessionID),
                    settings: launchSettings(for: handle.localSessionID),
                    botPolicy: botPolicyByLocalSessionID[handle.localSessionID]
                )
            )
            requestedModelByLocalSessionID[handle.localSessionID] = launchModelByLocalSessionID[handle.localSessionID]
            if launchModelByLocalSessionID[handle.localSessionID] != nil {
                unrestoredLaunchModels.insert(handle.localSessionID)
            } else {
                unrestoredLaunchModels.remove(handle.localSessionID)
            }
            let stream = await transport.messages()
            messageTasks[handle.localSessionID] = Task { [weak self] in
                for await frame in stream {
                    guard !Task.isCancelled else { break }
                    await self?.accept(frame, for: handle.localSessionID)
                }
                guard !Task.isCancelled else { return }
                await self?.transportStreamEnded(transport, for: handle.localSessionID)
            }
            let requestID = takeRequestID(prefix: "initialize")
            let asksForSuggestions = !sessionsWithoutNextMessageSuggestions.contains(handle.localSessionID)
                && asksForNextMessageSuggestions()
            let response = try await transport.request(
                ClaudeProtocol.initialize(id: requestID, promptSuggestions: asksForSuggestions),
                id: requestID
            )
            guard response.objectValue != nil else {
                throw HarnessAdapterError.invalidProviderEvent(
                    "Claude initialize response must be an object"
                )
            }
            initialResponses[handle.localSessionID] = response
            pausedSuggestionSessions.remove(handle.localSessionID)
            if asksForSuggestions {
                sessionsAskingForSuggestions.insert(handle.localSessionID)
            } else {
                sessionsAskingForSuggestions.remove(handle.localSessionID)
            }
            if let settled = response["capabilities"]?.arrayValue {
                capabilitiesByLocalSessionID[handle.localSessionID, default: []]
                    .formUnion(settled.compactMap(\.stringValue))
            }
            providerStateByLocalSessionID[handle.localSessionID] = claudeCapabilityState(
                initializeResponse: response,
                chromeIntegration: chromeIntegrationByLocalSessionID[handle.localSessionID] ?? false,
                permissionMode: earlyPermissionModeByLocalSessionID
                    .removeValue(forKey: handle.localSessionID)
            )
            _ = await refreshFlagSelectors(in: handle)
            if let frame = earlyCommandInitByLocalSessionID.removeValue(forKey: handle.localSessionID) {
                acceptComposerCommands(frame, for: handle.localSessionID)
            }
            emit(.sessionStarted(handle), for: handle.localSessionID)
            emit(.sessionStatusChanged(.ready), for: handle.localSessionID)
            for pending in response["pending_elicitation_requests"]?.arrayValue ?? [] {
                guard let request = pending["request"], let requestID = pending["request_id"]?.stringValue else { continue }
                await acceptElicitation(request, id: requestID, for: handle.localSessionID, rawData: nil)
            }
            if resumingExisting || forkSources[handle.localSessionID] != nil {
                refreshContextUsage(for: handle.localSessionID)
            }
            startupResumeMissing.removeValue(forKey: handle.localSessionID)
        } catch {
            let drainsStartupFrames = resumingExisting && forkSources[handle.localSessionID] == nil
            handles.removeValue(forKey: handle.localSessionID)
            transports.removeValue(forKey: handle.localSessionID)
            let messageTask = messageTasks.removeValue(forKey: handle.localSessionID)
            await transport.stop()
            if drainsStartupFrames {
                await messageTask?.value
            } else {
                messageTask?.cancel()
            }
            let startupMissing = startupResumeMissing.removeValue(forKey: handle.localSessionID)
            projections.removeValue(forKey: handle.localSessionID)
            earlyPermissionModeByLocalSessionID.removeValue(forKey: handle.localSessionID)
            earlyCommandInitByLocalSessionID.removeValue(forKey: handle.localSessionID)
            newSessionIDs.removeValue(forKey: handle.localSessionID)
            endedPrograms.remove(handle.localSessionID)
            untrustedFolders.remove(handle.localSessionID)
            eventChannel.close(handle.localSessionID)
            if drainsStartupFrames {
                if case let HarnessAdapterError.processExited(_, message) = error,
                   ClaudeSessionNotFound.explains(message) {
                    throw ClaudeSessionNotFound(
                        providerSessionID: handle.providerSessionID,
                        providerMessage: message.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
                if let startupMissing {
                    throw ClaudeSessionNotFound(
                        providerSessionID: handle.providerSessionID,
                        providerMessage: startupMissing.trimmingCharacters(in: .whitespacesAndNewlines)
                    )
                }
            }
            throw error
        }
    }

    private func accept(_ frame: ClaudeRawFrame, for localSessionID: UUID) async {
        let value = frame.value
        if ClaudeFolderTrust.isFrame(value) {
            untrustedFolders.insert(localSessionID)
            tellUntrustedFolder(for: localSessionID)
            return
        }
        if value["type"]?.stringValue == "result",
           value["startup_failure_reason"]?.stringValue == "resume_target_not_found" {
            let detail = value["errors"]?.arrayValue?.first?.stringValue ?? ""
            startupResumeMissing[localSessionID] = detail
            return
        }
        if value["type"]?.stringValue == "control_cancel_request",
           let requestID = value["request_id"]?.stringValue,
           let context = permissions[localSessionID]?.removeValue(forKey: requestID) {
            if context.isElicitation { answeredElicitations[localSessionID, default: []].insert(requestID) }
            emit(.permissionExpired(requestID), for: localSessionID, rawData: frame.data)
            let status: SessionStatus = permissions[localSessionID]?.isEmpty == false
                ? .waitingForApproval : foregroundSessions.contains(localSessionID) ? .running : .ready
            emit(.sessionStatusChanged(status), for: localSessionID, rawData: frame.data)
            return
        }
        if let lifecycle = ClaudeProtocol.commandLifecycle(in: value) {
            acceptCommandLifecycle(messageID: lifecycle.messageID, state: lifecycle.state,
                                   for: localSessionID, rawData: frame.data)
            return
        }
        if !foregroundSessions.contains(localSessionID), ClaudeProtocol.startsMainResponse(value) {
            foregroundSessions.insert(localSessionID)
            if followUpsTakenAtTurnEnd.remove(localSessionID) == nil {
                emit(.providerStartedTurn(messageID: nil), for: localSessionID, rawData: frame.data)
            }
            emit(.sessionStatusChanged(.running), for: localSessionID)
        }
        if value["type"]?.stringValue == "system", value["subtype"]?.stringValue == "init",
           value["parent_tool_use_id"]?.stringValue?.isEmpty != false {
            acceptComposerCommands(value, for: localSessionID)
            if let capabilities = ClaudeProtocol.initCapabilities(in: value) {
                capabilitiesByLocalSessionID[localSessionID, default: []].formUnion(capabilities)
            }
        }
        if value["type"]?.stringValue == "control_request",
           let request = value["request"], request["subtype"]?.stringValue == "elicitation",
           let requestID = value["request_id"]?.stringValue {
            await acceptElicitation(request, id: requestID, for: localSessionID, rawData: frame.data)
            return
        }
        if value["type"]?.stringValue == "control_request",
           value["request"]?["subtype"]?.stringValue == "can_use_tool",
           let requestID = value["request_id"]?.stringValue {
            let request = value["request"] ?? .object([:])
            let input = request["input"] ?? .object([:])
            if ClaudePermissionMode.isElevated(currentPermissionMode(for: localSessionID)),
               let refusal = ClaudeProtocol.bypassRefusal(of: request), let transport = transports[localSessionID],
               (try? await transport.send(ClaudeProtocol.permissionResponse(
                   requestID: requestID, decision: .deny, originalInput: input, denialMessage: refusal))) != nil {
                return
            }
            let structured = ClaudeProtocol.structure(
                toolName: request["tool_name"]?.stringValue,
                input: input
            )
            let isAnswerableTool = request["tool_name"]?.stringValue
                .map(ClaudeAnswerableTool.names.contains) ?? false
            let toolName = request["tool_name"]?.stringValue
            var mailDraft: MailDraftPreview?
            if MailDraftApproval.readsDraft(toolName: toolName) {
                mailDraft = await MailDraftApproval.draft(toolName: toolName, input: input)
            }
            let continued = await ScheduleToolApproval.continuedTask(toolName: toolName, input: input)
            let schedule = ScheduleToolApproval.request(toolName: toolName, input: input, continuing: continued)
                ?? LocalConnectorApproval.request(toolName: toolName, input: input, mailDraft: mailDraft)
            let suggestionOffer = structured == nil && !isAnswerableTool && schedule == nil
                && !AgentToolHarnessApproval.asksEachTime(claudeToolName: toolName)
                ? AgentToolHarnessApproval.allowsOnlyForSession(claudeToolName: toolName)
                    ? ClaudePermissionSuggestions.sessionOffer(from: request) : ClaudePermissionSuggestions.offer(from: request)
                : nil
            permissions[localSessionID, default: [:]][requestID] = PermissionContext(
                localSessionID: localSessionID,
                originalInput: input,
                suggestionOffer: suggestionOffer
            )
            emit(
                .permissionRequested(
                    PermissionRequest(
                        id: requestID,
                        title: schedule?.title
                            ?? request["title"]?.stringValue
                            ?? request["display_name"]?.stringValue
                            ?? "Use \(request["tool_name"]?.stringValue ?? "Claude tool")",
                        detail: schedule?.detail
                            ?? request["description"]?.stringValue
                            ?? request["decision_reason"]?.stringValue
                            ?? questionHeading(for: structured, input: input),
                        command: input["command"]?.stringValue,
                        actions: suggestionOffer.map(ClaudePermissionSuggestions.actions) ?? [],
                        structured: structured,
                        toolCallID: request["tool_use_id"]?.stringValue,
                        preview: structured == nil
                            ? ClaudeProtocol.preview(toolName: request["tool_name"]?.stringValue, input: input)
                            : nil,
                        requiresInAppAnswer: isAnswerableTool
                            || request["classifier_approvable"]?.boolValue == false
                    )
                ),
                for: localSessionID,
                rawData: frame.data
            )
            emit(.sessionStatusChanged(.waitingForApproval), for: localSessionID)
            return
        }

        if let mode = ClaudeProtocol.announcedPermissionMode(in: value) {
            acceptAnnouncedPermissionMode(mode, for: localSessionID, rawData: frame.data)
        }

        recordPromptCache(from: value, for: localSessionID)
        let endsMainTurn = value["type"]?.stringValue == "result"
            && value["parent_tool_use_id"]?.stringValue?.isEmpty != false
        let endsCallsByStop = value["type"]?.stringValue == "user" && turnStopRequests[localSessionID] == .requested
        let stoppedByRequest = endsMainTurn && turnStopRequests.removeValue(forKey: localSessionID).map {
            ClaudeProtocol.endsAbortedTurn(value, allowingUnstatedReason: $0 == .requested)
        } == true
        let payloads = projections[localSessionID, default: ClaudeSessionProjection()].payloads(from: value)
        if stoppedByRequest { emit(.turnStopped, for: localSessionID, rawData: frame.data) }
        for payload in payloads {
            if stoppedByRequest {
                if case .error = payload { continue }
                if case .usageLimitReached = payload { continue }
            }
            emit(endsCallsByStop ? ClaudeProtocol.endedByStop(payload) : payload, for: localSessionID, rawData: frame.data)
        }
        if endsMainTurn {
            foregroundSessions.remove(localSessionID)
            liftStopLimit(of: localSessionID)
            followUpsTakenAtTurnEnd.remove(localSessionID)
            if !lifecycleReportingSessions.contains(localSessionID) {
                let taken = unreadFollowUps.removeValue(forKey: localSessionID) ?? []
                for messageID in taken {
                    emit(.followUpDelivery(.init(messageID: messageID, state: .read)), for: localSessionID)
                }
                if !taken.isEmpty { followUpsTakenAtTurnEnd.insert(localSessionID) }
            }
            let status: SessionStatus = value["is_error"]?.boolValue == true && !stoppedByRequest ? .failed : .ready
            if !stoppedByRequest, let cut = ClaudeProtocol.turnCut(ofResult: value) {
                emit(.turnCutOff(cut), for: localSessionID, rawData: frame.data)
            }
            emit(.sessionStatusChanged(status), for: localSessionID, rawData: frame.data)
            refreshContextUsage(for: localSessionID)
            refreshMCPServerStatus(for: localSessionID)
        }
    }

    private func tellUntrustedFolder(for localSessionID: UUID) {
        guard untrustedFolders.contains(localSessionID), foregroundSessions.contains(localSessionID),
              botPolicyByLocalSessionID[localSessionID] == nil, !historyFreeSessionIDs.contains(localSessionID),
              !ClaudePermissionMode.isElevated(currentPermissionMode(for: localSessionID)) else { return }
        untrustedFolders.remove(localSessionID)
        guard toldNotices.state(of: .untrustedFolder, for: localSessionID) == nil else { return }
        toldNotices.note("", of: .untrustedFolder, for: localSessionID)
        emit(.activityCompleted(ClaudeFolderTrust.notice(accountFolder: environmentOverrides["CLAUDE_CONFIG_DIR"])),
             for: localSessionID)
    }

    private func acceptElicitation(_ request: JSONValue, id requestID: String, for localSessionID: UUID, rawData: Data?) async {
        guard permissions[localSessionID]?[requestID] == nil,
              answeredElicitations[localSessionID]?.contains(requestID) != true,
              let transport = transports[localSessionID] else { return }
        guard let form = ClaudeProtocol.elicitationForm(request) else {
            answeredElicitations[localSessionID, default: []].insert(requestID)
            try? await transport.send(ClaudeProtocol.elicitationResponse(requestID: requestID, action: .decline))
            return
        }
        permissions[localSessionID, default: [:]][requestID] = PermissionContext(
            localSessionID: localSessionID, originalInput: .object([:]), suggestionOffer: nil, isElicitation: true)
        func text(_ key: String) -> String? { request[key]?.stringValue.flatMap { $0.isEmpty ? nil : $0 } }
        emit(
            .permissionRequested(
                PermissionRequest(
                    id: requestID,
                    title: text("title") ?? text("display_name") ?? text("mcp_server_name") ?? L10n.string("Request"),
                    detail: text("message") ?? text("description"),
                    command: nil,
                    structured: form,
                    requiresInAppAnswer: true
                )
            ),
            for: localSessionID,
            rawData: rawData
        )
        emit(.sessionStatusChanged(.waitingForApproval), for: localSessionID)
    }

    private func cancelElicitations(in localSessionID: UUID, over transport: any ClaudeTransport) async {
        let pending = (permissions[localSessionID] ?? [:]).filter(\.value.isElicitation).keys.sorted()
        for requestID in pending {
            permissions[localSessionID]?.removeValue(forKey: requestID)
            answeredElicitations[localSessionID, default: []].insert(requestID)
        }
        for requestID in pending {
            try? await transport.send(ClaudeProtocol.elicitationResponse(requestID: requestID, action: .cancel))
            emit(.permissionExpired(requestID), for: localSessionID)
        }
    }

    private func refreshMCPServerStatus(for localSessionID: UUID) {
        guard let handle = handles[localSessionID], let transport = transports[localSessionID] else { return }
        let requestID = takeRequestID(prefix: "mcp")
        Task { [weak self] in
            guard let response = try? await transport.request(ClaudeMCPServers.mcpStatusRequest(id: requestID),
                                                              id: requestID),
                  let servers = ClaudeMCPServers.fromStatus(response) else { return }
            await self?.acceptMCPServers(servers, for: handle)
        }
    }

    private func acceptMCPServers(_ servers: [HarnessMCPServerStatus], for handle: HarnessSessionHandle) {
        guard handles[handle.localSessionID] == handle,
              var state = providerStateByLocalSessionID[handle.localSessionID],
              state.mcpServers != servers else { return }
        state.mcpServers = servers
        providerStateByLocalSessionID[handle.localSessionID] = state
        emit(.providerCapabilitiesChanged, for: handle.localSessionID)
    }

    private func recordPromptCache(from value: JSONValue, for localSessionID: UUID) {
        guard value["parent_tool_use_id"]?.stringValue?.isEmpty != false else { return }
        switch value["type"]?.stringValue {
        case "system" where value["subtype"]?.stringValue == "compact_boundary":
            promptCaches.removeValue(forKey: localSessionID)
        case "stream_event":
            let event = value["event"]
            switch event?["type"]?.stringValue {
            case "message_start":
                if let cache = ClaudePromptCacheState(responseStart: event?["message"]?["usage"], at: Date(),
                                                      previous: promptCaches[localSessionID]) {
                    promptCaches[localSessionID] = cache
                    modelChangedSinceRequest.remove(localSessionID)
                }
            case "message_delta":
                if let output = ClaudeEventProjector.unsigned(event?["usage"]?["output_tokens"]) {
                    promptCaches[localSessionID]?.outputTokens = output
                }
            default:
                break
            }
        default:
            break
        }
    }

    func promptCache(for localSessionID: UUID) -> ClaudePromptCacheState? {
        promptCaches[localSessionID]
    }

    func idleCompactionFacts(for localSessionID: UUID) async -> IdleCompactionFacts {
        var settings: ClaudeCompactionSettings?
        if let transport = transports[localSessionID] {
            let usageID = takeRequestID(prefix: "context")
            let settingsID = takeRequestID(prefix: "settings")
            if let usage = try? await transport.request(ClaudeProtocol.contextUsage(id: usageID), id: usageID),
               let autoCompact = usage["isAutoCompactEnabled"]?.boolValue,
               let answer = try? await transport.request(ClaudeProtocol.settings(id: settingsID), id: settingsID),
               let effective = answer["effective"] {
                let variable = IdleCompaction.minimumTokensVariable
                let minimum = effective["env"]?[variable]?.stringValue ?? environmentOverrides[variable]
                    ?? RuntimeProcessEnvironment.app[variable]
                settings = ClaudeCompactionSettings(
                    autoCompact: autoCompact, idleCompaction: effective["idleCompaction"]?.boolValue != false,
                    minimumContextTokens: IdleCompaction.minimumContextTokens(variable: minimum))
            }
        }
        return IdleCompactionFacts(cache: promptCaches[localSessionID],
                                   rateLimit: projections[localSessionID]?.rateLimitStatus,
                                   modelChanged: modelChangedSinceRequest.contains(localSessionID), settings: settings)
    }

    private func refreshContextUsage(for localSessionID: UUID) {
        guard let handle = handles[localSessionID], let transport = transports[localSessionID] else { return }
        let requestID = takeRequestID(prefix: "context")
        contextUsageRequestIDs[localSessionID] = requestID
        Task { [weak self] in
            guard let response = try? await transport.request(
                ClaudeProtocol.contextUsage(id: requestID), id: requestID
            ), let usage = ClaudeProtocol.contextUsage(from: response) else { return }
            await self?.publishContextUsage(usage, requestID: requestID, for: handle)
        }
    }

    private func publishContextUsage(
        _ usage: HarnessProtocolUsage,
        requestID: String,
        for handle: HarnessSessionHandle
    ) {
        guard handles[handle.localSessionID] == handle,
              contextUsageRequestIDs[handle.localSessionID] == requestID else { return }
        emit(.usageUpdated(usage), for: handle.localSessionID)
    }

    @discardableResult
    private func refreshFlagSelectors(in session: HarnessSessionHandle) async -> Bool {
        guard let initial = initialResponses[session.localSessionID],
              let advertised = initial["models"]?.arrayValue,
              advertised.contains(where: { $0["supportsEffort"]?.boolValue == true }),
              let transport = transports[session.localSessionID] else { return false }
        let id = takeRequestID(prefix: "settings")
        guard let response = try? await transport.request(ClaudeProtocol.settings(id: id), id: id),
              let effective = response["effective"], let applied = response["applied"],
              var state = providerStateByLocalSessionID[session.localSessionID] else { return false }
        flagSettings[session.localSessionID] = response
        if let requested = requestedModelByLocalSessionID[session.localSessionID] {
            showRequestedModel(requested, in: &state, for: session.localSessionID)
        } else if let index = state.selectors.firstIndex(where: { $0.id == "model" }) {
            let catalog = advertisedModels(for: session.localSessionID) ?? []
            if let model = [effective["model"]?.stringValue, applied["model"]?.stringValue].compactMap({ $0 })
                .lazy.compactMap({ ClaudeComposerModelProjection.option(for: $0, in: catalog)?.value }).first {
                state.selectors[index].currentValue = model
            }
        }
        let selected = state.selectors.first(where: { $0.id == "model" })?.currentValue
        guard let model = advertised.first(where: { $0["value"]?.stringValue == selected }) else { return false }
        state.selectors.removeAll { $0.id == "effort" || $0.id == "fastMode" }
        if model["supportsEffort"]?.boolValue == true, var levels = model["supportedEffortLevels"]?.arrayValue?.compactMap(\.stringValue), !levels.isEmpty {
            if let cap = effective["maxEffortLevel"]?.stringValue, let index = levels.firstIndex(of: cap) { levels = Array(levels.prefix(index + 1)) }
            state.selectors.append(.init(id: "effort", name: L10n.string("Reasoning effort"), description: nil, category: "thought_level",
                currentValue: applied["effort"]?.stringValue ?? effective["effortLevel"]?.stringValue ?? "default",
                choices: [.init(value: "default", name: L10n.string("Default"), description: nil)] + levels.map {
                    .init(value: $0, name: CodexReasoningLabel.name($0), description: nil)
                }))
        }
        if model["supportsFastMode"]?.boolValue == true, initial["fast_mode_disabled_reason"] == nil || initial["fast_mode_disabled_reason"] == .null {
            state.selectors.append(.init(id: "fastMode", name: L10n.string("Fast"), description: nil, category: "speed",
                currentValue: effective["fastMode"]?.boolValue == true ? "on" : "off",
                choices: [.init(value: "off", name: L10n.string("Off"), description: nil), .init(value: "on", name: L10n.string("On"), description: nil)]))
        }
        providerStateByLocalSessionID[session.localSessionID] = state
        return true
    }

    private func acceptComposerCommands(_ frame: JSONValue, for localSessionID: UUID) {
        guard var state = providerStateByLocalSessionID[localSessionID] else {
            earlyCommandInitByLocalSessionID[localSessionID] = frame
            return
        }
        var changed = false
        if let commands = ClaudeComposerCommands.refreshed(state.composerCommands, from: frame),
           commands != state.composerCommands {
            state.composerCommands = commands
            changed = true
        }
        if let servers = ClaudeMCPServers.fromInit(frame), servers != state.mcpServers {
            state.mcpServers = servers
            changed = true
        }
        guard changed else { return }
        providerStateByLocalSessionID[localSessionID] = state
        emit(.providerCapabilitiesChanged, for: localSessionID)
    }

    private func currentPermissionMode(for localSessionID: UUID) -> String? {
        providerStateByLocalSessionID[localSessionID]?.selectors.first { $0.id == "permissionMode" }?.currentValue
            ?? earlyPermissionModeByLocalSessionID[localSessionID]
    }

    private func acceptAnnouncedPermissionMode(
        _ mode: String,
        for localSessionID: UUID,
        rawData: Data
    ) {
        guard var state = providerStateByLocalSessionID[localSessionID] else {
            earlyPermissionModeByLocalSessionID[localSessionID] = mode
            return
        }
        guard let index = state.selectors.firstIndex(where: { $0.id == "permissionMode" }),
              state.selectors[index].currentValue != mode else { return }
        state.selectors[index].currentValue = mode
        providerStateByLocalSessionID[localSessionID] = state
        emit(.providerCapabilitiesChanged, for: localSessionID, rawData: rawData)
    }

    private func acceptCommandLifecycle(
        messageID: String,
        state: String,
        for localSessionID: UUID,
        rawData: Data
    ) {
        lifecycleReportingSessions.insert(localSessionID)
        defer { resumeFollowUpLifecycleWaiters(for: messageID) }
        guard unreadFollowUps[localSessionID]?.contains(messageID) == true else {
            if state == "started", foregroundSessions.insert(localSessionID).inserted {
                emit(.providerStartedTurn(messageID: messageID), for: localSessionID, rawData: rawData)
                emit(.sessionStatusChanged(.running), for: localSessionID)
            }
            return
        }
        if state != "queued" { queuedFollowUps[localSessionID]?.remove(messageID) }
        switch state {
        case "queued":
            queuedFollowUps[localSessionID, default: []].insert(messageID)
        case "started", "completed":
            unreadFollowUps[localSessionID]?.removeAll { $0 == messageID }
            let joinsRunningTurn = foregroundSessions.contains(localSessionID)
            emit(.followUpDelivery(.init(messageID: messageID, state: .read, joinsRunningTurn: joinsRunningTurn)),
                 for: localSessionID, rawData: rawData)
            if state == "started", foregroundSessions.insert(localSessionID).inserted {
                emit(.sessionStatusChanged(.running), for: localSessionID)
            }
        case "cancelled", "discarded", "refused":
            unreadFollowUps[localSessionID]?.removeAll { $0 == messageID }
            guard !followUpsBeingCancelled.contains(messageID) else { return }
            emit(.followUpDelivery(.init(messageID: messageID, state: .dropped)), for: localSessionID, rawData: rawData)
        default:
            break
        }
    }

    private func questionHeading(
        for structured: PermissionRequestStructure?,
        input: JSONValue
    ) -> String? {
        guard case .questions = structured else { return nil }
        return input["title"]?.stringValue
    }

    private func transport(for session: HarnessSessionHandle) throws -> any ClaudeTransport {
        guard handles[session.localSessionID] == session,
              let transport = transports[session.localSessionID] else {
            throw HarnessAdapterError.invalidProviderEvent(L10n.string("Claude session is not attached"))
        }
        return transport
    }

    private func transportStreamEnded(_ ended: any ClaudeTransport, for localSessionID: UUID) async {
        let ending = await ended.ending()
        guard transports[localSessionID] === ended, !endedPrograms.contains(localSessionID) else { return }
        let isInTurn = foregroundSessions.contains(localSessionID) || permissions[localSessionID]?.isEmpty == false
        let isStopped = isInTurn && turnStopRequests[localSessionID] == .requested
        let cutsWork = isInTurn || projections[localSessionID]?.hasLiveTasks == true
        await endProgram(ended, of: localSessionID, cuttingTurn: isStopped ? .stopped : cutsWork ? .failed(ending) : nil)
    }

    private func takeRequestID(prefix: String) -> String {
        defer { nextRequestNumber += 1 }
        return "nhc-\(prefix)-\(nextRequestNumber)"
    }

    private func claudeCapabilityState(
        initializeResponse: JSONValue,
        chromeIntegration: Bool,
        permissionMode: String? = nil
    ) -> ProviderCapabilityState {
        let models = modelChoices(initializeResponse: initializeResponse)
        let permissionModes = ClaudePermissionMode.selectable.compactMap { mode in
            ClaudePermissionMode.displayName(mode).map {
                ProviderCapabilityChoice(value: mode, name: $0, description: nil)
            }
        }
        return ProviderCapabilityState(
            selectors: [
                ProviderCapabilitySelector(
                    id: "model",
                    name: L10n.string("Model"),
                    description: L10n.string("Change the model for the active Claude Code session."),
                    category: "model",
                    currentValue: ClaudeProtocol.initialModel(in: initializeResponse)
                        ?? models[0].value,
                    choices: models
                ),
                ProviderCapabilitySelector(
                    id: "permissionMode",
                    name: L10n.string("Permission mode"),
                    description: L10n.string("Controls how Claude Code asks before using tools."),
                    category: "mode",
                    currentValue: permissionMode
                        ?? ClaudeProtocol.initialPermissionMode(in: initializeResponse) ?? "manual",
                    choices: permissionModes
                ),
                ProviderCapabilitySelector(
                    id: ClaudeLaunchOption.chromeIntegration,
                    name: L10n.string("Claude in Chrome"),
                    description: L10n.string(
                        "Claude Code takes this as a launch flag, so it applies the next time this task starts. The Chrome extension and any refusal stay with the CLI."
                    ),
                    category: "mode",
                    currentValue: chromeIntegration
                        ? ClaudeLaunchOption.on
                        : ClaudeLaunchOption.off,
                    choices: [
                        ProviderCapabilityChoice(
                            value: ClaudeLaunchOption.off,
                            name: L10n.string("Off"),
                            description: nil
                        ),
                        ProviderCapabilityChoice(
                            value: ClaudeLaunchOption.on,
                            name: L10n.string("On"),
                            description: nil
                        )
                    ]
                )
            ],
            notes: [
                L10n.string("Skills, agents, plugins, hooks, and MCP remain owned by Claude Code settings.")
            ],
            composerCommands: ClaudeComposerCommands.initial(initializeResponse)
        )
    }

    private func modelChoices(initializeResponse: JSONValue) -> [ProviderCapabilityChoice] {
        let exposedModels = (Self.models(in: initializeResponse) ?? []).map {
            ProviderCapabilityChoice(value: $0.value, name: $0.exactName, description: $0.description)
        }
        return exposedModels.isEmpty ? [
            ProviderCapabilityChoice(value: "sonnet", name: "Sonnet", description: nil),
            ProviderCapabilityChoice(value: "opus", name: "Opus", description: nil),
            ProviderCapabilityChoice(value: "fable", name: "Fable", description: nil)
        ] : exposedModels
    }

    private func showRequestedModel(_ model: String, in state: inout ProviderCapabilityState, for localSessionID: UUID) {
        guard let index = state.selectors.firstIndex(where: { $0.id == "model" }) else { return }
        let listed = ClaudeComposerModelProjection.option(for: model, in: advertisedModels(for: localSessionID) ?? [])
        let value = listed?.value ?? model
        var choices = modelChoices(initializeResponse: initialResponses[localSessionID] ?? .object([:]))
        if !choices.contains(where: { $0.value == value }) {
            choices.insert(.init(value: value, name: ClaudeComposerModelProjection.displayName(value), description: nil), at: 0)
        }
        let selector = state.selectors[index]
        state.selectors[index] = ProviderCapabilitySelector(
            id: selector.id, name: selector.name, description: selector.description,
            category: selector.category, currentValue: value, choices: choices
        )
    }

    private func emit(
        _ payload: HarnessEventPayload,
        for localSessionID: UUID,
        rawData: Data? = nil
    ) {
        eventChannel.emit(payload, for: localSessionID, rawProviderEvent: rawData)
    }

    private nonisolated func readVersion() async throws -> String {
        try await HarnessRuntimeVersionProbe.outputInBackground(executableURL: executableURL)
    }
}

extension ClaudeAdapter: HarnessAccountPluginSwitching {
    nonisolated var switchesAccountPlugins: Bool { true }

    func accountPlugins() async throws -> [HarnessAccountPlugin] {
        let result = try await runAccountPluginCommand(ClaudeAccountPlugins.listArguments)
        guard result.exitCode == 0 else {
            throw HarnessAdapterError.processExited(
                code: result.exitCode, message: result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try ClaudeAccountPlugins.plugins(fromListOutput: result.output)
    }

    func setAccountPlugin(_ id: String, enabled: Bool) async throws {
        try ClaudeAccountPlugins.checkSwitch(
            try await runAccountPluginCommand(ClaudeAccountPlugins.switchArguments(id: id, enabled: enabled)))
    }

    private func runAccountPluginCommand(_ arguments: [String]) async throws -> AccountCommandResult {
        do {
            return try await AccountCommandRunner.run(
                executableURL: executableURL, arguments: arguments, environment: environmentOverrides)
        } catch AccountCommandError.timedOut {
            throw HarnessAdapterError.capabilityUnavailable(L10n.string("Claude Code did not answer in time"))
        }
    }
}

extension ClaudeAdapter: HarnessRunningSessionRenaming {
    func renameRunningSession(_ session: HarnessSessionHandle, to title: String) async throws {
        guard let name = ClaudeLaunchOption.launchSessionName(title) else { return }
        let transport = try transport(for: session)
        let requestID = takeRequestID(prefix: "rename-session")
        _ = try await transport.request(
            ClaudeProtocol.renameSession(id: requestID, title: name, sessionID: session.providerSessionID),
            id: requestID)
    }
}

extension ClaudeAdapter: HarnessTaskSightReceiving {
    func setUnseen(since date: Date?, for localSessionID: UUID) {
        let paused = date != nil
        guard sessionsAskingForSuggestions.contains(localSessionID), let transport = transports[localSessionID],
              paused != pausedSuggestionSessions.contains(localSessionID) else { return }
        if paused {
            pausedSuggestionSessions.insert(localSessionID)
        } else {
            pausedSuggestionSessions.remove(localSessionID)
        }
        let requestID = takeRequestID(prefix: "suggestions")
        Task {
            _ = try? await transport.request(
                ClaudeProtocol.setPromptSuggestionsPaused(id: requestID, paused: paused), id: requestID)
        }
    }
}
