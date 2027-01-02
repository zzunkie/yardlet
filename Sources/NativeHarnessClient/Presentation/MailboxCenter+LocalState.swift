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
        let sums = Self.sums(counts)
        for (account, unread) in sums {
            for (folderID, more) in unread {
                guard let count = folderIndex[account]?.byID[folderID]?.unreadCount else { continue }
                var excess = -(count + more)
                Self.drop(&excess, from: &counts[folderID, default: [:]], of: account)
            }
        }
        addUnread(sums)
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
                                 before later: [MailChangeRun]) -> [UUID: [String: Int]] {
        var counts: [String: [MailThreadKey: Int]] = [:]
        for (folderID, unread) in run.unread {
            for (key, delta) in unread where failed.contains(key) {
                let role = folderIndex[key.accountID]?.byID[folderID]?.role
                var more = -delta, isUnread = delta < 0
                for next in later where !next.failed.contains(key) {
                    guard let change = next.changes[key] else { continue }
                    let leaves = change.leaves(role, folderID)
                    let now = !leaves && change.unread(after: isUnread)
                    let moved = (now ? 1 : 0) - (isUnread ? 1 : 0)
                    if changeLog.isCounted(next, in: key.accountID) { more += moved - (next.unread[folderID]?[key] ?? 0) }
                    next.unread[folderID, default: [:]][key] = moved
                    isUnread = now
                    if leaves { break }
                }
                run.unread[folderID]?[key] = nil
                counts[folderID, default: [:]][key] = more
            }
        }
        return Self.sums(counts)
    }

    func takeFolders(_ list: [MailFolder], of id: UUID, asked: Int) {
        guard changeLog.takes(asked, for: .numbers(id)) else { return }
        var unread: [String: Int] = [:], isSettled = true
        let runs = changeLog.runs(in: id, since: asked)
        for run in runs {
            changeLog.forgetUnread(of: run, settledBy: asked)
            for (folderID, deltas) in run.unread {
                for (key, delta) in deltas where key.accountID == id { unread[folderID, default: 0] += delta }
            }
            let mayCount = run.parts.contains { $0.accountID == id && $0.change.changesUnread }
            if mayCount { if run.finishedAt == nil { run.isCountedAgain.insert(id) } else { isSettled = false } }
        }
        for folder in list {
            guard let count = folder.unreadCount, let more = unread[folder.id] else { continue }
            var excess = -(count + more)
            for run in runs where excess > 0 { Self.drop(&excess, from: &run.unread[folder.id, default: [:]], of: id) }
        }
        let now = Self.adding(unread, to: list)
        if folders[id] != now { folders[id] = now }
        if !isSettled { recountLater([id]) }
    }

    func recountLater(_ accounts: Set<UUID>) {
        guard !accounts.isEmpty else { return }
        Task { [weak self] in
            for account in accounts { await self?.recount(account) }
        }
    }

    private static func drop(_ excess: inout Int, from unread: inout [MailThreadKey: Int], of account: UUID) {
        guard excess > 0 else { return }
        for (key, delta) in unread where excess > 0 && delta < 0 && key.accountID == account {
            unread[key] = nil
            excess += delta
        }
    }

    private static func sums(_ counts: [String: [MailThreadKey: Int]]) -> [UUID: [String: Int]] {
        var sums: [UUID: [String: Int]] = [:]
        for (folderID, unread) in counts {
            for (key, delta) in unread { sums[key.accountID, default: [:]][folderID, default: 0] += delta }
        }
        return sums
    }

    private static func adding(_ unread: [String: Int], to list: [MailFolder]) -> [MailFolder] {
        guard !unread.isEmpty else { return list }
        var list = list
        for index in list.indices where list[index].role != .drafts {
            guard let more = unread[list[index].id], let count = list[index].unreadCount else { continue }
            list[index].unreadCount = max(0, count + more)
        }
        return list
    }

    private func addUnread(_ counts: [UUID: [String: Int]]) {
        var next = folders
        for (account, unread) in counts {
            next[account] = next[account].map { Self.adding(unread, to: $0) }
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
