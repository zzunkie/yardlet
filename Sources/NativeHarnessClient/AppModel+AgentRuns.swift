import Foundation
import YardletAgentTools

extension AppModel {
    func runAgent(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        let prompt = (arguments["prompt"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return .error("Not started: prompt is required.") }
        guard prompt.count <= SessionToolCatalog.maximumMessageLength, !prompt.hasPrefix("/") else {
            return .error("Not started: the prompt must be words, not a slash command, and at most "
                + "\(SessionToolCatalog.maximumMessageLength) characters.")
        }
        guard arguments["harness"]?.stringValue?.isEmpty == false else {
            return .error("Not started: harness is required.")
        }
        let harness: HarnessKind
        switch sessionToolHarness(arguments["harness"], default: caller.harness) {
        case let .success(value): harness = value
        case let .failure(error): return error.result("Not started")
        }
        let stops = sessionTools.stops(of: caller.hostTaskID)
        guard mayStartAgentRun(for: caller, stops: stops) else {
            return .failure("Not started: the task that asked for it was stopped or is gone.", .refused, retry: .no)
        }
        guard case let .bool(clean) = arguments["clean"] ?? .bool(false) else {
            return .failure("Not started: clean must be a boolean.", .invalidArguments, retry: .withChanges)
        }
        if clean, harness != .claudeCode {
            let reason = switch harness {
            case .codex: "The App Server can still load the account's AGENTS.md."
            case .antigravityCLI: "ACP can still load personal skills with default customizations disabled."
            default: "Yardlet has no verified way to exclude personal instructions, memory and skills with this sign-in."
            }
            return .failure("Not started: \(harness.displayName) does not support clean runs. \(reason)", .refused, retry: .no)
        }
        if let refusal = await sessionToolSpawnRefusal(.agent, caller: caller) {
            return .failure("Not started: \(refusal)", .refused, retry: .no)
        }
        var options: [String: String]
        switch Self.providerOptions(for: harness, model: arguments["model"]?.stringValue,
                                    effort: arguments["effort"]?.stringValue) {
        case let .success(value): options = sessionToolInheritedOptions(harness: harness, caller: caller, chosen: value)
        case let .failure(error): return error.result("Not started")
        }
        if let mode = arguments["permissionMode"]?.stringValue?.trimmingCharacters(in: .whitespaces) {
            switch sessionToolPermission(mode, harness: harness, caller: caller, subject: "the subagent",
                                         personChooses: "New Task") {
            case let .success(permission): options = Self.options(options, withPermission: permission, harness: harness)
            case let .failure(error): return error.result("Not started")
            }
        }
        let inherited = TaskPermissionLevel.level(harness: harness, options: options)
        let permission = min(inherited, caller.permission)
        if permission < inherited, permission != .readOnly {
            options = Self.options(options, withPermission: nil, harness: harness)
        }
        if permission == .readOnly {
            guard let readOnly = Self.readOnlyOptions(for: harness) else {
                return .error("Not started: this task is read only, and Yardlet cannot run "
                    + "\(harness.displayName) read only.")
            }
            options.merge(readOnly) { _, new in new }
        }
        let folder: URL
        switch agentRunFolder(arguments["folder"]?.stringValue, caller: caller) {
        case let .success(value): folder = value
        case let .failure(error): return error.result("Not started")
        }
        if !caller.roots.contains(where: { Self.folder(folder, isInside: $0) }), sessionToolAsksPerson(caller) {
            let detail = L10n.format("%@ → %@", caller.title, ProjectSidebarPresentation.displayPath(for: folder))
                + "\n\n" + String(prompt.prefix(600))
            guard await askPerson(title: L10n.string("Run a subagent outside this task's folders"), detail: detail,
                                  caller: caller) else {
                return .failure("Not started: the person did not approve a subagent in that folder.", .refused, retry: .no)
            }
        }
        let account: AccountStart
        switch await assignAccount(harness: harness, model: Self.modelOption(options, harness: harness),
                                   requested: arguments["account"]?.stringValue) {
        case let .success(value): account = value
        case let .failure(error): return error.result("Not started")
        }
        guard mayStartAgentRun(for: caller, stops: stops) else {
            return .failure("Not started: the task that asked for it was stopped or is gone.", .refused, retry: .no)
        }
        let model = arguments["model"]?.stringValue?.trimmingCharacters(in: .whitespaces)
        let run = AgentRun(callerID: caller.id, hostTaskID: caller.hostTaskID, harness: harness,
                           model: model?.isEmpty == false ? model : nil, prompt: prompt, workspaceURL: folder,
                           depth: caller.agentDepth + 1, permission: permission)
        run.accountStart = account
        run.options = options
        let background = Self.bool(arguments["background"]) == true
        run.notifiesCaller = caller.id == caller.hostTaskID && Self.bool(arguments["notify"]) != false
        run.waitingCalls += 1
        defer { run.waitingCalls -= 1 }
        run.state = .queued
        sessionTools.add(run)
        sessionTools.noteRunning(run)
        sessionTools.noteStarted(run.id, by: caller.id)
        guard admitSessionToolStart(run.id, callerID: caller.id) else {
            sessionTools.enqueue(SessionToolCenter.QueuedStart(id: run.id, callerID: caller.id, firstMessage: nil) {
                [weak self, weak run] _ in
                guard let self, let run, run.state == .queued else { return }
                run.state = .starting
                run.startedAt = Date()
                do { try await self.startAgentRun(run, options: options, clean: clean) } catch {
                    self.finishAgentRun(run, state: .failed(error.localizedDescription))
                }
            })
            if background {
                return .text(ConversationAgentRunProjection.queuedLabel + "\(run.id.uuidString) on \(harness.displayName); "
                    + "it starts when there is room. wait_tasks with this id waits for it.\n" + account.toolLines)
            }
            return .text(await agentRunAnswer(run, caller: caller))
        }
        run.state = .starting
        do {
            try await startAgentRun(run, options: options, clean: clean)
        } catch {
            finishAgentRun(run, state: .failed(error.localizedDescription))
            return .error("Not started: \(error.localizedDescription)")
        }
        if background, !run.state.isFinished {
            return .text(ConversationAgentRunProjection.startedLabel + "\(run.id.uuidString) on \(harness.displayName). "
                + "wait_tasks with this id returns its answer.\n" + account.toolLines)
        }
        return .text(await agentRunAnswer(run, caller: caller))
    }

    private func mayStartAgentRun(for caller: SessionToolCaller, stops: Int) -> Bool {
        let host = caller.hostTaskID
        guard store.sessions.contains(where: { $0.id == host }), sessionTools.run(caller.id)?.state.isFinished != true,
              sessionTools.stops(of: host) == stops else { return false }
        return !continuations.stoppedByPerson.contains(host) || (caller.id != host && !isRunning(host))
    }

    private func agentRunAnswer(_ run: AgentRun, caller: SessionToolCaller) async -> String {
        while !run.state.isFinished, caller.remaining > .zero, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
        }
        return Self.agentRunResultText(run, approvalIn: agentRunApprovalPlace(run))
    }

    func agentRunApprovalPlace(_ run: AgentRun) -> String? {
        guard run.state == .waitingForApproval else { return nil }
        let title = store.sessions.first { $0.id == run.hostTaskID }?.title ?? ""
        return SessionToolText.link(title: title, taskID: run.hostTaskID)
    }

    static func readOnlyOptions(for harness: HarnessKind) -> [String: String]? {
        switch harness {
        case .claudeCode: [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.plan]
        case .antigravityCLI: [AntigravityPermissionMode.optionID: AntigravityPermissionMode.plan]
        case .codex: [:]
        default: nil
        }
    }

    static func agentRunResultText(_ run: AgentRun, approvalIn: String? = nil) -> String {
        var text = "\(ConversationAgentRunProjection.agentIDLabel)\(run.id.uuidString)\n"
            + "harness: \(run.harness.rawValue)" + (run.model.map { " · model: \($0)" } ?? "")
            + " · state: \(run.state.word)"
            + (run.accountStart.map { "\n" + $0.assignment.toolLine } ?? "")
        if let roomElsewhere = run.accountStart?.roomElsewhere { text += "\n" + roomElsewhere }
        if run.state == .queued {
            text += "\nIt is queued and starts when there is room; wait_tasks with this id waits for it."
        } else if run.state == .waitingForApproval {
            text += "\nIt waits for the person's approval" + (approvalIn.map { " on a card in \($0)" } ?? "")
                + " and goes on once they answer; wait_tasks with this id returns its answer."
            for request in run.pendingRequests { text += "\nIt asks: \(request.title)" }
        } else if !run.state.isFinished {
            text += "\nIt is still running; wait_tasks with this id returns its answer."
        }
        if let answer = run.currentAnswer { text += "\n\n" + Self.answerExcerpt(answer) }
        return text
    }

    private func agentRunFolder(_ value: String?, caller: SessionToolCaller) -> Result<URL, SessionToolError> {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else {
            return .success(caller.workspaceURL)
        }
        return sessionToolFolder(value, caller: caller)
    }

    static func folder(_ folder: URL, isInside root: URL) -> Bool {
        PathRules.current.isInside(folder.standardizedFileURL, folder: root.standardizedFileURL)
    }

    private func startAgentRun(_ run: AgentRun, options: [String: String], clean: Bool = false) async throws {
        guard let runtime = runtimeSelections.selectedURL(for: run.harness) else {
            throw SessionToolError(message: "\(run.harness.displayName) is not set up in Yardlet.")
        }
        let connection = run.accountStart.map(\.connection) ?? connections.selected(for: run.harness)
        func checkLimit() throws {
            if let limit = PlanLimit(accountChoice(harness: run.harness, connection: connection),
                                     model: Self.modelOption(options, harness: run.harness)) {
                throw SessionToolError(message: limit.toolMessage)
            }
        }
        try checkLimit()
        try connection?.validate(for: run.harness)
        let adapter = await registry.adapter(for: run.harness, executableURL: runtime,
                                             environmentScope: .native, connection: connection)
        guard run.state == .starting else { return }
        _ = try await adapter.probeRuntime()
        guard run.state == .starting else { return }
        if let launch = adapter as? any HarnessLaunchOptionConfiguring {
            var launchOptions = options
            if run.harness == .claudeCode { launchOptions[ClaudeLaunchOption.nextMessageSuggestions] = ClaudeLaunchOption.off }
            await launch.setLaunchOptions(launchOptions, for: run.id)
        }
        if !clean, !run.isEvaluationJudge, let configurable = adapter as? any HarnessAgentToolConfiguring,
           AgentToolInjectionRoute.route(for: run.harness) != nil {
            let scope = await connectorScope(for: SessionRecord(
                id: run.id, harness: run.harness, workspaceURL: run.workspaceURL, runtimeExecutableURL: runtime,
                title: run.label, connection: connection))
            guard run.state == .starting else { return }
            let server = agentTools?.agentToolServer(for: run.id, workspaceRoots: [run.workspaceURL],
                                                     connectorScope: scope)
            await configurable.setAgentToolServer(server, for: run.id)
        }
        if let history = adapter as? any HarnessHistoryFreeSessionConfiguring {
            run.keepsNoProviderHistory = await history.keepNoHistory(for: run.id)
        }
        if run.isEvaluationJudge, !run.keepsNoProviderHistory {
            throw SessionToolError(message: L10n.string("it cannot run without keeping a history of its own"))
        }
        if !clean, !run.isEvaluationJudge {
            let projectID = projects.project(containingRoot: run.workspaceURL)?.id
                ?? store.sessions.first(where: { $0.id == run.hostTaskID }).flatMap { projects.project(for: $0)?.id }
            await configureYardletInstructions(on: adapter, harness: run.harness, projectID: projectID, for: run.id)
        }
        if clean {
            guard let configurable = adapter as? any HarnessCleanLaunchConfiguring,
                  await configurable.prepareCleanLaunch(for: run.id) else {
                throw SessionToolError(message: "\(run.harness.displayName) cannot start a clean session.")
            }
        }
        guard run.state == .starting else { return }
        let handle = try await adapter.createSession(
            CreateHarnessSessionRequest(localSessionID: run.id, workspaceURL: run.workspaceURL, initialPrompt: nil))
        guard run.state == .starting else { return await adapter.close(handle) }
        run.adapter = adapter
        run.handle = handle
        if run.harness == .antigravityCLI { sessionTools.noteAntigravityConversation(handle.providerSessionID, of: run) }
        if !run.isEvaluationJudge { AccountHarnessScope.SubagentUse.note(run.harness, in: preferences) }
        if run.harness == .codex, run.permission == .readOnly {
            guard let provider = adapter as? any CodexCapabilityProviding else {
                throw SessionToolError(message: "this task is read only, and this Codex runtime cannot run read only.")
            }
            try await provider.selectRunLocation(.readOnly, for: handle)
        } else if run.harness == .codex, case let location = CodexRunLocation.restored(from: options),
                  location != .askForApproval, let provider = adapter as? any CodexCapabilityProviding {
            try await provider.selectRunLocation(location, for: handle)
        }
        if let selection = CodexModelSelection.restored(from: options),
           let provider = adapter as? any CodexCapabilityProviding {
            _ = try await provider.selectModel(selection, for: handle)
        } else if !options.isEmpty, run.harness != .claudeCode, let provider = adapter as? any ProviderCapabilityProviding {
            for (key, value) in options.sorted(by: { $0.key < $1.key }) {
                guard run.state == .starting else { return }
                do {
                    _ = try await provider.setProviderOption(id: key, value: value, in: handle)
                } catch where key == ClaudeLaunchOption.model {
                    throw SessionToolError(message: await modelRefusal(error, provider: provider, handle: handle))
                }
            }
        }
        guard run.state == .starting else { return }
        let events = await adapter.events(for: handle)
        guard run.state == .starting else { return }
        run.consumers.append(Task { [weak self, weak run] in
            for await envelope in events {
                guard let self, let run else { return }
                self.acceptAgentRun(envelope.payload, in: run)
            }
            guard !Task.isCancelled, let self, let run else { return }
            await self.agentRunEventsEnded(run, adapter: adapter, handle: handle)
        })
        if let codex = adapter as? any CodexPresentationProviding {
            let states = try await codex.presentationStates(for: handle)
            guard run.state == .starting else { return }
            run.consumers.append(Task { [weak self, weak run] in
                for await state in states {
                    guard let self, let run else { return }
                    self.acceptAgentRun(state, in: run)
                }
            })
        }
        try checkLimit()
        run.state = .running
        run.hasStartedTurn = true
        if run.harness != .codex {
            run.builder.appendUser(run.prompt)
        }
        let draft = CodexComposerDraft(inputs: [.text(run.prompt)])
        run.isStartingTurn = true
        do {
            if run.harness == .codex {
                try await CodexFollowUpDelivery(adapter: adapter, handle: handle).start(draft, contextualize: { $0 })
            } else {
                try await adapter.send(HarnessUserInput(text: run.prompt), to: handle)
            }
        } catch {
            run.isStartingTurn = false
            throw error
        }
        run.isStartingTurn = false
        await steerHeldMessages(of: run)
    }

    enum AgentRunDelivery: Equatable {
        case steered
        case afterStart
        case afterTurn
        case resumed
        case waitsForRoom
        case undelivered(String)
    }

    func deliverAgentRunMessage(_ text: String, to run: AgentRun) async -> AgentRunDelivery {
        switch run.state {
        case .queued, .starting:
            run.heldMessages.append(text)
            return .afterStart
        case .running, .waitingForApproval:
            guard run.handle != nil, !run.isStartingTurn else {
                run.heldMessages.append(text)
                return .afterStart
            }
            guard agentRunSteers(run) else {
                run.heldMessages.append(text)
                return .afterTurn
            }
            do {
                if try await steerAgentRun(run, with: text) { return .steered }
            } catch {
                return .undelivered(error.localizedDescription)
            }
            return await holdForNextTurn(text, of: run)
        case .completed, .failed, .stopped, .interrupted:
            guard run.isIdle else {
                return .undelivered(Self.closedAgentRunRefusal(run.id, state: run.state.word))
            }
            return await resumeAgentRun(run, with: text)
        }
    }

    private func holdForNextTurn(_ text: String, of run: AgentRun) async -> AgentRunDelivery {
        switch run.state {
        case .queued, .starting, .running, .waitingForApproval:
            run.heldMessages.append(text)
            return .afterTurn
        case .completed, .failed, .stopped, .interrupted:
            guard run.isIdle else {
                return .undelivered(Self.closedAgentRunRefusal(run.id, state: run.state.word))
            }
            return await resumeAgentRun(run, with: text)
        }
    }

    static func closedAgentRunRefusal(_ id: UUID, state: String) -> String {
        "agent \(id.uuidString) ended (\(state)) and its session is closed, so it cannot continue. Start a new "
            + "run_agent with what it needs to know, or create_task for work that goes on."
    }

    private func agentRunSteers(_ run: AgentRun) -> Bool {
        guard let adapter = run.adapter else { return false }
        if run.harness == .codex { return adapter is any CodexComposerProviding }
        return FollowUpPolicy(harness: run.harness)?.steers == true && adapter is any HarnessFollowUpQueueing
    }

    private func steerAgentRun(_ run: AgentRun, with text: String) async throws -> Bool {
        guard let adapter = run.adapter, let handle = run.handle else {
            throw SessionToolError(message: Self.closedAgentRunRefusal(run.id, state: run.state.word))
        }
        if run.harness == .codex, let composer = adapter as? any CodexComposerProviding {
            guard let turnID = await composer.activeTurnID(for: handle) else { return false }
            try await composer.submit(CodexComposerDraft(inputs: [.text(text)]),
                                      submission: .steer(expectedTurnID: turnID), to: handle)
            return true
        }
        guard let queueing = adapter as? any HarnessFollowUpQueueing else {
            throw SessionToolError(message: "\(run.harness.displayName) takes no message while it works.")
        }
        let messageID = UUID().uuidString
        run.unreadSteers[messageID] = text
        do {
            try await queueing.sendFollowUp(HarnessUserInput(text: text), messageID: messageID, priority: .next,
                                            to: handle)
        } catch {
            run.unreadSteers[messageID] = nil
            throw error
        }
        run.builder.appendUser(text, joinsRunningTurn: true)
        return true
    }

    private func steerHeldMessages(of run: AgentRun) async {
        guard agentRunSteers(run) else { return }
        while !run.heldMessages.isEmpty, run.state == .running || run.state == .waitingForApproval,
              !run.isStartingTurn {
            let text = run.heldMessages.removeFirst()
            let steered: Bool
            do { steered = try await steerAgentRun(run, with: text) } catch {
                run.lastError = error.localizedDescription
                steered = false
            }
            if !steered {
                run.heldMessages.insert(text, at: 0)
                break
            }
        }
        continueWithHeldMessages(run)
    }

    private func continueWithHeldMessages(_ run: AgentRun) {
        guard run.isIdle, !run.heldMessages.isEmpty else { return }
        let text = run.heldMessages.joined(separator: "\n\n")
        run.heldMessages = []
        if let refusal = agentRunTurnRefusal(run) {
            run.state = .failed(Self.heldMessagesRefusal(refusal.reason))
            if refusal.closes { closeIdleAgentRun(run) }
            sessionTools.keep(run)
            sessionToolApprovalsChanged(in: run.hostTaskID)
            return notifyAgentRunCaller(run)
        }
        if beginAgentRunTurn(run, with: text) { Task { await startAgentRunTurn(run, with: text) } }
    }

    static func heldMessagesRefusal(_ reason: String) -> String {
        "the messages sent while it worked were not delivered: \(reason)"
    }

    private func agentRunTurnRefusal(_ run: AgentRun) -> (reason: String, closes: Bool)? {
        guard runtimeSelections.selectedURL(for: run.harness) != nil else {
            return ("\(run.harness.displayName) is not set up in Yardlet.", true)
        }
        let connection = run.accountStart.map(\.connection) ?? connections.selected(for: run.harness)
        do { try connection?.validate(for: run.harness) } catch { return (error.localizedDescription, true) }
        if let limit = PlanLimit(accountChoice(harness: run.harness, connection: connection),
                                 model: Self.modelOption(run.options, harness: run.harness)) {
            return (limit.toolMessage, false)
        }
        return nil
    }

    private func resumeAgentRun(_ run: AgentRun, with text: String) async -> AgentRunDelivery {
        guard run.isIdle, run.adapter != nil, run.handle != nil else {
            return .undelivered(Self.closedAgentRunRefusal(run.id, state: run.state.word))
        }
        if let refusal = agentRunTurnRefusal(run) {
            guard refusal.closes else {
                return .undelivered("\(refusal.reason) Its session stays open; send the message again once it can run.")
            }
            closeIdleAgentRun(run)
            return .undelivered(Self.closedAgentRunRefusal(run.id, state: refusal.reason))
        }
        guard beginAgentRunTurn(run, with: text) else { return .waitsForRoom }
        await startAgentRunTurn(run, with: text)
        if case let .failed(reason) = run.state { return .undelivered(reason) }
        return .resumed
    }

    private func beginAgentRunTurn(_ run: AgentRun, with text: String) -> Bool {
        run.idleSince = nil
        run.idleExpiry?.cancel()
        run.idleExpiry = nil
        run.answer = nil
        run.sawWork = false
        run.lastError = nil
        run.usageLimit = nil
        run.unreadSteers = [:]
        run.steerTakenAtTurnEnd = false
        run.codexTurnBaseline = run.harness == .codex ? run.codexState?.thread?.turns.count ?? 0 : nil
        run.awaitsNextTranscriptTurn = run.harness != .codex
        run.state = .queued
        sessionTools.noteRunning(run)
        guard admitSessionToolStart(run.id, callerID: run.callerID) else {
            sessionTools.enqueue(SessionToolCenter.QueuedStart(id: run.id, callerID: run.callerID, firstMessage: nil) {
                [weak self, weak run] _ in
                guard let self, let run, run.state == .queued else { return }
                if let refusal = self.agentRunTurnRefusal(run) {
                    return self.finishAgentRun(run, state: .failed(refusal.reason), keepsSession: !refusal.closes)
                }
                run.state = .starting
                await self.startAgentRunTurn(run, with: text)
            })
            return false
        }
        run.state = .starting
        return true
    }

    private func startAgentRunTurn(_ run: AgentRun, with text: String) async {
        guard run.state == .starting else { return }
        guard let adapter = run.adapter, let handle = run.handle else {
            return finishAgentRun(run, state: .failed("its session closed before the message was sent"))
        }
        run.state = .running
        run.isStartingTurn = true
        do {
            if run.harness == .codex {
                try await CodexFollowUpDelivery(adapter: adapter, handle: handle)
                    .start(CodexComposerDraft(inputs: [.text(text)]), contextualize: { $0 })
            } else {
                run.builder.appendUser(text)
                run.awaitsNextTranscriptTurn = false
                try await adapter.send(HarnessUserInput(text: text), to: handle)
            }
        } catch {
            run.isStartingTurn = false
            return finishAgentRun(run, state: .failed(error.localizedDescription))
        }
        run.isStartingTurn = false
        await steerHeldMessages(of: run)
    }

    func acceptAgentRun(_ payload: HarnessEventPayload, in run: AgentRun) {
#if DEBUG
        let eventStart = EventCostLog.start()
        defer { EventCostLog.record(.agentRunEvent, since: eventStart) }
#endif
        guard !run.state.isFinished else { return }
        noteAgentScreenInput(payload, in: run.id)
        defer {
            if run.sawWork, run.awaitsSteeredTurn {
                run.stopAwaitingSteeredTurn()
                run.steerTakenAtTurnEnd = false
            }
        }
        let appliesConversation = run.codexState == nil || run.harness != .codex
        if appliesConversation {
            run.builder.apply(payload)
        }
        switch payload {
        case let .sessionStatusChanged(status):
            switch status {
            case .running:
                run.sawWork = true
                if run.state == .waitingForApproval, run.pendingRequests.isEmpty { run.state = .running }
            case .waitingForApproval:
                run.sawWork = true
                run.state = .waitingForApproval
            case .ready, .completed:
                if run.sawWork, run.harness != .codex { endAgentRunTurn(run) }
            case .failed:
                if run.sawWork || run.harness != .codex {
                    finishAgentRun(run, state: .failed(run.lastError ?? "the harness reported a failure"))
                }
            }
        case .assistantDelta, .assistantMessageCompleted, .activityStarted, .activityUpdated, .activityCompleted,
             .reasoningDelta, .reasoningCompleted, .progressUpdateCompleted:
            run.sawWork = true
        case let .usageLimitReached(limit):
            run.usageLimit = limit
        case .permissionRequested:
            run.sawWork = true
            run.state = .waitingForApproval
            if run.isEvaluationJudge { Task { await stopAgentRun(run) } }
        case .turnCompleted:
            if run.harness != .codex { endAgentRunTurn(run) }
        case let .followUpDelivery(delivery):
            noteAgentRunFollowUp(delivery, in: run)
        case let .error(message, recoverable, _):
            run.lastError = message
            if !recoverable, run.harness != .codex { finishAgentRun(run, state: .failed(message)) }
        default:
            break
        }
        if appliesConversation { sessionToolApprovalsChanged(in: run.hostTaskID) }
    }

    private func noteAgentRunFollowUp(_ delivery: HarnessFollowUpDelivery, in run: AgentRun) {
        guard let text = run.unreadSteers.removeValue(forKey: delivery.messageID) else { return }
        switch delivery.state {
        case .read:
            if delivery.joinsRunningTurn != true { run.steerTakenAtTurnEnd = true }
        case .dropped:
            run.lastError = "a message sent while it worked was dropped"
        case .returned:
            run.heldMessages.append(text)
        }
        if run.awaitsSteeredTurn, run.unreadSteers.isEmpty, !run.steerTakenAtTurnEnd { finishAgentRunTurn(run) }
    }

    private func endAgentRunTurn(_ run: AgentRun) {
        if run.awaitsSteeredTurn { return }
        guard run.usageLimit == nil, !run.unreadSteers.isEmpty || run.steerTakenAtTurnEnd else {
            return finishAgentRunTurn(run)
        }
        run.sawWork = false
        let wait = sessionTools.steeredTurnWaitOverride ?? SessionToolPolicy.steeredTurnWait
        run.steeredTurnWait = Task { [weak self, weak run] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self, let run, run.awaitsSteeredTurn, !run.sawWork else { return }
            self.finishAgentRunTurn(run)
        }
    }

    private func finishAgentRunTurn(_ run: AgentRun) {
        run.stopAwaitingSteeredTurn()
        run.unreadSteers = [:]
        guard let limit = run.usageLimit else { return finishAgentRun(run, state: .completed) }
        finishAgentRun(run, state: .failed(Self.planLimitFailure(limit)))
    }

    static func planLimitFailure(_ limit: HarnessRateLimit) -> String {
        var reason = "plan limit reached"
        if let resetsAt = limit.resetsAt { reason += ", resets \(SessionToolText.iso(resetsAt))" }
        if let words = limit.message?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty {
            reason += ": \"\(words)\""
        }
        return reason
    }

    func acceptAgentRun(_ state: CodexTaskState, in run: AgentRun) {
#if DEBUG
        let eventStart = EventCostLog.start()
        defer { EventCostLog.record(.agentRunState, since: eventStart) }
#endif
        guard !run.state.isFinished else { return }
        run.codexState = state
        if state.activeTurnID != nil { run.sawWork = true }
        let waits = !run.pendingRequests.isEmpty
        if run.state == .running || run.state == .waitingForApproval {
            run.state = waits ? .waitingForApproval : .running
        }
        if waits, run.isEvaluationJudge { Task { await stopAgentRun(run) } }
        if run.sawWork, state.activeTurnID == nil, (state.thread?.turns.count ?? 0) > (run.codexTurnBaseline ?? 0),
           let last = state.thread?.turns.last {
            switch last.status {
            case .completed: finishAgentRun(run, state: .completed)
            case .failed: finishAgentRun(run, state: .failed(last.error?["message"]?.stringValue ?? "the turn failed"))
            case .interrupted: finishAgentRun(run, state: .stopped)
            default: break
            }
        }
        sessionToolApprovalsChanged(in: run.hostTaskID)
    }

    private func agentRunEventsEnded(_ run: AgentRun, adapter: any HarnessAdapter,
                                     handle: HarnessSessionHandle) async {
        guard !run.state.isFinished else { return closeIdleAgentRun(run) }
        if let codex = adapter as? any CodexPresentationProviding,
           let state = try? await codex.presentationState(for: handle) {
            acceptAgentRun(state, in: run)
        }
        await registry.invalidate(adapter)
        finishAgentRun(run, state: .failed(run.lastError
            ?? "Connection to \(run.harness.displayName) ended."))
    }

    func respondToAgentRun(_ run: AgentRun, requestID: String, action: PermissionRequestAction?,
                           answer: PermissionStructuredAnswer?, decision: PermissionDecision) async {
        guard let adapter = run.adapter, let handle = run.handle else { return }
        do {
            if let answer, let responder = adapter as? any HarnessStructuredPermissionResponding {
                try await responder.respond(to: requestID, answer: answer, in: handle)
            } else if let action, let responder = adapter as? any HarnessPermissionActionResponding {
                try await responder.respond(to: requestID, selectedActionID: action.id, in: handle)
            } else {
                try await adapter.respond(to: requestID, decision: decision, in: handle)
            }
            run.builder.resolvePermission(id: requestID, decision: decision)
            if run.state == .waitingForApproval, run.pendingRequests.isEmpty { run.state = .running }
        } catch is HarnessRequestAlreadyAnswered {
        } catch {
            run.lastError = error.localizedDescription
        }
        sessionToolApprovalsChanged(in: run.hostTaskID)
        withdrawAnsweredApprovalNotifications(for: run.hostTaskID)
    }

    func respondToAgentRunCodex(_ run: AgentRun, requestID: String, response: CodexServerRequestResponse) async {
        guard let provider = run.adapter as? any CodexPresentationProviding, let handle = run.handle else { return }
        do {
            try await provider.respond(to: requestID, response: response, in: handle)
            if var state = run.codexState, let request = state.serverRequestsByID[requestID],
               let result = response.result(for: request.method),
               CodexTaskReducer().resolveServerRequest(id: requestID, response: result, in: &state) {
                run.codexState = state
            }
        } catch is HarnessRequestAlreadyAnswered {
        } catch {
            run.lastError = error.localizedDescription
        }
        sessionToolApprovalsChanged(in: run.hostTaskID)
        withdrawAnsweredApprovalNotifications(for: run.hostTaskID)
    }

    func stopAgentRun(_ run: AgentRun) async {
        closeIdleAgentRun(run)
        guard !run.state.isFinished else { return }
        if run.state == .running || run.state == .waitingForApproval, let adapter = run.adapter, let handle = run.handle {
            try? await adapter.interrupt(handle)
        }
        finishAgentRun(run, state: .stopped)
    }

    func finishAgentRun(_ run: AgentRun, state proposed: AgentRun.State, keepsSession: Bool = false) {
        guard !run.state.isFinished else { return }
        endAgentScreenInput(for: run.id)
        sessionTools.dequeue(run.id)
        sessionTools.refuseApprovals(of: run.id)
        let started = run.state != .queued
        let canStayOpen = (proposed == .completed || keepsSession) && !run.isEvaluationJudge && run.adapter != nil
            && run.handle != nil && store.sessions.contains { $0.id == run.hostTaskID }
        let held = run.heldMessages
        run.heldMessages = []
        let refusal = canStayOpen && !held.isEmpty ? agentRunTurnRefusal(run) : nil
        let state = refusal.map { AgentRun.State.failed(Self.heldMessagesRefusal($0.reason)) } ?? proposed
        let staysOpen = canStayOpen && refusal?.closes != true
        let continues = staysOpen && !held.isEmpty && refusal == nil
        let willNotify = !continues && run.notifiesCaller && run.waitingCalls == 0 && state != .interrupted
        if willNotify { sessionTools.beginAgentRunDelivery(run.id, forHost: run.hostTaskID) }
        run.state = state
        run.answer = run.latestAnswer ?? run.lastWords ?? run.answer
        run.finishTranscript(run.entries)
        run.unreadSteers = [:]
        run.stopAwaitingSteeredTurn()
        run.steerTakenAtTurnEnd = false
        run.isStartingTurn = false
        agentTools?.taskTurnEnded(run.id, keepsBrowserHandoffs: false)
        takeBackBrowserTabs(of: run)
        if !staysOpen { closeAgentRunSession(run) }
        if !run.isEvaluationJudge {
            sessionTools.noteEnded(run.id)
            sessionTools.keep(run)
            if started, !run.recordedForEvaluation {
                run.recordedForEvaluation = true
                recordAgentRunForRoutingEvaluation(run, state: state)
            }
        }
        sessionToolApprovalsChanged(in: run.hostTaskID)
        BrowserAgentUse.shared.endTurn(session: run.id)
        if continues {
            let text = held.joined(separator: "\n\n")
            if beginAgentRunTurn(run, with: text) { Task { await startAgentRunTurn(run, with: text) } }
            return
        }
        if staysOpen { keepAgentRunIdle(run) }
        notifyAgentRunCaller(run, reservedDelivery: willNotify)
    }

    private func notifyAgentRunCaller(_ run: AgentRun, reservedDelivery: Bool = false) {
        let shouldNotify = reservedDelivery || (run.notifiesCaller && run.waitingCalls == 0 && run.state != .interrupted)
        guard shouldNotify else { return }
        if !reservedDelivery { sessionTools.beginAgentRunDelivery(run.id, forHost: run.hostTaskID) }
        Task {
            defer {
                sessionTools.endAgentRunDelivery(run.id, forHost: run.hostTaskID)
                taskMayHaveSettled(run.hostTaskID)
            }
            await notifyCaller(of: run.id, hostTaskID: run.hostTaskID)
        }
    }

    private func closeAgentRunSession(_ run: AgentRun) {
        run.idleSince = nil
        run.idleExpiry?.cancel()
        run.idleExpiry = nil
        for consumer in run.consumers { consumer.cancel() }
        run.consumers = []
        agentTools?.releaseAgentTools(for: run.id)
        if taskWorkspaces.loadedState(for: run.id) != nil { taskWorkspaces.remove(for: run.id) }
        if let adapter = run.adapter, let handle = run.handle {
            Task { await adapter.close(handle) }
        }
        run.adapter = nil
        run.handle = nil
        Task { sessionTools.letGo(of: run) }
    }

    private func keepAgentRunIdle(_ run: AgentRun) {
        run.idleSince = .now
        run.idleExpiry?.cancel()
        let life = sessionTools.idleAgentRunLifeOverride ?? SessionToolPolicy.idleAgentRunLife
        run.idleExpiry = Task { [weak self, weak run] in
            try? await Task.sleep(for: life)
            guard !Task.isCancelled, let self, let run else { return }
            self.closeIdleAgentRun(run)
        }
        for oldest in sessionTools.idleRuns.dropLast(SessionToolPolicy.idleAgentRunLimit) { closeIdleAgentRun(oldest) }
    }

    func closeIdleAgentRun(_ run: AgentRun) {
        guard run.isIdle else { return }
        closeAgentRunSession(run)
    }

    func closeIdleAgentRuns(where shouldClose: (AgentRun) -> Bool = { _ in true }) {
        for run in sessionTools.idleRuns where shouldClose(run) { closeIdleAgentRun(run) }
    }

    func interruptAgentRunsForQuit(now: Date = Date()) {
        closeIdleAgentRuns()
        let cut = sessionTools.runs.values.filter { !$0.state.isFinished && !$0.isEvaluationJudge }
            .sorted { $0.startedAt < $1.startedAt }
        for run in cut { finishAgentRun(run, state: .interrupted) }
        sessionTools.noteInterrupted(cut.map { run in
            SessionToolCenter.InterruptedRun(id: run.id, hostTaskID: run.hostTaskID, interruptedAt: now,
                tellsCaller: run.notifiesCaller)
        })
    }

    func restoreAgentRunsCutOffByQuit() -> [SessionToolCenter.InterruptedRun] {
        var waitedFor: [SessionToolCenter.InterruptedRun] = []
        for interrupted in sessionTools.takeInterrupted() {
            guard sessionTools.run(interrupted.id) == nil,
                  store.sessions.contains(where: { $0.id == interrupted.hostTaskID }),
                  let kept = sessionTools.keptRun(interrupted.id, hostTaskID: interrupted.hostTaskID),
                  kept.wasCutOff else { continue }
            let run = AgentRun(id: kept.id, callerID: kept.callerID, hostTaskID: interrupted.hostTaskID,
                               harness: HarnessKind(rawValue: kept.harness), model: kept.model, prompt: kept.prompt,
                               workspaceURL: URL(filePath: kept.workspacePath, directoryHint: .isDirectory),
                               depth: (sessionTools.run(kept.callerID)?.depth ?? 0) + 1, startedAt: kept.startedAt)
            run.state = .interrupted
            run.answer = kept.answer
            run.finishTranscript(kept.entries)
            sessionTools.add(run)
            if kept.state != run.state.word {
                sessionTools.keep(run, codexTurns: kept.codexTurns)
            } else if sessionTools.letsGoOfFinishedRuns {
                run.letGoOfTranscript()
            }
            if interrupted.tellsCaller { waitedFor.append(interrupted) }
        }
        sessionTools.noteInterrupted(waitedFor)
        return waitedFor
    }

    func runEvaluationJudge(_ judge: RoutingJudge, prompt: String, folder: URL, timeout: Duration = .seconds(900),
                            while wanted: () -> Bool = { true }) async -> (answer: String?, failure: String?) {
        guard let readOnly = Self.readOnlyOptions(for: judge.harness) else {
            return (nil, L10n.string("it cannot run read only"))
        }
        var options = (try? Self.providerOptions(for: judge.harness, model: judge.model, effort: nil).get()) ?? [:]
        options.merge(readOnly) { _, new in new }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let run = AgentRun(callerID: Self.routingEvaluationHostID, hostTaskID: Self.routingEvaluationHostID,
                           harness: judge.harness, model: judge.model, prompt: prompt, workspaceURL: folder,
                           depth: SessionToolPolicy.maximumDepth, permission: .readOnly)
        run.isEvaluationJudge = true
        do {
            try await startAgentRun(run, options: options)
        } catch {
            finishAgentRun(run, state: .failed(error.localizedDescription))
            return (nil, error.localizedDescription)
        }
        let deadline = ContinuousClock.now + timeout
        while !run.state.isFinished, ContinuousClock.now < deadline, !Task.isCancelled, wanted() {
            try? await Task.sleep(for: .milliseconds(500))
        }
        if !run.state.isFinished {
            await stopAgentRun(run)
            return (nil, L10n.string("it ran out of time"))
        }
        switch run.state {
        case .completed: return run.answer.map { ($0, nil) } ?? (nil, L10n.string("it gave no answer"))
        case let .failed(reason): return (nil, reason)
        default: return (nil, L10n.string("it asked for a permission and was stopped"))
        }
    }

    static let routingEvaluationHostID = UUID(uuidString: "5E1F0A11-0000-4000-8000-000000000E7A")!
}
