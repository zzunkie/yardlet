import Foundation

struct MailThreadMenu: Equatable {
    let archives: Bool
    let notSpam: Bool
    let untrashes: Bool
    let deletes: Bool
    let moves: Bool
    let reportsSpam: Bool
    let read: Bool
    let star: Bool?

    @MainActor
    init(_ threads: [MailThreadSummary], role: MailFolderRole, in center: MailboxCenter) {
        let accounts = Set(threads.map(\.id.accountID))
        let canMove = !threads.isEmpty && accounts.allSatisfy { center.abilities(of: $0).movesThreads }
        archives = role == .inbox
        notSpam = role == .spam
        untrashes = role == .trash
        deletes = canMove && role != .trash
        moves = canMove && accounts.count == 1
        reportsSpam = canMove && ![.spam, .trash, .sent, .drafts].contains(role)
        read = threads.contains(where: \.isUnread)
        star = role == .trash ? nil : !threads.allSatisfy(\.isStarred)
    }

    struct Destination: Identifiable {
        let folder: MailFolder
        let place: MailboxSelection
        let parents: [String]
        var id: String { folder.id }
    }

    @MainActor
    static func destinations(of keys: [MailThreadKey], from source: MailboxSelection, matching words: String = "",
                             in center: MailboxCenter) -> [Destination] {
        guard let accountID = keys.first?.accountID else { return [] }
        let folders = center.folders[accountID] ?? []
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return folders.compactMap { folder in
            let place = MailboxSelection.folder(accountID: accountID, folderID: folder.id)
            guard !folder.role.isSetAside, MailDrop.admits(keys, into: place, from: source, in: center),
                  words.isEmpty || folder.name.localizedCaseInsensitiveContains(words) else { return nil }
            return Destination(folder: folder, place: place, parents: MailFolderPath.parents(of: folder, in: folders))
        }
    }
}
