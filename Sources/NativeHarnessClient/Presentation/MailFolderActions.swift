import Foundation

enum MailFolderAction: Equatable, Sendable {
    case favorite(isOn: Bool)
    case create
    case rename
    case delete(MailFolderDeletion)
    case empty
    case openInGmail

    @MainActor
    static func offered(for selection: MailboxSelection, in center: MailboxCenter) -> [MailFolderAction] {
        guard let accountID = selection.accountID, let folder = center.folder(selection) else { return [] }
        let abilities = center.abilities(of: accountID)
        var actions: [MailFolderAction] = []
        if center.keepsFavoritesHere {
            actions.append(.favorite(isOn: center.isFavorite(.folder(folder.id, of: accountID, named: folder.name))))
        }
        if folder.role == .label, abilities.managesFolders {
            actions += [.create, .rename, .delete(abilities.folderDeletion)]
        }
        if folder.role.isSetAside {
            if center.canEmpty(selection) {
                actions.append(.empty)
            } else if abilities.managesFolders, center.account(accountID)?.provider == .gmail {
                actions.append(.openInGmail)
            }
        }
        return actions
    }

    static func words(for deletion: MailFolderDeletion, count: Int) -> String {
        switch deletion {
        case .keepsMessages:
            L10n.counted(count, "%lld conversation loses this label and stays in the account. This can't be undone.",
                         "%lld conversations lose this label and stay in the account. This can't be undone.")
        case .deletesMessages:
            L10n.counted(count, "%lld message in it is deleted too. This can't be undone.",
                         "%lld messages in it are deleted too. This can't be undone.")
        }
    }

    static func wordsForEmptying(count: Int) -> String {
        L10n.counted(count, "%lld message is deleted for good. This can't be undone.",
                     "%lld messages are deleted for good. This can't be undone.")
    }
}

extension MailboxCenter {
    func renameFolderKeepingFavorite(_ selection: MailboxSelection, to name: String) async throws -> MailboxSelection {
        guard let accountID = selection.accountID else { throw MailFailure.noSuchFolder }
        let before = Set((folders[accountID] ?? []).map(\.id))
        try await renameFolder(selection, to: name)
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = folder(selection) ?? folders[accountID]?.first { !before.contains($0.id) && $0.name == wanted }
        guard let now else { return selection }
        let place = MailboxSelection.folder(accountID: accountID, folderID: now.id)
        if place != selection { leave(selection, for: place) }
        let renamed = MailFavorite.folder(now.id, of: accountID, named: now.name)
        if let old = favorites.first(where: { $0.selection == selection }), old != renamed {
            try await editFavorites { list in list.map { $0.id == old.id ? renamed : $0 } }
        }
        return place
    }

    func deleteFolderAndFavorite(_ selection: MailboxSelection) async throws {
        try await deleteFolder(selection)
        leave(selection)
        if let favorite = favorites.first(where: { $0.selection == selection }) { try await removeFavorite(favorite) }
    }
}
