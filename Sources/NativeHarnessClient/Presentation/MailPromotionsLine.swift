import Foundation

struct MailPromotionsLine: Equatable {
    var count: Int
    var names: String

    @MainActor
    static func line(in center: MailboxCenter, window: MailWindowState) -> MailPromotionsLine? {
        guard center.splitsPromotions, window.searchResults == nil, window.searchText.isEmpty,
              center.inboxAccounts(of: window.mailbox) != nil else { return nil }
        let account = window.mailbox.accountID
        let filter = window.filter
        return line(for: center.promotionThreads.filter {
            (account == nil || $0.id.accountID == account) && (filter.isActive ? filter.admits($0) : $0.isUnread)
        })
    }

    static func line(for threads: [MailThreadSummary]) -> MailPromotionsLine? {
        guard !threads.isEmpty else { return nil }
        var names: [String] = []
        for thread in threads where names.count < 3 {
            let name = thread.primarySender.displayName
            if !names.contains(name) { names.append(name) }
        }
        let shown = names.prefix(2).joined(separator: ", ")
        return MailPromotionsLine(count: threads.count,
                                  names: names.count > 2 ? L10n.format("%@ and others", shown) : shown)
    }
}
