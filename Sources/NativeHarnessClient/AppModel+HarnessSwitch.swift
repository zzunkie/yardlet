import Foundation

extension AppModel {
    @discardableResult
    func switchHarness(of source: SessionRecord, to target: HarnessSwitchTarget, permit: HarnessSwitchPermit? = nil,
                       while keeps: (() -> Bool)? = nil) async throws -> SessionRecord {
        guard let current = store.session(source.id), !store.isTemporary(current.id) else { throw HarnessSwitchError.busy }
        let wanted = { keeps?() ?? true }
        guard wanted() else { return current }
        if let chain = current.sessionChain, let pending = chain.pending, pending.phase == .prepared,
           chain.entry(pending.originEntryID)?.harness == target.harness {
            return try await cancelHarnessSwitch(of: current.id, while: wanted) ?? current
        }
        guard let switched = try await prepareSwitch(of: current, to: target, permit: permit, while: wanted) else {
            return store.session(current.id) ?? current
        }
        guard wanted() else { return try await undoSwitch(back: current) }
        return switched
    }

    private func undoSwitch(back previous: SessionRecord) async throws -> SessionRecord {
        do {
            let updated = try await store.changeSessionChain(id: previous.id) { record in
                if let chain = previous.sessionChain {
                    record.sessionChain = chain
                    if let entry = chain.entryInUse { record.use(entry) }
                } else if var chain = record.sessionChain, let origin = chain.cancelPrepared(at: Date()) {
                    record.sessionChain = chain
                    record.use(origin)
                }
            }
            forgetRuntimeState(of: previous.id)
            if let updated { followArchiveSegment(of: updated) }
            return updated ?? previous
        } catch {
            if let draft = composerDrafts.tasks.existingDraft(for: previous.id) {
                draft.plannedSwitch = previous.harness
                draft.plannedSwitchFailed = true
            }
            throw error
        }
    }

    static func withoutPreparedSwitch(_ record: SessionRecord) -> SessionRecord {
        guard var chain = record.sessionChain, chain.pending?.phase == .prepared,
              let origin = chain.cancelPrepared(at: Date()) else { return record }
        var record = record
        record.sessionChain = chain
        record.use(origin)
        return record
    }

    private func prepareSwitch(of current: SessionRecord, to target: HarnessSwitchTarget, permit: HarnessSwitchPermit?,
                               while wanted: () -> Bool) async throws -> SessionRecord? {
        guard isIdleForHarnessSwitch(current) else { throw HarnessSwitchError.busy }
        let base = Self.withoutPreparedSwitch(current)
        if base.sessionChain?.pending != nil { throw HarnessSwitchError.alreadySwitching }
        guard base.harness != target.harness else { throw HarnessSwitchError.sameHarness }
        await detachRuntime(of: current.id, reason: .harnessSwitch)?.value
        if (try? await conversationArchive.isEnrolled(current.id)) == false { noteConversationOpened(current.id) }
        await readNativeAppTurns(of: base, replacing: base.sessionChain != current.sessionChain)
        if current.sessionChain?.pending == nil {
            await readEarlierClaudeTurns(beforeLeaving: current)
            await keepCodexTurnsInTranscript(beforeLeaving: current)
        } else {
            addCodexTurnsToTranscript(ofOrigin: base)
        }
        await flushConversationArchive()
        let archive = (try? await conversationArchive.loadItems(for: current.id)) ?? []
        guard let latest = store.session(current.id), latest.harness == current.harness,
              latest.sessionChain?.pending == current.sessionChain?.pending,
              isIdleForHarnessSwitch(latest), handlesBySessionID[latest.id] == nil else { throw HarnessSwitchError.busy }
        let origin = Self.withoutPreparedSwitch(latest)
        let now = Date()
        var chain = origin.sessionChain ?? .starting(from: origin, device: TaskSessionChain.thisDevice, at: now)
        if let entry = chain.returnEntry(for: target, device: TaskSessionChain.thisDevice),
           await nativeSessionIsGone(entry, workspaceURL: origin.workspaceURL) {
            chain.markSessionGone(entry.id)
        }
        let elevates = chain.activeEntry.map {
            HarnessSwitchPermissions.mayRunWithoutAsking(
                leaving: $0, to: target.harness,
                returningTo: chain.returnEntry(for: target, device: TaskSessionChain.thisDevice))
        } ?? true
        try await prepare(&chain, of: origin, to: target, archive: archive, at: now)
        try await permit?.read().check(elevates: elevates)
        guard let unchanged = store.session(latest.id), unchanged.harness == latest.harness,
              unchanged.providerSessionID == latest.providerSessionID, unchanged.sessionChain == latest.sessionChain,
              isIdleForHarnessSwitch(unchanged), handlesBySessionID[latest.id] == nil else { throw HarnessSwitchError.busy }
        guard wanted() else { return nil }
        return try await adopt(chain, in: unchanged)
    }

    @discardableResult
    func cancelHarnessSwitch(of id: UUID, while keeps: (() -> Bool)? = nil) async throws -> SessionRecord? {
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
        if let keeps, !keeps() { return try await undoSwitch(back: record) }
        return updated
    }

    func harnessSwitchStartsOver(_ session: SessionRecord, after error: any Error) async -> Bool {
        guard let record = store.session(session.id), var chain = record.sessionChain, let pending = chain.pending,
              pending.phase == .prepared, pending.isReturn, chain.entryInUse?.id == pending.targetEntryID,
              let entry = chain.entry(pending.targetEntryID), HarnessSwitchResume.meansSessionGone(error),
              pending.carry != nil || composerDrafts.tasks.existingDraft(for: record.id)?.switchMode == nil else { return false }
        await flushConversationArchive()
        let archive = ((try? await conversationArchive.loadItems(for: record.id)) ?? [])
            .filter { $0.sequence <= pending.boundary.sequence }
        let now = Date()
        let preparedAt = pending.preparedAt
        let mode = pending.carry?.mode ?? .full
        chain.markSessionGone(entry.id)
        chain.cancelPrepared(at: now)
        let target = HarnessSwitchTarget(harness: entry.harness, connection: entry.storage.connection,
                                         scope: entry.storage.scope, runtimeExecutableURL: entry.storage.runtimeExecutableURL)
        guard (try? await prepare(&chain, of: record, to: target, archive: archive, mode: mode, at: preparedAt)) != nil,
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

    func followArchiveSegment(of shown: SessionRecord) {
        let record = Self.withoutPreparedSwitch(shown)
        guard let chain = record.sessionChain, chain.spansHarnesses || chain.pending != nil,
              let range = chain.entryInUse?.ranges.last else {
            conversationArchive.startSegment(nil, for: record.id)
            return
        }
        conversationArchive.startSegment(
            ConversationArchiveSegment(afterKey: range.start.itemKey, startedAt: range.startedAt), for: record.id)
    }

    func savesCodexTranscript(of id: UUID) -> Bool {
        guard let record = store.session(id) else { return true }
        return record.harness == .codex
    }

    func codexRanges(beside state: CodexTaskState, of id: UUID) -> [TaskHandoffRange]? {
        ChainedConversation.codexRanges(in: store.session(id)?.sessionChain, thread: state.thread?.id)
    }

    func codexTranscript(_ state: CodexTaskState, of id: UUID) -> [TranscriptEntry] {
        let ranges = codexRanges(beside: state, of: id)
        return ChainedConversation.snapshot(codex: CodexTranscriptSnapshotProjection.entries(from: state),
                                            keeping: ranges == nil ? [] : transcriptBySessionID[id] ?? [], codexRanges: ranges)
    }

    private func readEarlierClaudeTurns(beforeLeaving record: SessionRecord) async {
        guard record.sessionChain?.spansHarnesses != true else { return }
        while hasEarlierClaudeHistory(record), let tail = claudeTranscriptTailBySessionID[record.id],
              tail.bytes < ClaudeTranscriptTail.leavingBytes,
              (transcriptBySessionID[record.id] ?? []).count < FileTranscriptRepository.limit {
            await readEarlierClaudeHistory(for: record)
            guard claudeTranscriptTailBySessionID[record.id] != tail else { return }
        }
    }

    private func readEarlierCodexTurns(into state: inout CodexTaskState, beforeLeaving record: SessionRecord) async {
        guard let threadID = state.thread?.id, state.thread?.turnsNextCursor != nil,
              let reader = await detachedCodexThreadReader(for: record) else { return }
        for _ in 0..<CodexThreadPaging.pagesBeforeLeaving {
            guard let cursor = state.thread?.turnsNextCursor,
                  CodexTranscriptSnapshotProjection.entries(from: state).count < CodexTranscriptSnapshotProjection.limit,
                  let page = try? await reader.readThreadTurns(threadID: threadID, cursor: cursor,
                                                               limit: CodexThreadPaging.earlierTurns) else { break }
            CodexTaskReducer().mergeTurnPage(page, prepending: true, into: &state)
            guard state.thread?.turnsNextCursor != cursor else { break }
        }
        syncCodexStateToArchive(state, for: record.id, force: true)
    }

    private func keepCodexTurnsInTranscript(beforeLeaving record: SessionRecord) async {
        guard record.harness == .codex, var state = codexPresentationBySessionID[record.id], state.thread != nil else { return }
        await readEarlierCodexTurns(into: &state, beforeLeaving: record)
        if let thread = state.thread { await fileTaskIndex?.record(Self.fileTouches(of: thread, in: record), of: record.id) }
        guard matchingSession(record) != nil, handlesBySessionID[record.id] == nil else { return }
        keepTurns(of: state, inTranscriptOf: record)
        transcriptSnapshots.scheduleSave(transcriptBySessionID[record.id] ?? [], for: record.id)
    }

    private func addCodexTurnsToTranscript(ofOrigin record: SessionRecord) {
        guard record.harness == .codex, let state = codexPresentationBySessionID[record.id],
              let thread = state.thread?.id, thread == record.providerSessionID,
              preparedSwitchOrigin(of: record) != nil, handlesBySessionID[record.id] == nil else { return }
        let codex = ChainedConversation.codexEntries(CodexTranscriptSnapshotProjection.entries(from: state),
                                                     in: ChainedConversation.codexRanges(in: record.sessionChain, thread: thread))
        keepTranscript(ChainedConversation.merged(transcriptBySessionID[record.id] ?? [], codex), of: record)
    }

    func keepCodexTurnsInTranscript(of record: SessionRecord, adding archived: [TranscriptEntry]) {
        guard record.harness == .codex, let state = codexPresentationBySessionID[record.id], state.thread != nil else {
            return keepTranscript(ChainedConversation.merged(archived, transcriptBySessionID[record.id] ?? []), of: record)
        }
        keepTurns(of: state, inTranscriptOf: record, adding: archived)
    }

    private func keepTurns(of state: CodexTaskState, inTranscriptOf record: SessionRecord, adding archived: [TranscriptEntry] = []) {
        let codex = CodexTranscriptSnapshotProjection.entries(from: state)
        let transcript = transcriptBySessionID[record.id] ?? []
        guard !codex.isEmpty else { return keepTranscript(ChainedConversation.merged(archived, transcript), of: record) }
        let ranges = codexRanges(beside: state, of: record.id)
        let others = ranges.map {
            ChainedConversation.otherHarnessEntries(transcript, codexRanges: $0, codexIDs: Set(codex.map(\.id)))
        } ?? []
        keepTranscript(ChainedConversation.merged(ChainedConversation.merged(archived, others),
                                                  ChainedConversation.codexEntries(codex, in: ranges)), of: record)
    }

    private func keepTranscript(_ merged: [TranscriptEntry], of record: SessionRecord) {
        guard merged != transcriptBySessionID[record.id] ?? [] else { return }
        mutateTranscript(for: record.id, publishImmediately: true) { builder in
            builder = TranscriptBuilder(entries: merged, limit: merged.count + 2_000)
        }
        transcriptSnapshots.scheduleSave(merged, for: record.id)
    }

    func restoreChainedHistory(of id: UUID) async {
        guard let record = store.session(id), !store.isTemporary(id) else { return }
        let ranges = ChainedConversation.archivedRanges(in: record.sessionChain,
                                                        otherThan: record.harness == .codex ? .codex : nil,
                                                        session: record.providerSessionID)
        guard !ranges.isEmpty else { return }
        await flushConversationArchive()
        guard let items = try? await conversationArchive.loadItems(for: id) else { return }
        let archived = ChainedConversation.archivedEntries(items, in: ranges)
        let shown = Set((transcriptBySessionID[id] ?? []).map(\.id))
        guard archived.contains(where: { !shown.contains($0.id) }), let current = store.session(id),
              current.harness == record.harness, handlesBySessionID[id] == nil else { return }
        keepCodexTurnsInTranscript(of: current, adding: archived)
    }

    func harnessSwitchTitle(of id: UUID) -> String? {
        store.session(id).flatMap { isChainedAcrossHarnesses($0) ? $0.title : nil }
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

    func isIdleForHarnessSwitch(_ record: SessionRecord) -> Bool {
        record.status != .running && record.status != .waitingForApproval && !isRunning(record.id)
            && !isHeld(record, by: TaskBlocker.holdingOffRuntimeUse)
            && !isHeld(record, by: [.conversationChange, .edit, .shellCommand, .shellOutput, .messageOnItsWay])
    }

    private func prepare(_ chain: inout TaskSessionChain, of record: SessionRecord, to target: HarnessSwitchTarget,
                         archive: [ConversationArchiveItem], mode: HarnessSwitchContextMode = .full,
                         at date: Date) async throws {
        guard let origin = chain.activeEntry else { throw HarnessSwitchError.busy }
        let returning = chain.returnEntry(for: target, device: TaskSessionChain.thisDevice)
        let changed = await changedFiles(of: record.id, since: returning?.ranges.last?.endedAt ?? .distantPast)
        var carried = HarnessSwitchContext.carried(archive: archive, returningAfter: returning?.lastBoundary,
                                                   changedFiles: changed, from: origin.harness, to: target.harness,
                                                   mode: mode, hasYardletTools: hasYardletTools(target.harness))
        carried.carry.imagePaths = await HarnessSwitchImages.inReach(carried.carry.imagePaths)
        let leavingStage = HarnessSwitchPermissions.leavingStage(origin, harness: origin.harness,
                                                                 options: origin.providerOptions)
        let options = HarnessSwitchPermissions.options(
            leaving: origin, harness: origin.harness, current: origin.providerOptions,
            to: target.harness, returningTo: returning)
        let entry = try chain.prepareSwitch(
            to: target, workspaceURL: record.workspaceURL, options: options,
            boundary: HarnessSwitchContext.boundary(of: archive), context: carried.text,
            device: TaskSessionChain.thisDevice, originContext: nil, at: date)
        chain.noteHandoff(carried.text, carry: carried.carry)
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
