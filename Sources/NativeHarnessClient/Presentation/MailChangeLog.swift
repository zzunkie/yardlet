import Foundation

@MainActor
final class MailChangeRun {
    struct Part {
        let accountID: UUID
        let change: MailThreadChange
        var keys: [MailThreadKey]
        var messages: [String: [MailMovedMessages]] = [:]
    }

    let parts: [Part]
    let changes: [MailThreadKey: MailThreadChange]
    let accounts: Set<UUID>
    let refused: [MailThreadKey: MailFailure]
    let isUndo: Bool
    let generation: Int
    let regroupings: Int
    let prior: [MailThreadKey: MailboxCenter.MailThreadState]
    var before: MailboxCenter.ListSnapshot?
    var subject: String?
    fileprivate(set) var startedAt = 0
    fileprivate(set) var finishedAt: Int?
    var unread: [String: [MailThreadKey: Int]] = [:]
    var isCountedAgain: Set<UUID> = []
    private var readAt: [MailChangeLog.Place: Int] = [:]
    fileprivate(set) var failed: Set<MailThreadKey> = []

    init(_ parts: [Part], changes: [MailThreadKey: MailThreadChange], refused: [MailThreadKey: MailFailure], isUndo: Bool,
         generation: Int, regroupings: Int, prior: [MailThreadKey: MailboxCenter.MailThreadState], before: MailboxCenter.ListSnapshot?) {
        self.parts = parts
        self.changes = changes
        self.refused = refused
        self.isUndo = isUndo
        self.generation = generation
        self.regroupings = regroupings
        self.prior = prior
        self.before = before
        accounts = Set(parts.map(\.accountID))
    }

    func isMissing(from before: MailChangeRun, in place: MailChangeLog.Place) -> Bool {
        finishedAt.map { $0 > before.readAt[place] ?? 0 } ?? true
    }

    func rebase(_ id: UUID, inbox: [MailThreadSummary], promotions: [MailThreadSummary]?, isSplit: Bool, folderID: String?,
                asked: Int, besides settled: [MailChangeRun]) {
        guard let before else { return }
        readAt[.inbox(id)] = asked
        if promotions != nil { readAt[.promotions(id)] = asked }
        let read = Set((inbox + (promotions ?? [])).map(\.id))
        func missing(_ old: [MailThreadSummary]?) -> [MailThreadSummary] {
            lifted(from: old, besides: read, role: .inbox, folderID: folderID, settled)
        }
        let fromInbox = missing(before.inboxes[id]), fromPromotions = missing(before.promotions[id])
        self.before?.inboxes[id] = MailListReplay.adding(isSplit ? fromInbox : fromInbox + fromPromotions, to: inbox)
        if !isSplit {
            self.before?.promotions[id] = nil
        } else if let promotions {
            self.before?.promotions[id] = MailListReplay.adding(fromPromotions, to: promotions)
        }
    }

    func rebase(_ selection: MailboxSelection, _ list: MailListReplay, asked: Int, besides settled: [MailChangeRun]) {
        guard let before else { return }
        readAt[.folder(selection)] = asked
        let missing = lifted(from: before.folderLists[selection], besides: Set(list.threads.map(\.id)), role: list.role,
                             folderID: list.folderID, settled)
        self.before?.folderLists[selection] = MailListReplay.adding(missing, to: list.threads)
    }

    private func lifted(from old: [MailThreadSummary]?, besides read: Set<MailThreadKey>, role: MailFolderRole?, folderID: String?,
                        _ settled: [MailChangeRun]) -> [MailThreadSummary] {
        var replay = MailListReplay((old ?? []).filter { thread in
            !read.contains(thread.id) && changes[thread.id]?.leaves(role, folderID) == true
        }, role: role, folderID: folderID)
        guard !replay.threads.isEmpty else { return [] }
        for run in settled { replay.apply(run) }
        return replay.threads
    }
}

@MainActor
final class MailChangeLog {
    enum Place: Hashable {
        case inbox(UUID)
        case promotions(UUID)
        case folder(MailboxSelection)
        case numbers(UUID)
    }

    private(set) var runs: [MailChangeRun] = []
    private var clock = 0
    private var readings: Set<Int> = []
    private var taken: [Place: Int] = [:]
    private var versions: [Place: Int] = [:]

    func beginReading() -> Int {
        clock += 1
        readings.insert(clock)
        return clock
    }

    func endReading(_ reading: Int) {
        readings.remove(reading)
        prune()
    }

    func takes(_ reading: Int, for place: Place) -> Bool {
        guard reading >= taken[place] ?? 0 else { return false }
        taken[place] = reading
        versions[place, default: 0] += 1
        return true
    }

    func version(of place: Place) -> Int { versions[place] ?? 0 }

    func add(_ run: MailChangeRun) {
        clock += 1
        run.startedAt = clock
        runs.append(run)
    }

    func isCounted(_ run: MailChangeRun, in id: UUID) -> Bool {
        run.finishedAt.map { $0 > taken[.numbers(id)] ?? 0 } ?? true
    }

    func settled(after run: MailChangeRun, by reading: Int) -> [MailChangeRun] {
        runs(after: run).filter { $0.finishedAt.map { $0 <= reading } ?? false }
    }

    func forgetUnread(of run: MailChangeRun, in id: UUID, settledBy reading: Int, roles: [String: MailFolderRole]) {
        let settled = settled(after: run, by: reading)
        guard !settled.isEmpty else { return }
        for folderID in Array(run.unread.keys) {
            run.unread[folderID] = run.unread[folderID]?.filter { key, _ in
                key.accountID != id || !settled.contains {
                    !$0.failed.contains(key) && $0.changes[key]?.settlesUnread(in: roles[folderID], folderID) == true
                }
            }
        }
    }

    func runs(after run: MailChangeRun) -> [MailChangeRun] {
        runs.filter { $0.startedAt > run.startedAt && !$0.accounts.isDisjoint(with: run.accounts) }
    }

    func finish(_ run: MailChangeRun, failed: Set<MailThreadKey>) {
        clock += 1
        run.finishedAt = clock
        run.failed = failed
        prune()
    }

    func replay(_ list: inout MailListReplay, in id: UUID, since reading: Int,
                keeping keep: (MailChangeRun, MailListReplay) -> Void) {
        for run in runs(in: id, since: reading) {
            if run.finishedAt == nil { keep(run, list) }
            list.apply(run)
        }
    }

    func runs(in id: UUID, since reading: Int) -> [MailChangeRun] {
        runs.filter { $0.accounts.contains(id) && $0.finishedAt.map { $0 > reading } ?? true }
    }

    private func prune() {
        let oldest = readings.min() ?? .max
        let underWay = runs.lazy.filter { $0.finishedAt == nil }.map(\.startedAt).min() ?? .max
        runs.removeAll { run in run.finishedAt.map { $0 < oldest && run.startedAt < underWay } ?? false }
    }
}

struct MailListReplay {
    let role: MailFolderRole?
    let folderID: String?
    private(set) var threads: [MailThreadSummary]
    private var lifted: [MailThreadKey: MailThreadSummary] = [:]

    init(_ threads: [MailThreadSummary], role: MailFolderRole?, folderID: String?) {
        self.threads = threads
        self.role = role
        self.folderID = folderID
    }

    mutating func apply(_ changes: [MailThreadKey: MailThreadChange], besides failed: Set<MailThreadKey> = []) {
        threads = threads.compactMap { thread in
            guard let change = changes[thread.id], !failed.contains(thread.id) else { return thread }
            guard change.leaves(role, folderID) else { return change.marking(thread) }
            lifted[thread.id] = thread
            return nil
        }
        let back = lifted.values.filter { thread in
            !failed.contains(thread.id) && changes[thread.id]?.arrives(at: role, folderID) == true
        }
        for thread in back { lifted[thread.id] = nil }
        threads = Self.adding(back, to: threads)
    }

    @MainActor
    mutating func apply(_ run: MailChangeRun) { apply(run.changes, besides: run.failed) }

    static func adding(_ more: [MailThreadSummary], to threads: [MailThreadSummary]) -> [MailThreadSummary] {
        more.isEmpty ? threads : (threads + more).sorted { $0.date > $1.date }
    }
}

extension MailThreadChange {
    func leaves(_ role: MailFolderRole?, _ folderID: String?) -> Bool {
        switch self {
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

    func arrives(at role: MailFolderRole?, _ folderID: String?) -> Bool {
        switch self {
        case .read, .starred: false
        case .archived: role == .archive
        case .notSpam, .untrash: role == .inbox
        case .trashed: role == .trash
        case .spam: role == .spam
        case let .moved(_, to): folderID == to
        }
    }

    var changesUnread: Bool {
        if case .starred = self { false } else { true }
    }

    func settlesUnread(in role: MailFolderRole?, _ folderID: String) -> Bool {
        if case .read = self { true } else { leaves(role, folderID) }
    }

    func unread(after isUnread: Bool) -> Bool {
        if case let .read(read) = self { !read } else { isUnread }
    }

    func marking(_ thread: MailThreadSummary) -> MailThreadSummary {
        var thread = thread
        switch self {
        case let .read(read): thread.isUnread = !read
        case let .starred(starred): thread.isStarred = starred
        default: break
        }
        return thread
    }
}
