import Foundation

actor StructuredHeadlessAdapter: HarnessAdapter, ProviderCapabilityProviding, HarnessBotSessionConfiguring {
    nonisolated let kind: HarnessKind

    private let executableURL: URL
    private let flavor: StructuredHeadlessFlavor
    private let projector: StructuredHeadlessEventProjector
    private let cursorChatTimeout: Duration

    private var handles: [UUID: HarnessSessionHandle] = [:]
    private var processes: [UUID: Process] = [:]
    private var readerTasks: [UUID: Task<Void, Never>] = [:]
    private var stderrReaderTasks: [UUID: Task<Void, Never>] = [:]
    private var eventChannel = HarnessEventChannel()
    private var hasAssistantText: Set<UUID> = []
    private var terminalSessionIDs: Set<UUID> = []
    private var stderrBySessionID: [UUID: Data] = [:]
    private var lastWordsBySessionID: [UUID: LastWords] = [:]
    private var interruptedSessionIDs: Set<UUID> = []
    private var activitiesBySessionID: [UUID: [String: HarnessActivity]] = [:]
    private var optionsByLocalSessionID: [UUID: StructuredHeadlessSessionOptions] = [:]
    private var modelChoicesByLocalSessionID: [UUID: [ProviderCapabilityChoice]] = [:]
    private var promptsBySessionID: [UUID: String] = [:]
    private var trustRequestsBySessionID: [UUID: String] = [:]
    private var streamedSessionIDs: Set<UUID> = []
    private var trustedRunSessionIDs: Set<UUID> = []
    private var botFenceByLocalSessionID: [UUID: HarnessBotProcessFence] = [:]
    private let botFencing: any BotProcessFencing

    init(
        kind: HarnessKind,
        executableURL: URL,
        cursorChatTimeout: Duration = .seconds(30),
        botFencing: any BotProcessFencing = BotProcessFences.current
    ) {
        guard let flavor = StructuredHeadlessFlavor(harness: kind) else {
            preconditionFailure("Unsupported structured headless harness: \(kind.rawValue)")
        }
        self.kind = kind
        self.executableURL = executableURL.standardizedFileURL
        self.flavor = flavor
        self.projector = StructuredHeadlessEventProjector(flavor: flavor)
        self.cursorChatTimeout = cursorChatTimeout
        self.botFencing = botFencing
    }

    func setBotSessionPolicy(_ policy: HarnessBotSessionPolicy, for localSessionID: UUID) -> Bool {
        guard handles[localSessionID] == nil else { return false }
        botFenceByLocalSessionID.removeValue(forKey: localSessionID)?.stop()
        guard policy.restricts else { return true }
        guard let fence = HarnessBotProcessFence(kind: kind, policy: policy, fencing: botFencing), fence.isAvailable
        else { return false }
        botFenceByLocalSessionID[localSessionID] = fence
        return true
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
                acceptsImages: false,
                hasSubagents: false
            ),
            fingerprint: fingerprint
        )
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws
        -> HarnessSessionHandle {
        let providerSessionID = try await createCursorChat(in: request.workspaceURL, localSessionID: request.localSessionID)
        let handle = HarnessSessionHandle(
            harness: kind,
            localSessionID: request.localSessionID,
            providerSessionID: providerSessionID,
            workspaceURL: request.workspaceURL.standardizedFileURL
        )
        handles[handle.localSessionID] = handle
        optionsByLocalSessionID[handle.localSessionID] = .init()
        emit(.sessionStarted(handle), for: handle.localSessionID)
        emit(.sessionStatusChanged(.ready), for: handle.localSessionID)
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
            harness: kind,
            localSessionID: localSessionID,
            providerSessionID: providerSessionID,
            workspaceURL: workspaceURL.standardizedFileURL
        )
        handles[localSessionID] = handle
        optionsByLocalSessionID[localSessionID] = .init()
        emit(.sessionStarted(handle), for: localSessionID)
        emit(.sessionStatusChanged(.ready), for: localSessionID)
        return handle
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        if let request = trustRequestsBySessionID.removeValue(forKey: session.localSessionID) {
            emit(.permissionExpired(request), for: session.localSessionID)
        }
        try await startTurn(prompt, in: session, trustsWorkspace: false)
    }

    private func startTurn(_ prompt: String, in session: HarnessSessionHandle, trustsWorkspace: Bool) async throws {
        await LoginShellPath.ready()
        guard handles[session.localSessionID] != nil else {
            throw HarnessAdapterError.invalidProviderEvent(
                L10n.string("Headless session is not attached")
            )
        }
        if let finishing = processes[session.localSessionID], terminalSessionIDs.contains(session.localSessionID) {
            for _ in 0..<250 where processes[session.localSessionID] === finishing {
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        guard processes[session.localSessionID] == nil else {
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("A headless prompt is already running")
            )
        }

        hasAssistantText.remove(session.localSessionID)
        terminalSessionIDs.remove(session.localSessionID)
        stderrBySessionID.removeValue(forKey: session.localSessionID)
        lastWordsBySessionID.removeValue(forKey: session.localSessionID)
        completeOwnedActivities(for: session.localSessionID)
        promptsBySessionID[session.localSessionID] = prompt
        streamedSessionIDs.remove(session.localSessionID)
        if trustsWorkspace {
            trustedRunSessionIDs.insert(session.localSessionID)
        } else {
            trustedRunSessionIDs.remove(session.localSessionID)
        }

        let process = Process()
        let stdoutPipe = Pipe.childOutput()
        let stderrPipe = Pipe.childOutput()
        let providerSessionID = handles[session.localSessionID]?.providerSessionID
            ?? session.providerSessionID
        var effectiveOptions = optionsByLocalSessionID[session.localSessionID] ?? .init()
        var effectiveTrust = trustsWorkspace
        if let fence = botFenceByLocalSessionID[session.localSessionID], fence.policy.withoutTools {
            effectiveOptions.mode = "ask"
            effectiveOptions.sandbox = "enabled"
            effectiveTrust = false
        }
        let rawArguments = flavor.arguments(
            prompt: prompt,
            providerSessionID: providerSessionID,
            options: effectiveOptions,
            trustsWorkspace: effectiveTrust
        )
        let rawEnvironment = RuntimeProcessEnvironment.values(
            executableURL: executableURL,
            overrides: [
                "NO_COLOR": "1",
                "PAGER": "cat",
                "GIT_PAGER": "cat"
            ]
        )
        if let fence = botFenceByLocalSessionID[session.localSessionID] {
            let wrapped = try fence.wrap(BotProcessLaunch(
                executable: executableURL.nativePath,
                arguments: rawArguments,
                environment: rawEnvironment,
                workspace: session.workspaceURL.standardizedFileURL.nativePath
            ), includePlanArguments: false)
            process.executableURL = URL(filePath: wrapped.executable)
            process.arguments = wrapped.arguments
            process.environment = wrapped.environment
        } else {
            process.executableURL = executableURL
            process.arguments = rawArguments
            process.environment = rawEnvironment
        }
        process.currentDirectoryURL = session.workspaceURL
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let exit = try ProcessExit(running: process, asAgent: true)
        let chunks = stdoutPipe.fileHandleForReading.chunks(until: exit)
        let stderrChunks = stderrPipe.fileHandleForReading.chunks(until: exit)
        processes[session.localSessionID] = process
        emit(.sessionStatusChanged(.running), for: session.localSessionID)
        readerTasks[session.localSessionID] = Task { [weak self] in
            var buffer = Data()
            for await chunk in chunks {
                buffer.append(chunk)
                while let newline = buffer.firstIndex(of: 0x0A) {
                    let line = Data(buffer[..<newline])
                    buffer.removeSubrange(...newline)
                    if !line.isEmpty { await self?.accept(line, for: session.localSessionID) }
                }
            }
            if !buffer.isEmpty { await self?.accept(buffer, for: session.localSessionID) }
        }
        stderrReaderTasks[session.localSessionID] = Task { [weak self] in
            for await chunk in stderrChunks {
                await self?.appendStderr(chunk, for: session.localSessionID)
            }
        }
        exit.whenEnded { [weak self] in
            Task { await self?.processDidTerminate(process, status: exit.status, for: session.localSessionID) }
        }
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {
        if let request = trustRequestsBySessionID.removeValue(forKey: session.localSessionID) {
            emit(.permissionExpired(request), for: session.localSessionID)
            emit(.sessionStatusChanged(.ready), for: session.localSessionID)
            return
        }
        guard let process = processes[session.localSessionID], process.isRunning else { return }
        interruptedSessionIDs.insert(session.localSessionID)
        NativeProcessTree.interrupt(process: process)
    }

    func respond(
        to permissionRequestID: String,
        decision: PermissionDecision,
        in session: HarnessSessionHandle
    ) async throws {
        if trustRequestsBySessionID[session.localSessionID] == permissionRequestID {
            trustRequestsBySessionID.removeValue(forKey: session.localSessionID)
            guard decision == .allow, let prompt = promptsBySessionID[session.localSessionID] else {
                emit(.sessionStatusChanged(.ready), for: session.localSessionID)
                return
            }
            try await startTurn(prompt, in: session, trustsWorkspace: true)
            return
        }
        throw HarnessAdapterError.capabilityUnavailable(
            L10n.string("This headless runtime does not expose structured permission responses")
        )
    }

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        eventChannel.subscribe(to: session.localSessionID)
    }

    func providerCapabilities(
        for session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        try requireRegistered(session)
        let localSessionID = session.localSessionID
        var errors: [String] = []
        do {
            let choices = try await catalogChoices(
                arguments: ["--list-models"],
                workspaceURL: session.workspaceURL
            )
            if handles[localSessionID] == session {
                modelChoicesByLocalSessionID[localSessionID] = choices
            }
        } catch {
            if handles[localSessionID] == session {
                modelChoicesByLocalSessionID.removeValue(forKey: localSessionID)
            }
            errors.append(L10n.format("Model catalog unavailable: %@", error.localizedDescription))
        }
        return capabilityState(for: localSessionID, errors: errors)
    }

    func setProviderOption(
        id: String,
        value: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        try requireRegistered(session)
        var options = optionsByLocalSessionID[session.localSessionID] ?? .init()
        switch (flavor, id) {
        case (.cursor, StructuredHeadlessOptionID.model):
            if value == "default" {
                options.model = nil
                break
            }
            if modelChoicesByLocalSessionID[session.localSessionID]?.isEmpty != false {
                _ = try await providerCapabilities(for: session)
            }
            guard modelChoicesByLocalSessionID[session.localSessionID]?.contains(where: {
                $0.value == value
            }) == true else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("That model is not available from the current runtime")
                )
            }
            options.model = value

        case (.cursor, StructuredHeadlessOptionID.executionMode):
            guard ["default", "plan", "ask"].contains(value) else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("That Cursor execution mode is not available")
                )
            }
            options.mode = value == "default" ? nil : value

        case (.cursor, StructuredHeadlessOptionID.reviewPolicy):
            guard ["default", "auto-review"].contains(value) else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("That Cursor review policy is not available")
                )
            }
            options.reviewPolicy = value == "default" ? nil : value

        case (.cursor, StructuredHeadlessOptionID.sandbox):
            guard ["default", "enabled"].contains(value) else {
                throw HarnessAdapterError.capabilityUnavailable(
                    L10n.string("That Cursor sandbox mode is not available")
                )
            }
            options.sandbox = value == "default" ? nil : value

        default:
            throw HarnessAdapterError.capabilityUnavailable(
                L10n.string("This headless runtime does not expose that setting")
            )
        }
        optionsByLocalSessionID[session.localSessionID] = options
        var state = capabilityState(for: session.localSessionID, errors: [])
        state.actionMessage = L10n.string("The setting will apply to the next prompt")
        return state
    }

    func performProviderAction(
        id: String,
        in session: HarnessSessionHandle
    ) async throws -> ProviderCapabilityState {
        try requireRegistered(session)
        throw HarnessAdapterError.capabilityUnavailable(
            L10n.string("This headless runtime does not expose session actions")
        )
    }

    func close(_ session: HarnessSessionHandle) async {
        if let process = processes.removeValue(forKey: session.localSessionID), process.isRunning {
            NativeProcessTree.terminate(process: process)
        }
        readerTasks.removeValue(forKey: session.localSessionID)?.cancel()
        stderrReaderTasks.removeValue(forKey: session.localSessionID)?.cancel()
        handles.removeValue(forKey: session.localSessionID)
        hasAssistantText.remove(session.localSessionID)
        terminalSessionIDs.remove(session.localSessionID)
        stderrBySessionID.removeValue(forKey: session.localSessionID)
        lastWordsBySessionID.removeValue(forKey: session.localSessionID)
        interruptedSessionIDs.remove(session.localSessionID)
        botFenceByLocalSessionID.removeValue(forKey: session.localSessionID)?.stop()
        activitiesBySessionID.removeValue(forKey: session.localSessionID)
        optionsByLocalSessionID.removeValue(forKey: session.localSessionID)
        modelChoicesByLocalSessionID.removeValue(forKey: session.localSessionID)
        promptsBySessionID.removeValue(forKey: session.localSessionID)
        trustRequestsBySessionID.removeValue(forKey: session.localSessionID)
        streamedSessionIDs.remove(session.localSessionID)
        trustedRunSessionIDs.remove(session.localSessionID)
        eventChannel.close(session.localSessionID)
    }

    private func accept(_ data: Data, for localSessionID: UUID) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data) else { return }
        streamedSessionIDs.insert(localSessionID)
        let projection = projector.project(
            value,
            hasAssistantText: hasAssistantText.contains(localSessionID)
        )
        if let providerSessionID = projection.providerSessionID,
           let oldHandle = handles[localSessionID],
           providerSessionID != oldHandle.providerSessionID {
            let newHandle = HarnessSessionHandle(
                harness: oldHandle.harness,
                localSessionID: oldHandle.localSessionID,
                providerSessionID: providerSessionID,
                workspaceURL: oldHandle.workspaceURL
            )
            handles[localSessionID] = newHandle
            emit(.sessionStarted(newHandle), for: localSessionID, rawData: data)
        }
        let stoppedByRequest = projection.isTerminal && interruptedSessionIDs.contains(localSessionID)
        for payload in projection.payloads {
            if stoppedByRequest {
                if case .error = payload { continue }
                if case .turnCompleted = payload { continue }
            }
            if case .assistantDelta = payload { hasAssistantText.insert(localSessionID) }
            remember(payload, for: localSessionID)
            emit(payload, for: localSessionID, rawData: data)
        }
        if stoppedByRequest {
            completeOwnedActivities(for: localSessionID, rawData: data)
            terminalSessionIDs.insert(localSessionID)
            return
        }
        if projection.isTerminal {
            completeOwnedActivities(for: localSessionID, rawData: data)
            terminalSessionIDs.insert(localSessionID)
            let failed = projection.payloads.contains {
                if case .error = $0 { return true }
                return false
            }
            emit(.sessionStatusChanged(failed ? .failed : .ready), for: localSessionID, rawData: data)
        }
    }

    private func processDidTerminate(_ process: Process, status: Int32, for localSessionID: UUID) async {
        let ended = ContinuousClock.now
        await readerTasks[localSessionID]?.value
        await stderrReaderTasks[localSessionID]?.value
        guard handles[localSessionID] != nil else {
            interruptedSessionIDs.remove(localSessionID)
            terminalSessionIDs.remove(localSessionID)
            stderrBySessionID.removeValue(forKey: localSessionID)
            activitiesBySessionID.removeValue(forKey: localSessionID)
            return
        }
        guard processes[localSessionID] === process else { return }
        processes.removeValue(forKey: localSessionID)
        readerTasks.removeValue(forKey: localSessionID)
        stderrReaderTasks.removeValue(forKey: localSessionID)
        completeOwnedActivities(for: localSessionID)
        if interruptedSessionIDs.remove(localSessionID) != nil {
            stderrBySessionID.removeValue(forKey: localSessionID)
            emit(.sessionStatusChanged(.ready), for: localSessionID)
            return
        }
        let detail = PrintedErrors.text(stderrBySessionID.removeValue(forKey: localSessionID) ?? Data())
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let reachedResult = terminalSessionIDs.remove(localSessionID) != nil
        let recent = lastWordsBySessionID.removeValue(forKey: localSessionID)?.text(before: ended) ?? ""
        guard let words = Self.failure(status: status, printed: recent, reachedResult: reachedResult) else { return }
        if status != 0, !streamedSessionIDs.contains(localSessionID), !trustedRunSessionIDs.contains(localSessionID),
           Self.asksForWorkspaceTrust(detail), let folder = handles[localSessionID]?.workspaceURL {
            let request = "cursor-workspace-trust-\(UUID().uuidString.lowercased())"
            trustRequestsBySessionID[localSessionID] = request
            emit(.permissionRequested(Self.workspaceTrustRequest(id: request, folder: folder)), for: localSessionID)
            emit(.sessionStatusChanged(.waitingForApproval), for: localSessionID)
            return
        }
        emit(.error(message: words, recoverable: true), for: localSessionID)
        emit(.sessionStatusChanged(.failed), for: localSessionID)
    }

    nonisolated static func failure(status: Int32, printed: String, reachedResult: Bool) -> String? {
        guard !reachedResult else { return nil }
        guard status == 0 else { return HarnessAdapterError.processExited(code: status, message: printed).localizedDescription }
        return (PrintedReason.isNamed(in: printed) ? PrintedReason.words(in: printed) : nil)
            ?? L10n.string("Harness process exited without a terminal result")
    }

    nonisolated static func asksForWorkspaceTrust(_ stderr: String) -> Bool {
        stderr.contains("Workspace Trust Required")
    }

    nonisolated static func workspaceTrustRequest(id: String, folder: URL) -> PermissionRequest {
        PermissionRequest(
            id: id,
            title: L10n.string("Trust this folder in Cursor?"),
            detail: L10n.format(
                "Cursor Agent can run code and access files in %@. It runs there only once you trust the folder's contents, and remembers your answer for the folder.",
                folder.programPath),
            command: nil,
            actions: [
                PermissionRequestAction(id: "trust", text: LocalizedText("Trust this folder"), decision: .allow, kind: "allow_always"),
                PermissionRequestAction(id: "quit", text: LocalizedText("Don't trust"), decision: .deny, kind: "reject_once")
            ],
            requiresInAppAnswer: true
        )
    }

    private func remember(_ payload: HarnessEventPayload, for localSessionID: UUID) {
        switch payload {
        case let .activityStarted(activity), let .activityUpdated(activity):
            activitiesBySessionID[localSessionID, default: [:]][activity.id] = activity
        case let .activityCompleted(activity):
            activitiesBySessionID[localSessionID]?.removeValue(forKey: activity.id)
        default:
            break
        }
    }

    private func completeOwnedActivities(for localSessionID: UUID, rawData: Data? = nil) {
        let remaining = activitiesBySessionID.removeValue(forKey: localSessionID) ?? [:]
        for var activity in remaining.values.sorted(by: { $0.id < $1.id }) {
            activity.outcome = .stopped
            emit(.activityCompleted(activity), for: localSessionID, rawData: rawData)
        }
    }

    private func appendStderr(_ data: Data, for localSessionID: UUID) {
        var buffer = stderrBySessionID[localSessionID] ?? Data()
        buffer.append(data)
        if buffer.count > 16 * 1024 { buffer.removeFirst(buffer.count - 16 * 1024) }
        stderrBySessionID[localSessionID] = buffer
        lastWordsBySessionID[localSessionID, default: LastWords()].add(data, at: .now)
    }

    private enum CursorChatCreation: Sendable {
        case exited(status: Int32, output: Data)
        case timedOut
    }

    private func createCursorChat(in workspaceURL: URL, localSessionID: UUID? = nil) async throws -> String {
        await LoginShellPath.ready()
        let process = Process()
        let pipe = Pipe.childOutput()
        let rawEnvironment = RuntimeProcessEnvironment.values(
            executableURL: executableURL,
            overrides: [
                "NO_COLOR": "1",
                "PAGER": "cat",
                "GIT_PAGER": "cat"
            ]
        )
        if let localSessionID, let fence = botFenceByLocalSessionID[localSessionID] {
            let wrapped = try fence.wrap(BotProcessLaunch(
                executable: executableURL.nativePath,
                arguments: ["create-chat"],
                environment: rawEnvironment,
                workspace: workspaceURL.standardizedFileURL.nativePath
            ), includePlanArguments: false)
            process.executableURL = URL(filePath: wrapped.executable)
            process.arguments = wrapped.arguments
            process.environment = wrapped.environment
        } else {
            process.executableURL = executableURL
            process.arguments = ["create-chat"]
            process.environment = rawEnvironment
        }
        process.currentDirectoryURL = workspaceURL.standardizedFileURL
        process.standardOutput = pipe
        process.standardError = pipe

        let exit = try ProcessExit(running: process, asAgent: true)
        let chunks = pipe.fileHandleForReading.chunks(until: exit)

        let timeout = cursorChatTimeout
        let creation = await withTaskGroup(of: CursorChatCreation?.self) { group in
            group.addTask {
                var output = Data()
                for await chunk in chunks { output.append(chunk) }
                guard await exit.wait(timeout: timeout) else { return nil }
                return CursorChatCreation.exited(status: exit.status, output: output)
            }
            group.addTask {
                do { try await Task.sleep(for: timeout) } catch { return nil }
                return .timedOut
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first ?? .timedOut
        }

        switch creation {
        case .timedOut:
            if !exit.hasEnded { NativeProcessTree.terminate(process: process) }
            throw HarnessAdapterError.invalidProviderEvent(
                L10n.string("Cursor did not create a chat in time")
            )
        case let .exited(status, output):
            let text = PrintedErrors.text(output)
            guard status == 0 else {
                throw HarnessAdapterError.processExited(
                    code: status,
                    message: text.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            guard let chatID = text.split(whereSeparator: \.isWhitespace)
                .map(String.init)
                .first(where: { UUID(uuidString: $0) != nil }) else {
                throw HarnessAdapterError.invalidProviderEvent(
                    L10n.string("Cursor did not return a chat identifier")
                )
            }
            return chatID
        }
    }

    private func requireRegistered(_ session: HarnessSessionHandle) throws {
        guard handles[session.localSessionID] == session else {
            throw HarnessAdapterError.invalidProviderEvent(
                L10n.string("Headless session is not attached")
            )
        }
    }

    private func capabilityState(
        for localSessionID: UUID,
        errors: [String]
    ) -> ProviderCapabilityState {
        let options = optionsByLocalSessionID[localSessionID] ?? .init()
        var selectors: [ProviderCapabilitySelector] = []
        if let models = modelChoicesByLocalSessionID[localSessionID], !models.isEmpty {
            let choices = [choice("default", L10n.string("Default"))] + models
            let current = options.model ?? "default"
            selectors.append(ProviderCapabilitySelector(
                id: StructuredHeadlessOptionID.model,
                name: L10n.string("Model"),
                description: L10n.string("Choose a model reported by the installed runtime."),
                category: "model",
                currentValue: choices.contains(where: { $0.value == current })
                    ? current : "default",
                choices: choices
            ))
        }
        switch flavor {
        case .cursor:
            selectors.append(contentsOf: [
                ProviderCapabilitySelector(
                    id: StructuredHeadlessOptionID.executionMode,
                    name: L10n.string("Execution mode"),
                    description: L10n.string("Applied to each subsequent Cursor invocation."),
                    category: "mode",
                    currentValue: options.mode ?? "default",
                    choices: [
                        choice("default", L10n.string("Default")),
                        choice("plan", L10n.string("Plan")),
                        choice("ask", L10n.string("Ask"))
                    ]
                ),
                ProviderCapabilitySelector(
                    id: StructuredHeadlessOptionID.reviewPolicy,
                    name: L10n.string("Review policy"),
                    description: L10n.string("Smart Auto reviews tool calls before they run."),
                    category: "mode",
                    currentValue: options.reviewPolicy ?? "default",
                    choices: [
                        choice("default", L10n.string("Default")),
                        choice("auto-review", L10n.string("Smart Auto"))
                    ]
                ),
                sandboxSelector(currentValue: options.sandbox)
            ])
        }
        return ProviderCapabilityState(
            selectors: selectors,
            notes: [
                L10n.string("Headless settings are passed as official CLI flags on the next prompt."),
                L10n.string("Yardlet never offers force or dangerously-skip-permissions modes.")
            ],
            errors: errors
        )
    }

    private func sandboxSelector(currentValue: String?) -> ProviderCapabilitySelector {
        ProviderCapabilitySelector(
            id: StructuredHeadlessOptionID.sandbox,
            name: L10n.string("Sandbox mode"),
            description: L10n.string("Use the runtime default or explicitly enable its sandbox."),
            category: "mode",
            currentValue: currentValue ?? "default",
            choices: [
                choice("default", L10n.string("Default")),
                choice("enabled", L10n.string("Enabled"))
            ]
        )
    }

    private func choice(_ value: String, _ name: String) -> ProviderCapabilityChoice {
        ProviderCapabilityChoice(value: value, name: name, description: nil)
    }

    private func catalogChoices(
        arguments: [String],
        workspaceURL: URL
    ) async throws -> [ProviderCapabilityChoice] {
        await LoginShellPath.ready()
        let output = try await Self.runCatalogCommand(
            executableURL,
            arguments,
            workspaceURL: workspaceURL
        ).get()
        return Self.catalogChoices(in: output.stdout)
    }

    struct CatalogOutput: Sendable {
        let stdout: String
        let stderr: String
    }

    nonisolated static func runCatalogCommand(
        _ executableURL: URL, _ arguments: [String], workspaceURL: URL, environment: [String: String] = [:]
    ) async -> Result<CatalogOutput, any Error> {
        await Task.detached {
            Result { try runCatalogCommandSync(executableURL, arguments, workspaceURL: workspaceURL, environment: environment) }
        }.value
    }

    nonisolated static func runCatalogCommandSync(
        _ executableURL: URL, _ arguments: [String], workspaceURL: URL, environment: [String: String] = [:],
        limit: Duration = .seconds(60)
    ) throws -> CatalogOutput {
        let process = Process()
        let outputPipe = Pipe.childOutput()
        let errorPipe = Pipe.childOutput()
        process.executableURL = executableURL
        process.currentDirectoryURL = workspaceURL.standardizedFileURL
        process.arguments = arguments
        process.standardOutput = outputPipe
        process.standardError = errorPipe
        process.standardInput = FileHandle.childNullDevice()
        process.environment = RuntimeProcessEnvironment.values(executableURL: executableURL, overrides: environment)
        let exit = try ProcessExit(running: process, asAgent: true)
        let standardOutput = PipeOutput(reading: outputPipe.fileHandleForReading, until: exit)
        let standardError = PipeOutput(reading: errorPipe.fileHandleForReading, until: exit)
        guard exit.waitBlockingThread(timeout: limit) else {
            NativeProcessTree.terminate(process: process)
            throw HarnessAdapterError.processExited(code: -1, message: L10n.string("Timed out"))
        }
        let output = String(decoding: standardOutput.wholeBlockingThread(), as: UTF8.self)
        let error = PrintedErrors.text(standardError.wholeBlockingThread()).trimmingCharacters(in: .whitespacesAndNewlines)
        guard exit.status == 0 else {
            throw HarnessAdapterError.processExited(
                code: exit.status,
                message: error.isEmpty ? output : error
            )
        }
        return CatalogOutput(stdout: output, stderr: error)
    }

    nonisolated static func catalogChoices(in output: String) -> [ProviderCapabilityChoice] {
        var seen: Set<String> = []
        return output.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let line = String(rawLine)
                .replacingOccurrences(
                    of: "\u{001B}\\[[0-9;]*[A-Za-z]",
                    with: "",
                    options: .regularExpression
                )
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return nil }
            let columns = line.split(whereSeparator: { $0 == "\t" }).map(String.init)
            let words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let value = columns.count > 1 ? columns.first : words.first,
                  value != "Fetching", value != "Available", value.lowercased() != "model",
                  seen.insert(value).inserted else { return nil }
            let name: String
            if columns.count > 1 {
                name = columns.dropFirst().joined(separator: " ")
            } else {
                name = words.dropFirst().joined(separator: " ")
            }
            return ProviderCapabilityChoice(
                value: value,
                name: name.isEmpty ? value : name,
                description: nil
            )
        }
    }

    private nonisolated func readVersion() async throws -> String {
        try await HarnessRuntimeVersionProbe.outputInBackground(executableURL: executableURL, inheritsAppEnvironment: true)
    }

    private func emit(
        _ payload: HarnessEventPayload,
        for localSessionID: UUID,
        rawData: Data? = nil
    ) {
        eventChannel.emit(payload, for: localSessionID, rawProviderEvent: rawData)
    }
}
