import Foundation

extension MailboxCenter {
    func save(_ composition: MailComposition) async throws -> MailComposition {
        guard let transport = transports[composition.accountID] else { throw MailFailure.accountGone }
        var saved = composition
        saved.draftID = try await transport.saveDraft(composition)
        saved.savedFiles = composition.attachments
        return saved
    }

    @discardableResult
    func sendDraft(_ draftID: String, of composition: MailComposition) async throws -> MailThreadKey? {
        guard let transport = transports[composition.accountID] else { throw MailFailure.accountGone }
        _ = try await transport.sendDraft(draftID)
        return await afterWriting(composition)
    }

    @discardableResult
    func discard(_ composition: MailComposition) async throws -> MailThreadKey? {
        guard let id = composition.draftID else { return composition.threadKey }
        guard let transport = transports[composition.accountID] else { throw MailFailure.accountGone }
        try await transport.discardDraft(id)
        return await afterWriting(composition, isDiscarded: true)
    }

    func composition(editing message: MailMessage, in thread: MailThread) async throws -> MailComposition {
        let key = thread.summary.id
        guard let transport = transports[key.accountID] else { throw MailFailure.accountGone }
        let draftID = try await transport.draftID(forMessage: message.id)
        let line = { (addresses: [MailAddress]) in addresses.map(MailComposition.formatted).joined(separator: ", ") }
        let answered = thread.messages.last { !$0.isDraft && $0.date <= message.date }
        let references = [answered?.references, answered?.messageID].compactMap { $0 }.joined(separator: " ")
        let kind: MailComposition.Kind = answered == nil && (message.references ?? "").isEmpty ? .new : .reply
        var composition = MailComposition(accountID: key.accountID, kind: kind, threadID: key.threadID, draftID: draftID,
                                          to: line(message.to), cc: line(message.cc), bcc: line(message.bcc),
                                          subject: message.subject, body: message.text,
                                          htmlBody: message.html.flatMap { $0.isEmpty ? nil : MailRichText.sanitizeHTML($0) },
                                          inReplyTo: answered?.messageID,
                                          references: references.isEmpty ? nil : references)
        composition.keepsDraftFiles = !message.attachments.isEmpty
        composition.originalFiles = message.attachments.map(\.name)
        return composition
    }

    @discardableResult
    func afterWriting(_ composition: MailComposition, keeping draftID: String? = nil,
                      isDiscarded: Bool = false) async -> MailThreadKey? {
        let account = composition.accountID
        var place: MailThreadKey?
        if let key = composition.threadKey {
            place = await readWritten(key, draftID: draftID, isDiscarded: isDiscarded)
            _ = await reread(account, arrived: [])
        }
        Task { [weak self] in await self?.rereadWritten(account, counts: draftID == nil) }
        return place
    }

    private func readWritten(_ key: MailThreadKey, draftID: String?, isDiscarded: Bool) async -> MailThreadKey? {
        guard let transport = transports[key.accountID] else { return key }
        let isAlone = opened[key].map { $0.messages.count == 1 && $0.messages[0].isDraft } ?? false
        if isAlone, isDiscarded {
            replace(key, with: nil)
            return nil
        }
        if let fresh = try? await transport.thread(key.threadID) {
            guard transports[key.accountID] != nil else { return key }
            remember(fresh, for: key)
            tellReaders(key, isNow: key)
            return key
        }
        guard isAlone else { return key }
        guard let draftID else {
            replace(key, with: nil)
            return nil
        }
        guard draftID != key.threadID, let moved = try? await transport.thread(draftID), transports[key.accountID] != nil
        else { return key }
        let next = MailThreadKey(accountID: key.accountID, threadID: draftID)
        replace(key, with: moved.summary)
        remember(moved, for: next)
        tellReaders(key, isNow: next)
        return next
    }

    func tellReaders(_ key: MailThreadKey, isNow place: MailThreadKey) {
        for reader in readers { reader.window?.follow(key, to: place, in: self) }
    }

    func tellReaders(of move: MailMove, besides window: MailWindowState) {
        for reader in readers where reader.window !== window { reader.window?.follow(move, in: self) }
    }

    private func replace(_ key: MailThreadKey, with summary: MailThreadSummary?) {
        opened[key] = nil
        openedOrder.removeAll { $0 == key }
        for (selection, list) in folderLists where list.contains(where: { $0.id == key }) {
            folderLists[selection] = list.compactMap { $0.id == key ? summary : $0.id == summary?.id ? nil : $0 }
        }
    }

    private func rereadWritten(_ account: UUID, counts: Bool) async {
        let roles: [MailFolderRole] = counts ? [.drafts, .sent] : [.drafts]
        for selection in folderLists.keys where selection.accountID == account {
            if let role = folder(selection)?.role, roles.contains(role) { await read(selection, keepsPages: true) }
        }
        if counts { await recount(account) }
    }
}
