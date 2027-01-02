import Foundation

enum MailFolderIndent {
    static let deepest = 6
    static let deepestInPanel = 3

    static func steps(_ depth: Int, upTo limit: Int = deepest) -> Int { min(depth, limit) }
}

enum MailFolderLine: Identifiable, Equatable {
    case account(MailAccount, folded: Bool)
    case folder(MailFolder, MailAccount, depth: Int)
    case labels(MailAccount, folded: Bool)
    case failure(MailAccount, String)
    case gap(MailAccount)

    var id: String {
        switch self {
        case let .account(account, _): "\(account.id)"
        case let .folder(folder, account, _): "\(account.id)/\(folder.id)"
        case let .labels(account, _): "\(account.id)/labels"
        case let .failure(account, _): "\(account.id)/failure"
        case let .gap(account): "\(account.id)/gap"
        }
    }

    @MainActor
    static func lines(in center: MailboxCenter, window: MailWindowState) -> [MailFolderLine] {
        let startsFolded = center.accounts.count > 1
        return center.accounts.flatMap { account -> [MailFolderLine] in
            let folded = startsFolded != window.toggledAccounts.contains(account.id)
            var lines: [MailFolderLine] = [.account(account, folded: folded)]
            if !folded {
                let folders = center.folders[account.id] ?? []
                lines += folders.filter { $0.role != .label || $0.within != nil }.map { .folder($0, account, depth: 1 + $0.depth) }
                let labels = folders.filter { $0.role == .label && $0.within == nil }
                if !labels.isEmpty {
                    let labelsFolded = window.foldedLabels.contains(account.id)
                    lines.append(.labels(account, folded: labelsFolded))
                    if !labelsFolded { lines += labels.map { .folder($0, account, depth: 2 + $0.depth) } }
                }
                if folders.isEmpty || account.needsSignIn == true, let failure = center.failures[account.id] {
                    lines.append(.failure(account, failure.message))
                }
            }
            return lines + [.gap(account)]
        }
    }
}

enum MailListText {
    static func note(on role: MailFolderRole, provider: MailProvider) -> String {
        switch (role, provider) {
        case (.spam, .gmail): L10n.string("Gmail deletes mail that has been in Spam for 30 days.")
        case (.trash, .gmail): L10n.string("Gmail deletes mail that has been in the Trash for 30 days.")
        case (.spam, _): L10n.string("Mail the service took for spam.")
        default: L10n.string("Mail moved to the trash.")
        }
    }

    static func labels(of provider: MailProvider) -> String {
        L10n.string(provider == .gmail ? "Labels" : "Folders")
    }

    static func missingGoogleAccounts(_ addresses: [String]) -> String {
        addresses.count == 1
            ? L10n.format("%@ is connected for agent tools, not Mail.", addresses[0])
            : L10n.format("%lld Google accounts are connected for agent tools, not Mail.", addresses.count)
    }

    @MainActor
    static func title(in center: MailboxCenter, window: MailWindowState) -> String {
        window.searchResults != nil ? L10n.string("Search results")
            : center.folder(window.mailbox)?.name ?? L10n.string("All inboxes")
    }

    @MainActor
    static func failure(in center: MailboxCenter, window: MailWindowState) -> String? {
        if window.searchResults != nil { return words(window.searchFailures, of: center.accounts) }
        guard window.searchText.isEmpty, !center.loadingFolders.contains(window.mailbox) else { return nil }
        let promotions = center.promotionFailures
        guard let accountID = window.mailbox.accountID else {
            return center.isLoading ? nil : words(center.failures, of: center.accounts) ?? notGrouped(words(promotions, of: center.accounts))
        }
        if center.folder(window.mailbox)?.role == .inbox {
            return center.isLoading ? nil : center.failures[accountID]?.message ?? notGrouped(promotions[accountID]?.message)
        }
        return center.listFailures[window.mailbox]?.message
    }

    private static func notGrouped(_ reason: String?) -> String? {
        reason.map { L10n.format("Promotions and newsletters could not be read: %@", $0) }
    }

    private static func words(_ failures: [UUID: MailFailure], of accounts: [MailAccount]) -> String? {
        let failed = accounts.compactMap { account in failures[account.id].map { (account.shortName, $0.message) } }
        guard let first = failed.first else { return nil }
        if failed.count == accounts.count, failed.allSatisfy({ $0.1 == first.1 }) { return first.1 }
        return failed.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
    }

    @MainActor
    static func ending(in center: MailboxCenter, window: MailWindowState) -> String? {
        guard window.searchResults == nil, window.searchText.isEmpty else { return nil }
        let failures = center.moreFailures(in: window.mailbox)
        return window.mailbox == .allInboxes ? words(failures, of: center.accounts) : failures.values.first?.message
    }

    @MainActor
    static func empty(in center: MailboxCenter, window: MailWindowState) -> String? {
        if window.isSearching { return L10n.string("Searching…") }
        if failure(in: center, window: window) != nil { return nil }
        if window.searchResults != nil || !window.searchText.isEmpty { return L10n.string("No messages found") }
        if center.accounts.isEmpty { return nil }
        if center.isLoading || center.loadingFolders.contains(window.mailbox) { return L10n.string("Loading mail…") }
        if window.mailbox == .allInboxes || center.folder(window.mailbox)?.role == .inbox {
            return L10n.string("No mail in the inbox")
        }
        return L10n.string("No mail here")
    }
}

enum MailSenderMark {
    static func letter(of address: MailAddress) -> String {
        address.displayName.trimmingCharacters(in: .punctuationCharacters.union(.whitespaces)).first
            .map { String($0).uppercased() } ?? "?"
    }

    static func tint(of address: MailAddress) -> (red: Double, green: Double, blue: Double) {
        let sum = address.address.lowercased().unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return tints[sum % tints.count]
    }

    private static let tints: [(red: Double, green: Double, blue: Double)] = [
        (0.145, 0.388, 0.922), (0.059, 0.463, 0.431), (0.486, 0.227, 0.929), (0.706, 0.325, 0.035),
        (0.745, 0.094, 0.365), (0.263, 0.220, 0.792), (0.082, 0.502, 0.239), (0.012, 0.412, 0.631),
    ]
}

extension MailThreadSummary {
    var primarySender: MailAddress {
        senders.first ?? MailAddress(name: nil, address: id.threadID)
    }
}
