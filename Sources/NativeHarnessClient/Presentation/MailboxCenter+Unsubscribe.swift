import Foundation

extension MailboxCenter {
    enum Unsubscribing: Equatable {
        case sending
        case done
        case failed(String)
    }

    func unsubscribing(from message: MailMessage, in accountID: UUID) -> Unsubscribing? {
        unsubscribes[accountID]?[message.messageID ?? message.id]
    }

    func unsubscribe(from message: MailMessage, by way: MailUnsubscribe.Way, in accountID: UUID,
                     request: MailUnsubscribeRequest) async -> MailFailure? {
        let key = message.messageID ?? message.id, earlier = unsubscribes[accountID]?[key]
        guard earlier != .sending, earlier != .done else { return nil }
        unsubscribes[accountID, default: [:]][key] = .sending
        do {
            try await unsubscribe(by: way, in: accountID, request: request)
            unsubscribes[accountID]?[key] = .done
            return nil
        } catch {
            let failure = Self.failure(error)
            unsubscribes[accountID]?[key] = .failed(failure.message)
            return failure
        }
    }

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
