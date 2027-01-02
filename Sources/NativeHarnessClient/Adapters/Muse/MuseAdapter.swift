import Foundation

actor MuseAdapter:
    HarnessAdapter,
    HarnessPermissionActionResponding,
    HarnessStructuredPermissionResponding,
    ProviderCapabilityProviding,
    HarnessBotSessionConfiguring
{
    private struct ModelSelection: Sendable {
        let providerID: String
        let profileID: String?
        let modelID: String
        let displayLabel: String
        let description: String?
        let reasoningEfforts: [String]?

        var optionValue: String {
            [providerID, profileID ?? "", modelID]
                .map { Data($0.utf8).base64EncodedString() }
                .joined(separator: ".")
        }
    }

    private struct PermissionContext: Sendable {
        let localSessionID: UUID
        let approvalID: String
        let sourceIndex: Int64
        let decisionsByChoiceID: [String: PermissionDecision]
        let actions: [PermissionRequestAction]
    }

    private struct UserInputContext: Sendable {
        let localSessionID: UUID
        let prompt: MuseUserInputPrompt
    }

    private struct InFlightResponse: Sendable {
        let localSessionID: UUID
        var serverResolved = false
        var serverResolvedRawData: Data? = nil
    }

    nonisolated let kind: HarnessKind

    private let executableURL: URL
    private let launchArguments: [String]
    private var transport: any MuseTransport
    private let makeTransport: @Sendable () -> any MuseTransport
    private let projector = MuseEventProjector()
    private let subscriptionUsageStore: MuseSubscriptionUsageStore

    private var initialized = false
    private var transportStopped = false
    private var sessionsStarting = 0
    private var subscriptionUsageRead: Task<Void, Never>?
    private var subscriptionUsageUnavailable = false
    private var nextRequestID: Int64 = 1
    private var commandIDMint = MuseCommandIDMint()
    private var messageTask: Task<Void, Never>?
    private var handles: [UUID: HarnessSessionHandle] = [:]
    private var localSessionIDByProviderID: [String: UUID] = [:]
    private var activeTurnIDByLocalSessionID: [UUID: String] = [:]
    private var stoppingTurnIDs: [UUID: String] = [:]
    private var itemKindsByLocalSessionID: [UUID: [String: String]] = [:]
    private var reasoningPartsByLocalSessionID: [UUID: [String: Int]] = [:]
    private var activitiesByLocalSessionID: [UUID: [String: HarnessActivity]] = [:]
    private var permissions: [String: PermissionContext] = [:]
    private var inFlightApprovals: [String: InFlightResponse] = [:]
    private var userInputs: [String: UserInputContext] = [:]
    private var inFlightUserInputs: [String: InFlightResponse] = [:]
    private var unpresentableUserInputs: [String: UUID] = [:]
    private var modelSelectionsByLocalSessionID: [UUID: [String: ModelSelection]] = [:]
    private var selectedModelByLocalSessionID: [UUID: String] = [:]
    private var approvalModeByLocalSessionID: [UUID: String] = [:]
    private var reasoningEffortByLocalSessionID: [UUID: String] = [:]
    private var botFenceByLocalSessionID: [UUID: HarnessBotProcessFence] = [:]
    private let botFencing: any BotProcessFencing
    private var eventChannel = HarnessEventChannel()

    init(
        kind: HarnessKind = .museCode,
        executableURL: URL,
        launchArguments: [String] = ["serve"],
        transport: (any MuseTransport)? = nil,
        transportFactory: (@Sendable () -> any MuseTransport)? = nil,
        subscriptionUsageStore: MuseSubscriptionUsageStore = .shared,
        botFencing: any BotProcessFencing = BotProcessFences.current
    ) {
        self.kind = kind
        self.executableURL = executableURL.standardizedFileURL
        self.launchArguments = launchArguments
        self.botFencing = botFencing
        if let transportFactory {
            makeTransport = transportFactory
        } else if let transport {
            makeTransport = { transport }
        } else {
            makeTransport = { MuseProcessTransport(executableURL: executableURL) }
        }
        self.transport = makeTransport()
        self.subscriptionUsageStore = subscriptionUsageStore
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
                hasPlans: false,
                acceptsImages: true,
                hasSubagents: false
            ),
            fingerprint: fingerprint
        )
    }

    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) -> Bool {
        guard !initialized, handles[localSessionID] == nil else { return false }
        botFenceByLocalSessionID.removeValue(forKey: localSessionID)?.stop()
        guard policy.restricts else { return true }
        guard let fence = HarnessBotProcessFence(kind: kind, policy: policy, fencing: botFencing), fence.isAvailable
        else { return false }
        botFenceByLocalSessionID[localSessionID] = fence
        return true
    }

    private func botLaunchWrap(for localSessionID: UUID) -> (@Sendable (BotProcessLaunch) throws -> BotFencedLaunch)? {
        guard let fence = botFenceByLocalSessionID[localSessionID] else { return nil }
        return { try fence.wrap($0) }
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws
        -> HarnessSessionHandle {
        try await startingSession { try await startSession(request) }
    }

    func resumeSession(
        providerSessionID: String,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> HarnessSessionHandle {
        try await startingSession {
            try await resumeHostSession(providerSessionID, localSessionID: localSessionID, workspaceURL: workspaceURL)
        }
    }

    private func startingSession(
        _ start: () async throws -> HarnessSessionHandle
    ) async throws -> HarnessSessionHandle {
        sessionsStarting += 1
        do {
            let handle = try await start()
            sessionsStarting -= 1
            return handle
        } catch {
            sessionsStarting -= 1
            await stopTransportIfUnused()
            throw error
        }
    }

    private func startSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        try await ensureInitialized(workspaceURL: request.workspaceURL, wrap: botLaunchWrap(for: request.localSessionID))
        var registeredHandle: HarnessSessionHandle?
        do {
            let id = takeRequestID()
            let result = try await transport.request(
                MuseProtocol.startSession(
                    id: id,
                    commandID: takeCommandID(),
                    workspaceURL: request.workspaceURL
                ),
                id: id
            )
            guard let providerSessionID = result["session"]?["sessionId"]?.stringValue else {
                throw HarnessAdapterError.invalidProviderEvent(
                    "MSP session/start response is missing session.sessionId"
                )
            }
            let handle = HarnessSessionHandle(
                harness: kind,
                localSessionID: request.localSessionID,
                providerSessionID: providerSessionID,
                workspaceURL: request.workspaceURL.standardizedFileURL
            )
            register(handle, providerSession: result["session"])
            registeredHandle = handle
            if let prompt = request.initialPrompt, !prompt.isEmpty {
                try await send(prompt, to: handle)
            }
            return handle
        } catch {
            if let registeredHandle { await close(registeredHandle) }
            throw error
        }
    }

    private func resumeHostSession(
        _ providerSessionID: String,
        localSessionID: UUID,
        workspaceURL: URL
    ) async throws -> HarnessSessionHandle {
        try await ensureInitialized(workspaceURL: workspaceURL)
        let id = takeRequestID()
        let result = try await transport.request(
            MuseProtocol.resumeSession(
                id: id,
                commandID: takeCommandID(),
                providerSessionID: providerSessionID
            ),
            id: id
        )
        guard result["session"]?["sessionId"]?.stringValue == providerSessionID else {
            throw HarnessAdapterError.invalidProviderEvent(
                "MSP session/resume response did not preserve session identity"
            )
        }
        let handle = HarnessSessionHandle(
            harness: kind,
            localSessionID: localSessionID,
            providerSessionID: providerSessionID,
            workspaceURL: workspaceURL.standardizedFileURL
        )
        register(handle, providerSession: result["session"])
        return handle
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        try await startTurn(prompt: prompt, images: [], to: session)
    }

    func send(_ input: HarnessUserInput, to session: HarnessSessionHandle) async throws {
        try await startTurn(
            prompt: input.promptText,
            images: try input.encodedImages(),
            to: session
        )
    }

    private func startTurn(
        prompt: String,
        images: [HarnessUserInput.EncodedImage],
        to session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        guard activeTurnIDByLocalSessionID[session.localSessionID] == nil else {
            throw HarnessAdapterError.capabilityUnavailable(
                "A Muse turn is already running"
            )
        }
        let id = takeRequestID()
        let result = try await transport.request(
            MuseProtocol.startTurn(
                id: id,
                commandID: takeCommandID(),
                providerSessionID: session.providerSessionID,
                prompt: prompt,
                images: images,
                reasoningEffort: effectiveReasoningEffort(for: session.localSessionID)
            ),
            id: id
        )
        guard result["status"]?.stringValue == "accepted",
              let turnID = result["turnId"]?.stringValue else {
            throw HarnessAdapterError.invalidProviderEvent(
                "MSP turn/start response did not accept a turn"
            )
        }
        activeTurnIDByLocalSessionID[session.localSessionID] = turnID
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {
        try requireRegistered(session)
        let id = takeRequestID()
        let expectedTurnID = activeTurnIDByLocalSessionID[session.localSessionID]
        stoppingTurnIDs[session.localSessionID] = expectedTurnID
        do {
            let result = try await transport.request(
                MuseProtocol.interruptTurn(
                    id: id,
                    commandID: takeCommandID(),
                    providerSessionID: session.providerSessionID,
                    turnID: expectedTurnID
                ),
                id: id
            )
            guard result["status"]?.stringValue == "accepted",
                  let interruptedTurnID = result["turnId"]?.stringValue,
                  expectedTurnID == nil || interruptedTurnID == expectedTurnID else {
                throw HarnessAdapterError.invalidProviderEvent(
                    "MSP turn/interrupt response did not accept the active turn"
                )
            }
        } catch {
            if expectedTurnID != nil, case HarnessAdapterError.processExited = error { return }
            if stoppingTurnIDs[session.localSessionID] == expectedTurnID {
                stoppingTurnIDs.removeValue(forKey: session.localSessionID)
            }
            throw error
        }
    }

    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        if let context = userInputs[permissionRequestID] {
            try await respondToUserInput(context, decision: decision, in: session)
            return
        }
        guard let context = permissions[permissionRequestID],
              context.localSessionID == session.localSessionID,
              let action = PermissionActionPreference.preferred(
                  from: context.actions,
                  decision: decision
              ) else {
            throw HarnessAdapterError.invalidProviderEvent(
                "Unknown, already-resolved, or unsupported MSP approval decision"
            )
        }
        try await respond(to: permissionRequestID, selectedActionID: action.id, in: session)
    }

    func respond(
        to permissionRequestID: String,
        selectedActionID: String,
        in session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        if let context = userInputs[permissionRequestID] {
            let decision: PermissionDecision? = switch selectedActionID {
            case "allow": .allow
            case "deny": .deny
            default: nil
            }
            guard let decision else {
                throw HarnessAdapterError.invalidProviderEvent(
                    "MSP user-input prompt has no action \(selectedActionID)"
                )
            }
            try await respondToUserInput(context, decision: decision, in: session)
            return
        }
        guard let context = permissions[permissionRequestID],
              context.localSessionID == session.localSessionID else {
            throw HarnessAdapterError.invalidProviderEvent(
                "Unknown or already-resolved MSP approval request"
            )
        }
        guard context.decisionsByChoiceID[selectedActionID] != nil else {
            throw HarnessAdapterError.invalidProviderEvent(
                "MSP approval action is not available"
            )
        }
        guard inFlightApprovals[permissionRequestID] == nil else {
            throw HarnessRequestAlreadyAnswered()
        }
        inFlightApprovals[permissionRequestID] = InFlightResponse(localSessionID: session.localSessionID)
        let result: JSONValue
        do {
            let id = takeRequestID()
            result = try await transport.request(
                MuseProtocol.decideApproval(
                    id: id,
                    commandID: takeCommandID(),
                    providerSessionID: session.providerSessionID,
                    approvalID: context.approvalID,
                    sourceIndex: context.sourceIndex,
                    choiceID: selectedActionID
                ),
                id: id
            )
            guard result["status"]?.stringValue == "accepted",
                  result["approvalId"]?.stringValue == context.approvalID else {
                throw HarnessAdapterError.invalidProviderEvent(
                    "MSP approval/decide response did not accept the decision"
                )
            }
        } catch {
            let inFlight = inFlightApprovals.removeValue(forKey: permissionRequestID)
            if inFlight?.serverResolved == true,
               let removed = permissions.removeValue(forKey: permissionRequestID),
               removed.localSessionID == session.localSessionID,
               handles[session.localSessionID] != nil {
                emit(
                    .permissionExpired(permissionRequestID),
                    for: session.localSessionID,
                    rawData: inFlight?.serverResolvedRawData
                )
                emit(
                    .sessionStatusChanged(sessionStatusAfterSettling(session.localSessionID)),
                    for: session.localSessionID,
                    rawData: inFlight?.serverResolvedRawData
                )
            }
            throw error
        }
        let inFlight = inFlightApprovals.removeValue(forKey: permissionRequestID)
        let isTerminal = result["terminal"]?.boolValue == true || inFlight?.serverResolved == true
        if isTerminal {
            if permissions.removeValue(forKey: permissionRequestID) != nil,
               handles[session.localSessionID] != nil {
                emit(
                    .sessionStatusChanged(sessionStatusAfterSettling(session.localSessionID)),
                    for: session.localSessionID
                )
            }
        } else if permissions[permissionRequestID] != nil,
                  handles[session.localSessionID] != nil {
            emit(.sessionStatusChanged(.waitingForApproval), for: session.localSessionID)
        }
    }

    func respond(
        to permissionRequestID: String,
        answer: PermissionStructuredAnswer,
        in session: HarnessSessionHandle
    ) async throws {
        try requireRegistered(session)
        guard let context = userInputs[permissionRequestID],
              context.localSessionID == session.localSessionID else {
            throw HarnessAdapterError.invalidProviderEvent(
                "Unknown or already-settled MSP user-input prompt"
            )
        }
        switch answer {
        case let .questions(answers):
            guard let wireAnswers = context.prompt.wireAnswers(for: answers) else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("Answer every question before submitting.")
                )
            }
            let id = takeRequestID()
            try await performUserInputRequest(
                context,
                operation: "userInput/answer",
                request: MuseProtocol.answerUserInput(
                    id: id,
                    commandID: takeCommandID(),
                    providerSessionID: session.providerSessionID,
                    userInputID: context.prompt.userInputID,
                    answers: wireAnswers
                ),
                id: id
            )
        case let .denial(reason):
            try await cancelUserInput(context, reason: reason, in: session)
        case .form:
            throw HarnessAdapterError.invalidProviderEvent("An MSP prompt is not an MCP form")
        }
    }

    private func respondToUserInput(
        _ context: UserInputContext,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws {
        guard context.localSessionID == session.localSessionID else {
            throw HarnessAdapterError.invalidProviderEvent(
                "Unknown or already-settled MSP user-input prompt"
            )
        }
        guard decision == .deny else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("Answer every question before submitting.")
            )
        }
        try await cancelUserInput(context, reason: "The user declined to answer.", in: session)
    }

    private func cancelUserInput(
        _ context: UserInputContext,
        reason: String,
        in session: HarnessSessionHandle
    ) async throws {
        let id = takeRequestID()
        try await performUserInputRequest(
            context,
            operation: "userInput/cancel",
            request: MuseProtocol.cancelUserInput(
                id: id,
                commandID: takeCommandID(),
                providerSessionID: session.providerSessionID,
                userInputID: context.prompt.userInputID,
                reason: reason
            ),
            id: id
        )
    }

    private func performUserInputRequest(
        _ context: UserInputContext,
        operation: String,
        request: JSONValue,
        id: Int64
    ) async throws {
        let userInputID = context.prompt.userInputID
        guard inFlightUserInputs[userInputID] == nil else {
            throw HarnessRequestAlreadyAnswered()
        }
        inFlightUserInputs[userInputID] = InFlightResponse(localSessionID: context.localSessionID)
        do {
            let result = try await transport.request(request, id: id)
            try requireAcceptedUserInput(result, context: context, operation: operation)
        } catch {
            let inFlight = inFlightUserInputs.removeValue(forKey: userInputID)
            if inFlight?.serverResolved == true,
               let removed = userInputs.removeValue(forKey: userInputID),
               removed.localSessionID == context.localSessionID,
               handles[context.localSessionID] != nil {
                emit(
                    .permissionExpired(userInputID),
                    for: context.localSessionID,
                    rawData: inFlight?.serverResolvedRawData
                )
                emit(
                    .sessionStatusChanged(sessionStatusAfterSettling(context.localSessionID)),
                    for: context.localSessionID,
                    rawData: inFlight?.serverResolvedRawData
                )
            }
            throw error
        }
        _ = inFlightUserInputs.removeValue(forKey: userInputID)
        settleUserInput(context)
    }

    private func requireAcceptedUserInput(
        _ result: JSONValue,
        context: UserInputContext,
        operation: String
    ) throws {
        let settledID = result["userInputId"]?.stringValue
        guard result["status"]?.stringValue == "accepted",
              settledID == nil || settledID == context.prompt.userInputID else {
            throw HarnessAdapterError.invalidProviderEvent(
                "MSP \(operation) response did not accept the prompt"
            )
        }
    }

    private func settleUserInput(_ context: UserInputContext, expired: Bool = false, rawData: Data? = nil) {
        guard userInputs.removeValue(forKey: context.prompt.userInputID) != nil else { return }
        if expired {
            emit(.permissionExpired(context.prompt.userInputID), for: context.localSessionID, rawData: rawData)
        }
        emit(
            .sessionStatusChanged(sessionStatusAfterSettling(context.localSessionID)),
            for: context.localSessionID,
            rawData: rawData
        )
    }

    private func hasPendingRequests(for localSessionID: UUID) -> Bool {
        permissions.values.contains { $0.localSessionID == localSessionID }
            || userInputs.values.contains { $0.localSessionID == localSessionID }
    }

    private func sessionStatusAfterSettling(_ localSessionID: UUID) -> SessionStatus {
        if hasPendingRequests(for: localSessionID) { return .waitingForApproval }
        return activeTurnIDByLocalSessionID[localSessionID] != nil ? .running : .ready
    }

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        let stream = eventChannel.subscribe(to: session.localSessionID)
        if handles[session.localSessionID] != session { eventChannel.finish(session.localSessionID) }
        return stream
    }

    func providerCapabilities(
        for session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        try requireRegistered(session)
        var catalogError: String?
        do {
            let id = takeRequestID()
            let result = try await transport.request(
                MuseProtocol.listModels(id: id, providerSessionID: session.providerSessionID),
                id: id
            )
            adoptModelCatalog(result, for: session.localSessionID)
        } catch {
            catalogError = L10n.format("Model catalog unavailable: %@", error.localizedDescription)
        }
        return capabilityState(for: session.localSessionID, catalogError: catalogError)
    }

    func setProviderOption(
        id: String,
        value: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        try requireRegistered(session)
        switch id {
        case "model":
            if modelSelectionsByLocalSessionID[session.localSessionID]?[value] == nil {
                _ = try await providerCapabilities(for: session)
            }
            guard let selection = modelSelectionsByLocalSessionID[session.localSessionID]?[value]
            else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("That model is not available in the current Muse catalog")
                )
            }
            let requestID = takeRequestID()
            let result = try await transport.request(
                MuseProtocol.setModel(
                    id: requestID,
                    commandID: takeCommandID(),
                    providerSessionID: session.providerSessionID,
                    providerID: selection.providerID,
                    profileID: selection.profileID,
                    modelID: selection.modelID,
                    displayLabel: selection.displayLabel
                ),
                id: requestID
            )
            try requireAccepted(result, operation: "session/setModel")
            selectedModelByLocalSessionID[session.localSessionID] = value

        case "approvalMode":
            guard Self.approvalModes.contains(value) else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("That Muse approval mode is not available")
                )
            }
            let requestID = takeRequestID()
            let result = try await transport.request(
                MuseProtocol.setApprovalMode(
                    id: requestID,
                    commandID: takeCommandID(),
                    providerSessionID: session.providerSessionID,
                    mode: value
                ),
                id: requestID
            )
            try requireAccepted(result, operation: "session/setApprovalMode")
            approvalModeByLocalSessionID[session.localSessionID] =
                result["effectiveMode"]?["mode"]?.stringValue ?? value

        case "reasoningEffort":
            guard value == "default" || Self.reasoningEffortTiers.contains(value) else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("That Muse reasoning effort is not available")
                )
            }
            if value == "default" {
                reasoningEffortByLocalSessionID.removeValue(forKey: session.localSessionID)
            } else {
                reasoningEffortByLocalSessionID[session.localSessionID] = value
            }

        default:
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("Muse Code does not expose that setting")
            )
        }
        var state = try await providerCapabilities(for: session)
        state.actionMessage = L10n.string("Muse Code session setting updated")
        return state
    }

    func performProviderAction(
        id: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        try requireRegistered(session)
        guard id == ProviderCapabilityActionID.compact else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("Muse Code does not expose that action")
            )
        }
        let requestID = takeRequestID()
        let result = try await transport.request(
            MuseProtocol.compactSession(
                id: requestID,
                commandID: takeCommandID(),
                providerSessionID: session.providerSessionID
            ),
            id: requestID
        )
        guard let status = result["status"]?.stringValue,
              status == "accepted" || status == "noop" else {
            throw HarnessAdapterError.invalidProviderEvent(
                "MSP session/compact did not accept the command"
            )
        }
        var state = try await providerCapabilities(for: session)
        state.actionMessage = status == "noop"
            ? L10n.string("Muse Code had no conversation context to compact")
            : L10n.string("Muse Code started compacting this conversation")
        return state
    }

    func close(_ session: HarnessSessionHandle) async {
        let wasOpen = forget(session)
        eventChannel.close(session.localSessionID)
        if wasOpen {
            await stopTransportIfUnused()
        }
    }

    @discardableResult
    private func forget(_ session: HarnessSessionHandle) -> Bool {
        let wasOpen = handles.removeValue(forKey: session.localSessionID) != nil
        localSessionIDByProviderID.removeValue(forKey: session.providerSessionID)
        activeTurnIDByLocalSessionID.removeValue(forKey: session.localSessionID)
        stoppingTurnIDs.removeValue(forKey: session.localSessionID)
        itemKindsByLocalSessionID.removeValue(forKey: session.localSessionID)
        reasoningPartsByLocalSessionID.removeValue(forKey: session.localSessionID)
        activitiesByLocalSessionID.removeValue(forKey: session.localSessionID)
        forgetTurnRequests(of: session.localSessionID)
        modelSelectionsByLocalSessionID.removeValue(forKey: session.localSessionID)
        selectedModelByLocalSessionID.removeValue(forKey: session.localSessionID)
        approvalModeByLocalSessionID.removeValue(forKey: session.localSessionID)
        reasoningEffortByLocalSessionID.removeValue(forKey: session.localSessionID)
        botFenceByLocalSessionID.removeValue(forKey: session.localSessionID)?.stop()
        return wasOpen
    }

    private func ensureInitialized(workspaceURL: URL,
                                   wrap: (@Sendable (BotProcessLaunch) throws -> BotFencedLaunch)? = nil) async throws {
        guard !initialized else { return }
        if transportStopped {
            transport = makeTransport()
            transportStopped = false
        }
        let currentTransport = transport
        do {
            try await currentTransport.start(
                MuseLaunchConfiguration(
                    arguments: launchArguments,
                    workspaceURL: workspaceURL,
                    wrap: wrap
                )
            )
            if transport === currentTransport, !transportStopped, messageTask == nil {
                let stream = await currentTransport.messages()
                if transport === currentTransport, !transportStopped, messageTask == nil {
                    messageTask = Task { [weak self] in
                        for await frame in stream {
                            guard !Task.isCancelled else { break }
                            await self?.accept(frame)
                        }
                        guard !Task.isCancelled else { return }
                        await self?.transportEnded(currentTransport)
                    }
                }
            }
            let id = takeRequestID()
            let result = try await currentTransport.request(MuseProtocol.initialize(id: id), id: id)
            guard result["schema"]?["version"]?.integerValue == 1 else {
                throw HarnessAdapterError.unsupportedRuntime(
                    version: "MSP \(result["schema"]?["version"]?.integerValue ?? -1)"
                )
            }
            guard transport === currentTransport, !transportStopped else {
                throw HarnessAdapterError.processExited(code: -1, message: "Muse transport stopped")
            }
            try await currentTransport.send(MuseProtocol.initialized)
            guard transport === currentTransport, !transportStopped else {
                throw HarnessAdapterError.processExited(code: -1, message: "Muse transport stopped")
            }
            initialized = true
            subscriptionUsageUnavailable = false
            refreshSubscriptionUsage()
        } catch {
            if transport === currentTransport, !transportStopped {
                messageTask?.cancel()
                messageTask = nil
                initialized = false
                transportStopped = true
                await currentTransport.stop()
            }
            throw error
        }
    }

    private func transportEnded(_ ended: any MuseTransport) async {
        let ending = await ended.ending()
        guard transport === ended, !transportStopped else { return }
        let message = ending?.localizedDescription ?? L10n.format("Connection to %@ ended.", kind.displayName)
        for session in Array(handles.values) {
            let id = session.localSessionID
            if let turnID = activeTurnIDByLocalSessionID[id], stoppingTurnIDs[id] == turnID {
                emit(.turnStopped, for: id)
            } else if activeTurnIDByLocalSessionID[id] != nil {
                emit(.error(message: message, recoverable: true), for: id)
                emit(.sessionStatusChanged(.failed), for: id)
            }
            forget(session)
            eventChannel.finish(id)
        }
        messageTask = nil
        subscriptionUsageRead?.cancel()
        subscriptionUsageRead = nil
        initialized = false
        transportStopped = true
        await ended.stop()
    }

    private func register(_ handle: HarnessSessionHandle, providerSession: JSONValue?) {
        handles[handle.localSessionID] = handle
        localSessionIDByProviderID[handle.providerSessionID] = handle.localSessionID
        if let modelID = providerSession?["modelId"]?.stringValue {
            selectedModelByLocalSessionID[handle.localSessionID] = modelID
        }
        if let approvalMode = providerSession?["approvalMode"]?["mode"]?.stringValue {
            approvalModeByLocalSessionID[handle.localSessionID] = approvalMode
        }
        if let activeTurnID = providerSession?["activeTurnId"]?.stringValue {
            activeTurnIDByLocalSessionID[handle.localSessionID] = activeTurnID
        }
        emit(.sessionStarted(handle), for: handle.localSessionID)
        let status: SessionStatus = providerSession?["status"]?.stringValue == "running"
            ? .running
            : .ready
        emit(.sessionStatusChanged(status), for: handle.localSessionID)
    }

    private func accept(_ frame: MuseRawFrame) async {
        let value = frame.value
        guard let method = value["method"]?.stringValue else { return }
        if let rpcID = value["id"] {
            switch method {
            case "approval/request":
                await acceptApprovalRequest(
                    params: value["params"] ?? .object([:]),
                    rpcID: rpcID,
                    rawData: frame.data
                )
            case "userInput/request":
                await acceptUserInputRequest(
                    params: value["params"] ?? .object([:]),
                    rpcID: rpcID,
                    rawData: frame.data
                )
            default:
                try? await transport.send(MuseProtocol.methodNotFound(id: rpcID))
            }
            return
        }
        if method == "usage/changed" {
            if let usage = MuseSubscriptionUsage(value["params"]) {
                await subscriptionUsageStore.record(usage, for: kind)
            }
            return
        }
        guard let params = value["params"],
              let providerSessionID = params["sessionId"]?.stringValue,
              let localSessionID = localSessionIDByProviderID[providerSessionID] else {
            return
        }

        switch method {
        case "turn/started":
            if let turnID = params["turnId"]?.stringValue {
                activeTurnIDByLocalSessionID[localSessionID] = turnID
            }
            emit(.sessionStatusChanged(.running), for: localSessionID, rawData: frame.data)

        case "item/started", "item/updated":
            guard let item = params["item"],
                  let itemID = item["itemId"]?.stringValue else { return }
            if let kind = item["kind"]?.stringValue {
                itemKindsByLocalSessionID[localSessionID, default: [:]][itemID] = kind
            }
            let fallback = activitiesByLocalSessionID[localSessionID]?[itemID]
            if let activity = projector.activity(from: item, fallback: fallback) {
                activitiesByLocalSessionID[localSessionID, default: [:]][itemID] = activity
                emit(
                    method == "item/started"
                        ? .activityStarted(activity)
                        : .activityUpdated(activity),
                    for: localSessionID,
                    rawData: frame.data
                )
            }

        case "item/delta":
            guard let itemID = params["itemId"]?.stringValue else { return }
            let itemKind = itemKindsByLocalSessionID[localSessionID]?[itemID]
            if let delta = projector.reasoningDelta(from: params, itemKind: itemKind),
               !delta.text.isEmpty {
                emit(
                    .reasoningDelta(
                        reasoningText(delta, itemID: itemID, in: localSessionID)
                    ),
                    for: localSessionID,
                    rawData: frame.data
                )
            } else if let delta = projector.assistantDelta(from: params, itemKind: itemKind),
               !delta.isEmpty {
                emit(.assistantDelta(delta), for: localSessionID, rawData: frame.data)
            } else if let fallback = activitiesByLocalSessionID[localSessionID]?[itemID],
                      let activity = projector.updatedActivity(from: params, fallback: fallback) {
                activitiesByLocalSessionID[localSessionID, default: [:]][itemID] = activity
                emit(.activityUpdated(activity), for: localSessionID, rawData: frame.data)
            }

        case "item/completed":
            guard let item = params["item"],
                  let itemID = item["itemId"]?.stringValue else { return }
            if let text = projector.reasoningCompletion(from: item) {
                emit(.reasoningCompleted(text), for: localSessionID, rawData: frame.data)
            } else if let text = projector.assistantCompletion(from: item) {
                emit(.assistantMessageCompleted(text), for: localSessionID, rawData: frame.data)
            } else if let activity = projector.activity(
                from: item,
                fallback: activitiesByLocalSessionID[localSessionID]?[itemID]
            ) {
                activitiesByLocalSessionID[localSessionID, default: [:]][itemID] = activity
                emit(.activityCompleted(activity), for: localSessionID, rawData: frame.data)
            }
            itemKindsByLocalSessionID[localSessionID]?.removeValue(forKey: itemID)
            reasoningPartsByLocalSessionID[localSessionID]?.removeValue(forKey: itemID)

        case "session/tokenUsage":
            if let usage = projector.usage(fromTokenUsage: params) {
                emit(.usageUpdated(usage), for: localSessionID, rawData: frame.data)
            }

        case "session/contextUsage":
            if let usage = projector.usage(fromContextUsage: params) {
                emit(.usageUpdated(usage), for: localSessionID, rawData: frame.data)
            }

        case "approval/resolved":
            if let approvalID = params["approvalId"]?.stringValue,
               let context = permissions[approvalID],
               context.localSessionID == localSessionID {
                if var inFlight = inFlightApprovals[approvalID],
                   inFlight.localSessionID == localSessionID {
                    inFlight.serverResolved = true
                    inFlight.serverResolvedRawData = frame.data
                    inFlightApprovals[approvalID] = inFlight
                } else {
                    permissions.removeValue(forKey: approvalID)
                    emit(.permissionExpired(approvalID), for: localSessionID, rawData: frame.data)
                    emit(
                        .sessionStatusChanged(sessionStatusAfterSettling(localSessionID)),
                        for: localSessionID,
                        rawData: frame.data
                    )
                }
            }

        case "userInput/settled":
            if let userInputID = params["userInputId"]?.stringValue,
               let context = userInputs[userInputID],
               context.localSessionID == localSessionID {
                if var inFlight = inFlightUserInputs[userInputID],
                   inFlight.localSessionID == localSessionID {
                    inFlight.serverResolved = true
                    inFlight.serverResolvedRawData = frame.data
                    inFlightUserInputs[userInputID] = inFlight
                } else {
                    settleUserInput(context, expired: true, rawData: frame.data)
                }
            }

        case "turn/completed":
            activeTurnIDByLocalSessionID.removeValue(forKey: localSessionID)
            forgetTurnRequests(of: localSessionID)
            refreshSubscriptionUsage()
            itemKindsByLocalSessionID[localSessionID] = [:]
            reasoningPartsByLocalSessionID[localSessionID] = [:]
            activitiesByLocalSessionID[localSessionID] = [:]
            let terminal = params["terminal"]?.stringValue
            switch terminal {
            case "completed", "cancelled":
                emit(.turnCompleted, for: localSessionID, rawData: frame.data)
                emit(.sessionStatusChanged(.ready), for: localSessionID, rawData: frame.data)
            case "failed":
                emit(
                    .error(
                        message: params["error"]?["message"]?.stringValue
                            ?? params["reason"]?.stringValue
                            ?? "Muse turn failed",
                        recoverable: params["error"]?["retryable"]?.boolValue ?? true
                    ),
                    for: localSessionID,
                    rawData: frame.data
                )
                emit(.sessionStatusChanged(.failed), for: localSessionID, rawData: frame.data)
            default:
                emit(
                    .error(
                        message: params["reason"]?.stringValue
                            ?? "Muse turn ended with terminal state \(terminal ?? "unknown")",
                        recoverable: true
                    ),
                    for: localSessionID,
                    rawData: frame.data
                )
                emit(.sessionStatusChanged(.failed), for: localSessionID, rawData: frame.data)
            }

        default:
            break
        }
    }

    private func reasoningText(
        _ delta: MuseReasoningDelta,
        itemID: String,
        in localSessionID: UUID
    ) -> String {
        guard let part = delta.summaryPart else { return delta.text }
        let previous = reasoningPartsByLocalSessionID[localSessionID]?[itemID]
        reasoningPartsByLocalSessionID[localSessionID, default: [:]][itemID] = part
        guard let previous, previous != part else { return delta.text }
        return MuseReasoningDelta.partSeparator + delta.text
    }

    private func acceptApprovalRequest(
        params: JSONValue,
        rpcID: JSONValue,
        rawData: Data
    ) async {
        do {
            try await transport.send(MuseProtocol.acknowledgeServerRequest(id: rpcID))
        } catch {
            return
        }
        guard let providerSessionID = params["sessionId"]?.stringValue,
              let localSessionID = localSessionIDByProviderID[providerSessionID],
              let approvalID = params["approvalId"]?.stringValue,
              let sourceIndex = params["currentRequirementId"]?["sourceIndex"]?.integerValue,
              let request = projector.permissionRequest(from: params) else { return }
        let decisions = Dictionary(
            request.actions.map { ($0.id, $0.decision) }, uniquingKeysWith: { first, _ in first }
        )
        permissions[approvalID] = PermissionContext(
            localSessionID: localSessionID,
            approvalID: approvalID,
            sourceIndex: sourceIndex,
            decisionsByChoiceID: decisions,
            actions: request.actions
        )
        emit(.permissionRequested(request), for: localSessionID, rawData: rawData)
        emit(.sessionStatusChanged(.waitingForApproval), for: localSessionID)
    }

    private func acceptUserInputRequest(
        params: JSONValue,
        rpcID: JSONValue,
        rawData: Data
    ) async {
        let localSessionID = params["sessionId"]?.stringValue
            .flatMap { localSessionIDByProviderID[$0] }
        guard let localSessionID, let prompt = projector.userInputPrompt(from: params) else {
            try? await transport.send(MuseProtocol.cannotPresent(id: rpcID))
            if let localSessionID,
               let userInputID = params["userInputId"]?.stringValue,
               unpresentableUserInputs.updateValue(localSessionID, forKey: userInputID) == nil {
                emit(
                    .error(
                        message: L10n.string(
                            "Muse Code asked a question Yardlet cannot show. Stop the turn to continue."
                        ),
                        recoverable: true
                    ),
                    for: localSessionID,
                    rawData: rawData
                )
            }
            return
        }
        do {
            try await transport.send(MuseProtocol.acknowledgeServerRequest(id: rpcID))
        } catch {
            return
        }
        guard userInputs[prompt.userInputID] == nil else { return }
        userInputs[prompt.userInputID] = UserInputContext(
            localSessionID: localSessionID,
            prompt: prompt
        )
        emit(.permissionRequested(prompt.permissionRequest), for: localSessionID, rawData: rawData)
        emit(.sessionStatusChanged(.waitingForApproval), for: localSessionID)
    }

    private func forgetTurnRequests(of localSessionID: UUID) {
        permissions = permissions.filter { $0.value.localSessionID != localSessionID }
        inFlightApprovals = inFlightApprovals.filter { $0.value.localSessionID != localSessionID }
        userInputs = userInputs.filter { $0.value.localSessionID != localSessionID }
        inFlightUserInputs = inFlightUserInputs.filter { $0.value.localSessionID != localSessionID }
        unpresentableUserInputs = unpresentableUserInputs.filter { $0.value != localSessionID }
    }

    private func requireRegistered(_ session: HarnessSessionHandle) throws {
        guard handles[session.localSessionID] == session else {
            throw HarnessAdapterError.invalidProviderEvent(
                L10n.string("Muse session is not attached")
            )
        }
    }

    private static let approvalModes = [
        "promptUnmatched", "onRequest", "denyUnmatched", "allowAll"
    ]

    private static let reasoningEfforts = [
        "default", "none", "minimal", "low", "medium", "high", "xhigh", "ultra"
    ]

    private static let reasoningEffortTiers = [
        "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"
    ]

    private func adoptModelCatalog(_ result: JSONValue, for localSessionID: UUID) {
        var selections: [String: ModelSelection] = [:]
        var activeOptionValue: String?
        for row in result["models"]?.arrayValue ?? [] {
            guard let modelID = row["modelId"]?.stringValue,
                  let providerID = row["providerId"]?.stringValue else { continue }
            let selection = ModelSelection(
                providerID: providerID,
                profileID: row["profileId"]?.stringValue,
                modelID: modelID,
                displayLabel: row["displayLabel"]?.stringValue ?? modelID,
                description: row["description"]?.stringValue,
                reasoningEfforts: row["variants"]?.arrayValue?
                    .compactMap(\.stringValue)
                    .filter(Self.reasoningEffortTiers.contains)
            )
            selections[selection.optionValue] = selection
            if row["isActive"]?.boolValue == true {
                activeOptionValue = selection.optionValue
            }
        }
        modelSelectionsByLocalSessionID[localSessionID] = selections
        if let activeOptionValue {
            selectedModelByLocalSessionID[localSessionID] = activeOptionValue
        }
    }

    private static func ordered(_ selections: [String: ModelSelection]) -> [ModelSelection] {
        selections.values.sorted {
            $0.displayLabel.localizedCaseInsensitiveCompare($1.displayLabel) == .orderedAscending
        }
    }

    private func currentModel(for localSessionID: UUID) -> ModelSelection? {
        let selections = modelSelectionsByLocalSessionID[localSessionID] ?? [:]
        if let selected = selectedModelByLocalSessionID[localSessionID],
           let selection = selections[selected] {
            return selection
        }
        return Self.ordered(selections).first
    }

    private func offeredReasoningEfforts(for localSessionID: UUID) -> [String] {
        guard let tiers = currentModel(for: localSessionID)?.reasoningEfforts else {
            return Self.reasoningEfforts
        }
        return ["default"] + tiers
    }

    private func effectiveReasoningEffort(for localSessionID: UUID) -> String? {
        guard let effort = reasoningEffortByLocalSessionID[localSessionID],
              offeredReasoningEfforts(for: localSessionID).contains(effort) else { return nil }
        return effort
    }

    private func capabilityState(
        for localSessionID: UUID,
        catalogError: String?
    ) -> ProviderCapabilityState {
        let modelSelections = modelSelectionsByLocalSessionID[localSessionID] ?? [:]
        var selectors: [ProviderCapabilitySelector] = []
        if let current = currentModel(for: localSessionID) {
            let labelCounts = Dictionary(
                grouping: modelSelections.values,
                by: \.displayLabel
            ).mapValues(\.count)
            let choices = Self.ordered(modelSelections).map {
                ProviderCapabilityChoice(
                    value: $0.optionValue,
                    name: labelCounts[$0.displayLabel, default: 0] > 1
                        ? "\($0.displayLabel) · \($0.providerID)"
                        : $0.displayLabel,
                    description: $0.description
                )
            }
            selectors.append(ProviderCapabilitySelector(
                id: "model",
                name: L10n.string("Model"),
                description: L10n.string("Choose a model from Muse Code's live catalog."),
                category: "model",
                currentValue: current.optionValue,
                choices: choices
            ))
        }
        selectors.append(ProviderCapabilitySelector(
            id: "approvalMode",
            name: L10n.string("Approval policy"),
            description: L10n.string("Choose Muse Code's preconfigured approval policy."),
            category: "mode",
            currentValue: approvalModeByLocalSessionID[localSessionID] ?? "onRequest",
            choices: [
                ProviderCapabilityChoice(
                    value: "onRequest", name: L10n.string("On request"), description: nil
                ),
                ProviderCapabilityChoice(
                    value: "promptUnmatched", name: L10n.string("Prompt unmatched"), description: nil
                ),
                ProviderCapabilityChoice(
                    value: "denyUnmatched", name: L10n.string("Deny unmatched"), description: nil
                ),
                ProviderCapabilityChoice(
                    value: "allowAll", name: L10n.string("Allow all"), description: nil
                )
            ]
        ))
        selectors.append(ProviderCapabilitySelector(
            id: "reasoningEffort",
            name: L10n.string("Reasoning effort"),
            description: L10n.string("Applied to each subsequent Muse turn."),
            category: "thought_level",
            currentValue: effectiveReasoningEffort(for: localSessionID) ?? "default",
            choices: offeredReasoningEfforts(for: localSessionID).map {
                ProviderCapabilityChoice(
                    value: $0,
                    name: $0 == "default" ? L10n.string("Default") : $0.capitalized,
                    description: nil
                )
            }
        ))
        return ProviderCapabilityState(
            selectors: selectors,
            actions: [ProviderCapabilityAction(
                id: ProviderCapabilityActionID.compact,
                title: L10n.string("Compact conversation"),
                description: L10n.string("Ask Muse Code to compact this session's context."),
                systemImage: "arrow.down.right.and.arrow.up.left"
            )],
            notes: [
                L10n.string("These controls come from the installed MSP v1 runtime."),
                L10n.string("Yardlet does not offer Muse Code's allow-all approval mode.")
            ],
            errors: catalogError.map { [$0] } ?? []
        )
    }

    private func requireAccepted(_ result: JSONValue, operation: String) throws {
        guard result["status"]?.stringValue == "accepted" else {
            throw HarnessAdapterError.invalidProviderEvent(
                "MSP \(operation) did not accept the command"
            )
        }
    }

    private func stopTransportIfUnused() async {
        guard handles.isEmpty, sessionsStarting == 0, !transportStopped else { return }
        messageTask?.cancel()
        messageTask = nil
        subscriptionUsageRead?.cancel()
        subscriptionUsageRead = nil
        initialized = false
        transportStopped = true
        await transport.stop()
    }

    private func refreshSubscriptionUsage() {
        guard initialized, !subscriptionUsageUnavailable, subscriptionUsageRead == nil else { return }
        subscriptionUsageRead = Task { [weak self] in
            await self?.readSubscriptionUsage()
        }
    }

    private func readSubscriptionUsage() async {
        defer { if !Task.isCancelled { subscriptionUsageRead = nil } }
        let id = takeRequestID()
        do {
            let result = try await transport.request(MuseProtocol.readUsage(id: id), id: id)
            if let usage = MuseSubscriptionUsage(result["usage"]) {
                await subscriptionUsageStore.record(usage, for: kind)
            }
        } catch {
            guard !Task.isCancelled else { return }
            subscriptionUsageUnavailable = true
        }
    }

    private func takeRequestID() -> Int64 {
        defer { nextRequestID += 1 }
        return nextRequestID
    }

    private func takeCommandID() -> String {
        commandIDMint.next()
    }

    private func emit(
        _ payload: HarnessEventPayload,
        for localSessionID: UUID,
        rawData: Data? = nil
    ) {
        eventChannel.emit(payload, for: localSessionID, rawProviderEvent: rawData)
    }

    private nonisolated func readVersion() async throws -> String {
        try await HarnessRuntimeVersionProbe.outputInBackground(executableURL: executableURL, inheritsAppEnvironment: true)
    }
}
