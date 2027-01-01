import Foundation

enum WindowsMailDrop: Equatable {
    case mailbox(MailboxSelection, isAdmitted: Bool)
    case favorite(MailFavorite.ID)

    var logWords: String {
        switch self {
        case .mailbox(_, true): "a mailbox"
        case .mailbox(_, false): "a mailbox that refuses"
        case .favorite: "a favorite"
        }
    }
}

enum WindowsMailOpener: Hashable {
    case folders
    case account(UUID)
    case strip(UUID)

    static let hold: Duration = .milliseconds(450)
}

enum WindowsMailQuickAction: Equatable {
    case archive, delete, star(Bool)

    static func offered(_ menu: MailThreadMenu) -> [WindowsMailQuickAction] {
        var actions: [WindowsMailQuickAction] = []
        if menu.archives { actions.append(.archive) }
        if menu.deletes { actions.append(.delete) }
        if let star = menu.star { actions.append(.star(star)) }
        return actions
    }

    var change: MailThreadChange {
        switch self {
        case .archive: .archived
        case .delete: .trashed
        case let .star(star): .starred(star)
        }
    }

    var title: String {
        switch self {
        case .archive: L10n.string("Archive")
        case .delete: L10n.string("Delete")
        case let .star(star): L10n.string(star ? "Star" : "Remove star")
        }
    }
}

enum WindowsMailList {
    static let rowsAtOnce = 40

    static func click(isControlDown: Bool, isShiftDown: Bool) -> MailListClick {
        isShiftDown ? .extend : isControlDown ? .toggle : .open
    }

    static func first(of count: Int, where holds: (Int) -> Bool) -> Int {
        var low = 0, high = count
        while low < high {
            let middle = (low + high) / 2
            if holds(middle) { high = middle } else { low = middle + 1 }
        }
        return low
    }

    static func space(isControlDown: Bool, isShiftDown: Bool, isPicking: Bool) -> MailListClick? {
        guard isPicking || isControlDown else { return nil }
        return isShiftDown ? .extend : .toggle
    }

    static func picked(_ count: Int) -> String {
        L10n.counted(count, "%lld conversation selected", "%lld conversations selected")
    }

    static func logWords(_ filter: MailListFilter) -> String {
        let on = [filter.unread ? "unread" : nil, filter.starred ? "starred" : nil, filter.withFiles ? "files" : nil]
            .compactMap(\.self)
        return on.isEmpty ? "none" : on.joined(separator: ", ")
    }

    static func logWords(_ role: MailFolderRole?) -> String {
        switch role {
        case .inbox: "inbox"
        case .starred: "starred"
        case .sent: "sent"
        case .drafts: "drafts"
        case .archive: "archive"
        case .spam: "spam"
        case .trash: "trash"
        case .label: "label"
        case nil: "gone"
        }
    }

    @MainActor
    static func logWords(for window: MailWindowState, in center: MailboxCenter) -> String {
        if window.person != nil { return "person" }
        switch window.mailbox {
        case .allInboxes: return "all"
        case .promotions: return "promotions"
        case .folder: return logWords(center.folder(window.mailbox)?.role)
        }
    }

    private static let inks: [(light: Int, dark: Int)] = [
        (0x2C5FA8, 0x8FB7EE), (0x2B7350, 0x8ED0A8), (0x6A49A8, 0xC7ACF2), (0x9A4A1F, 0xF0B48E), (0x8A3A66, 0xEBA6CB),
        (0x5E6366, 0xB9BDC2),
    ]
    static var inkCount: Int { inks.count }

    static func ink(at index: Int, dark: Bool) -> Int {
        let pair = inks[index % inks.count]
        return dark ? pair.dark : pair.light
    }
}

struct WindowsMailListTitle: Equatable {
    var name: String
    var parent: String?
    var account: String?
    var tint: Int?
    var count: Int?

    var spoken: String {
        [name, parent, account, count.map { L10n.format("%lld unread", $0) }].compactMap(\.self).joined(separator: ", ")
    }

    @MainActor
    static func shown(in center: MailboxCenter, window: MailWindowState) -> WindowsMailListTitle {
        if let person = window.person { return WindowsMailListTitle(name: person.name) }
        guard window.searchResults == nil else { return WindowsMailListTitle(name: L10n.string("Search results")) }
        switch window.mailbox {
        case .allInboxes:
            return WindowsMailListTitle(name: L10n.string("All inboxes"), count: some(center.unreadInInboxes))
        case .promotions:
            return WindowsMailListTitle(name: L10n.string("Promotions & news"),
                                        count: some(center.promotionThreads.filter(\.isUnread).count))
        case let .folder(accountID, _):
            let isOneOfMany = center.accounts.count > 1
            let account = isOneOfMany ? center.account(accountID) : nil
            let tint = account.flatMap { account in center.accounts.firstIndex { $0.id == account.id } }
            guard let folder = center.folder(window.mailbox) else {
                return WindowsMailListTitle(name: L10n.string("All inboxes"), account: account?.address, tint: tint)
            }
            let parent = MailFolderPath.parents(of: folder, in: center.folders[accountID] ?? []).last
            return WindowsMailListTitle(name: folder.name, parent: parent, account: account?.address, tint: tint,
                                        count: some(folder.unreadCount ?? 0))
        }
    }

    private static func some(_ count: Int) -> Int? { count > 0 ? count : nil }
}

extension MailFolderPanelLine {
    var isOpen: Bool? {
        switch self {
        case let .account(_, _, isOpen), let .strip(_, _, isOpen): isOpen
        case let .folder(_, _, _, _, isOpen): isOpen
        default: nil
        }
    }

    var place: MailboxSelection? {
        switch self {
        case .all: .allInboxes
        case .promotions: .promotions
        case let .favorite(favorite, _, _): favorite.selection
        case let .folder(folder, account, _, _, _): .folder(accountID: account.id, folderID: folder.id)
        default: nil
        }
    }

    var opener: WindowsMailOpener? {
        switch self {
        case let .account(account, _, false): .account(account.id)
        case let .strip(account, _, false): .strip(account.id)
        default: nil
        }
    }

    func toggle(_ folds: inout MailFolderFolds) {
        switch self {
        case let .account(account, _, _): folds.toggledAccounts.formSymmetricDifference([account.id])
        case let .strip(account, _, _): folds.openStrips.formSymmetricDifference([account.id])
        case .folder: if let place { folds.openFolders.formSymmetricDifference([place]) }
        default: break
        }
    }
}
