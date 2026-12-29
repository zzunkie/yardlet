import Foundation

struct BotTarget: Equatable, Hashable, Sendable {
    var harnessID: String
    var accountID: String?
}

enum BotReplacementReason: String, Equatable, Sendable {
    case firstSession
    case agentChanged
    case sessionUnavailable
    case startFresh
}

struct BotTurnReport: Equatable, Sendable {
    var work: BotWork
    var sent: String?
    var result: BotTurnResult
    var session: BotRunnerSession?
    var replacement: BotReplacementReason?
    var rolledBack = false
}

enum BotRuntimeError: Error, Equatable, Sendable {
    case noActiveDefinition
    case unknownAgent(String)
}

actor BotRuntime {
    nonisolated let botID: String
    let store: BotStateStore
    let runner: any BotRunner
    let log: any BotConversationLog
    let workingFolder: URL
    let now: @Sendable () -> Date
    var target: BotTarget
    var pendingTarget: BotTarget?
    var pendingReplacement: BotReplacementReason?
    var active: BotRunnerSession?
    var launchedRevision: Int?
    var holds: Set<String> = []
    private var queue = BotWorkQueue()
    private var drainTask: Task<Void, Never>?
    private(set) var reports: [BotTurnReport] = []

    init(botID: String, store: BotStateStore, runner: any BotRunner, log: any BotConversationLog, workingFolder: URL,
         target: BotTarget, now: @escaping @Sendable () -> Date = Date.init) {
        self.botID = botID
        self.store = store
        self.runner = runner
        self.log = log
        self.workingFolder = workingFolder
        self.target = target
        self.now = now
    }

    var isWorking: Bool { drainTask != nil }
    var isWaitingOnPerson: Bool { !holds.isEmpty }
    var queuedCount: Int { queue.count }

    func enqueue(_ work: BotWork) {
        queue.enqueue(work)
        guard drainTask == nil else { return }
        drainTask = Task { await self.drain() }
    }

    func untilIdle() async {
        while let task = drainTask { await task.value }
    }

    func hold(_ id: String) { holds.insert(id) }

    func release(_ id: String) {
        holds.remove(id)
        if !queue.isEmpty, drainTask == nil { drainTask = Task { await self.drain() } }
    }

    func stop() async {
        if let active { await runner.stop(active) }
        active = nil
        launchedRevision = nil
    }

    private func drain() async {
        while let work = queue.next() {
            reports.append(await run(work))
        }
        drainTask = nil
    }

    func role() throws -> BotRole {
        guard let revision = try store.activeRevision(botID: botID),
              case let .success(document) = BotDefinitionDocument.parse(revision.snapshot.definitionText) else {
            throw BotRuntimeError.noActiveDefinition
        }
        return BotRole(revision: revision.id, definition: document.definition, instructions: revision.snapshot.instructions)
    }

    func launch(_ role: BotRole, _ profile: BotAgentProfile, for target: BotTarget) -> BotRunnerLaunch {
        BotRunnerLaunch(botID: botID, workingFolder: workingFolder, harnessID: target.harnessID, accountID: target.accountID,
                        instructions: BotContextDelivery.launchInstructions(role, capabilities: profile.capabilities),
                        policy: BotAgentFit.policy(for: role.definition, on: profile))
    }

    private func run(_ work: BotWork) async -> BotTurnReport {
        let role: BotRole
        do { role = try self.role() } catch {
            return BotTurnReport(work: work, result: BotTurnResult(outcome: .failed("\(error)"), reply: ""))
        }
        let link = try? store.currentSession(botID: botID)
        if active == nil, let link, let session = link.sessionID {
            let previous = BotTarget(harnessID: link.harnessID, accountID: link.accountID)
            let wantsNew = (previous != target || pendingReplacement == .startFresh) && holds.isEmpty
            if !wantsNew, let profile = runner.profile(for: previous.harnessID) {
                let resumed = BotRunnerSession(harnessID: previous.harnessID, accountID: previous.accountID, sessionID: session)
                do {
                    try await runner.resume(resumed, launch: launch(role, profile, for: previous))
                    active = resumed
                    launchedRevision = profile.capabilities.separateInstructions ? role.revision : nil
                } catch {
                    return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
                }
            }
        }
        guard let session = active else {
            let reason: BotReplacementReason = link == nil ? .firstSession
                : (pendingReplacement ?? (link.map { BotTarget(harnessID: $0.harnessID, accountID: $0.accountID) } == target
                    ? .sessionUnavailable : .agentChanged))
            return await replace(reason, work: work, role: role, previous: nil)
        }
        if holds.isEmpty, let reason = pendingReplacement ?? (session.target == target ? nil : .agentChanged) {
            return await replace(reason, work: work, role: role, previous: session)
        }
        return await continueTurn(work, in: session, role: role)
    }

    func continueTurn(_ work: BotWork, in session: BotRunnerSession, role: BotRole) async -> BotTurnReport {
        guard let profile = runner.profile(for: session.harnessID) else {
            return BotTurnReport(work: work, result: BotTurnResult(outcome: .failed("unknown agent"), reply: ""))
        }
        let idle = await runner.pendingEvents(in: session)
        if idle.contains(.sessionUnavailable) {
            active = nil
            return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
        }
        guard var link = try? store.currentSession(botID: botID) else {
            return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
        }
        if idle.contains(.compacted) {
            try? store.markNeedsFullDelivery(botID: botID, taskID: link.taskID)
            link.needsFullDelivery = true
        }
        guard let input = try? deliveryInput(role, profile, link: link, handoff: nil) else {
            return BotTurnReport(work: work, result: BotTurnResult(outcome: .failed("state unavailable"), reply: ""))
        }
        let payload = BotContextDelivery.payload(for: work, input)
        let result = await runner.send(payload.text, in: session)
        try? await log.record(sent: payload.text, reply: result.reply, compacted: result.events.contains(.compacted),
                              harnessID: session.harnessID, sessionID: session.sessionID, at: now())
        if result.succeeded {
            try? store.markDelivered(botID: botID, taskID: link.taskID, definitionRevision: payload.marks.definitionRevision,
                                     memoryRevision: payload.marks.memoryRevision,
                                     promiseRevision: payload.marks.promiseRevision, full: payload.marks.full)
        }
        if result.events.contains(.compacted) { try? store.markNeedsFullDelivery(botID: botID, taskID: link.taskID) }
        if result.events.contains(.sessionUnavailable) {
            active = nil
            if !result.succeeded { return await replace(.sessionUnavailable, work: work, role: role, previous: nil) }
        }
        return BotTurnReport(work: work, sent: payload.text, result: result, session: session)
    }

    func deliveryInput(_ role: BotRole, _ profile: BotAgentProfile, link: BotSessionLink?,
                       handoff: String?) throws -> BotDeliveryInput {
        BotDeliveryInput(role: role, capabilities: profile.capabilities, link: link,
                         roleCarriedByLaunch: launchedRevision == role.revision,
                         memories: try store.memories(forBot: botID, includingForgotten: true),
                         promises: try store.promises(botID: botID), memoryRevision: try store.memoryRevision(),
                         promiseRevision: try store.promiseRevision(), handoff: handoff)
    }
}

extension BotRunnerSession {
    var target: BotTarget { BotTarget(harnessID: harnessID, accountID: accountID) }
}
