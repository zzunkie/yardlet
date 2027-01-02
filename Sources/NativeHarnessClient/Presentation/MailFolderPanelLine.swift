import Foundation

struct MailFolderFolds: Equatable {
    var toggledAccounts: Set<UUID> = []
    var openFolders: Set<MailboxSelection> = []
    var openStrips: Set<UUID> = []
    var query = ""

    mutating func forgetAccounts(keeping kept: Set<UUID>) {
        toggledAccounts.formIntersection(kept)
        openFolders = openFolders.filter { $0.accountID.map(kept.contains) ?? false }
        openStrips.formIntersection(kept)
    }
}

enum MailFolderPanelLine: Identifiable, Equatable {
    case all(unread: Int)
    case promotions(unread: Int)
    case favoritesHeading
    case favorite(MailFavorite, parent: String?, unread: Int?)
    case rule
    case account(MailAccount, unread: Int?, isOpen: Bool)
    case folder(MailFolder, MailAccount, level: Int, parent: String?, isOpen: Bool?)
    case strip(MailAccount, title: String, isOpen: Bool)
    case failure(MailAccount, String)
    case nothingFound

    var id: String {
        switch self {
        case .all: "all"
        case .promotions: "promotions"
        case .favoritesHeading: "favorites"
        case let .favorite(favorite, _, _): "favorite/\(favorite.id)"
        case .rule: "rule"
        case let .account(account, _, _): "\(account.id)"
        case let .folder(folder, account, _, _, _): "\(account.id)/\(folder.id)"
        case let .strip(account, _, _): "\(account.id)//strip"
        case let .failure(account, _): "\(account.id)//failure"
        case .nothingFound: "nothing"
        }
    }

    static let searchedFrom = 24
    static let tucked: Set<MailFolderRole> = [.starred, .archive, .spam, .trash]

    @MainActor
    static func offersSearch(in center: MailboxCenter) -> Bool {
        center.accounts.reduce(0) { $0 + (center.folders[$1.id]?.count ?? 0) } >= searchedFrom
    }

    @MainActor
    static func lines(in center: MailboxCenter, window: MailWindowState, listsFavorites: Bool = true) -> [MailFolderPanelLine] {
        let folds = window.folds
        let words = folds.query.trimmingCharacters(in: .whitespacesAndNewlines)
        if offersSearch(in: center), !words.isEmpty { return found(words, in: center) }
        var lines: [MailFolderPanelLine] = [.all(unread: center.unreadInInboxes)]
        if center.splitsPromotions {
            lines.append(.promotions(unread: center.promotionThreads.filter(\.isUnread).count))
        }
        if listsFavorites { lines += favorites(in: center) + [.rule] }
        for (index, account) in center.accounts.enumerated() {
            lines += section(of: account, isFirst: index == 0, in: center, window: window)
        }
        return lines
    }

    @MainActor
    private static func favorites(in center: MailboxCenter) -> [MailFolderPanelLine] {
        let favorites = MailFavoriteStrip.shown(in: center)
        guard !favorites.isEmpty else { return [] }
        return [.favoritesHeading] + favorites.map { favorite in
            let folder = favorite.selection.flatMap(center.folder)
            let folders = favorite.accountID.flatMap { center.folders[$0] } ?? []
            let parent = folder.flatMap { MailFolderPath.parents(of: $0, in: folders).last }
            return .favorite(favorite, parent: parent, unread: folder?.unreadCount)
        }
    }

    @MainActor
    private static func section(of account: MailAccount, isFirst: Bool, in center: MailboxCenter,
                                window: MailWindowState) -> [MailFolderPanelLine] {
        let folds = window.folds
        let folders = center.folders[account.id] ?? []
        let isOpen = isFirst != folds.toggledAccounts.contains(account.id)
        let unread = folders.first { $0.role == .inbox }?.unreadCount
        var lines: [MailFolderPanelLine] = [.account(account, unread: isOpen ? nil : unread, isOpen: isOpen)]
        guard isOpen else { return lines }
        lines += folders.filter { $0.role != .label && !tucked.contains($0.role) }
            .flatMap { tree(MailFolderPath.holding($0, in: folders), of: account, folds: folds, chosen: window.mailbox) }
        let away = folders.filter { tucked.contains($0.role) }
        if !away.isEmpty {
            let held = away.map { MailFolderPath.holding($0, in: folders) }
            let holdsChosen = held.joined().contains { window.mailbox == .folder(accountID: account.id, folderID: $0.id) }
            let isOut = holdsChosen || folds.openStrips.contains(account.id)
            lines.append(.strip(account, title: away.map { shortName(of: $0.role) }.joined(separator: ", "), isOpen: isOut))
            if isOut { lines += held.flatMap { tree($0, of: account, folds: folds, chosen: window.mailbox, level: 2) } }
        }
        lines += tree(folders.filter { $0.role == .label && $0.within == nil }, of: account, folds: folds, chosen: window.mailbox)
        if folders.isEmpty || account.needsSignIn == true, let failure = center.failures[account.id] {
            lines.append(.failure(account, failure.message))
        }
        return lines
    }

    private static func shortName(of role: MailFolderRole) -> String {
        switch role {
        case .starred: L10n.string("Starred")
        case .spam: L10n.string("Spam")
        case .trash: L10n.string("Mail trash")
        default: L10n.string("Archive")
        }
    }

    static func tree(_ labels: [MailFolder], of account: MailAccount, folds: MailFolderFolds,
                     chosen: MailboxSelection, level: Int = 1) -> [MailFolderPanelLine] {
        func place(_ folder: MailFolder) -> MailboxSelection { .folder(accountID: account.id, folderID: folder.id) }
        var above: Set<String> = []
        if let index = labels.firstIndex(where: { place($0) == chosen }) {
            var depth = labels[index].depth
            for label in labels[..<index].reversed() where label.depth < depth {
                above.insert(label.id)
                depth = label.depth
            }
        }
        var lines: [MailFolderPanelLine] = []
        var closedAt: Int?
        for (index, label) in labels.enumerated() {
            if let closed = closedAt, label.depth > closed { continue }
            closedAt = nil
            let hasChildren = labels.indices.contains(index + 1) && labels[index + 1].depth > label.depth
            let isOpen = above.contains(label.id) || folds.openFolders.contains(place(label))
            if hasChildren, !isOpen { closedAt = label.depth }
            lines.append(.folder(label, account, level: level + label.depth, parent: nil, isOpen: hasChildren ? isOpen : nil))
        }
        return lines
    }

    @MainActor
    private static func found(_ words: String, in center: MailboxCenter) -> [MailFolderPanelLine] {
        let showsAccount = center.accounts.count > 1
        let lines = center.accounts.flatMap { account -> [MailFolderPanelLine] in
            let folders = center.folders[account.id] ?? []
            return folders.filter { $0.name.localizedCaseInsensitiveContains(words) }.map { folder in
                let path = (showsAccount ? [account.shortName] : []) + MailFolderPath.parents(of: folder, in: folders)
                let parent = path.isEmpty ? nil : path.joined(separator: " › ")
                return .folder(folder, account, level: 0, parent: parent, isOpen: nil)
            }
        }
        return lines.isEmpty ? [.nothingFound] : lines
    }
}

enum MailFolderPath {
    static func holding(_ folder: MailFolder, in folders: [MailFolder]) -> [MailFolder] {
        [folder] + folders.filter { $0.within == folder.id }
    }

    static func parents(of folder: MailFolder, in folders: [MailFolder]) -> [String] {
        guard folder.depth > 0, let index = folders.firstIndex(where: { $0.id == folder.id }) else { return [] }
        var names: [String] = []
        var depth = folder.depth
        for other in folders[..<index].reversed()
            where other.depth < depth && (other.id == folder.within || other.role == .label && other.within == folder.within) {
            names.append(other.name)
            depth = other.depth
        }
        return names.reversed()
    }
}
