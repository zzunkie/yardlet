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

    func update(_ changes: [MailThreadKey: MailThreadChange]) -> [String: [MailThreadKey: Int]] {
        guard !changes.isEmpty else { return [:] }
        let accounts = Set(changes.keys.map(\.accountID))
        var counts: [String: [MailThreadKey: Int]] = [:]
        func edited(_ list: [MailThreadSummary], _ role: MailFolderRole?, _ folderID: String?) -> (threads: [MailThreadSummary], unread: [MailThreadKey: Int])? {
            var unread: [MailThreadKey: Int] = [:], isTouched = false
            let threads = list.compactMap { thread -> MailThreadSummary? in
                guard let change = changes[thread.id] else { return thread }
                let now = change.leaves(role, folderID) ? nil : change.marking(thread)
                if now != thread { isTouched = true }
                let delta = (now?.isUnread == true ? 1 : 0) - (thread.isUnread ? 1 : 0)
                if delta != 0 { unread[thread.id] = delta }
                return now
            }
            return isTouched ? (threads, unread) : nil
        }
        func count(_ unread: [MailThreadKey: Int], in folderID: String?) {
            if !unread.isEmpty, let folderID { counts[folderID, default: [:]].merge(unread, uniquingKeysWith: +) }
        }
        var nextInboxes = inboxes, nextPromotions = promotions, nextLists = folderLists
        for account in accounts {
            let inboxID = folder(of: account, role: .inbox)?.id
            if let inbox = inboxes[account], let now = edited(inbox, .inbox, inboxID) {
                nextInboxes[account] = now.threads
                count(now.unread, in: inboxID)
            }
            if let promoted = promotions[account], let now = edited(promoted, .inbox, inboxID) {
                nextPromotions[account] = now.threads
                count(now.unread, in: inboxID)
            }
        }
        for (selection, list) in folderLists {
            guard let account = selection.accountID, accounts.contains(account) else { continue }
            let folder = folder(selection)
            guard let now = edited(list, folder?.role, folder?.id) else { continue }
            nextLists[selection] = now.threads
            if folder?.role != .inbox { count(now.unread, in: folder?.id) }
        }
        if nextInboxes != inboxes { inboxes = nextInboxes }
        if nextPromotions != promotions { promotions = nextPromotions }
        if nextLists != folderLists { folderLists = nextLists }
        var changed: [UUID: [String: MailUnreadChange]] = [:]
        for (folderID, unread) in counts {
            for (key, delta) in unread { changed[key.accountID, default: [:]][folderID, default: .init()].add(delta) }
        }
        addUnread(changed)
        for (key, var thread) in opened {
            guard let change = changes[key], !change.movesThread else { continue }
            change.mark(&thread)
            opened[key] = thread
        }
        merge()
        return counts
    }

    func restore(_ failed: Set<MailThreadKey>, of run: MailChangeRun, before later: [MailChangeRun]) {
        guard let before = run.before else { return }
        let accounts = Set(failed.map(\.accountID))
        func back(_ path: WritableKeyPath<ListSnapshot, [MailThreadSummary]?>, to current: [MailThreadSummary],
                  in place: MailChangeLog.Place, _ folder: MailFolder?) -> [MailThreadSummary] {
            guard let old = before[keyPath: path] else { return current }
            var replay = MailListReplay(old.filter { failed.contains($0.id) }, role: folder?.role, folderID: folder?.id)
            guard !replay.threads.isEmpty else { return current }
            for next in later where next.isMissing(from: run, in: place) {
                if let theirs = next.before?[keyPath: path] {
                    next.before?[keyPath: path] = Self.putting(replay.threads, into: theirs, inOrderOf: old)
                }
                replay.apply(next)
            }
            let listed = Set(current.map(\.id))
            return Self.putting(replay.threads.filter { thread in
                listed.contains(thread.id) || run.changes[thread.id]?.leaves(folder?.role, folder?.id) == true
            }, into: current, inOrderOf: old)
        }
        var nextInboxes = inboxes, nextPromotions = promotions, nextLists = folderLists
        for account in accounts {
            let inbox = folder(of: account, role: .inbox)
            if before.inboxes[account] != nil {
                nextInboxes[account] = back(\.inboxes[account], to: inboxes[account] ?? [], in: .inbox(account), inbox)
            }
            if before.promotions[account] != nil {
                nextPromotions[account] = back(\.promotions[account], to: promotions[account] ?? [], in: .promotions(account), inbox)
            }
        }
        for (selection, list) in folderLists {
            guard let account = selection.accountID, accounts.contains(account) else { continue }
            nextLists[selection] = back(\.folderLists[selection], to: list, in: .folder(selection), folder(selection))
        }
        if nextInboxes != inboxes { inboxes = nextInboxes }
        if nextPromotions != promotions { promotions = nextPromotions }
        if nextLists != folderLists { folderLists = nextLists }
        addUnread(unreadTakenBack(failed, of: run, before: later))
        for key in failed {
            guard var thread = before.opened[key] else { continue }
            for next in later {
                next.before?.opened[key]?.takeMarks(of: thread)
                if !next.failed.contains(key) { next.changes[key]?.mark(&thread) }
            }
            opened[key]?.takeMarks(of: thread)
        }
        merge()
    }

    private func unreadTakenBack(_ failed: Set<MailThreadKey>, of run: MailChangeRun,
                                 before later: [MailChangeRun]) -> [UUID: [String: MailUnreadChange]] {
        var changed: [UUID: [String: MailUnreadChange]] = [:]
        for (folderID, unread) in run.unread {
            for (key, delta) in unread where failed.contains(key) {
                let role = folderIndex[key.accountID]?.byID[folderID]?.role
                var change = changed[key.accountID]?[folderID] ?? .init(), isUnread = delta < 0
                change.remove(delta)
                for next in later where !next.failed.contains(key) {
                    guard let theirs = next.changes[key] else { continue }
                    let leaves = theirs.leaves(role, folderID)
                    let now = !leaves && theirs.unread(after: isUnread)
                    let moved = (now ? 1 : 0) - (isUnread ? 1 : 0)
                    if changeLog.isCounted(next, in: key.accountID) {
                        change.remove(next.unread[folderID]?[key] ?? 0)
                        change.add(moved)
                    }
                    next.unread[folderID, default: [:]][key] = moved == 0 ? nil : moved
                    isUnread = now
                    if leaves { break }
                }
                run.unread[folderID]?[key] = nil
                changed[key.accountID, default: [:]][folderID] = change
            }
        }
        return changed
    }

    func takeFolders(_ list: [MailFolder], of id: UUID, asked: Int) {
        guard changeLog.takes(asked, for: .numbers(id)) else { return }
        var unread: [String: MailUnreadChange] = [:], isSettled = true
        let roles = Dictionary(list.map { ($0.id, $0.role) }, uniquingKeysWith: { first, _ in first })
        for run in changeLog.runs(in: id, since: asked) {
            changeLog.forgetUnread(of: run, in: id, settledBy: asked, roles: roles)
            for (folderID, deltas) in run.unread {
                for (key, delta) in deltas where key.accountID == id { unread[folderID, default: .init()].add(delta) }
            }
            let mayCount = run.parts.contains { $0.accountID == id && $0.change.changesUnread }
            if mayCount { if run.finishedAt == nil { run.isCountedAgain.insert(id) } else { isSettled = false } }
        }
        unreadHeld[id] = [:]
        let now = adding(unread, to: list, of: id)
        if folders[id] != now { folders[id] = now }
        if !isSettled { recountLater([id]) }
    }

    func recountLater(_ accounts: Set<UUID>) {
        guard !accounts.isEmpty else { return }
        Task { [weak self] in
            for account in accounts { await self?.recount(account) }
        }
    }

    private func adding(_ unread: [String: MailUnreadChange], to list: [MailFolder], of account: UUID) -> [MailFolder] {
        guard !unread.isEmpty else { return list }
        var list = list
        for index in list.indices where list[index].role != .drafts {
            let folder = list[index]
            guard let change = unread[folder.id], let count = folder.unreadCount else { continue }
            list[index].unreadCount = unreadHeld[account, default: [:]][folder.id, default: .init()].count(count, after: change)
        }
        return list
    }

    private func addUnread(_ changed: [UUID: [String: MailUnreadChange]]) {
        var next = folders
        for (account, unread) in changed {
            next[account] = next[account].map { adding(unread, to: $0, of: account) }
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
