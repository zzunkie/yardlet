import Foundation

enum MailReadingWords {
    static let longestName = 28

    static func name(_ sender: MailAddress) -> String {
        let name = sender.displayName
        return name.count > longestName ? name.prefix(longestName).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    static func offersUnsubscribe(_ message: MailMessage, me: String, role: MailFolderRole?) -> Bool {
        !message.isDraft && MailReadingState.trustsSenders(in: role) && message.from.address.caseInsensitiveCompare(me) != .orderedSame
    }

    static func unsubscribe(_ way: MailUnsubscribe.Way, from address: String) -> String? {
        switch way {
        case let .oneClick(url): L10n.format("A request to unsubscribe goes to %@.", url.host() ?? "")
        case let .mail(letter): L10n.format("An email with the subject “%2$@” goes to %1$@ from %3$@.", letter.to, letter.subject, address)
        case .page: nil
        }
    }
}
