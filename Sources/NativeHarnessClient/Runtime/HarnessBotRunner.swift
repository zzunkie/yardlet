import Foundation

final class HarnessBotRunner: BotRunner, @unchecked Sendable {
    typealias AdapterSource = @Sendable (_ harness: HarnessKind, _ accountID: String?) async throws -> any HarnessAdapter
    typealias PermissionAnswer = @Sendable (PermissionRequest) async -> PermissionDecision

    private struct Live {
        var adapter: any HarnessAdapter
        var handle: HarnessSessionHandle
        var compactionsSeen: Int
        var log: HarnessBotEventLog
        var read: Int
    }

    private let adapterSource: AdapterSource
    private let answer: PermissionAnswer
    private let turnTimeout: Duration
    private let lock = NSLock()
    private var live: [BotRunnerSession: Live] = [:]

    init(adapterSource: @escaping AdapterSource, turnTimeout: Duration = .seconds(600),
         answer: @escaping PermissionAnswer = { _ in .deny }) {
        self.adapterSource = adapterSource
        self.turnTimeout = turnTimeout
        self.answer = answer
    }

    func profile(for harnessID: String) -> BotAgentProfile? {
        HarnessCatalog.descriptor(for: HarnessKind(rawValue: harnessID)).map {
            BotAgentProfile(vendor: $0.vendor, capabilities: $0.bot)
        }
    }

    func start(_ launch: BotRunnerLaunch) async throws -> BotRunnerSession {
        let (adapter, localID) = try await prepare(launch)
        let handle: HarnessSessionHandle
        do {
            handle = try await adapter.createSession(CreateHarnessSessionRequest(
                localSessionID: localID, workspaceURL: launch.workingFolder, initialPrompt: nil))
        } catch {
            throw BotRunnerError.startFailed(error.localizedDescription)
        }
        let session = BotRunnerSession(harnessID: launch.harnessID, accountID: launch.accountID,
                                       sessionID: handle.providerSessionID)
        await register(session, adapter: adapter, handle: handle)
        return session
    }

    func resume(_ session: BotRunnerSession, launch: BotRunnerLaunch) async throws {
        let (adapter, localID) = try await prepare(launch)
        do {
            let handle = try await adapter.resumeSession(providerSessionID: session.sessionID, localSessionID: localID,
                                                         workspaceURL: launch.workingFolder)
            await register(session, adapter: adapter, handle: handle)
        } catch {
            throw BotRunnerError.sessionUnavailable(error.localizedDescription)
        }
    }

    func send(_ text: String, in session: BotRunnerSession) async -> BotTurnResult {
        guard let current = lock.withLock({ live[session] }) else {
            return BotTurnResult(outcome: .failed("session is not open"), reply: "", events: [.sessionUnavailable])
        }
        let before = await current.log.settledCount()
        let between = await current.log.events(from: current.read)
        lock.withLock { live[session]?.read = before }
        do {
            try await current.adapter.send(text, to: current.handle)
        } catch {
            return BotTurnResult(outcome: .failed(error.localizedDescription), reply: "")
        }
        var (result, read) = await collect(from: before, in: current)
        lock.withLock { live[session]?.read = read }
        let compactedInState = await newCompactions(in: session)
        if Self.compacted(between) || compactedInState, !result.events.contains(.compacted) {
            result.events.append(.compacted)
        }
        return result
    }

    func adapterSession(for session: BotRunnerSession) -> (adapter: any HarnessAdapter, handle: HarnessSessionHandle)? {
        lock.withLock { live[session].map { ($0.adapter, $0.handle) } }
    }

    func stop(_ session: BotRunnerSession) async {
        guard let current = lock.withLock({ live.removeValue(forKey: session) }) else { return }
        await current.log.close()
        await current.adapter.close(current.handle)
    }

    func pendingEvents(in session: BotRunnerSession) async -> [BotRunnerEvent] {
        guard let current = lock.withLock({ live[session] }) else { return [.sessionUnavailable] }
        let between = await current.log.events(from: current.read)
        lock.withLock { live[session]?.read = current.read + between.count }
        let compactedInState = await newCompactions(in: session)
        return Self.compacted(between) || compactedInState ? [.compacted] : []
    }

    private static func compacted(_ events: [HarnessEventEnvelope]) -> Bool {
        events.contains {
            if case let .contextCompaction(compaction) = $0.payload { return compaction.phase == .completed }
            return false
        }
    }

    private func prepare(_ launch: BotRunnerLaunch) async throws -> (any HarnessAdapter, UUID) {
        let kind = HarnessKind(rawValue: launch.harnessID)
        guard HarnessCatalog.descriptor(for: kind) != nil else { throw BotRunnerError.unknownAgent(launch.harnessID) }
        let adapter = try await adapterSource(kind, launch.accountID)
        let localID = UUID()
        if let instructions = launch.instructions, let configuring = adapter as? any HarnessYardletInstructionsConfiguring {
            await configuring.setYardletInstructions(YardletInstructionsDelivery(text: instructions), for: localID)
        }
        if let configuring = adapter as? any HarnessBotSessionConfiguring {
            _ = await configuring.setBotSessionPolicy(launch.policy, for: localID)
        }
        return (adapter, localID)
    }

    private func register(_ session: BotRunnerSession, adapter: any HarnessAdapter, handle: HarnessSessionHandle) async {
        let seen = await Self.compactionCount(adapter, handle)
        let log = HarnessBotEventLog()
        await log.follow(await adapter.events(for: handle))
        let read = await log.settledCount()
        lock.withLock { live[session] = Live(adapter: adapter, handle: handle, compactionsSeen: seen, log: log, read: read) }
    }

    private func newCompactions(in session: BotRunnerSession) async -> Bool {
        guard let current = lock.withLock({ live[session] }) else { return false }
        let count = await Self.compactionCount(current.adapter, current.handle)
        return lock.withLock {
            guard count > (live[session]?.compactionsSeen ?? count) else { return false }
            live[session]?.compactionsSeen = count
            return true
        }
    }

    private static func compactionCount(_ adapter: any HarnessAdapter, _ handle: HarnessSessionHandle) async -> Int {
        guard let presenting = adapter as? any CodexPresentationProviding,
              let state = try? await presenting.refreshPresentationState(for: handle) else { return 0 }
        return (state.thread?.turns ?? []).flatMap(\.items).filter {
            if case .contextCompaction = $0.content { return true }
            return false
        }.count
    }

    private func collect(from start: Int, in current: Live) async -> (BotTurnResult, Int) {
        let timeout = turnTimeout
        let answer = answer
        let log = current.log
        let adapter = current.adapter
        let handle = current.handle
        return await withTaskGroup(of: (BotTurnResult, Int)?.self) { group in
            group.addTask {
                var deltas = ""
                var completed: [String] = []
                var events: [BotRunnerEvent] = []
                var index = start
                func reply() -> String { completed.isEmpty ? deltas : completed.joined(separator: "\n\n") }
                while let event = await log.event(at: index) {
                    index += 1
                    switch event.payload {
                    case let .assistantDelta(text): deltas += text
                    case let .assistantMessageCompleted(text): completed.append(text)
                    case let .contextCompaction(compaction) where compaction.phase == .completed:
                        if !events.contains(.compacted) { events.append(.compacted) }
                    case let .permissionRequested(request):
                        try? await adapter.respond(to: request.id, decision: await answer(request), in: handle)
                    case .turnCompleted:
                        return (BotTurnResult(outcome: .completed, reply: reply(), events: events), index)
                    case .turnStopped, .turnCutOff:
                        return (BotTurnResult(outcome: .cancelled, reply: reply(), events: events), index)
                    case let .error(message, recoverable, _) where !recoverable:
                        return (BotTurnResult(outcome: .failed(message), reply: reply(), events: events), index)
                    default: break
                    }
                }
                if Task.isCancelled { return nil }
                return (BotTurnResult(outcome: .failed("the agent stopped"), reply: reply(),
                                      events: events + [.sessionUnavailable]), index)
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return Task.isCancelled ? nil : (BotTurnResult(outcome: .failed(Self.timedOut), reply: ""), start)
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            if first?.0.outcome == .failed(Self.timedOut) { try? await adapter.interrupt(handle) }
            return first ?? (BotTurnResult(outcome: .cancelled, reply: ""), start)
        }
    }

    static let timedOut = "the turn timed out"
}
