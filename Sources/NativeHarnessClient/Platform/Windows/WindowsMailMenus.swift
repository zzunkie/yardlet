import Foundation

extension MailThreadMenu.Item {
    var change: MailThreadChange? {
        switch self {
        case .notSpam: .notSpam
        case .untrash: .untrash
        case .archive: .archived
        case .delete: .trashed
        case let .read(isRead): .read(isRead)
        case let .star(isStarred): .starred(isStarred)
        case .spam: .spam
        case .move, .forward, .openInNewTab, .rule, .favorite, .openOriginal, .print, .savePDF, .blockPictures: nil
        }
    }

    var title: String {
        switch self {
        case .notSpam: L10n.string("Not spam")
        case .untrash: L10n.string("Move out of the Trash")
        case .archive: L10n.string("Archive")
        case .delete: L10n.string("Delete")
        case .move: L10n.string("Move to…")
        case .forward: L10n.string("Mail forward")
        case let .read(isRead): L10n.string(isRead ? "Mark as read" : "Mark as unread")
        case let .star(isStarred): L10n.string(isStarred ? "Star" : "Remove star")
        case let .favorite(person, isOn):
            isOn ? L10n.format("Remove %@ from favorites", person.name) : L10n.format("Add %@ to favorites", person.name)
        case .openInNewTab: L10n.string("Open in New Tab")
        case let .openOriginal(provider): L10n.string(provider == .outlook ? "Open in Outlook" : "Open in Gmail")
        case .spam: L10n.string("Report as spam")
        case .print: L10n.string("Print…")
        case .savePDF: L10n.string("Save as PDF…")
        case let .blockPictures(sender): L10n.format("Block Images from %@", sender.displayName)
        case .rule: ""
        }
    }
}

enum WindowsMailThreadMenu {
    static func offered(_ items: [MailThreadMenu.Item]) -> [MailThreadMenu.Item] {
        var offered: [MailThreadMenu.Item] = []
        for item in items where !isMissing(item) && (item != .rule || (offered.last ?? .rule) != .rule) { offered.append(item) }
        if offered.last == .rule { offered.removeLast() }
        return offered
    }

    private static func isMissing(_ item: MailThreadMenu.Item) -> Bool {
        switch item {
        case .print, .savePDF, .blockPictures: true
        default: false
        }
    }
}

extension MailFolderAction {
    var title: String {
        switch self {
        case let .favorite(isOn): L10n.string(isOn ? "Remove from favorites" : "Add to favorites")
        case .create: L10n.string("New mailbox inside…")
        case .rename: L10n.string("Rename…")
        case .delete: L10n.string("Delete…")
        case .empty: L10n.string("Empty…")
        case .openInGmail: L10n.string("Open in Gmail")
        }
    }

    var startsGroup: Bool {
        switch self {
        case .create, .empty, .openInGmail: true
        case .favorite, .rename, .delete: false
        }
    }
}

enum WindowsMailboxName {
    static func chosen(_ typed: String, insteadOf name: String) -> String? {
        let words = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty || words == name ? nil : words
    }
}
