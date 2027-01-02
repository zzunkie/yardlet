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
    init(_ threads: [MailThreadSummary], in window: MailWindowState, _ center: MailboxCenter) {
        let roles = window.searchResults == nil ? [window.role(in: center)] : Set(threads.map { window.role(of: $0, in: center) })
        let accounts = Set(threads.map(\.id.accountID))
        let canMove = !threads.isEmpty && accounts.allSatisfy { center.abilities(of: $0).movesThreads }
        func fits(_ change: MailThreadChange) -> Bool { roles.contains { Self.fits(change, role: $0) } }
        archives = fits(.archived)
        notSpam = fits(.notSpam)
        untrashes = fits(.untrash)
        deletes = canMove && fits(.trashed)
        moves = canMove && accounts.count == 1 && window.origins(of: threads, in: center).isComplete
        reportsSpam = canMove && fits(.spam)
        read = threads.contains(where: \.isUnread)
        star = roles == [.trash] ? nil : !threads.allSatisfy(\.isStarred)
    }

    static func fits(_ change: MailThreadChange, role: MailFolderRole?) -> Bool {
        switch change {
        case .archived: role == .inbox
        case .notSpam: role == .spam
        case .untrash: role == .trash
        case .trashed: role.map { $0 != .trash } ?? false
        case .spam: role.map { ![.spam, .trash, .sent, .drafts].contains($0) } ?? false
        default: true
        }
    }

    enum Item: Equatable {
        case notSpam, untrash, archive, delete, move, forward, openInNewTab, spam, rule, print, savePDF
        case blockPictures(MailAddress)
        case read(Bool)
        case star(Bool)
        case favorite(MailFavorite, isOn: Bool)
        case openOriginal(MailProvider)
    }

    @MainActor
    static func items(for threads: [MailThreadSummary], in window: MailWindowState, _ center: MailboxCenter,
                      opensTabs: Bool, offersReading: Bool = false) -> [Item] {
        let menu = MailThreadMenu(threads, in: window, center)
        let one = threads.count == 1 ? threads[0] : nil
        var changes: [Item] = []
        if menu.notSpam { changes.append(.notSpam) }
        if menu.untrashes { changes.append(.untrash) }
        if menu.archives { changes.append(.archive) }
        if menu.deletes { changes.append(.delete) }
        if menu.moves { changes.append(.move) }
        var marks: [Item] = [.read(menu.read)]
        if let star = menu.star { marks.append(.star(star)) }
        var opens: [Item] = []
        if let one {
            let account = center.account(one.id.accountID)
            if center.keepsFavoritesHere, let person = MailFavorite.person(of: one, besides: account) {
                marks.append(.favorite(person, isOn: center.isFavorite(person)))
            }
            if opensTabs { opens.append(.openInNewTab) }
            if let account, center.hasOriginal(one.id) { opens.append(.openOriginal(account.provider)) }
        }
        var prints: [Item] = [], pictures: [Item] = []
        if offersReading, let one, let open = window.printable, open.summary.id == one.id {
            prints = [.print, .savePDF]
            pictures = center.pictureSenders(of: open).map(Item.blockPictures)
        }
        let forwards: [Item] = one != nil && window.composition == nil ? [.forward] : []
        let groups = [changes, forwards, marks, pictures, prints, opens, menu.reportsSpam ? [.spam] : []].filter { !$0.isEmpty }
        return Array(groups.joined(separator: [.rule]))
    }

    struct Destination: Identifiable {
        let folder: MailFolder
        let place: MailboxSelection
        let parents: [String]
        var id: String { folder.id }
    }

    @MainActor
    static func destinations(of origins: MailOrigins, matching words: String = "", in center: MailboxCenter) -> [Destination] {
        guard let accountID = origins.keys.first?.accountID else { return [] }
        let folders = center.folders[accountID] ?? []
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return folders.compactMap { folder in
            let place = MailboxSelection.folder(accountID: accountID, folderID: folder.id)
            guard !folder.role.isSetAside, MailDrop.admits(origins, into: place, in: center),
                  words.isEmpty || folder.name.localizedCaseInsensitiveContains(words) else { return nil }
            return Destination(folder: folder, place: place, parents: MailFolderPath.parents(of: folder, in: folders))
        }
    }
}

extension MailFavorite {
    static func person(of thread: MailThreadSummary, besides me: MailAccount?) -> MailFavorite? {
        thread.senders.first { $0.address.caseInsensitiveCompare(me?.address ?? "") != .orderedSame }
            .flatMap { MailFavorite.person($0.address, named: $0.name).checked }
    }
}

extension MailboxCenter {
    func hasOriginal(_ key: MailThreadKey) -> Bool {
        if let opened = openedThread(key) { return opened.webURL != nil }
        return account(key.accountID).map { $0.provider != .imap } ?? false
    }

    func original(of key: MailThreadKey) async throws -> URL {
        if let url = openedThread(key)?.webURL { return url }
        guard let transport = transports[key.accountID] else { throw MailFailure.accountGone }
        guard let url = try await transport.thread(key.threadID).webURL else { throw MailFailure.unsupported }
        return url
    }
}
