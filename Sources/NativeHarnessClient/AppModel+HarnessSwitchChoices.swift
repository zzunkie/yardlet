import Foundation

extension AppModel {
    func hasAnotherHarness(than session: SessionRecord) -> Bool {
        runtimeSelections.newTaskDescriptors.contains { $0.id != session.harness }
    }

    func harnessSwitchChoices(for record: SessionRecord, state: HarnessHandoffState) -> [HarnessSwitchChoice] {
        let working = state.stage == .planned || state.stage == .none ? record.harness : state.origin
        var kinds = runtimeSelections.newTaskDescriptors.map(\.id)
        for kind in [state.origin, record.harness].reversed() where !kinds.contains(kind) { kinds.insert(kind, at: 0) }
        return kinds.map { kind in
            let account = connections.choice(for: kind, connection: harnessSwitchConnection(kind, for: record))
            return HarnessSwitchChoice.make(harness: kind, metrics: account.quotas, needsLogin: account.needsLogin,
                                            isNow: kind == working, isCurrent: kind == record.harness)
        }
    }

    func harnessSwitchConnection(_ harness: HarnessKind, for record: SessionRecord) -> ProviderConnection? {
        if harness == record.harness { return record.connection }
        if let entry = returnEntry(harness, in: record) { return entry.storage.connection }
        return connections.selected(for: harness)
    }

    private func returnEntry(_ harness: HarnessKind, in record: SessionRecord) -> TaskSessionEntry? {
        record.sessionChain?.entries.last {
            $0.harness == harness && $0.device == TaskSessionChain.thisDevice && $0.sessionGone != true
                && $0.providerSessionID != nil
        }
    }

    func harnessSwitchTarget(_ harness: HarnessKind, for record: SessionRecord) -> HarnessSwitchTarget? {
        let selected = runtimeSelections.selectedURL(for: harness)
        if let entry = returnEntry(harness, in: record) {
            return HarnessSwitchTarget(harness: harness, connection: entry.storage.connection, scope: entry.storage.scope,
                                       runtimeExecutableURL: selected ?? entry.storage.runtimeExecutableURL)
        }
        guard let selected else { return nil }
        return HarnessSwitchTarget(harness: harness, connection: connections.selected(for: harness),
                                   runtimeExecutableURL: selected)
    }

    func chooseHarnessForNextMessage(_ harness: HarnessKind, in id: UUID, permit: HarnessSwitchPermit? = nil) async throws {
        try await checkHarnessSwitch(to: harness, in: id, for: permit)
        guard let record = store.session(id) else { return }
        guard composerDrafts.tasks.existingDraft(for: id)?.startsPlannedSwitch == true else {
            return try await chooseNextHarness(harness, in: id, permit: permit)
        }
        guard record.harness == harness else { throw HarnessSwitchError.busy }
        endPlannedHarnessSwitch(id)
    }

    private func chooseNextHarness(_ harness: HarnessKind, in id: UUID, permit: HarnessSwitchPermit?) async throws {
        guard store.session(id) != nil else { return }
        let draft = composerDrafts.tasks.draft(for: id)
        let retries = draft.plannedSwitchFailed && !draft.startsPlannedSwitch
        if retries {
            draft.dropsFailedSwitch = false
            draft.startsPlannedSwitch = true
        }
        defer {
            if retries {
                draft.dropsFailedSwitch = nil
                draft.startsPlannedSwitch = false
                scheduleFollowUpDrain(for: id)
                scheduleShellDelivery(for: id)
            }
        }
        do {
            try await retakeHarnessSwitchSend(id)
            guard let record = store.session(id) else { return }
            try await choose(harness, for: record, draft: draft, permit: permit)
        } catch {
            if draft.plannedSwitch != nil { draft.plannedSwitchFailed = true }
            throw error
        }
    }

    private func choose(_ harness: HarnessKind, for record: SessionRecord, draft: TaskComposerDraft,
                        permit: HarnessSwitchPermit?) async throws {
        let id = record.id
        let keeps: (() -> Bool)? = draft.dropsFailedSwitch != nil ? { draft.dropsFailedSwitch == false }
            : draft.plannedSwitch == harness ? { draft.plannedSwitch == harness } : nil
        if let chain = record.sessionChain, let pending = chain.pending, pending.phase == .prepared,
           chain.entry(pending.originEntryID)?.harness == harness {
            _ = try await cancelHarnessSwitch(of: id, while: keeps)
            if let keeps, !keeps() {
                if draft.dropsFailedSwitch == true { letGoOfPlannedSwitch(id) }
                return
            }
            draft.switchMode = nil
            letGoOfPlannedSwitch(id)
            return
        }
        if let pending = record.sessionChain?.pending, pending.phase != .prepared {
            draft.clearPlannedSwitch()
            throw harnessSwitchUnsettled(id) ?? .alreadySwitching
        }
        guard record.harness != harness else {
            letGoOfPlannedSwitch(id)
            return
        }
        guard let target = harnessSwitchTarget(harness, for: record) else { throw HarnessSwitchError.busy }
        guard isIdleForHarnessSwitch(record) else {
            if draft.plannedSwitchFailed { throw HarnessSwitchError.busy }
            if draft.plannedSwitch != harness || draft.plannedSwitchPermit != nil { draft.plannedSwitchPermit = permit }
            draft.plannedSwitch = harness
            scheduleShellDelivery(for: id)
            return
        }
        try await switchHarness(of: record, to: target, permit: permit, while: keeps)
        if let keeps, !keeps() {
            if draft.dropsFailedSwitch == true { letGoOfPlannedSwitch(id) }
            return
        }
        draft.switchMode = nil
        draft.clearPlannedSwitch()
        scheduleFollowUpDrain(for: id)
        scheduleShellDelivery(for: id)
    }

    func endPlannedHarnessSwitch(_ id: UUID) {
        guard let draft = composerDrafts.tasks.existingDraft(for: id),
              draft.plannedSwitch != nil || draft.plannedSwitchFailed else { return }
        guard draft.dropsFailedSwitch == nil else {
            draft.dropsFailedSwitch = true
            return
        }
        letGoOfPlannedSwitch(id)
    }

    private func letGoOfPlannedSwitch(_ id: UUID) {
        guard let draft = composerDrafts.tasks.existingDraft(for: id),
              draft.plannedSwitch != nil || draft.plannedSwitchFailed else { return }
        draft.clearPlannedSwitch()
        scheduleFollowUpDrain(for: id)
        scheduleShellDelivery(for: id)
    }

    func startPlannedHarnessSwitchSoon(_ id: UUID) {
        guard let draft = composerDrafts.tasks.existingDraft(for: id), draft.plannedSwitch != nil,
              !draft.plannedSwitchFailed, !draft.startsPlannedSwitch, let record = store.session(id) else { return }
        guard isIdleForHarnessSwitch(record) else {
            if isHeld(record, by: [.shellOutput]) { scheduleShellDelivery(for: id) }
            return
        }
        draft.startsPlannedSwitch = true
        Task { [weak self] in
            await self?.followUps.changeSettings(of: id) {
                await self?.startPlannedHarnessSwitch(in: id, draft: draft) ?? false
            }
            draft.startsPlannedSwitch = false
            self?.scheduleFollowUpDrain(for: id)
            self?.scheduleShellDelivery(for: id)
        }
    }

    func waitsForPlannedSwitch(_ id: UUID) -> Bool {
        composerDrafts.tasks.existingDraft(for: id).map { $0.plannedSwitch != nil || $0.startsPlannedSwitch } ?? false
    }

    private func startPlannedHarnessSwitch(in id: UUID, draft: TaskComposerDraft) async -> Bool {
        guard let harness = draft.plannedSwitch, let record = store.session(id), isIdleForHarnessSwitch(record) else { return true }
        let planned = draft.plannedSwitchID, permit = draft.plannedSwitchPermit
        do {
            try await checkHarnessSwitch(to: harness, in: id, for: permit)
        } catch {
            guard draft.plannedSwitchID == planned else { return true }
            draft.plannedSwitchFailed = true
            draft.notice = error.localizedDescription
            return false
        }
        guard draft.plannedSwitchID == planned else { return true }
        do {
            try await chooseNextHarness(harness, in: id, permit: permit)
            return true
        } catch {
            draft.notice = error.localizedDescription
            return false
        }
    }

    func chooseHarnessSwitchMode(_ mode: HarnessSwitchContextMode, for id: UUID) -> Task<Void, any Error> {
        composerDrafts.tasks.draft(for: id).switchMode = mode
        return Task { try await setHarnessSwitchMode(mode, for: id) }
    }

    func applyChosenHarnessSwitchMode(_ id: UUID) async throws {
        guard let chosen = composerDrafts.tasks.existingDraft(for: id)?.switchMode,
              let pending = store.session(id)?.sessionChain?.pending, pending.phase == .prepared else { return }
        if let carry = pending.carry, carry.mode != chosen {
            do {
                try await setHarnessSwitchMode(chosen, for: id)
            } catch {
                throw HarnessSwitchError.modeNotSaved
            }
        }
        guard store.session(id)?.sessionChain?.pending?.carry?.mode == chosen else { throw HarnessSwitchError.modeNotSaved }
    }

    func setHarnessSwitchMode(_ mode: HarnessSwitchContextMode, for id: UUID) async throws {
        var failure: (any Error)?
        await followUps.changeSettings(of: id) {
            do {
                try await changeHarnessSwitchMode(mode, for: id)
                return true
            } catch {
                failure = error
                return false
            }
        }
        if let failure { throw failure }
    }

    private func changeHarnessSwitchMode(_ mode: HarnessSwitchContextMode, for id: UUID) async throws {
        guard let pending = store.session(id)?.sessionChain?.pending, pending.phase == .prepared,
              let carry = pending.carry, carry.mode != mode else { return }
        await flushConversationArchive()
        let archive = ((try? await conversationArchive.loadItems(for: id)) ?? [])
            .filter { $0.sequence <= pending.boundary.sequence }
        var carried = HarnessSwitchContext.carried(
            archive: archive, returningAfter: carry.returningAfter, changedFiles: carry.changedFiles,
            from: carry.origin, to: carry.target, mode: mode, hasYardletTools: hasYardletTools(carry.target))
        carried.carry.imagePaths = await HarnessSwitchImages.inReach(carried.carry.imagePaths)
        let chosen = carried
        try await store.changeSessionChain(id: id) { record in
            guard record.sessionChain?.pending?.preparedAt == pending.preparedAt else { return }
            record.sessionChain?.noteHandoff(chosen.text, carry: chosen.carry)
        }
    }

    func harnessSwitchImages(for id: UUID) -> [URL] {
        guard let pending = store.session(id)?.sessionChain?.pending, pending.phase == .prepared,
              let carry = pending.carry else { return [] }
        let takesImages = providerCapabilitiesBySessionID[id]?.acceptsImageInput
        return HarnessSwitchImages.toAttach(carry.reattachedImages(negotiated: takesImages))
    }

    func hasYardletTools(_ harness: HarnessKind) -> Bool {
        agentTools != nil && AgentToolInjectionRoute.route(for: harness) != nil
    }

    @discardableResult
    func keepHarnessSwitch(_ id: UUID) async -> HarnessSwitchSettlement {
        await resolveUncertainHarnessSwitch(id, delivered: true)
    }

    @discardableResult
    func undoHarnessSwitch(_ id: UUID) async -> HarnessSwitchSettlement {
        await resolveUncertainHarnessSwitch(id, delivered: false)
    }
}
