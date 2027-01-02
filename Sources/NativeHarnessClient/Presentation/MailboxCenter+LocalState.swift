import Foundation

extension MailboxCenter {
    struct ListSnapshot {
        var inboxes: [UUID: [MailThreadSummary]]
        var promotions: [UUID: [MailThreadSummary]]
        var folderLists: [MailboxSelection: [MailThreadSummary]]
        var opened: [MailThreadKey: MailThread]
    }

    func snapshot() -> ListSnapshot {
        ListSnapshot(inboxes: inboxes, promotions: promotions, folderLists: folderLists, opened: opened)
    }

    func update(_ changes: [MailThreadKey: MailThreadChange]) {
        guard !changes.isEmpty else { return }
        let accounts = Set(changes.keys.map(\.accountID))
        var counts: [UUID: [String: Int]] = [:]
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
        func count(_ delta: Int, in account: UUID, _ folderID: String?) {
            if delta != 0, let folderID { counts[account, default: [:]][folderID, default: 0] += delta }
        }
        var nextInboxes = inboxes, nextPromotions = promotions, nextLists = folderLists
        for account in accounts {
            let inboxID = folder(of: account, role: .inbox)?.id
            if let inbox = inboxes[account], let now = edited(inbox, .inbox, inboxID) {
                nextInboxes[account] = now.threads
                count(now.unread, in: account, inboxID)
            }
            if let promoted = promotions[account], let now = edited(promoted, .inbox, inboxID) {
                nextPromotions[account] = now.threads
                count(now.unread, in: account, inboxID)
            }
        }
        for (selection, list) in folderLists {
            guard let account = selection.accountID, accounts.contains(account) else { continue }
            let folder = folder(selection)
            guard let now = edited(list, folder?.role, folder?.id) else { continue }
            nextLists[selection] = now.threads
            if folder?.role != .inbox { count(now.unread, in: account, folder?.id) }
        }
        if nextInboxes != inboxes { inboxes = nextInboxes }
        if nextPromotions != promotions { promotions = nextPromotions }
        if nextLists != folderLists { folderLists = nextLists }
        addUnread(counts)
        for (key, var thread) in opened {
            guard let change = changes[key], !change.movesThread else { continue }
            change.mark(&thread)
            opened[key] = thread
        }
        merge()
    }

    func restore(_ failed: Set<MailThreadKey>, of run: MailChangeRun, before later: [MailChangeRun]) {
        guard let before = run.before else { return }
        let accounts = Set(failed.map(\.accountID))
        var counts: [UUID: [String: Int]] = [:]
        func back(_ path: WritableKeyPath<ListSnapshot, [MailThreadSummary]?>, to current: [MailThreadSummary],
                  in place: MailChangeLog.Place, of account: UUID, _ folder: MailFolder?) -> [MailThreadSummary] {
            guard let old = before[keyPath: path] else { return current }
            var replay = MailListReplay(old.filter { failed.contains($0.id) }, role: folder?.role, folderID: folder?.id)
            guard !replay.threads.isEmpty else { return current }
            for next in later where next.isMissing(from: run, in: place) {
                if let theirs = next.before?[keyPath: path] {
                    next.before?[keyPath: path] = Self.putting(replay.threads, into: theirs, inOrderOf: old)
                }
                replay.apply(next)
            }
            let now = Self.putting(replay.threads, into: current, inOrderOf: old)
            func unread(_ list: [MailThreadSummary]) -> Int { list.count { $0.isUnread && failed.contains($0.id) } }
            if let folder, run.counted.contains(account) { counts[account, default: [:]][folder.id, default: 0] += unread(now) - unread(current) }
            return now
        }
        var nextInboxes = inboxes, nextPromotions = promotions, nextLists = folderLists
        for account in accounts {
            let inbox = folder(of: account, role: .inbox)
            if before.inboxes[account] != nil {
                nextInboxes[account] = back(\.inboxes[account], to: inboxes[account] ?? [], in: .inbox(account), of: account, inbox)
            }
            if before.promotions[account] != nil {
                nextPromotions[account] = back(\.promotions[account], to: promotions[account] ?? [], in: .promotions(account),
                                               of: account, inbox)
            }
        }
        for (selection, list) in folderLists {
            guard let account = selection.accountID, accounts.contains(account) else { continue }
            nextLists[selection] = back(\.folderLists[selection], to: list, in: .folder(selection), of: account, folder(selection))
        }
        if nextInboxes != inboxes { inboxes = nextInboxes }
        if nextPromotions != promotions { promotions = nextPromotions }
        if nextLists != folderLists { folderLists = nextLists }
        addUnread(counts)
        for key in failed {
            guard var thread = before.opened[key] else { continue }
            for next in later {
                next.before?.opened[key]?.takeMarks(of: thread)
                if !next.failed.contains(key) { next.changes[key]?.mark(&thread) }
            }
            opened[key]?.takeMarks(of: thread)
        }
        merge()
        Task { [weak self] in
            for account in accounts { await self?.recount(account) }
        }
    }

    private func addUnread(_ counts: [UUID: [String: Int]]) {
        var next = folders
        for (account, unread) in counts {
            guard var list = next[account] else { continue }
            for index in list.indices where list[index].role != .drafts {
                guard let more = unread[list[index].id], let count = list[index].unreadCount else { continue }
                list[index].unreadCount = max(0, count + more)
            }
            next[account] = list
        }
        if next != folders { folders = next }
    }

    static func restoring(_ current: [MailThreadSummary], _ old: [MailThreadSummary],
                          _ failed: Set<MailThreadKey>) -> [MailThreadSummary] {
        putting(old.filter { failed.contains($0.id) }, into: current, inOrderOf: old)
    }

    static func putting(_ rows: [MailThreadSummary], into current: [MailThreadSummary],
                        inOrderOf old: [MailThreadSummary]) -> [MailThreadSummary] {
        var back = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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

extension MailThreadChange {
    func mark(_ thread: inout MailThread) {
        switch self {
        case let .read(read):
            thread.summary.isUnread = !read
            for index in thread.messages.indices { thread.messages[index].isUnread = !read && thread.messages[index].isUnread }
        case let .starred(starred): thread.summary.isStarred = starred
        default: break
        }
    }

    func takingBack(_ thread: MailThreadSummary, to old: MailThreadSummary) -> MailThreadSummary {
        var thread = thread
        switch self {
        case .read: thread.isUnread = old.isUnread
        case .starred: thread.isStarred = old.isStarred
        default: break
        }
        return thread
    }
}

extension MailThread {
    mutating func takeMarks(of old: MailThread) {
        summary.isUnread = old.summary.isUnread
        summary.isStarred = old.summary.isStarred
        let unread = Dictionary(old.messages.map { ($0.id, $0.isUnread) }, uniquingKeysWith: { first, _ in first })
        for index in messages.indices {
            if let was = unread[messages[index].id] { messages[index].isUnread = was }
        }
    }
}
