import Foundation

final class HarnessBotRunner: BotRunner, @unchecked Sendable {
    typealias AdapterSource = @Sendable (_ harness: HarnessKind, _ accountID: String?) async throws -> any HarnessAdapter
    typealias PermissionAnswer = @Sendable (PermissionRequest) async -> PermissionDecision
    typealias ToolServer = @Sendable (_ botID: String, _ localSessionID: UUID, _ harness: HarnessKind) async
        -> AgentToolServerLaunch?
    typealias ToolRelease = @Sendable (_ localSessionID: UUID) async -> Void
    typealias TextToolSource = @Sendable (_ botID: String, _ localSessionID: UUID, _ harness: HarnessKind) async
        -> BotTextTools?
    typealias HarnessHome = @Sendable (_ botID: String, _ harness: HarnessKind) -> URL?

    private struct Live {
        var adapter: any HarnessAdapter
        var handle: HarnessSessionHandle
        var log: HarnessBotEventLog
        var read: Int
        var localID: UUID
        var textTools: BotTextTools?
        var codec = BotTextToolCodec()
        var guided = false
    }

    private let adapterSource: AdapterSource
    private let answer: PermissionAnswer
    private let turnTimeout: Duration
    private let toolServer: ToolServer?
    private let releaseTools: ToolRelease?
    private let textTools: TextToolSource?
    private let harnessHome: HarnessHome?
    private let fencing: any BotProcessFencing
    private let lock = NSLock()
    private var live: [BotRunnerSession: Live] = [:]

    init(adapterSource: @escaping AdapterSource, turnTimeout: Duration = .seconds(600),
         answer: @escaping PermissionAnswer = { _ in .deny }, toolServer: ToolServer? = nil,
         releaseTools: ToolRelease? = nil, textTools: TextToolSource? = nil, harnessHome: HarnessHome? = nil,
         fencing: any BotProcessFencing = BotProcessFences.current) {
        self.harnessHome = harnessHome
        self.fencing = fencing
        self.adapterSource = adapterSource
        self.turnTimeout = turnTimeout
        self.answer = answer
        self.toolServer = toolServer
        self.releaseTools = releaseTools
        self.textTools = textTools
    }

    func profile(for harnessID: String) -> BotAgentProfile? {
        let kind = HarnessKind(rawValue: harnessID)
        return HarnessCatalog.descriptor(for: kind).map {
            var capabilities = $0.bot
            if HarnessBotProcessPlans.needsFence(kind), harnessHome == nil || fencing.availability != .available {
                capabilities.turnsOffConnectors = false
                capabilities.blocksShellAndWebExfiltration = false
                capabilities.keepsWorkspaceReadOnly = false
            }
            return BotAgentProfile(vendor: $0.vendor, capabilities: capabilities)
        }
    }

    func start(_ launch: BotRunnerLaunch) async throws -> BotRunnerSession {
        let (adapter, localID, tools) = try await prepare(launch)
        let handle: HarnessSessionHandle
        do {
            handle = try await adapter.createSession(CreateHarnessSessionRequest(
                localSessionID: localID, workspaceURL: launch.workingFolder, initialPrompt: nil))
        } catch {
            await releaseTools?(localID)
            throw BotRunnerError.startFailed(error.localizedDescription)
        }
        let session = BotRunnerSession(harnessID: launch.harnessID, accountID: launch.accountID,
                                       sessionID: handle.providerSessionID)
        await register(session, adapter: adapter, handle: handle, localID: localID, textTools: tools)
        return session
    }

    func resume(_ session: BotRunnerSession, launch: BotRunnerLaunch) async throws {
        await evict(session)
        let (adapter, localID, tools) = try await prepare(launch)
        do {
            let handle = try await adapter.resumeSession(providerSessionID: session.sessionID, localSessionID: localID,
                                                         workspaceURL: launch.workingFolder)
            await register(session, adapter: adapter, handle: handle, localID: localID, textTools: tools)
        } catch {
            await releaseTools?(localID)
            throw BotRunnerError.sessionUnavailable(error.localizedDescription)
        }
    }

    func send(_ text: String, in session: BotRunnerSession) async -> BotTurnResult {
        guard let current = lock.withLock({ live[session] }) else {
            return BotTurnResult(outcome: .failed("session is not open"), reply: "", events: [.disconnected])
        }
        let between = await current.log.events(from: current.read)
        let finished = await current.log.isFinished
        if finished || HarnessBotTurnReading.disconnected(between) {
            await evict(session)
            return BotTurnResult(outcome: .failed("the agent stopped"), reply: "", events: [.disconnected])
        }
        let compacted = HarnessBotTurnReading.compacted(between)
        guard let tools = current.textTools else {
            return await exchange(text, in: session, current: current, compacted: compacted)
        }
        var message = text
        if !current.guided || compacted {
            message = current.codec.guide(tools.tools) + "\n\n" + text
            lock.withLock { live[session]?.guided = true }
        }
        let first = await exchange(message, in: session, current: current, compacted: false)
        let loop = BotTextToolLoop(codec: current.codec, tools: tools) { [self] followUp in
            await exchange(followUp, in: session, current: current, compacted: false)
        }
        var result = await loop.finish(first)
        if result.events.contains(.compacted) {
            lock.withLock { live[session]?.guided = false }
        } else if compacted {
            result.events.append(.compacted)
        }
        return result
    }

    private func exchange(_ text: String, in session: BotRunnerSession, current: Live, compacted: Bool) async -> BotTurnResult {
        let before = await current.log.settledCount()
        do {
            try await current.adapter.send(text, to: current.handle)
        } catch {
            return BotTurnResult(outcome: .failed(error.localizedDescription), reply: "")
        }
        lock.withLock { live[session]?.read = before }
        var (result, end) = await collect(from: before, in: current)
        if compacted, !result.events.contains(.compacted) {
            result.events.append(.compacted)
        }
        if result.events.contains(.disconnected) {
            await evict(session)
        } else {
            lock.withLock { live[session]?.read = end }
            await current.log.trim(before: end)
        }
        return result
    }

    func adapterSession(for session: BotRunnerSession) -> (adapter: any HarnessAdapter, handle: HarnessSessionHandle)? {
        lock.withLock { live[session].map { ($0.adapter, $0.handle) } }
    }

    func stop(_ session: BotRunnerSession) async {
        await evict(session)
    }

    func pendingEvents(in session: BotRunnerSession) async -> [BotRunnerEvent] {
        guard let current = lock.withLock({ live[session] }) else { return [.disconnected] }
        let between = await current.log.events(from: current.read)
        let finished = await current.log.isFinished
        if finished || HarnessBotTurnReading.disconnected(between) {
            await evict(session)
            return [.disconnected]
        }
        let end = current.read + between.count
        lock.withLock { live[session]?.read = end }
        await current.log.trim(before: end)
        return HarnessBotTurnReading.compacted(between) ? [.compacted] : []
    }

    func instructionFiles(in session: BotRunnerSession) async -> [String]? {
        guard let current = lock.withLock({ live[session] }),
              let reporting = current.adapter as? any HarnessInstructionSourceReporting else { return nil }
        return await reporting.instructionSources(for: current.localID)
    }

    private func evict(_ session: BotRunnerSession) async {
        guard let current = lock.withLock({ live.removeValue(forKey: session) }) else { return }
        await current.log.close()
        await current.adapter.close(current.handle)
        await releaseTools?(current.localID)
    }

    private func prepare(_ launch: BotRunnerLaunch) async throws -> (any HarnessAdapter, UUID, BotTextTools?) {
        let kind = HarnessKind(rawValue: launch.harnessID)
        guard HarnessCatalog.descriptor(for: kind) != nil else { throw BotRunnerError.unknownAgent(launch.harnessID) }
        let adapter = try await adapterSource(kind, launch.accountID)
        let localID = UUID()
        if let instructions = launch.instructions, let configuring = adapter as? any HarnessYardletInstructionsConfiguring {
            await configuring.setYardletInstructions(YardletInstructionsDelivery(text: instructions), for: localID)
        }
        var policy = launch.policy
        policy.home = harnessHome?(launch.botID, kind)
        let fenced = await (adapter as? any HarnessBotSessionConfiguring)?.setBotSessionPolicy(policy, for: localID)
        let refusesToolFree = launch.withoutTools && HarnessCatalog.descriptor(for: kind)?.bot.closesEveryWayOut != true
        if refusesToolFree || (launch.policy != .unrestricted && fenced != true) {
            throw BotRunnerError.startFailed("this agent cannot keep a bot inside its limits")
        }
        if launch.withoutTools || !launch.attachesTools {
            _ = await (adapter as? any HarnessHistoryFreeSessionConfiguring)?.keepNoHistory(for: localID)
        } else if let toolServer, let configuring = adapter as? any HarnessAgentToolConfiguring,
                  AgentToolInjectionRoute.route(for: kind) != nil {
            await configuring.setAgentToolServer(await toolServer(launch.botID, localID, kind), for: localID)
        } else if let textTools {
            return (adapter, localID, await textTools(launch.botID, localID, kind))
        }
        return (adapter, localID, nil)
    }

    private func register(_ session: BotRunnerSession, adapter: any HarnessAdapter, handle: HarnessSessionHandle,
                          localID: UUID, textTools: BotTextTools?) async {
        let log = HarnessBotEventLog()
        await log.follow(await adapter.events(for: handle))
        let read = await log.settledCount()
        await log.trim(before: read)
        lock.withLock { live[session] = Live(adapter: adapter, handle: handle, log: log, read: read, localID: localID,
                                     textTools: textTools) }
    }

    private func collect(from start: Int, in current: Live) async -> (BotTurnResult, Int) {
        let timeout = turnTimeout
        let answer = answer
        let log = current.log
        let adapter = current.adapter
        let handle = current.handle
        return await withTaskGroup(of: (BotTurnResult, Int)?.self) { group in
            group.addTask {
                var turn = HarnessBotTurnReading()
                var index = start
                while let event = await log.event(at: index) {
                    index += 1
                    if case let .permissionRequested(request) = event.payload {
                        await Self.respond(to: request, answer: answer, adapter: adapter, handle: handle)
                    }
                    if let result = turn.read(event) { return (result, index) }
                }
                if Task.isCancelled { return nil }
                return (turn.ended("the agent stopped"), index)
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return nil }
                return (BotTurnResult(outcome: .failed(Self.timedOut), reply: "", events: [.disconnected]), start)
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if first?.0.outcome == .failed(Self.timedOut) { try? await adapter.interrupt(handle) }
            return first ?? (BotTurnResult(outcome: .cancelled, reply: ""), start)
        }
    }

    static let timedOut = "the turn timed out"

    static func respond(to request: PermissionRequest, answer: PermissionAnswer, adapter: any HarnessAdapter,
                        handle: HarnessSessionHandle) async {
        let offered = BotOutgoingRules.forBotSession(request)
        let decision = request.actions.isEmpty || offered.actions.contains { $0.decision == .allow }
            ? await answer(offered) : .deny
        switch BotOutgoingRules.choice(for: request, decision: decision) {
        case .deny:
            try? await adapter.respond(to: request.id, decision: .deny, in: handle)
        case .allow:
            try? await adapter.respond(to: request.id, decision: .allow, in: handle)
        case let .allowOnly(actionID):
            if let picking = adapter as? any HarnessPermissionActionResponding {
                try? await picking.respond(to: request.id, selectedActionID: actionID, in: handle)
            } else {
                try? await adapter.respond(to: request.id, decision: .deny, in: handle)
            }
        }
    }
}
