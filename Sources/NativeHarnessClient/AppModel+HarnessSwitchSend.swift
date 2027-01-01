import Foundation

extension AppModel {
    func harnessSwitchWillSend(_ id: UUID, sending text: String, person: String,
                               entryID: UUID? = nil) async throws -> String? {
        guard let record = store.session(id), let pending = record.sessionChain?.pending else { return nil }
        switch pending.phase {
        case .sent:
            throw HarnessSwitchError.alreadySwitching
        case .uncertain:
            throw HarnessSwitchError.deliveryUnknown
        case .deliveredWithoutReply:
            if let sent = pending.send?.messageText,
               SwitchDeliveryCheck.fingerprint(sent) == SwitchDeliveryCheck.fingerprint(person) {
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
            messageText: person, transcriptEntryID: entryID)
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

    func harnessSwitchAllowsEdit(of session: SessionRecord, turnAt date: Date?) -> Bool {
        guard let chain = store.session(session.id)?.sessionChain, chain.spansHarnesses else { return true }
        guard let date, date != TranscriptEntry.unrecordedTime, let range = chain.entryInUse?.ranges.last else { return false }
        if range.contains(date) { return true }
        guard session.harness == .codex, range.endedAt.map({ date <= $0 }) ?? true else { return false }
        return date >= Date(timeIntervalSince1970: range.startedAt.timeIntervalSince1970.rounded(.down))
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
        if pending.phase == .prepared, status == .failed, cause == .notStarted {
            _ = try? await cancelHarnessSwitch(of: id)
            return
        }
        guard pending.phase == .sent, status != .running, status != .waitingForApproval else { return }
        guard status == .completed || status == .ready && store.session(id)?.completionState == .completed else {
            await harnessSwitchSendFailed(id)
            return
        }
        _ = try? await store.changeSessionChain(id: id) { $0.sessionChain?.confirm(at: Date()) }
        scheduleFollowUpDrain(for: id)
        scheduleShellDelivery(for: id)
    }

    @discardableResult
    func harnessSwitchSendFailed(_ id: UUID, restoresDraft: Bool = true) async -> SwitchDeliveryVerdict? {
        guard let record = store.session(id), let pending = record.sessionChain?.pending else { return nil }
        switch pending.phase {
        case .prepared:
            _ = try? await cancelHarnessSwitch(of: id)
            return .notDelivered
        case .sent:
            guard let send = pending.send else { return nil }
            let verdict = await harnessSwitchDelivery(of: record, send)
            await settleHarnessSwitch(id, as: verdict, restoring: restoresDraft ? send.messageText : nil)
            return verdict
        case .deliveredWithoutReply, .uncertain:
            return nil
        }
    }

    func resolveUncertainHarnessSwitch(_ id: UUID, delivered: Bool) async {
        guard let pending = store.session(id)?.sessionChain?.pending, pending.phase == .uncertain else { return }
        await settleHarnessSwitch(id, as: delivered ? .deliveredWithoutReply : .notDelivered,
                                  restoring: pending.send?.messageText)
    }

    func resolvePendingHarnessSwitches() async {
        for record in store.sessions {
            guard let pending = record.sessionChain?.pending, pending.phase == .sent, let send = pending.send else { continue }
            await settleHarnessSwitch(record.id, as: await harnessSwitchDelivery(of: record, send), restoring: send.messageText)
        }
    }

    func settleHarnessSwitch(_ id: UUID, as verdict: SwitchDeliveryVerdict, restoring text: String?) async {
        if verdict == .notDelivered { await detachRuntime(of: id, reason: .harnessSwitch)?.value }
        if verdict == .notDelivered, let pending = store.session(id)?.sessionChain?.pending {
            dropUndeliveredSwitchMessage(pending, of: id)
        }
        let updated = try? await store.changeSessionChain(id: id) { record in
            guard var chain = record.sessionChain else { return }
            let entry = chain.settle(verdict, at: Date())
            record.sessionChain = chain
            if verdict == .notDelivered, let entry { record.use(entry) }
        }
        guard verdict == .notDelivered, let updated else {
            scheduleFollowUpDrain(for: id)
            scheduleShellDelivery(for: id)
            return
        }
        forgetRuntimeState(of: id)
        followArchiveSegment(of: updated)
        let draft = composerDrafts.tasks.draft(for: id)
        if let text, !text.isEmpty, draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { draft.text = text }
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
