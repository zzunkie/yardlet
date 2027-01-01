import Foundation

extension MailWindowState {
    func click(_ key: MailThreadKey, as click: MailListClick, in center: MailboxCenter) {
        switch click {
        case .open where picks.isPicking, .toggle: picks.toggle(key, besides: selection)
        case .extend: picks.extend(to: key, from: selection, in: rows(in: center))
        case .open:
            if picks.isActive { picks.clear() }
            select(key, in: center)
        }
    }

    func pickAll(in center: MailboxCenter) {
        let rows = rows(in: center)
        guard !rows.isEmpty else { return }
        picks.takeAll(rows)
    }

    func picked(in center: MailboxCenter) -> [MailThreadSummary] {
        picks.keys.isEmpty ? [] : picks.ordered(in: rows(in: center))
    }

    func targets(of thread: MailThreadSummary, in center: MailboxCenter) -> [MailThreadSummary] {
        guard picks.contains(thread.id) else { return [thread] }
        let picked = picked(in: center)
        return picked.isEmpty ? [thread] : picked
    }

    func role(in center: MailboxCenter) -> MailFolderRole {
        searchResults == nil ? center.folder(mailbox)?.role ?? .inbox : .inbox
    }

    func show(_ person: MailFavorite, in center: MailboxCenter) {
        guard person.kind == .person, let address = person.address else { return }
        mailbox = .allInboxes
        showsFolders = false
        searchText = ""
        clearSearch()
        picks.clear()
        self.person = person
        readMail(with: address, in: center)
    }

    func readMail(with address: String, in center: MailboxCenter) {
        searching?.cancel()
        center.noteReading(in: self)
        isSearching = true
        if searchResults == nil { searchResults = [] }
        searching = Task { [weak self] in
            let found = await center.mail(with: address)
            guard let self, !Task.isCancelled, self.person?.address == address else { return }
            self.searchResults = found.threads.filter { center.account($0.id.accountID) != nil }
            self.searchFailures = found.failures.filter { center.account($0.key) != nil }
            self.isSearching = false
        }
    }

    func reload(in center: MailboxCenter) {
        if let address = person?.address { return readMail(with: address, in: center) }
        if searchResults != nil { return runSearch(in: center) }
        Task { await center.load(mailbox) }
    }

    func drop(_ keys: [MailThreadKey], on destination: MailboxSelection, in center: MailboxCenter) -> Bool {
        guard MailDrop.admits(keys, into: destination, from: mailbox, in: center) else { return false }
        switch center.folder(destination)?.role {
        case .trash?: apply(.trashed, to: keys, in: center)
        case .spam?: apply(.spam, to: keys, in: center)
        default: move(keys, to: destination, in: center)
        }
        return true
    }

    func reflect(_ change: MailThreadChange, on keys: [MailThreadKey]) {
        guard let results = searchResults else { return }
        let changed = Set(keys)
        func edited(_ edit: (inout MailThreadSummary) -> Void) -> [MailThreadSummary] {
            results.map { summary in
                guard changed.contains(summary.id) else { return summary }
                var summary = summary
                edit(&summary)
                return summary
            }
        }
        switch change {
        case let .read(read): searchResults = edited { $0.isUnread = !read }
        case let .starred(starred): searchResults = edited { $0.isStarred = starred }
        default: searchResults = results.filter { !changed.contains($0.id) }
        }
    }
}

enum MailDrop {
    @MainActor
    static func admits(_ keys: [MailThreadKey], into destination: MailboxSelection, from source: MailboxSelection?,
                       in center: MailboxCenter) -> Bool {
        guard !keys.isEmpty, let accountID = destination.accountID, let folder = center.folder(destination),
              keys.allSatisfy({ $0.accountID == accountID }), center.abilities(of: accountID).movesThreads,
              destination != source else { return false }
        switch folder.role {
        case .sent, .drafts, .starred: return false
        case .inbox: return source?.accountID != nil
        case .archive, .spam, .trash, .label: return true
        }
    }
}
