import Foundation

extension MailboxCenter {
    struct ListSnapshot {
        var inboxes: [UUID: [MailThreadSummary]]
        var promotions: [UUID: [MailThreadSummary]]
        var folderLists: [MailboxSelection: [MailThreadSummary]]
        var folders: [UUID: [MailFolder]]
        var opened: [MailThreadKey: MailThread]
    }

    func snapshot() -> ListSnapshot {
        ListSnapshot(inboxes: inboxes, promotions: promotions, folderLists: folderLists, folders: folders, opened: opened)
    }

    func update(_ keys: Set<MailThreadKey>, with change: MailThreadChange) {
        guard !keys.isEmpty else { return }
        let accounts = Set(keys.map(\.accountID))
        var counts = folders
        func changed(_ list: [MailThreadSummary], leaves: Bool) -> [MailThreadSummary] {
            guard list.contains(where: { keys.contains($0.id) }) else { return list }
            if leaves { return list.filter { !keys.contains($0.id) } }
            return list.map { summary in
                guard keys.contains(summary.id) else { return summary }
                var summary = summary
                switch change {
                case let .read(read): summary.isUnread = !read
                case let .starred(starred): summary.isStarred = starred
                default: break
                }
                return summary
            }
        }
        func count(_ old: [MailThreadSummary], _ new: [MailThreadSummary], in account: UUID, _ isFolder: (MailFolder) -> Bool) {
            func unread(_ list: [MailThreadSummary]) -> Int { list.filter { keys.contains($0.id) && $0.isUnread }.count }
            let delta = unread(new) - unread(old)
            guard delta != 0, let index = counts[account]?.firstIndex(where: { $0.role != .drafts && isFolder($0) }),
                  let unread = counts[account]?[index].unreadCount else { return }
            counts[account]?[index].unreadCount = max(0, unread + delta)
        }
        var nextInboxes = inboxes, nextPromotions = promotions, nextLists = folderLists
        for account in accounts {
            let inboxID = folder(of: account, role: .inbox)?.id
            let leaves = Self.leaves(change, role: .inbox, folderID: inboxID)
            if let inbox = inboxes[account] {
                let updated = changed(inbox, leaves: leaves)
                nextInboxes[account] = updated
                count(inbox, updated, in: account) { $0.role == .inbox }
            }
            if let promoted = promotions[account] {
                let updated = changed(promoted, leaves: leaves)
                nextPromotions[account] = updated
                count(promoted, updated, in: account) { $0.role == .inbox }
            }
        }
        for (selection, list) in folderLists {
            guard let account = selection.accountID, accounts.contains(account) else { continue }
            let folder = folder(selection)
            let updated = changed(list, leaves: Self.leaves(change, role: folder?.role, folderID: folder?.id))
            guard updated != list else { continue }
            nextLists[selection] = updated
            count(list, updated, in: account) { selection == .folder(accountID: account, folderID: $0.id) && $0.role != .inbox }
        }
        if nextInboxes != inboxes { inboxes = nextInboxes }
        if nextPromotions != promotions { promotions = nextPromotions }
        if nextLists != folderLists { folderLists = nextLists }
        if counts != folders { folders = counts }
        for key in keys {
            guard var thread = opened[key] else { continue }
            switch change {
            case let .read(read):
                thread.summary.isUnread = !read
                for index in thread.messages.indices { thread.messages[index].isUnread = !read && thread.messages[index].isUnread }
            case let .starred(starred): thread.summary.isStarred = starred
            default: continue
            }
            opened[key] = thread
        }
        merge()
    }

    static func leaves(_ change: MailThreadChange, role: MailFolderRole?, folderID: String?) -> Bool {
        switch change {
        case .read: false
        case let .starred(starred): !starred && role == .starred
        case .archived: role == .inbox
        case .notSpam: role == .spam
        case .untrash: role == .trash
        case .trashed: role != .trash
        case .spam: role != .spam
        case let .moved(from, _): folderID == from
        }
    }

    func restore(_ before: ListSnapshot, _ failed: Set<MailThreadKey>) {
        let accounts = Set(failed.map(\.accountID))
        var nextInboxes = inboxes, nextPromotions = promotions, nextLists = folderLists
        for account in accounts {
            if let old = before.inboxes[account] { nextInboxes[account] = Self.restoring(inboxes[account] ?? [], old, failed) }
            if let old = before.promotions[account] {
                nextPromotions[account] = Self.restoring(promotions[account] ?? [], old, failed)
            }
        }
        for (selection, old) in before.folderLists {
            guard let account = selection.accountID, accounts.contains(account), folderLists[selection] != nil else { continue }
            nextLists[selection] = Self.restoring(folderLists[selection] ?? [], old, failed)
        }
        if nextInboxes != inboxes { inboxes = nextInboxes }
        if nextPromotions != promotions { promotions = nextPromotions }
        if nextLists != folderLists { folderLists = nextLists }
        var counts = folders
        for account in accounts { counts[account] = before.folders[account] ?? counts[account] }
        if counts != folders { folders = counts }
        for key in failed {
            guard let old = before.opened[key], var thread = opened[key] else { continue }
            thread.summary.isUnread = old.summary.isUnread
            thread.summary.isStarred = old.summary.isStarred
            let unread = Dictionary(old.messages.map { ($0.id, $0.isUnread) }, uniquingKeysWith: { first, _ in first })
            for index in thread.messages.indices {
                if let was = unread[thread.messages[index].id] { thread.messages[index].isUnread = was }
            }
            opened[key] = thread
        }
        merge()
        Task { [weak self] in
            for account in accounts { await self?.recount(account) }
        }
    }

    static func restoring(_ current: [MailThreadSummary], _ old: [MailThreadSummary],
                          _ failed: Set<MailThreadKey>) -> [MailThreadSummary] {
        var back = Dictionary(old.filter { failed.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !back.isEmpty else { return current }
        let list = current.map { back.removeValue(forKey: $0.id) ?? $0 }
        guard !back.isEmpty else { return list }
        let order = Dictionary(old.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { first, _ in first })
        return (list + back.values).enumerated().sorted { lhs, rhs in
            switch (order[lhs.element.id], order[rhs.element.id]) {
            case let (left?, right?): left < right
            default: lhs.element.date == rhs.element.date ? lhs.offset < rhs.offset : lhs.element.date > rhs.element.date
            }
        }.map(\.element)
    }
}
