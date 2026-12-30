import Foundation

struct BotTransferSummary: Equatable, Sendable {
    enum Part: String, Equatable, Sendable {
        case definition, memories, openPromises, recentActivity, topics, recentConversation
        case harnessCompactionSummaries, harnessBuiltInMemory
    }

    var fromVendor: String?
    var toVendor: String
    var memoryCount: Int
    var openPromiseCount: Int
    var activityDays = Int(BotSessionHandoff.activityWindow / 86_400)
    var carried: [Part] = [.definition, .memories, .openPromises, .recentActivity, .topics, .recentConversation]
    var leftBehind: [Part] = [.harnessCompactionSummaries, .harnessBuiltInMemory]
}

enum BotSwitchRequest: Equatable, Sendable {
    case unchanged
    case scheduled
    case needsConfirmation(BotTransferSummary)
}

extension BotRuntime {
    func changeAgent(to newTarget: BotTarget) throws -> BotSwitchRequest {
        guard let profile = runner.profile(for: newTarget.harnessID) else {
            throw BotRuntimeError.unknownAgent(newTarget.harnessID)
        }
        guard BotAgentFit.canRun(try role().definition, on: profile) else {
            throw BotRuntimeError.agentCannotReadMailOrCalendar(newTarget.harnessID)
        }
        let current = try currentTarget()
        guard newTarget != current else {
            target = newTarget
            pendingTarget = nil
            if pendingReplacement == .agentChanged { pendingReplacement = nil }
            return .unchanged
        }
        let fromVendor = current.flatMap { runner.profile(for: $0.harnessID)?.vendor }
        let confirmed = try store.confirmedVendors(botID: botID).union(fromVendor.map { [$0] } ?? [])
        if let fromVendor, profile.vendor != fromVendor, !confirmed.contains(profile.vendor) {
            pendingTarget = newTarget
            let memories = try store.memories(forBot: botID).filter { $0.status == .active }.count
            let promises = try store.promises(botID: botID, statuses: [.open]).count
            return .needsConfirmation(BotTransferSummary(fromVendor: fromVendor, toVendor: profile.vendor,
                                                         memoryCount: memories, openPromiseCount: promises))
        }
        target = newTarget
        pendingTarget = nil
        pendingReplacement = .agentChanged
        return .scheduled
    }

    func confirmTransfer() throws -> Bool {
        guard let pending = pendingTarget, let profile = runner.profile(for: pending.harnessID) else { return false }
        guard BotAgentFit.canRun(try role().definition, on: profile) else {
            pendingTarget = nil
            throw BotRuntimeError.agentCannotReadMailOrCalendar(pending.harnessID)
        }
        try store.confirmVendor(profile.vendor, botID: botID)
        target = pending
        pendingTarget = nil
        pendingReplacement = .agentChanged
        return true
    }

    func startFresh() {
        pendingReplacement = .startFresh
    }

    var waitingReplacement: BotReplacementReason? { pendingReplacement }

    private func currentTarget() throws -> BotTarget? {
        if let active { return active.target }
        return try store.currentSession(botID: botID).map { BotTarget(harnessID: $0.harnessID, accountID: $0.accountID) }
    }

    func replace(_ reason: BotReplacementReason, work: BotWork, role: BotRole,
                 previous: BotRunnerSession?) async -> BotTurnReport {
        if stopping { return stopped(work) }
        let wanted = target
        if var refused = refusal(work, role, on: wanted.harnessID) {
            refused.replacement = reason
            return refused
        }
        guard let profile = runner.profile(for: wanted.harnessID) else {
            return BotTurnReport(work: work, result: BotTurnResult(outcome: .failed("unknown agent"), reply: ""),
                                 replacement: reason)
        }
        let candidate: BotRunnerSession
        let opening = launch(role, profile, for: wanted)
        do {
            candidate = try await runner.start(opening)
        } catch {
            return await rollBack(reason, work: work, role: role, previous: previous,
                                  failure: BotTurnResult(outcome: .failed("\(error)"), reply: ""))
        }
        if stopping {
            await runner.stop(candidate)
            return stopped(work)
        }
        let savedLaunch = launchedRevision
        launchedRevision = profile.capabilities.separateInstructions ? role.revision : nil
        let history = (try? await log.items()) ?? []
        if stopping {
            await runner.stop(candidate)
            launchedRevision = savedLaunch
            return stopped(work)
        }
        let handoff = reason == .firstSession && history.isEmpty ? nil : handoffText(role, history: history)
        let access = BotAccess(role.definition)
        let carriesPrivate = access.readsMailOrCalendar || handoff != nil && !access.opensWebTools && privateCut() != nil
        guard let input = try? deliveryInput(role, profile, link: nil, handoff: handoff) else {
            await runner.stop(candidate)
            launchedRevision = savedLaunch
            return BotTurnReport(work: work, result: BotTurnResult(outcome: .failed("state unavailable"), reply: ""))
        }
        let payload = BotContextDelivery.payload(for: work, input)
        let result = await runner.send(payload.text, in: candidate)
        if stopping {
            await runner.stop(candidate)
            launchedRevision = savedLaunch
            return interrupted(work, sent: payload.text, result: result)
        }
        guard result.succeeded, !result.events.contains(.sessionUnavailable),
              !result.events.contains(.disconnected) else {
            await runner.stop(candidate)
            launchedRevision = savedLaunch
            return await rollBack(reason, work: work, role: role, previous: previous, failure: result, sent: payload.text)
        }
        try? await log.record(sent: payload.text, reply: result.reply, compacted: result.events.contains(.compacted),
                              harnessID: candidate.harnessID, sessionID: candidate.sessionID, at: now())
        let link = BotSessionLink(botID: botID, taskID: UUID().uuidString, harnessID: candidate.harnessID,
                                  accountID: candidate.accountID, sessionID: candidate.sessionID,
                                  lastDeliveredDefinitionRevision: payload.marks.definitionRevision,
                                  lastDeliveredMemoryRevision: payload.marks.memoryRevision,
                                  lastDeliveredPromiseRevision: payload.marks.promiseRevision,
                                  needsFullDelivery: result.events.contains(.compacted), updatedAt: now(),
                                  readPrivate: carriesPrivate)
        do {
            try store.linkSession(link)
            try store.confirmVendor(profile.vendor, botID: botID)
            try store.recordActivity(botID: botID, kind: "session.opened", summary: reason.rawValue)
        } catch {
            await runner.stop(candidate)
            launchedRevision = savedLaunch
            return await rollBack(reason, work: work, role: role, previous: previous,
                                  failure: BotTurnResult(outcome: .failed("\(error)"), reply: ""), sent: payload.text)
        }
        if let previous, previous != candidate { await runner.stop(previous) }
        pendingReplacement = nil
        let report = BotTurnReport(work: work, sent: payload.text, result: result, session: candidate, replacement: reason)
        if stopping {
            await runner.stop(candidate)
            active = nil
            return report
        }
        active = candidate
        activePolicy = opening.policy
        activeAccess = BotAccess(role.definition)
        return report
    }

    private func rollBack(_ reason: BotReplacementReason, work: BotWork, role: BotRole, previous: BotRunnerSession?,
                          failure: BotTurnResult, sent: String? = nil) async -> BotTurnReport {
        if stopping { return interrupted(work, sent: sent, result: failure) }
        guard reason == .agentChanged || reason == .startFresh else {
            return BotTurnReport(work: work, sent: sent, result: failure, replacement: reason)
        }
        pendingReplacement = nil
        var session = previous
        if let previous, !(runner.profile(for: previous.harnessID).map { BotAgentFit.canRun(role.definition, on: $0) } ?? false) {
            await runner.stop(previous)
            if active == previous { active = nil }
            if stopping { return interrupted(work, sent: sent, result: failure) }
            return BotTurnReport(work: work, sent: sent, result: failure, replacement: reason)
        }
        if session == nil, let link = try? store.currentSession(botID: botID), let id = link.sessionID,
           let profile = runner.profile(for: link.harnessID), BotAgentFit.canRun(role.definition, on: profile) {
            let resumed = BotRunnerSession(harnessID: link.harnessID, accountID: link.accountID, sessionID: id)
            switch await reopen(resumed, role: role, profile: profile) {
            case .opened: session = resumed
            case .stopped: return interrupted(work, sent: sent, result: failure)
            case .unavailable: break
            }
        }
        guard let session else { return BotTurnReport(work: work, sent: sent, result: failure, replacement: reason) }
        target = session.target
        if active != session { active = session }
        var report = await continueTurn(work, in: session, role: role)
        report.replacement = reason
        report.rolledBack = true
        return report
    }

    private func handoffText(_ role: BotRole, history: [ConversationArchiveItem]) -> String {
        let window = now().addingTimeInterval(-BotSessionHandoff.activityWindow)
        let cut = BotAccess(role.definition).opensWebTools ? privateCut() : nil
        let input = BotSessionHandoff.Input(role: role,
                                            memories: (try? store.memories(forBot: botID)) ?? [],
                                            promises: (try? store.promises(botID: botID, statuses: [.open])) ?? [],
                                            activity: ((try? store.activity(botID: botID, since: window)) ?? [])
                                                .filter { item in cut.map { item.timestamp > $0 } ?? true },
                                            conversation: history.filter { item in cut.map { item.timestamp > $0 } ?? true },
                                            now: now())
        return BotSessionHandoff.bundle(input).renderedText
    }

    private func privateCut() -> Date? {
        guard let links = try? store.sessionLinks(botID: botID) else { return now() }
        return links.filter(\.readPrivate).map { $0.retiredAt ?? now() }.max()
    }
}
