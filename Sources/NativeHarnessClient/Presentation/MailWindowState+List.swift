import Foundation

extension MailWindowState {
    func click(_ key: MailThreadKey, as click: MailListClick, in center: MailboxCenter) {
        let rows = rows(in: center), open = selection.flatMap { id in rows.contains { $0.id == id } ? id : nil }
        switch click {
        case .open where picks.isPicking, .toggle: picks.toggle(key, besides: open)
        case .extend: picks.extend(to: key, from: open, in: rows)
        case .open:
            picks.clear()
            select(key, in: center)
        }
    }

    func leave(_ place: MailboxSelection, for next: MailboxSelection, in center: MailboxCenter) {
        guard mailbox == place else { return }
        if searchResults == nil { show(next, in: center) } else { mailbox = next }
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
        renewListing()
        center.noteReading(in: self)
        isSearching = true
        if searchResults == nil { setResults([]) }
        searching = Task { [weak self] in
            let found = await center.mail(with: address)
            guard let self, !Task.isCancelled, self.person?.address == address else { return }
            self.show(found.threads, found.failures, in: center)
        }
    }

    func forward(_ key: MailThreadKey, in center: MailboxCenter) {
        select(key, in: center)
        Task {
            guard let account = center.account(key.accountID), let full = try? await center.open(key),
                  selection == key, let last = full.messages.last(where: { !$0.isDraft }) else { return }
            write(.forward, account: account, message: last, in: full, center: center)
        }
    }

    func reload(in center: MailboxCenter) {
        if let address = person?.address { return readMail(with: address, in: center) }
        if searchResults != nil { return runSearch(in: center) }
        Task { await center.load(mailbox) }
    }
}
