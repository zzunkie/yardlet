import Foundation

extension AppModel {
    @discardableResult
    func switchHarness(of source: SessionRecord, to target: HarnessSwitchTarget) async throws -> SessionRecord {
        guard let current = store.session(source.id), !store.isTemporary(current.id) else { throw HarnessSwitchError.busy }
        if let chain = current.sessionChain, let pending = chain.pending, pending.phase == .prepared,
           chain.entry(pending.originEntryID)?.harness == target.harness {
            return try await cancelHarnessSwitch(of: current.id) ?? current
        }
        guard current.status != .running, current.status != .waitingForApproval, !isRunning(current.id),
              !isHeld(current, by: TaskBlocker.holdingOffRuntimeUse) else { throw HarnessSwitchError.busy }
        if let pending = current.sessionChain?.pending, pending.phase != .prepared { throw HarnessSwitchError.alreadySwitching }
        guard current.harness != target.harness else { throw HarnessSwitchError.sameHarness }
        await detachRuntime(of: current.id, reason: .harnessSwitch)?.value
        await readNativeAppTurns(of: current)
        await flushConversationArchive()
        let archive = (try? await conversationArchive.loadItems(for: current.id)) ?? []
        guard let latest = store.session(current.id), latest.harness == current.harness else { throw HarnessSwitchError.busy }
        let now = Date()
        var chain = latest.sessionChain ?? .starting(from: latest, device: TaskSessionChain.thisDevice, at: now)
        if chain.pending != nil { chain.cancelPrepared(at: now) }
        var returning = chain.returnEntry(for: target, device: TaskSessionChain.thisDevice)
        if let entry = returning, nativeSessionIsGone(entry, workspaceURL: latest.workspaceURL) {
            chain.markSessionGone(entry.id)
            returning = nil
        }
        let boundary = HarnessSwitchContext.boundary(of: archive)
        let changed = await changedFiles(of: latest.id, since: returning?.ranges.last?.endedAt ?? .distantPast)
        let bundle = HarnessSwitchContext.bundle(archive: archive, nativeTurns: [],
                                                 returningAfter: returning?.lastBoundary, changedFiles: changed)
        let envelope = HarnessSwitchContext.envelope(bundle, isReturn: returning != nil, from: latest.harness)
        let options = HarnessSwitchPermissions.options(
            leaving: chain.activeEntry, harness: latest.harness, current: latest.providerOptions,
            to: target.harness, returningTo: returning)
        let entry = try chain.prepareSwitch(
            to: target, workspaceURL: latest.workspaceURL, options: options, boundary: boundary,
            context: envelope.isEmpty ? "" : envelope.text, device: TaskSessionChain.thisDevice,
            originContext: nil, at: now)
        if let index = chain.entries.firstIndex(where: { $0.id == entry.id }) {
            chain.entries[index].carriedStage = HarnessSwitchPermissions.stage(harness: entry.harness,
                                                                               options: entry.providerOptions)
        }
        let prepared = chain
        let updated = try await store.changeSessionChain(id: latest.id) { record in
            record.sessionChain = prepared
            if let entry = prepared.entryInUse { record.use(entry) }
        }
        forgetRuntimeState(of: latest.id)
        followArchiveSegment(of: updated ?? latest)
        return updated ?? latest
    }

    @discardableResult
    func cancelHarnessSwitch(of id: UUID) async throws -> SessionRecord? {
        guard let record = store.session(id) else { return nil }
        guard record.sessionChain?.pending?.phase == .prepared else { return record }
        await detachRuntime(of: id, reason: .harnessSwitch)?.value
        let updated = try await store.changeSessionChain(id: id) { record in
            guard var chain = record.sessionChain, let origin = chain.cancelPrepared(at: Date()) else { return }
            record.sessionChain = chain
            record.use(origin)
        }
        forgetRuntimeState(of: id)
        if let updated { followArchiveSegment(of: updated) }
        return updated
    }

    func harnessSwitchContext(for id: UUID) -> String? {
        guard let pending = store.session(id)?.sessionChain?.pending, pending.phase == .prepared,
              !pending.context.isEmpty else { return nil }
        return pending.context
    }

    func harnessSwitchWillSend(_ id: UUID, sending text: String, person: String) async throws -> String? {
        guard let record = store.session(id), let pending = record.sessionChain?.pending else { return nil }
        guard pending.phase == .prepared else {
            if pending.phase != .sent {
                try await store.changeSessionChain(id: id) { $0.sessionChain?.confirm(at: Date()) }
            }
            return nil
        }
        let send = PendingSwitchSend(
            targetHarness: record.harness,
            targetProviderSessionID: handlesBySessionID[id]?.providerSessionID ?? record.providerSessionID,
            targetStorageLocation: TaskStorageLocation(of: record), clientMessageUUID: UUID().uuidString.lowercased(),
            promptFingerprint: SwitchDeliveryCheck.fingerprint(text), startedAt: Date(), receivedFirstReply: false,
            messageText: person)
        try await store.changeSessionChain(id: id) { record in
            record.sessionChain?.markSent(send)
            record.sessionChain?.noteTargetSession(send.targetProviderSessionID)
        }
        return send.clientMessageUUID
    }

    func harnessSwitchHeard(_ payload: HarnessEventPayload, in id: UUID) {
        guard SwitchDeliveryCheck.confirmsSwitch(payload), let pending = store.session(id)?.sessionChain?.pending,
              pending.phase != .prepared else { return }
        Task { try? await store.changeSessionChain(id: id) { $0.sessionChain?.confirm(at: Date()) } }
    }

    func harnessSwitchTurnEnded(_ id: UUID, as status: SessionStatus, cause: TurnEndCause) async {
        guard let pending = store.session(id)?.sessionChain?.pending else { return }
        if pending.phase == .prepared, status == .failed, cause == .notStarted {
            _ = try? await cancelHarnessSwitch(of: id)
            return
        }
        guard pending.phase == .sent else { return }
        if status == .completed {
            _ = try? await store.changeSessionChain(id: id) { $0.sessionChain?.confirm(at: Date()) }
        } else if status == .failed {
            await harnessSwitchSendFailed(id)
        }
    }

    func harnessSwitchSendFailed(_ id: UUID) async {
        guard let record = store.session(id), let pending = record.sessionChain?.pending else { return }
        switch pending.phase {
        case .prepared:
            _ = try? await cancelHarnessSwitch(of: id)
        case .sent:
            guard let send = pending.send else { return }
            await settleHarnessSwitch(id, as: await harnessSwitchDelivery(of: record, send), restoring: send.messageText)
        case .deliveredWithoutReply, .uncertain:
            return
        }
    }

    func resolveUncertainHarnessSwitch(_ id: UUID, delivered: Bool) async {
        guard let pending = store.session(id)?.sessionChain?.pending, pending.phase == .uncertain else { return }
        await settleHarnessSwitch(id, as: delivered ? .deliveredWithoutReply : .notDelivered,
                                  restoring: pending.send?.messageText)
    }

    func resolvePendingHarnessSwitches() async {
        for record in store.sessions where record.sessionChain != nil {
            followArchiveSegment(of: record)
            guard let pending = record.sessionChain?.pending, pending.phase == .sent, let send = pending.send else { continue }
            await settleHarnessSwitch(record.id, as: await harnessSwitchDelivery(of: record, send), restoring: send.messageText)
        }
    }

    func settleHarnessSwitch(_ id: UUID, as verdict: SwitchDeliveryVerdict, restoring text: String?) async {
        if verdict == .notDelivered { await detachRuntime(of: id, reason: .harnessSwitch)?.value }
        let updated = try? await store.changeSessionChain(id: id) { record in
            guard var chain = record.sessionChain else { return }
            let entry = chain.settle(verdict, at: Date())
            record.sessionChain = chain
            if verdict == .notDelivered, let entry { record.use(entry) }
        }
        guard verdict == .notDelivered, let updated else { return }
        forgetRuntimeState(of: id)
        followArchiveSegment(of: updated)
        let draft = composerDrafts.tasks.draft(for: id)
        if let text, !text.isEmpty, draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft.text = text }
    }

    func followArchiveSegment(of record: SessionRecord) {
        guard let chain = record.sessionChain, chain.spansHarnesses || chain.pending != nil,
              let range = chain.entryInUse?.ranges.last else {
            conversationArchive.startSegment(nil, for: record.id)
            return
        }
        conversationArchive.startSegment(
            ConversationArchiveSegment(afterKey: range.start.itemKey, startedAt: range.startedAt), for: record.id)
    }

    private func forgetRuntimeState(of id: UUID) {
        providerCapabilitiesBySessionID[id] = nil
        forgetModelRestoreError(of: id)
        errorBySessionID.removeValue(forKey: id)
    }

    private func changedFiles(of id: UUID, since date: Date) async -> [String] {
        guard let rewind = fileRewind else { return [] }
        let turns = await rewind.rewindPoints(of: id)
        return TurnScopedChangedFiles.paths(
            from: turns, in: [TaskHandoffRange(start: .start, end: nil, startedAt: date, endedAt: nil)])
    }
}
