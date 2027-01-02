import Foundation

extension MailWindowState {
    func openAIDraftPrompt(for thread: MailThread? = nil, in center: MailboxCenter) {
        if composition == nil, let thread, let last = thread.messages.last(where: { !$0.isDraft }),
           let account = center.account(thread.summary.id.accountID) {
            write(.reply, account: account, message: last, in: thread, center: center)
        }
        let choices = center.availableDraftAgents()
        aiDraft.openPrompt(defaultHarnessID: choices.first?.id)
    }

    func startAIDraft(in center: MailboxCenter) {
        guard let current = composition, !aiDraft.isDrafting, !isLeaving else { return }
        let choices = center.availableDraftAgents()
        guard let chosenID = aiDraft.selectedHarnessID ?? choices.first?.id,
              let choice = choices.first(where: { $0.id == chosenID }) ?? choices.first else {
            aiDraft.errorMessage = L10n.string("No AI harness is available to draft this message.")
            return
        }
        guard let drafter = center.aiDrafter else {
            aiDraft.errorMessage = L10n.string("In-place drafting is unavailable right now.")
            return
        }
        let accountAddress = center.account(current.accountID)?.address ?? ""
        let contextThread = current.threadKey.flatMap { key in
            thread?.summary.id == key ? thread : center.openedThread(key)
        }
        let context = MailAIDraftContext.from(composition: current, thread: contextThread,
                                              accountAddress: accountAddress, instruction: aiDraft.promptText)
        let targetCompositionID = current.id
        let accountID = current.accountID
        aiDraft.selectedHarnessID = choice.id
        aiDraft.errorMessage = nil
        aiDraft.isDrafting = true
        aiDraft.task?.cancel()
        aiDraft.task = Task { [weak self] in
            defer {
                if let self {
                    self.aiDraft.isDrafting = false
                    self.aiDraft.task = nil
                }
            }
            do {
                let drafted = try await drafter.draft(context, harnessID: choice.id)
                guard let self, !Task.isCancelled, var active = self.composition,
                      active.id == targetCompositionID else { return }
                let attribution = MailAIDraftAttribution(harnessID: choice.id, name: choice.modelTitle ?? choice.name)
                self.aiDraft.applyDraft(drafted, attribution: attribution, into: &active,
                                        signature: center.signature(for: accountID))
                self.composition = active
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.aiDraft.errorMessage = error.localizedDescription
            }
        }
    }

    func cancelAIDraft() {
        aiDraft.cancel()
    }

    @discardableResult
    func undoAIDraft() -> Bool {
        guard var current = composition else { return false }
        let restored = aiDraft.undo(into: &current)
        if restored { composition = current }
        return restored
    }
}
