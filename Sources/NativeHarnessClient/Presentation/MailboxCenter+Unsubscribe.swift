import Foundation

extension MailboxCenter {
    func unsubscribe(by way: MailUnsubscribe.Way, in accountID: UUID,
                     request: MailUnsubscribeRequest = MailUnsubscribeRequest()) async throws {
        switch way {
        case let .oneClick(url):
            try await request.send(to: url)
        case let .mail(letter):
            guard let transport = transports[accountID] else { throw MailFailure.accountGone }
            let composition = MailComposition(accountID: accountID, to: letter.to, subject: letter.subject, body: letter.body)
            let draft = try await transport.saveDraft(composition)
            do {
                _ = try await transport.sendDraft(draft)
            } catch {
                if Self.failure(error).message != MailFailure.perhapsSent { try? await transport.discardDraft(draft) }
                throw error
            }
        case .page:
            throw MailFailure.unsupported
        }
    }
}
