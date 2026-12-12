import Foundation

struct IdleCompactionRun: Equatable {
    var opened = false
    var ended = false
}

extension AppModel {
    func armIdleCompaction(for id: UUID) {
        cancelIdleCompaction(for: id)
        guard IdleCompactionPreference.isOn(in: preferences),
              store.sessions.first(where: { $0.id == id })?.harness == .claudeCode,
              let compacting = adaptersBySessionID[id] as? any HarnessIdleCompacting else { return }
        idleCompactionTimers[id] = Task { [weak self] in
            let armed = await compacting.promptCache(for: id)
            guard let armed, let due = IdleCompaction.fireDate(for: armed) else {
                if !Task.isCancelled { self?.idleCompactionTimers[id] = nil }
                return
            }
            try? await Task.sleep(for: .seconds(max(0, due.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self else { return }
            self.idleCompactionTimers[id] = nil
            await self.fireIdleCompaction(id, armed: armed, due: due)
        }
    }

    func cancelIdleCompaction(for id: UUID) {
        idleCompactionTimers.removeValue(forKey: id)?.cancel()
    }

    func idleCompactionTurnStarted(_ id: UUID) {
        cancelIdleCompaction(for: id)
        idleCompactionRuns.removeValue(forKey: id)
    }

    func idleCompactionEvent(_ payload: HarnessEventPayload,
                             for id: UUID) -> (payload: HarnessEventPayload?, opensTurn: Bool)? {
        guard var run = idleCompactionRuns[id], !run.ended else { return nil }
        var compaction: HarnessContextCompaction
        switch payload {
        case let .contextCompaction(update):
            compaction = update
        case let .error(message, _, _):
            compaction = HarnessContextCompaction(phase: .failed, message: message)
        case let .activityCompleted(activity) where activity.id.hasPrefix(ClaudeEventProjector.commandOutputPrefix):
            return (nil, false)
        default:
            return nil
        }
        compaction.whileIdle = true
        let opensTurn = !run.opened
        run.opened = true
        idleCompactionRuns[id] = run
        if let compactionID = compaction.providerID {
            Task { try? await store.recordIdleCompaction(id: id, compactionID: compactionID) }
        }
        return (.contextCompaction(compaction), opensTurn)
    }

    func fireIdleCompaction(_ id: UUID, armed: ClaudePromptCacheState, due: Date) async {
        guard IdleCompactionPreference.isOn(in: preferences) else { return }
        if let held = idleCompactionHold(id) { return recordIdleCompaction(id, held) }
        guard let compacting = adaptersBySessionID[id] as? any HarnessIdleCompacting else { return }
        let facts = await compacting.idleCompactionFacts(for: id)
        if let skip = IdleCompaction.skip(armed: armed, due: due, now: Date(), facts: facts) {
            return recordIdleCompaction(id, skip.rawValue)
        }
        guard IdleCompactionPreference.isOn(in: preferences) else { return }
        if let held = idleCompactionHold(id) { return recordIdleCompaction(id, held) }
        await compactWhileIdle(id)
    }

    private func idleCompactionHold(_ id: UUID) -> String? {
        guard let task = store.sessions.first(where: { $0.id == id }), task.harness == .claudeCode,
              handlesBySessionID[id] != nil, adaptersBySessionID[id] is any HarnessIdleCompacting else { return "no_runtime" }
        if planLimit(for: task) != nil { return "plan_limit" }
        if continuations.accountSwitchesAfterTurn[id] != nil || isHeld(task, by: TaskBlocker.holdingOffRuntimeUse) { return "account_move" }
        if idleCompactionRuns[id]?.ended == false || accountMoveBlocker(of: task) != nil { return "busy" }
        return nil
    }

    private func compactWhileIdle(_ id: UUID) async {
        guard let adapter = adaptersBySessionID[id], let handle = handlesBySessionID[id] else { return }
        idleCompactionRuns[id] = IdleCompactionRun()
        submissionStartedAt[id] = Date()
        try? await store.updateSession(id: id, status: .running, updatesRecency: false)
        do {
            if let task = store.sessions.first(where: { $0.id == id }) { try checkPlanLimit(task) }
            try await adapter.send(HarnessUserInput(text: "/compact"), to: handle)
            recordIdleCompaction(id, "started")
        } catch {
            guard let run = idleCompactionRuns[id], !run.ended else { return }
            mutateTranscript(for: id, publishImmediately: true) { builder in
                if !run.opened { builder.appendUser("", origin: .provider) }
                builder.apply(.contextCompaction(HarnessContextCompaction(
                    phase: .failed, message: error.localizedDescription, whileIdle: true)))
            }
            await turnEnded(id, as: .ready, cause: .notStarted)
            recordIdleCompaction(id, "not_sent")
        }
    }

    private func recordIdleCompaction(_ id: UUID, _ outcome: String) {
        coordinationLog.record(.init(event: "idle-compaction", task: id.uuidString,
                                     harness: HarnessKind.claudeCode.rawValue, reason: outcome))
    }
}
