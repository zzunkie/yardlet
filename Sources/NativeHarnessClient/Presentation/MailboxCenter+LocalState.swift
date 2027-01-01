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

    func update(_ changes: [MailThreadKey: MailThreadChange]) {
        guard !changes.isEmpty else { return }
        let accounts = Set(changes.keys.map(\.accountID))
        var counts = folders
        func edited(_ list: [MailThreadSummary], _ role: MailFolderRole?, _ folderID: String?) -> (threads: [MailThreadSummary], unread: Int)? {
            var unread = 0, isTouched = false
            let threads = list.compactMap { thread -> MailThreadSummary? in
                guard let change = changes[thread.id] else { return thread }
                let now = change.leaves(role, folderID) ? nil : change.marking(thread)
                if now != thread { isTouched = true }
                unread += (now?.isUnread == true ? 1 : 0) - (thread.isUnread ? 1 : 0)
                return now
            }
            return isTouched ? (threads, unread) : nil
        }
        func count(_ delta: Int, in account: UUID, _ isFolder: (MailFolder) -> Bool) {
            guard delta != 0, let index = counts[account]?.firstIndex(where: { $0.role != .drafts && isFolder($0) }),
                  let unread = counts[account]?[index].unreadCount else { return }
            counts[account]?[index].unreadCount = max(0, unread + delta)
        }
        var nextInboxes = inboxes, nextPromotions = promotions, nextLists = folderLists
        for account in accounts {
            let inboxID = folder(of: account, role: .inbox)?.id
            if let inbox = inboxes[account], let now = edited(inbox, .inbox, inboxID) {
                nextInboxes[account] = now.threads
                count(now.unread, in: account) { $0.role == .inbox }
            }
            if let promoted = promotions[account], let now = edited(promoted, .inbox, inboxID) {
                nextPromotions[account] = now.threads
                count(now.unread, in: account) { $0.role == .inbox }
            }
        }
        for (selection, list) in folderLists {
            guard let account = selection.accountID, accounts.contains(account) else { continue }
            let folder = folder(selection)
            guard let now = edited(list, folder?.role, folder?.id) else { continue }
            nextLists[selection] = now.threads
            count(now.unread, in: account) { selection == .folder(accountID: account, folderID: $0.id) && $0.role != .inbox }
        }
        if nextInboxes != inboxes { inboxes = nextInboxes }
        if nextPromotions != promotions { promotions = nextPromotions }
        if nextLists != folderLists { folderLists = nextLists }
        if counts != folders { folders = counts }
        for (key, var thread) in opened {
            guard let change = changes[key] else { continue }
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
