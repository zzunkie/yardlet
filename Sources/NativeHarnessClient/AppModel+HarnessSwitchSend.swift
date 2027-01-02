import Foundation

enum HarnessSwitchSettlement: Equatable {
    case settled
    case busy
    case gone
    case notSaved
}

extension AppModel {
    func harnessSwitchWillSend(_ id: UUID, sending text: String, person: CodexComposerDraft,
                               entryID: UUID? = nil, returning place: UnsentMessagePlace = .composer) async throws -> String? {
        guard let record = store.session(id), let pending = record.sessionChain?.pending else { return nil }
        switch pending.phase {
        case .sent:
            throw HarnessSwitchError.alreadySwitching
        case .uncertain:
            throw HarnessSwitchError.deliveryUnknown
        case .deliveredWithoutReply:
            if let sent = pending.send?.messageText,
               SwitchDeliveryCheck.fingerprint(sent) == SwitchDeliveryCheck.fingerprint(person.text) {
                throw HarnessSwitchError.alreadyDelivered
            }
            try await store.changeSessionChain(id: id) { $0.sessionChain?.confirm(at: Date()) }
            return nil
        case .prepared:
            break
        }
        let send = PendingSwitchSend(
            targetHarness: record.harness,
            targetProviderSessionID: handlesBySessionID[id]?.providerSessionID ?? record.providerSessionID,
            targetStorageLocation: TaskStorageLocation(of: record), clientMessageUUID: UUID().uuidString.lowercased(),
            promptFingerprint: SwitchDeliveryCheck.fingerprint(text), startedAt: Date(), receivedFirstReply: false,
            messageText: person.text, transcriptEntryID: entryID, message: person,
            returnsToQueue: place == .queue ? true : nil)
        continuations.switchChecks.removeValue(forKey: id)
        try await store.changeSessionChain(id: id) { record in
            record.sessionChain?.markSent(send)
            record.sessionChain?.noteTargetSession(send.targetProviderSessionID)
        }
        return send.clientMessageUUID
    }

    func takeBackHarnessSwitchSend(_ id: UUID, sent clientMessageUUID: String?) async {
        guard let clientMessageUUID, store.session(id) != nil else { return }
        composerDrafts.tasks.draft(for: id).untakenSwitchSend = clientMessageUUID
        do {
            try await retakeHarnessSwitchSend(id)
        } catch {
            composerDrafts.tasks.existingDraft(for: id)?.notice = error.localizedDescription
        }
    }

    func retakeHarnessSwitchSend(_ id: UUID) async throws {
        guard let draft = composerDrafts.tasks.existingDraft(for: id), let sent = draft.untakenSwitchSend else { return }
        if store.session(id)?.sessionChain?.pending?.send?.clientMessageUUID == sent {
            try await store.changeSessionChain(id: id) { $0.sessionChain?.takeBackSend(sent) }
        }
        if draft.untakenSwitchSend == sent { draft.untakenSwitchSend = nil }
    }

    func sendRefusal(for session: SessionRecord, queueing: Bool) -> TaskSendRefusal? {
        let refusal = sendRefusal(for: session)
        guard queueing else { return refusal }
        if case .switchUnsettled? = refusal { return refusal }
        return nil
    }

    func harnessSwitchHoldsChanges(_ session: SessionRecord) -> String? {
        let current = store.session(session.id) ?? session
        if let refusal = sendRefusal(for: current) { return refusal.message }
        guard current.sessionChain?.pending != nil else { return nil }
        return L10n.string("Send a message to finish switching to this AI first.")
    }

    func harnessSwitchIsPending(_ session: SessionRecord) -> Bool {
        (store.session(session.id) ?? session).sessionChain?.pending != nil
    }

    func harnessSwitchOwnTurns(of session: SessionRecord) -> HarnessSwitchOwnTurns {
        let current = store.session(session.id) ?? session
        return HarnessSwitchOwnTurns(chain: current.sessionChain, harness: current.harness,
                                     providerSessionID: current.providerSessionID,
                                     thread: codexPresentationBySessionID[session.id]?.thread)
    }

    func harnessSwitchAllowsEdit(of session: SessionRecord, turnAt date: Date?) -> Bool {
        guard let chain = store.session(session.id)?.sessionChain, chain.spansHarnesses else { return true }
        return chain.entryInUse?.ranges.last?.allowsChange(ofTurnAt: date, inWholeSeconds: session.harness == .codex) ?? false
    }

    func harnessSwitchRefusesEdit(of session: SessionRecord, turnAt date: Date?) -> String? {
        if let message = harnessSwitchHoldsChanges(session) { return message }
        return harnessSwitchAllowsEdit(of: session, turnAt: date) ? nil : L10n.string("This message can no longer be edited.")
    }

    func harnessSwitchSendWasReturned(_ id: UUID) async -> Bool {
        await harnessSwitchSendFailed(id, restoresDraft: false) == .notDelivered
    }

    func harnessSwitchHeard(_ payload: HarnessEventPayload, in id: UUID) {
        guard SwitchDeliveryCheck.confirmsSwitch(payload), let pending = store.session(id)?.sessionChain?.pending,
              pending.phase == .sent else { return }
        Task { try? await store.changeSessionChain(id: id) { $0.sessionChain?.confirm(at: Date()) } }
    }

    func harnessSwitchTurnEnded(_ id: UUID, as status: SessionStatus, cause: TurnEndCause) async {
        guard let pending = store.session(id)?.sessionChain?.pending else { return }
        if pending.phase == .prepared {
            if status == .failed, cause == .notStarted { _ = try? await cancelHarnessSwitch(of: id) }
            return
        }
        guard status != .running, status != .waitingForApproval else { return }
        guard status == .completed || status == .ready && store.session(id)?.completionState == .completed else {
            guard pending.phase == .sent, let sent = pending.send?.clientMessageUUID,
                  composerDrafts.tasks.existingDraft(for: id)?.untakenSwitchSend != sent else { return }
            await harnessSwitchSendFailed(id)
            return
        }
        _ = try? await store.changeSessionChain(id: id) { $0.sessionChain?.confirm(at: Date()) }
        scheduleFollowUpDrain(for: id)
        scheduleShellDelivery(for: id)
    }

    @discardableResult
    func harnessSwitchSendFailed(_ id: UUID, restoresDraft: Bool = true) async -> SwitchDeliveryVerdict? {
        let phase = store.session(id)?.sessionChain?.pending?.phase
        if phase == .prepared {
            _ = try? await cancelHarnessSwitch(of: id)
            return .notDelivered
        }
        if let check = continuations.switchChecks[id] { return await check.value }
        guard phase == .sent, let record = store.session(id), let send = record.sessionChain?.pending?.send else { return nil }
        let check = Task { await checkHarnessSwitch(record, send, restoresDraft: restoresDraft) }
        continuations.switchChecks[id] = check
        return await check.value
    }

    private func checkHarnessSwitch(_ record: SessionRecord, _ send: PendingSwitchSend,
                                    restoresDraft: Bool) async -> SwitchDeliveryVerdict? {
        let verdict = await harnessSwitchDelivery(of: record, send)
        guard let pending = store.session(record.id)?.sessionChain?.pending, pending.phase == .sent,
              pending.send?.clientMessageUUID == send.clientMessageUUID else { return nil }
        switch await settleHarnessSwitch(record.id, pending, as: verdict, restoring: restoresDraft ? send.messageText : nil,
                                         to: send.returnsToQueue == true ? .queue : .composer) {
        case .settled, .notSaved: return verdict
        case .busy, .gone: return nil
        }
    }

    func resolveUncertainHarnessSwitch(_ id: UUID, delivered: Bool) async -> HarnessSwitchSettlement {
        guard let pending = store.session(id)?.sessionChain?.pending, pending.phase == .uncertain else { return .gone }
        let draft = composerDrafts.tasks.draft(for: id)
        guard !draft.settlesSwitch else { return .busy }
        draft.clearPlannedSwitch()
        let settled = await settleHarnessSwitch(id, pending, as: delivered ? .deliveredWithoutReply : .notDelivered,
                                                restoring: pending.send?.messageText)
        if settled == .notSaved { draft.notice = L10n.string("Yardlet couldn't save your answer. Choose again.") }
        return settled
    }

    func resolvePendingHarnessSwitches() async {
        for record in store.sessions {
            guard let pending = record.sessionChain?.pending, pending.phase == .sent, let send = pending.send else { continue }
            await settleHarnessSwitch(record.id, pending, as: await harnessSwitchDelivery(of: record, send),
                                      restoring: send.messageText, to: send.returnsToQueue == true ? .queue : .composer)
        }
    }

    @discardableResult
    func settleHarnessSwitch(_ id: UUID, _ pending: PendingHarnessSwitch, as verdict: SwitchDeliveryVerdict,
                             restoring text: String?, to place: UnsentMessagePlace = .composer) async -> HarnessSwitchSettlement {
        let draft = composerDrafts.tasks.draft(for: id)
        guard !draft.settlesSwitch else { return .busy }
        draft.settlesSwitch = true
        defer { draft.settlesSwitch = false }
        let message = text.map { text in pending.send.flatMap { $0.messageText == text ? $0.written : nil } ?? CodexComposerDraft(text) }
        if verdict == .notDelivered { await detachRuntime(of: id, reason: .harnessSwitch)?.value }
        var found = false
        let updated = try? await store.changeSessionChain(id: id) { record in
            found = record.sessionChain?.pending?.isSameSend(as: pending) == true
            guard found, var chain = record.sessionChain else { return }
            let entry = chain.settle(verdict, at: Date())
            record.sessionChain = chain
            if verdict == .notDelivered, let entry { record.use(entry) }
        }
        guard verdict == .notDelivered, found, let updated else {
            scheduleFollowUpDrain(for: id)
            scheduleShellDelivery(for: id)
            return updated == nil ? .notSaved : found ? .settled : .gone
        }
        dropUndeliveredSwitchMessage(pending, of: id)
        forgetRuntimeState(of: id)
        followArchiveSegment(of: updated)
        guard let message, !message.isEmpty, !followUps.queue(for: id).contains(where: { $0.draft == message }) else {
            return .settled
        }
        giveBack(message, to: place, in: id, reason: nil)
        return .settled
    }

    private func dropUndeliveredSwitchMessage(_ pending: PendingHarnessSwitch, of id: UUID) {
        let entries = transcriptBySessionID[id] ?? []
        let first = pending.send?.transcriptEntryID.flatMap { entryID in entries.firstIndex { $0.id == entryID } }
            ?? entries.firstIndex { $0.createdAt >= pending.preparedAt }
        if let first {
            mutateTranscript(for: id, publishImmediately: true) { builder in
                let kept = Array(builder.entries.prefix(first))
                builder = TranscriptBuilder(entries: kept, limit: kept.count + 2_000)
            }
        }
        recordConversationArchiveRevision(for: id, kind: .rewind, rewoundToKey: pending.boundary.itemKey)
    }
}
