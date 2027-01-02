import Foundation

extension MailWindowState {
    func write(_ kind: MailComposition.Kind, account: MailAccount, message: MailMessage? = nil, in thread: MailThread? = nil,
               center: MailboxCenter) {
        guard !isLeaving else { return }
        keepAsDraft(in: center)
        var started = message.flatMap { message in thread.map { MailComposition.answering(message, in: $0, as: kind, from: account) } }
            ?? MailComposition(accountID: account.id)
        if NewDesign.isOn {
            started = MailSignatureFormatter.applying(center.signature(for: account.id), to: started)
        }
        open(started, in: center)
    }

    func switchAccount(to accountID: UUID, in center: MailboxCenter) {
        guard var current = composition, current.kind == .new, current.draftID == nil,
              current.accountID != accountID, !isLeaving else { return }
        current.accountID = accountID
        if NewDesign.isOn {
            current = MailSignatureFormatter.applying(center.signature(for: accountID), to: current)
        }
        composition = current
        if NewDesign.isOn {
            center.prepareRecipientSuggestions(for: accountID)
        }
    }

    func open(_ started: MailComposition, in center: MailboxCenter) {
        drafts[started.accountID, default: [:]][started.id] = DraftState(openedContent: started.content, draftID: started.draftID)
        place(started, in: center)
    }

    func place(_ started: MailComposition, failure: String? = nil, in center: MailboxCenter) {
        isAway = false
        unsentNote = nil
        writingFailure = failure
        composition = started
        center.follow(self)
        if NewDesign.isOn {
            center.prepareRecipientSuggestions(for: started.accountID)
        }
    }

    func resume(in center: MailboxCenter, draft: MailComposition? = nil) {
        isAway = false
        isResting = false
        guard composition == nil, !isLeaving,
              let kept = center.writing.take(for: Set(center.accounts.map(\.id)), draft: draft) else { return }
        let started = kept.composition
        drafts[started.accountID, default: [:]][started.id] = DraftState(draftID: started.draftID, savedFiles: started.savedFiles)
        let unsent = kept.wasLeaving ? L10n.string("This message has not been sent yet. Check it and send it again.") : nil
        let note = kept.failure ?? unsent
        place(started, failure: note, in: center)
        unsentNote = kept.wasLeaving ? note : nil
    }

    func leave(_ center: MailboxCenter) {
        isAway = true
        attachments.leave()
        if !isLeaving, let composition, unsentNote != nil || isChanged(composition) { putAside(in: center) }
    }

    func rest(in center: MailboxCenter) {
        isResting = true
        attachments.leave()
        guard !isLeaving else { return }
        keepOpen(in: center)
    }

    func keepOpen(in center: MailboxCenter) {
        guard let composition else { return }
        guard unsentNote != nil || isChanged(composition) else { return center.writing.forget(composition.id) }
        center.writing.keep(composition, failure: unsentNote, wasLeaving: unsentNote != nil, isOpen: true)
    }

    func putAside(in center: MailboxCenter, exceptFor staying: Set<UUID> = []) {
        guard let current = composition, !staying.contains(current.accountID) else { return }
        let waits = sendsAt != nil
        undoSend()
        composition = nil
        writingFailure = nil
        guard waits || isSending || unsentNote != nil || isChanged(current) else { return center.writing.forget(current.id) }
        center.writing.keep(current, failure: isSending ? MailFailure.perhapsSent : unsentNote, wasLeaving: waits || isSending || unsentNote != nil)
    }

    func comeBack(_ written: MailComposition, _ error: any Error, wasLeaving: Bool, in center: MailboxCenter) {
        let isOpen = composition?.id == written.id
        if isResting || !center.isShown { center.noteNewMail() }
        if isOpen, !isAway, !isResting {
            writingFailure = error.localizedDescription
            if wasLeaving { unsentNote = writingFailure }
            keepOpen(in: center)
            return
        }
        if isOpen { composition = nil }
        center.writing.keep(written, failure: error.localizedDescription, wasLeaving: wasLeaving)
        if !isAway, !isResting { resume(in: center) }
    }

    var losesByDiscarding: Bool {
        composition.map { $0.draftID != nil || isChanged($0) } ?? false
    }

    func keeps(_ draft: MailComposition) -> Bool {
        guard let composition, MailWritingStore.isSame(composition, draft) else { return false }
        guard isAway || isResting, !isLeaving, saves.isEmpty, unsentNote == nil, !isChanged(composition) else { return true }
        self.composition = nil
        writingFailure = nil
        return false
    }

    func isChanged(_ composition: MailComposition) -> Bool {
        drafts[composition.accountID]?[composition.id]?.openedContent.map { $0 != composition.content } ?? true
    }

    func withDraft(_ message: MailMessage, in thread: MailThread, center: MailboxCenter,
                           _ act: @escaping @MainActor (MailComposition) async throws -> Void) {
        draftInHand = message.id
        placeInHand = thread.summary.id
        failure = nil
        let chosen = selection, account = thread.summary.id.accountID
        let saving = saves.values.contains { $0.accountID == account } ? lastSave : nil
        Task {
            defer {
                draftInHand = nil
                placeInHand = nil
                isTakingDraftToSend = false
            }
            await saving?.value
            let (message, thread) = latest(message, in: thread, center)
            do {
                let draft = try await center.composition(editing: message, in: thread)
                guard center.account(draft.accountID) != nil else { return }
                try await act(draft)
            } catch {
                guard isStill(chosen) else { return }
                failure = MailboxCenter.failure(error)
            }
        }
    }

    func isStill(_ chosen: MailThreadKey?) -> Bool {
        selection == chosen || (placeInHand != nil && selection == placeInHand)
    }

    func latest(_ message: MailMessage, in thread: MailThread, _ center: MailboxCenter) -> (MailMessage, MailThread) {
        guard message.isDraft, let fresh = placeInHand.flatMap(center.openedThread) else { return (message, thread) }
        let known = Set(thread.messages.map(\.id)), drafts = fresh.messages.filter(\.isDraft)
        let new = drafts.filter { !known.contains($0.id) }
        let draft = drafts.first { $0.id == message.id } ?? (new.count == 1 ? new[0] : nil)
        return draft.map { ($0, fresh) } ?? (message, thread)
    }

    func edit(_ message: MailMessage, in thread: MailThread, center: MailboxCenter) {
        guard draftInHand == nil, composition == nil else { return }
        let chosen = selection
        withDraft(message, in: thread, center: center) { [self] draft in
            guard composition == nil, isStill(chosen) else { return }
            guard !center.isOpen(draft, besides: self) else { throw MailFailure.openElsewhere }
            if center.writing.holds(draft: draft) {
                guard !isAway, !isResting else { return }
                resume(in: center, draft: draft)
                guard composition == nil else { return }
                guard !center.writing.holds(draft: draft) else { throw MailFailure.openElsewhere }
            }
            open(draft, in: center)
        }
    }

    func save(in center: MailboxCenter) async {
        guard let current = composition, sendsAt == nil, isChanged(current) else { return }
        await enqueueSave(current, in: center).value
    }

    @discardableResult
    func enqueueSave(_ snapshot: MailComposition, in center: MailboxCenter, closes: Bool = false) -> Task<Void, Never> {
        let previous = lastSave
        let saveID = UUID()
        let task = Task {
            await previous?.value
            defer {
                self.saves[saveID] = nil
                if closes, Task.isCancelled { center.writing.letGo(snapshot.id) }
            }
            guard !Task.isCancelled else { return }
            let snapshot = self.withDraftState(snapshot)
            self.isSaving = true
            defer { if !Task.isCancelled { self.isSaving = false } }
            do {
                let saved = try await center.save(snapshot)
                center.writing.saved(saved)
                guard !Task.isCancelled else { return }
                self.noteSaved(saved)
                self.noteLoss(of: snapshot, savedAs: saved, in: center)
                if self.composition?.id == snapshot.id, self.isResting || self.unsentNote != nil { self.keepOpen(in: center) }
                if self.composition?.id == snapshot.id, self.unsentNote == nil { self.writingFailure = nil }
                self.follow(saved, to: await center.afterWriting(saved, keeping: saved.draftID), in: center)
            } catch {
                guard !Task.isCancelled else { return }
                let snapshot = self.noteUnsaved(snapshot)
                if closes { return self.comeBack(snapshot, error, wasLeaving: false, in: center) }
                if self.composition?.id == snapshot.id { self.writingFailure = error.localizedDescription }
            }
        }
        saves[saveID] = (snapshot.accountID, task)
        lastSave = task
        return task
    }

    func withDraftState(_ written: MailComposition) -> MailComposition {
        var written = written
        let state = drafts[written.accountID]?[written.id]
        written.draftID = state?.draftID ?? written.draftID
        written.savedFiles = state?.savedFiles
        written.threadID = movedDrafts[written.id] ?? written.threadID
        return written
    }

    func noteSaved(_ saved: MailComposition) {
        drafts[saved.accountID, default: [:]][saved.id] = DraftState(openedContent: saved.content, draftID: saved.draftID,
                                                                     savedFiles: saved.savedFiles)
        guard composition?.id == saved.id, composition?.accountID == saved.accountID,
              composition?.draftID != saved.draftID || composition?.savedFiles != saved.savedFiles else { return }
        composition?.draftID = saved.draftID
        composition?.savedFiles = saved.savedFiles
    }

    func noteLoss(of written: MailComposition, savedAs saved: MailComposition, in center: MailboxCenter) {
        guard let earlier = written.draftID, earlier != saved.draftID,
              let account = center.account(written.accountID), account.provider != .imap else { return }
        toldOfLoss[written.id] = toldOfLoss[written.id] == true ? nil : false
    }

    func takesLoss(of written: MailComposition) -> Bool {
        guard toldOfLoss[written.id] == false else { return false }
        toldOfLoss[written.id] = nil
        return true
    }

    func noteUnsaved(_ written: MailComposition) -> MailComposition {
        guard written.draftID != nil else { return written }
        var written = written
        written.savedFiles = []
        drafts[written.accountID, default: [:]][written.id] = DraftState(draftID: written.draftID, savedFiles: [])
        if composition?.id == written.id, composition?.accountID == written.accountID { composition?.savedFiles = [] }
        return written
    }

    func close(in center: MailboxCenter) {
        guard composition != nil, !isLeaving else { return }
        keepAsDraft(in: center)
        resume(in: center)
    }

    func keepAsDraft(in center: MailboxCenter) {
        guard let current = composition else { return }
        composition = nil
        aiDraft.clear()
        writingFailure = nil
        guard isChanged(current) else {
            cleanStagedFiles(of: current)
            return center.writing.forget(current.id)
        }
        center.writing.keep(current, isClosing: true)
        enqueueSave(current, in: center, closes: true)
    }
}
