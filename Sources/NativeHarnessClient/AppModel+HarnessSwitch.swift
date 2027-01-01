import Foundation

extension AppModel {
    @discardableResult
    func switchHarness(of source: SessionRecord, to target: HarnessSwitchTarget) async throws -> SessionRecord {
        guard var current = store.session(source.id), !store.isTemporary(current.id) else { throw HarnessSwitchError.busy }
        if let pending = current.sessionChain?.pending, pending.phase == .prepared {
            let restored = try await cancelHarnessSwitch(of: current.id) ?? current
            guard restored.harness != target.harness else { return restored }
            current = restored
        }
        guard isIdleForHarnessSwitch(current) else { throw HarnessSwitchError.busy }
        if current.sessionChain?.pending != nil { throw HarnessSwitchError.alreadySwitching }
        guard current.harness != target.harness else { throw HarnessSwitchError.sameHarness }
        await detachRuntime(of: current.id, reason: .harnessSwitch)?.value
        await readNativeAppTurns(of: current)
        await flushConversationArchive()
        let archive = (try? await conversationArchive.loadItems(for: current.id)) ?? []
        guard let latest = store.session(current.id), latest.harness == current.harness, latest.sessionChain?.pending == nil,
              isIdleForHarnessSwitch(latest), handlesBySessionID[latest.id] == nil else { throw HarnessSwitchError.busy }
        let now = Date()
        var chain = latest.sessionChain ?? .starting(from: latest, device: TaskSessionChain.thisDevice, at: now)
        if let entry = chain.returnEntry(for: target, device: TaskSessionChain.thisDevice),
           await nativeSessionIsGone(entry, workspaceURL: latest.workspaceURL) {
            chain.markSessionGone(entry.id)
        }
        try await prepare(&chain, of: latest, to: target, archive: archive, at: now)
        guard let unchanged = store.session(latest.id), unchanged.harness == latest.harness,
              unchanged.providerSessionID == latest.providerSessionID, unchanged.sessionChain == latest.sessionChain,
              isIdleForHarnessSwitch(unchanged), handlesBySessionID[latest.id] == nil else { throw HarnessSwitchError.busy }
        return try await adopt(chain, in: unchanged)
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

    func harnessSwitchStartsOver(_ session: SessionRecord, after error: any Error) async -> Bool {
        guard let record = store.session(session.id), var chain = record.sessionChain, let pending = chain.pending,
              pending.phase == .prepared, pending.isReturn, chain.entryInUse?.id == pending.targetEntryID,
              let entry = chain.entry(pending.targetEntryID), HarnessSwitchResume.meansSessionGone(error) else { return false }
        await flushConversationArchive()
        let archive = ((try? await conversationArchive.loadItems(for: record.id)) ?? [])
            .filter { $0.sequence <= pending.boundary.sequence }
        let now = Date()
        let preparedAt = pending.preparedAt
        chain.markSessionGone(entry.id)
        chain.cancelPrepared(at: now)
        let target = HarnessSwitchTarget(harness: entry.harness, connection: entry.storage.connection,
                                         scope: entry.storage.scope, runtimeExecutableURL: entry.storage.runtimeExecutableURL)
        guard (try? await prepare(&chain, of: record, to: target, archive: archive, at: preparedAt)) != nil,
              chain.pending?.isReturn == false, matchingSession(session) != nil,
              (try? await adopt(chain, in: record)) != nil else { return false }
        return true
    }

    func harnessSwitchContext(for id: UUID) -> String? {
        guard let pending = store.session(id)?.sessionChain?.pending, pending.phase == .prepared,
              !pending.context.isEmpty else { return nil }
        return pending.context
    }

    func harnessSwitchUnsettled(_ id: UUID) -> HarnessSwitchError? {
        switch store.session(id)?.sessionChain?.pending?.phase {
        case .sent?: .alreadySwitching
        case .uncertain?: .deliveryUnknown
        default: nil
        }
    }

    func prepareSessionChainsAtLaunch() {
        for record in store.sessions where record.sessionChain != nil { followArchiveSegment(of: record) }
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

    func isChainedAcrossHarnesses(_ record: SessionRecord) -> Bool {
        guard let chain = record.sessionChain else { return false }
        return chain.spansHarnesses || chain.pending != nil
    }

    func forgetRuntimeState(of id: UUID) {
        providerCapabilitiesBySessionID[id] = nil
        forgetModelRestoreError(of: id)
        errorBySessionID.removeValue(forKey: id)
    }

    private func isIdleForHarnessSwitch(_ record: SessionRecord) -> Bool {
        record.status != .running && record.status != .waitingForApproval && !isRunning(record.id)
            && !isHeld(record, by: TaskBlocker.holdingOffRuntimeUse)
            && !isHeld(record, by: [.conversationChange, .edit, .shellCommand, .shellOutput, .messageOnItsWay])
    }

    private func prepare(_ chain: inout TaskSessionChain, of record: SessionRecord, to target: HarnessSwitchTarget,
                         archive: [ConversationArchiveItem], at date: Date) async throws {
        guard let origin = chain.activeEntry else { throw HarnessSwitchError.busy }
        let returning = chain.returnEntry(for: target, device: TaskSessionChain.thisDevice)
        let changed = await changedFiles(of: record.id, since: returning?.ranges.last?.endedAt ?? .distantPast)
        let bundle = HarnessSwitchContext.bundle(archive: archive, nativeTurns: [],
                                                 returningAfter: returning?.lastBoundary, changedFiles: changed)
        let envelope = HarnessSwitchContext.envelope(bundle, isReturn: returning != nil, from: origin.harness)
        let leavingStage = HarnessSwitchPermissions.leavingStage(origin, harness: origin.harness,
                                                                 options: origin.providerOptions)
        let options = HarnessSwitchPermissions.options(
            leaving: origin, harness: origin.harness, current: origin.providerOptions,
            to: target.harness, returningTo: returning)
        let entry = try chain.prepareSwitch(
            to: target, workspaceURL: record.workspaceURL, options: options,
            boundary: HarnessSwitchContext.boundary(of: archive), context: envelope.isEmpty ? "" : envelope.text,
            device: TaskSessionChain.thisDevice, originContext: nil, at: date)
        if let index = chain.entries.firstIndex(where: { $0.id == entry.id }) {
            chain.entries[index].carriedStage = HarnessSwitchPermissions.stage(
                harness: entry.harness, options: entry.providerOptions) ?? leavingStage
        }
    }

    private func adopt(_ chain: TaskSessionChain, in record: SessionRecord) async throws -> SessionRecord {
        let updated = try await store.changeSessionChain(id: record.id) { record in
            record.sessionChain = chain
            if let entry = chain.entryInUse { record.use(entry) }
        }
        forgetRuntimeState(of: record.id)
        followArchiveSegment(of: updated ?? record)
        return updated ?? record
    }

    private func changedFiles(of id: UUID, since date: Date) async -> [String] {
        guard let rewind = fileRewind else { return [] }
        let turns = await rewind.rewindPoints(of: id)
        return TurnScopedChangedFiles.paths(
            from: turns, in: [TaskHandoffRange(start: .start, end: nil, startedAt: date, endedAt: nil)])
    }
}
