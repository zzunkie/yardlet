import Foundation

extension MailWindowState {
    func discard(in center: MailboxCenter) {
        guard let current = composition, sendsAt == nil, !isSending else { return }
        composition = nil
        writingFailure = nil
        center.writing.forget(current.id)
        cleanStagedFiles(of: current)
        aiDraft.clear()
        let previous = lastSave
        let isSaved = !isChanged(current)
        Task {
            await previous?.value
            var current = current
            current.draftID = drafts[current.accountID]?[current.id]?.draftID ?? current.draftID
            current.threadID = movedDrafts[current.id] ?? current.threadID
            let before = rows(in: center)
            do {
                follow(current, to: try await center.discard(current), in: center, before: before)
            } catch {
                guard center.account(current.accountID) != nil else { return }
                let reason = L10n.format("The draft could not be discarded: %@", error.localizedDescription)
                comeBack(withDraftState(current), MailFailure(kind: .unavailable, message: reason), wasLeaving: false, in: center)
                if isSaved, composition?.id == current.id { drafts[current.accountID]?[current.id]?.openedContent = current.content }
            }
        }
        resume(in: center)
    }

    func send(in center: MailboxCenter) {
        guard let current = composition, sendsAt == nil, !isSending else { return }
        for field in [current.to, current.cc, current.bcc] {
            if let bad = MailComposition.firstInvalidRecipient(in: field) {
                writingFailure = GmailOutgoingMessage.Problem.invalidAddress(bad).localizedDescription
                return
            }
        }
        guard !MailComposition.recipients(current.to + "," + current.cc + "," + current.bcc).isEmpty else {
            writingFailure = L10n.string("Add at least one recipient.")
            return
        }
        writingFailure = nil
        unsentNote = nil
        let wait = undoWindow
        sendsAt = .now.addingTimeInterval(Double(wait.components.seconds))
        sendingAccount = current.accountID
        sending = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, self.sendsAt != nil else { return }
            self.sendsAt = nil
            self.isSending = true
            defer { if !Task.isCancelled { self.isSending = false } }
            await self.lastSave?.value
            guard !Task.isCancelled else { return }
            var current = self.withDraftState(current)
            do {
                if current.draftID == nil || self.isChanged(current) {
                    do {
                        let saved = try await center.save(current)
                        center.writing.saved(saved)
                        guard !Task.isCancelled else { return }
                        self.noteSaved(saved)
                        self.noteLoss(of: current, savedAs: saved, in: center)
                        current = saved
                    } catch {
                        if !Task.isCancelled { current = self.noteUnsaved(current) }
                        throw error
                    }
                }
                if self.takesLoss(of: current) { throw MailFailure.draftGone }
                guard let draftID = current.draftID else { return }
                let before = self.rows(in: center)
                let place: MailThreadKey?
                do {
                    place = try await center.sendDraft(draftID, of: current)
                } catch let failure as MailFailure where failure.kind == .gone && !current.keepsDraftFiles {
                    guard !Task.isCancelled else { return }
                    current = self.noteUnsaved(current)
                    self.toldOfLoss[current.id] = true
                    throw MailFailure.draftGone
                }
                center.writing.forget(current.id)
                self.cleanStagedFiles(of: current)
                self.aiDraft.clear()
                guard !Task.isCancelled else { return }
                if self.composition?.id == current.id { self.composition = nil }
                self.follow(current, to: place, in: center, before: before)
                self.isSending = false
                if !self.isAway { self.resume(in: center) }
            } catch {
                guard !Task.isCancelled else { return }
                self.isSending = false
                self.comeBack(current, error, wasLeaving: true, in: center)
            }
        }
    }

    func undoSend() {
        guard sendsAt != nil, !isSending else { return }
        sending?.cancel()
        sending = nil
        sendsAt = nil
    }

    func sendDraft(_ message: MailMessage, in thread: MailThread, center: MailboxCenter) {
        guard draftInHand == nil, composition == nil, !isLeaving else { return }
        isTakingDraftToSend = true
        withDraft(message, in: thread, center: center) { [self] draft in
            guard composition == nil else { return }
            guard !center.isOpen(draft, besides: self), !center.writing.isOpen(draft: draft) else { throw MailFailure.openElsewhere }
            guard !center.writing.holds(draft: draft) else {
                throw MailFailure(kind: .unavailable,
                                  message: L10n.string("This message has not been sent yet. Check it and send it again."))
            }
            open(draft, in: center)
            isTakingDraftToSend = false
            send(in: center)
        }
    }

    func discardDraft(_ message: MailMessage, in thread: MailThread, center: MailboxCenter) {
        guard draftInHand == nil else { return }
        withDraft(message, in: thread, center: center) { [self] draft in
            guard !center.isOpen(draft, besides: self) else { throw MailFailure.openElsewhere }
            let before = rows(in: center)
            follow(draft, to: try await center.discard(draft), in: center, before: before)
        }
    }
}
