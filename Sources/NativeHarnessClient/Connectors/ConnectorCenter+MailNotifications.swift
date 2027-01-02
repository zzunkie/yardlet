import Foundation

extension ConnectorCenter {
    var mailNotificationAccounts: [MailNotificationAccount] {
        mailAccounts().map { MailNotificationAccount(id: $0.0.id, address: $0.0.address) }
    }
}
