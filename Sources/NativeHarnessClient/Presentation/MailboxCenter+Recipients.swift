import Foundation

extension MailboxCenter {
    func prepareRecipientSuggestions(for accountID: UUID) {
        guard isEnabled || !accounts.isEmpty else { return }
        harvestLoadedRecipients()
        ensureSentRecipientsLoaded(for: accountID)
        for account in accounts where account.id != accountID {
            ensureSentRecipientsLoaded(for: account.id)
        }
    }

    func harvestLoadedRecipients() {
        for list in inboxes.values { recipientDirectory.harvest(summaries: list) }
        for list in promotions.values { recipientDirectory.harvest(summaries: list) }
        for list in folderLists.values { recipientDirectory.harvest(summaries: list) }
        for thread in opened.values { recipientDirectory.harvest(thread: thread) }
    }

    func ensureSentRecipientsLoaded(for accountID: UUID) {
        guard recipientDirectory.needsSentLoad(for: accountID),
              let transport = transports[accountID] else { return }
        let expectedGeneration = generation
        let task = Task { [weak self] in
            guard let self else { return }
            do {
                var sent = self.folder(of: accountID, role: .sent)
                if sent == nil {
                    let loadedFolders = try await transport.folders()
                    guard !Task.isCancelled, self.generation == expectedGeneration, self.transports[accountID] != nil else {
                        self.recipientDirectory.markSentFinishedWithoutLoading(accountID)
                        return
                    }
                    sent = loadedFolders.first { $0.role == .sent }
                }
                guard let sent else {
                    self.recipientDirectory.markSentLoaded(accountID)
                    return
                }
                let page = try await transport.list(sent, pageToken: nil)
                guard !Task.isCancelled, self.generation == expectedGeneration, self.transports[accountID] != nil else {
                    self.recipientDirectory.markSentFinishedWithoutLoading(accountID)
                    return
                }
                self.recipientDirectory.harvest(summaries: page.threads)
                self.recipientDirectory.markSentLoaded(accountID)
            } catch {
                self.recipientDirectory.markSentFinishedWithoutLoading(accountID)
            }
        }
        recipientDirectory.markSentLoading(accountID, task: task)
    }

    func recipientSuggestions(for query: String, excluding: Set<String> = [], limit: Int = 6) async -> [MailRecipientSuggestion] {
        let token = MailRecipientDirectory.currentToken(in: query)
        guard !token.isEmpty else { return [] }
        let contacts = await searchContacts?(token) ?? []
        return recipientDirectory.suggestions(for: query, excluding: excluding, contacts: contacts, limit: limit)
    }
}
