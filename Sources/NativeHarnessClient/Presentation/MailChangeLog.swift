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
    fileprivate(set) var finishedAt: Int?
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

    func rebase(_ id: UUID, inbox: [MailThreadSummary], promotions: [MailThreadSummary]?, isSplit: Bool) {
        guard let before else { return }
        let read = Set((inbox + (promotions ?? [])).map(\.id))
        func missing(_ old: [MailThreadSummary]?) -> [MailThreadSummary] {
            (old ?? []).filter { changes[$0.id] != nil && !read.contains($0.id) }
        }
        let fromInbox = missing(before.inboxes[id]), fromPromotions = missing(before.promotions[id])
        self.before?.inboxes[id] = MailListReplay.adding(isSplit ? fromInbox : fromInbox + fromPromotions, to: inbox)
        if !isSplit {
            self.before?.promotions[id] = nil
        } else if let promotions {
            self.before?.promotions[id] = MailListReplay.adding(fromPromotions, to: promotions)
        }
    }

    func rebase(_ selection: MailboxSelection, _ list: [MailThreadSummary]) {
        guard let before else { return }
        let read = Set(list.map(\.id))
        let missing = (before.folderLists[selection] ?? []).filter { changes[$0.id] != nil && !read.contains($0.id) }
        self.before?.folderLists[selection] = MailListReplay.adding(missing, to: list)
    }
}

@MainActor
final class MailChangeLog {
    enum Place: Hashable {
        case inbox(UUID)
        case folder(MailboxSelection)
    }

    private(set) var runs: [MailChangeRun] = []
    private var clock = 0
    private var readings: Set<Int> = []
    private var taken: [Place: Int] = [:]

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
        return true
    }

    func add(_ run: MailChangeRun) { runs.append(run) }

    func finish(_ run: MailChangeRun, failed: Set<MailThreadKey>) {
        clock += 1
        run.finishedAt = clock
        run.failed = failed
        prune()
    }

    func replay(_ list: inout MailListReplay, in id: UUID, since reading: Int,
                keeping keep: (MailChangeRun, [MailThreadSummary]) -> Void) {
        for run in runs(in: id, since: reading) {
            if run.finishedAt == nil { keep(run, list.threads) }
            list.apply(run.changes, besides: run.failed)
        }
    }

    func runs(in id: UUID, since reading: Int) -> [MailChangeRun] {
        runs.filter { $0.accounts.contains(id) && $0.finishedAt.map { $0 > reading } ?? true }
    }

    private func prune() {
        let oldest = readings.min() ?? .max
        runs.removeAll { $0.finishedAt.map { $0 < oldest } ?? false }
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
