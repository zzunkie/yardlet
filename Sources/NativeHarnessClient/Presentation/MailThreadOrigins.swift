import Foundation

struct MailOrigins: Equatable, Sendable {
    let keys: [MailThreadKey]
    let accounts: Set<UUID>
    let mailbox: MailboxSelection?
    let places: [MailThreadKey: String]
    let sources: Set<String>
    let isComplete: Bool

    init(_ keys: [MailThreadKey], in mailbox: MailboxSelection) {
        self.keys = keys
        accounts = Set(keys.map(\.accountID))
        self.mailbox = mailbox
        places = [:]
        sources = []
        isComplete = true
    }

    init(_ keys: [MailThreadKey], places: [MailThreadKey: String]) {
        self.keys = keys
        accounts = Set(keys.map(\.accountID))
        mailbox = nil
        self.places = places
        sources = Set(places.values)
        isComplete = keys.allSatisfy { places[$0] != nil }
    }
}

enum MailDrop {
    @MainActor
    static func admits(_ origins: MailOrigins, into destination: MailboxSelection, in center: MailboxCenter) -> Bool {
        guard !origins.keys.isEmpty, let accountID = destination.accountID, let folder = center.folder(destination),
              origins.accounts == [accountID], center.abilities(of: accountID).movesThreads else { return false }
        let movesSome = if let mailbox = origins.mailbox { destination != mailbox } else { origins.sources != [folder.id] }
        guard movesSome else { return false }
        switch folder.role {
        case .sent, .drafts, .starred: return false
        case .spam, .trash: return true
        case .inbox: return origins.mailbox.map { $0.accountID != nil } ?? origins.isComplete
        case .archive, .label: return origins.isComplete
        }
    }
}

extension MailThreadSummary {
    @MainActor
    func folderID(in center: MailboxCenter) -> String? {
        guard let folderIDs else { return nil }
        let isGmail = center.account(id.accountID)?.provider == .gmail
        func place(_ role: MailFolderRole) -> String? {
            center.folder(of: id.accountID, role: role)?.id ?? (isGmail ? role.defaultID(for: .gmail) : nil)
        }
        if let inbox = place(.inbox), folderIDs.contains(inbox) { return inbox }
        if isGmail {
            return [MailFolderRole.trash, .spam].compactMap(place).first(where: folderIDs.contains) ?? GmailMailTransport.allMail
        }
        let own = Set([MailFolderRole.sent, .drafts].compactMap(place))
        let others = folderIDs.filter { !own.contains($0) }
        return others.count == 1 ? others[0] : others.isEmpty && folderIDs.count == 1 ? folderIDs[0] : nil
    }
}

extension MailboxCenter {
    func role(ofFolder folderID: String, in accountID: UUID) -> MailFolderRole? {
        if let folder = folder(.folder(accountID: accountID, folderID: folderID)) { return folder.role }
        guard account(accountID)?.provider == .gmail else { return nil }
        return [MailFolderRole.inbox, .trash, .spam, .archive].first { $0.defaultID(for: .gmail) == folderID } ?? .label
    }
}

extension MailWindowState {
    func role(of thread: MailThreadSummary, in center: MailboxCenter) -> MailFolderRole? {
        guard searchResults != nil else { return role(in: center) }
        guard let folderID = placed(thread).folderID(in: center) else { return nil }
        return center.role(ofFolder: folderID, in: thread.id.accountID) ?? .label
    }

    func origins(of threads: [MailThreadSummary], in center: MailboxCenter) -> MailOrigins {
        let keys = threads.map(\.id)
        guard searchResults != nil else { return MailOrigins(keys, in: mailbox) }
        return MailOrigins(keys, places: Dictionary(threads.compactMap { thread in
            placed(thread).folderID(in: center).map { (thread.id, $0) }
        }, uniquingKeysWith: { first, _ in first }))
    }

    func origins(of keys: [MailThreadKey], in center: MailboxCenter) -> MailOrigins {
        searchResults == nil ? MailOrigins(keys, in: mailbox) : origins(of: summaries(of: keys), in: center)
    }

    func summaries(of keys: [MailThreadKey]) -> [MailThreadSummary] {
        let wanted = Set(keys)
        var known = Dictionary((searchResults ?? []).filter { wanted.contains($0.id) }.map { ($0.id, $0) },
                               uniquingKeysWith: { first, _ in first })
        if let open = thread?.summary, wanted.contains(open.id), known[open.id] == nil { known[open.id] = open }
        return keys.compactMap { known[$0] }
    }

    func fitting(_ change: MailThreadChange, _ threads: [MailThreadSummary], in center: MailboxCenter) -> [MailThreadSummary] {
        guard searchResults != nil else { return threads }
        return threads.filter { MailThreadMenu.fits(change, role: role(of: $0, in: center)) }
    }

    func placed(_ thread: MailThreadSummary) -> MailThreadSummary {
        guard thread.id == selection, let listed = searchResults?.first(where: { $0.id == thread.id }),
              listed.folderIDs != nil else { return thread }
        return listed
    }
}
