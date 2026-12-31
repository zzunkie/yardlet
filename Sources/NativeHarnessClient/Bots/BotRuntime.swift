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
    case leftPrivateForWeb
}

struct BotTurnReport: Equatable, Sendable {
    var work: BotWork
    var sent: String?
    var result: BotTurnResult
    var session: BotRunnerSession?
    var replacement: BotReplacementReason?
    var rolledBack = false
    var notices: [BotMemoryNotice] = []
    var draftDecision: BotSpokenApproval.Decision?
    var quiet = false
}

enum BotRuntimeError: Error, Equatable, Sendable {
    case noActiveDefinition
    case unknownAgent(String)
    case agentCannotReadMailOrCalendar(String)
    case stopped
}

actor BotRuntime {
    nonisolated let botID: String
    let store: BotStateStore
    let runner: any BotRunner
    let log: any BotConversationLog
    let workingFolder: URL
    let now: @Sendable () -> Date
    let turns: BotTurnContexts
    var target: BotTarget
    var pendingTarget: BotTarget?
    var pendingReplacement: BotReplacementReason?
    var active: BotRunnerSession? {
        didSet {
            if active == nil {
                activePolicy = nil
                activeAccess = nil
            }
        }
    }
    var activePolicy: HarnessBotSessionPolicy?
    var activeAccess: BotAccess?
    var launchedRevision: Int?
    var holds: Set<String> = []
    var stopping = false
    var queue = BotWorkQueue()
    var drafts: BotDraftGate?
    var notify: (@Sendable (BotProactiveNotice) -> Void)?
    private var drainTask: Task<Void, Never>?
    private(set) var reports: [BotTurnReport] = []

    init(botID: String, store: BotStateStore, runner: any BotRunner, log: any BotConversationLog, workingFolder: URL,
         target: BotTarget, now: @escaping @Sendable () -> Date = Date.init, turns: BotTurnContexts = .shared) {
        self.botID = botID
        self.turns = turns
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
        var work = work
        if work.kind == .person, work.receivedAt == nil { work.receivedAt = now() }
        queue.enqueue(work)
        guard drainTask == nil else { return }
        drainTask = Task { await self.drain() }
    }

    func untilIdle() async {
        while let task = drainTask { await task.value }
    }

    func hold(_ id: String) { holds.insert(id) }

    func setNotify(_ notify: (@Sendable (BotProactiveNotice) -> Void)?) { self.notify = notify }

    func logTurn(_ work: BotWork, sent: String, result: BotTurnResult, in session: BotRunnerSession) async {
        guard !(result.succeeded && BotProactive.isQuiet(result.reply, for: work)) else { return }
        try? await log.record(sent: sent, reply: result.reply, compacted: result.events.contains(.compacted),
                              harnessID: session.harnessID, sessionID: session.sessionID, at: now())
    }

    func release(_ id: String) {
        holds.remove(id)
        if !queue.isEmpty, drainTask == nil { drainTask = Task { await self.drain() } }
    }

    func stop() async {
        stopping = true
        let session = active
        active = nil
        launchedRevision = nil
        if let session { await runner.stop(session) }
        while let task = drainTask { await task.value }
        stopping = false
    }

    func resumeWork() {
        guard !stopping, !queue.isEmpty, drainTask == nil else { return }
        drainTask = Task { await self.drain() }
    }

    private func drain() async {
        while !stopping, let work = queue.next() {
            if let report = await perform(work) { reports.append(report) }
        }
        drainTask = nil
    }

    enum Reopening { case opened, unavailable, stopped }

    func reopen(_ session: BotRunnerSession, role: BotRole, profile: BotAgentProfile) async -> Reopening {
        if stopping { return .stopped }
        let launch = launch(role, profile, for: session.target)
        do {
            try await runner.resume(session, launch: launch)
        } catch {
            return stopping ? .stopped : .unavailable
        }
        if stopping {
            await runner.stop(session)
            return .stopped
        }
        active = session
        activePolicy = launch.policy
        activeAccess = BotAccess(role.definition)
        launchedRevision = nil
        return .opened
    }

    func stopped(_ work: BotWork, sent: String? = nil) -> BotTurnReport {
        interrupted(work, sent: sent, result: BotTurnResult(outcome: .cancelled, reply: ""))
    }

    func interrupted(_ work: BotWork, sent: String?, result: BotTurnResult) -> BotTurnReport {
        queue.putBack(work)
        return BotTurnReport(work: work, sent: sent,
                             result: BotTurnResult(outcome: .cancelled, reply: result.reply, events: result.events))
    }

    func refusal(_ work: BotWork, _ role: BotRole, on harnessID: String) -> BotTurnReport? {
        guard let profile = runner.profile(for: harnessID) else {
            return BotTurnReport(work: work, result: BotTurnResult(
                outcome: .failed("\(BotRuntimeError.unknownAgent(harnessID))"), reply: ""))
        }
        guard BotAgentFit.canRun(role.definition, on: profile) else {
            return BotTurnReport(work: work, result: BotTurnResult(
                outcome: .failed("\(BotRuntimeError.agentCannotReadMailOrCalendar(harnessID))"), reply: ""))
        }
        return nil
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

    func run(_ work: BotWork) async -> BotTurnReport {
        if stopping { return stopped(work) }
        let role: BotRole
        do { role = try self.role() } catch {
            return BotTurnReport(work: work, result: BotTurnResult(outcome: .failed("\(error)"), reply: ""))
        }
        let link = try? store.currentSession(botID: botID)
        if BotAccess(role.definition).opensWebTools, active.map({ readPrivate($0) }) ?? (link?.readPrivate == true) {
            if let active { await runner.stop(active) }
            active = nil
            pendingReplacement = nil
            return await replace(.leftPrivateForWeb, work: work, role: role, previous: nil)
        }
        if active == nil, let link, let session = link.sessionID {
            let previous = BotTarget(harnessID: link.harnessID, accountID: link.accountID)
            let wantsNew = (previous != target || pendingReplacement == .startFresh) && holds.isEmpty
            if !wantsNew, let profile = runner.profile(for: previous.harnessID) {
                if let refusal = refusal(work, role, on: previous.harnessID) { return refusal }
                let resumed = BotRunnerSession(harnessID: previous.harnessID, accountID: previous.accountID, sessionID: session)
                switch await reopen(resumed, role: role, profile: profile) {
                case .opened: break
                case .stopped: return stopped(work)
                case .unavailable: return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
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
        if let refusal = refusal(work, role, on: session.harnessID) { return refusal }
        guard let profile = runner.profile(for: session.harnessID) else {
            return BotTurnReport(work: work, result: BotTurnResult(outcome: .failed("unknown agent"), reply: ""))
        }
        let access = BotAccess(role.definition)
        if access.opensWebTools, readPrivate(session) {
            await runner.stop(session)
            if active == session { active = nil }
            return await replace(.leftPrivateForWeb, work: work, role: role, previous: nil)
        }
        if activePolicy != BotAgentFit.policy(for: role.definition, on: profile) || activeAccess != access {
            await runner.stop(session)
            active = nil
            switch await reopen(session, role: role, profile: profile) {
            case .opened: break
            case .stopped: return stopped(work)
            case .unavailable: return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
            }
        }
        let idle = await runner.pendingEvents(in: session)
        if stopping { return stopped(work) }
        if idle.contains(.disconnected), !idle.contains(.sessionUnavailable) {
            active = nil
            return await run(again: work, role: role)
        }
        if idle.contains(.sessionUnavailable) {
            active = nil
            return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
        }
        guard var link = try? store.currentSession(botID: botID) else {
            return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
        }
        if access.readsMailOrCalendar, !link.readPrivate {
            do { try store.markReadPrivate(botID: botID, taskID: link.taskID) } catch {
                return BotTurnReport(work: work, result: BotTurnResult(outcome: .failed("state unavailable"), reply: ""))
            }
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
        if stopping { return interrupted(work, sent: payload.text, result: result) }
        await logTurn(work, sent: payload.text, result: result, in: session)
        if result.succeeded {
            try? store.markDelivered(botID: botID, taskID: link.taskID, definitionRevision: payload.marks.definitionRevision,
                                     memoryRevision: payload.marks.memoryRevision,
                                     promiseRevision: payload.marks.promiseRevision, full: payload.marks.full)
            try? store.markCallsRead(payload.marks.callIDs)
        }
        if result.events.contains(.compacted) { try? store.markNeedsFullDelivery(botID: botID, taskID: link.taskID) }
        if result.events.contains(.sessionUnavailable) {
            active = nil
            if !result.succeeded { return await replace(.sessionUnavailable, work: work, role: role, previous: nil) }
        } else if result.events.contains(.disconnected), active == session {
            active = nil
            launchedRevision = nil
        }
        return BotTurnReport(work: work, sent: payload.text, result: result, session: session)
    }

    private func run(again work: BotWork, role: BotRole) async -> BotTurnReport {
        if stopping { return stopped(work) }
        launchedRevision = nil
        guard let link = try? store.currentSession(botID: botID), let id = link.sessionID,
              let profile = runner.profile(for: link.harnessID) else {
            return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
        }
        if let refusal = refusal(work, role, on: link.harnessID) { return refusal }
        let resumed = BotRunnerSession(harnessID: link.harnessID, accountID: link.accountID, sessionID: id)
        switch await reopen(resumed, role: role, profile: profile) {
        case .opened: return await continueTurn(work, in: resumed, role: role)
        case .stopped: return stopped(work)
        case .unavailable: return await replace(.sessionUnavailable, work: work, role: role, previous: nil)
        }
    }

    private func readPrivate(_ session: BotRunnerSession) -> Bool {
        guard let link = try? store.currentSession(botID: botID) else { return true }
        return link.readPrivate || link.sessionID != session.sessionID
    }

    func deliveryInput(_ role: BotRole, _ profile: BotAgentProfile, link: BotSessionLink?,
                       handoff: String?) throws -> BotDeliveryInput {
        BotDeliveryInput(role: role, capabilities: profile.capabilities, link: link,
                         roleCarriedByLaunch: launchedRevision == role.revision,
                         memories: try store.memories(forBot: botID, includingForgotten: true),
                         promises: try store.promises(botID: botID), memoryRevision: try store.memoryRevision(),
                         promiseRevision: try store.promiseRevision(), handoff: handoff,
                         calls: try store.unreadCalls(in: conversation))
    }
}

extension BotRuntime {
    nonisolated var conversation: BotParty { .bot(botID, name: "") }
}

extension BotRunnerSession {
    var target: BotTarget { BotTarget(harnessID: harnessID, accountID: accountID) }
}
