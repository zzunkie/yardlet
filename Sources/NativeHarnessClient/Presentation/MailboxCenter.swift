import Foundation
import Observation

enum MailboxPreference {
    static let key = "YardletMailbox"
    static let notificationsKey = "YardletMailNotifications"
    static let cursorsKey = "Yardlet.mailboxCursors"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        SidebarTabReading.isOn(.mail, legacyKey: key, in: defaults)
    }

    static func notifies(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: notificationsKey) as? Bool ?? true
    }
}

@MainActor @Observable
final class MailboxCenter {
    private(set) var isEnabled = false
    private(set) var accounts: [MailAccount] = []
    var accountsReading = AccountsReading.known
    @ObservationIgnored var readAccountsAgain: (@MainActor () -> Void)?
    private(set) var threads: [MailThreadSummary] = []
    private(set) var isLoading = false
    private(set) var failures: [UUID: MailFailure] = [:]
    private(set) var folders: [UUID: [MailFolder]] = [:]
    private(set) var folderLists: [MailboxSelection: [MailThreadSummary]] = [:]
    private(set) var loadingFolders: Set<MailboxSelection> = []
    private(set) var listFailures: [MailboxSelection: MailFailure] = [:]
    private(set) var moreFailures: [MailboxSelection: MailFailure] = [:]
    private(set) var moreInboxFailures: [UUID: MailFailure] = [:]
    private(set) var hasUnseenMail = false
    @ObservationIgnored private var unseenThreads: Set<MailThreadKey> = []

    private(set) var inboxNextPages: [UUID: String] = [:]
    private(set) var folderNextPages: [MailboxSelection: String] = [:]
    @ObservationIgnored private var loadingMore: Set<MailboxSelection> = []
    @ObservationIgnored private var transports: [UUID: any MailAccountTransport] = [:]
    private(set) var inboxes: [UUID: [MailThreadSummary]] = [:]
    @ObservationIgnored private var opened: [MailThreadKey: MailThread] = [:]
    @ObservationIgnored private var openedOrder: [MailThreadKey] = []
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var watches: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var delayedWatches: Set<UUID> = []
    @ObservationIgnored private var isWatching = false
    @ObservationIgnored private var visibleWindows: Set<UUID> = []
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var memoryCursors: [String: String] = [:]
    @ObservationIgnored var announce: (@MainActor ([MailThreadSummary]) -> Void)?
    @ObservationIgnored var watchInterval: Duration = .seconds(60)
    @ObservationIgnored let writing = MailWritingStore()
    @ObservationIgnored private var writers: [Writer] = []
    @ObservationIgnored private var readers: [Writer] = []
    @ObservationIgnored private var lastChosen: MailboxSelection?

    private struct Writer {
        weak var window: MailWindowState?
    }

    static let openedLimit = 30
    static let longestWatchWait: Duration = .seconds(600)

    init(defaults: UserDefaults? = .yardlet) {
        self.defaults = defaults
    }

    func transport(for accountID: UUID) -> (any MailAccountTransport)? { transports[accountID] }

    var isShown: Bool { !visibleWindows.isEmpty }

    func setVisible(_ visible: Bool, window: UUID) {
        if visible {
            visibleWindows.insert(window)
            noteShown()
        } else {
            visibleWindows.remove(window)
        }
    }

    func follow(_ window: MailWindowState) {
        writers.removeAll { $0.window == nil || $0.window === window }
        writers.append(Writer(window: window))
    }

    func isOpen(_ draft: MailComposition, besides window: MailWindowState) -> Bool {
        writers.contains { $0.window !== window && $0.window?.keeps(draft) == true }
    }

    func noteReading(in window: MailWindowState) {
        readers.removeAll { $0.window == nil || $0.window === window }
        readers.append(Writer(window: window))
    }

    func putWritingAside(exceptFor staying: Set<UUID> = []) {
        for writer in writers { writer.window?.putAside(in: self, exceptFor: staying) }
    }

    func setAccounts(_ entries: [(MailAccount, any MailAccountTransport)]) {
        let staying = Set(entries.map { $0.0.id })
        putWritingAside(exceptFor: staying)
        keepCursors(for: staying)
        generation += 1
        let earlier = Dictionary(accounts.map { ($0.id, $0.needsSignIn) }, uniquingKeysWith: { $1 })
        accounts = entries.map(\.0)
        transports = Dictionary(entries.map { ($0.0.id, $0.1) }, uniquingKeysWith: { $1 })
        let kept = Set(accounts.map(\.id))
        inboxes = inboxes.filter { kept.contains($0.key) }
        let asBefore = Set(accounts.filter { earlier[$0.id] == .some($0.needsSignIn) }.map(\.id))
        failures = failures.filter { asBefore.contains($0.key) }
        folders = folders.filter { kept.contains($0.key) }
        folderLists = folderLists.filter { $0.key.accountID.map(kept.contains) ?? false }
        inboxNextPages = inboxNextPages.filter { kept.contains($0.key) }
        folderNextPages = folderNextPages.filter { $0.key.accountID.map(kept.contains) ?? false }
        listFailures = listFailures.filter { $0.key.accountID.map(kept.contains) ?? false }
        moreFailures = [:]
        moreInboxFailures = [:]
        loadingFolders = []
        isLoading = false
        for key in openedOrder where !kept.contains(key.accountID) { opened[key] = nil }
        openedOrder.removeAll { !kept.contains($0.accountID) }
        for (id, watch) in watches { watch.cancel(); watches[id] = nil }
        delayedWatches = []
        if isWatching { for (id, transport) in transports { watches[id] = watch(id, transport) } }
        merge()
        keepUnseen { kept.contains($0.accountID) }
        if !isShown, writing.waits(for: kept) { noteNewMail() }
    }

    func forgetAccount(_ accountID: UUID) {
        pruneCursors { $0 != accountID.uuidString }
        if transports[accountID] != nil {
            setAccounts(accounts.compactMap { account in
                guard account.id != accountID, let transport = transports[account.id] else { return nil }
                return (account, transport)
            })
        }
    }

    func keepCursors(for accounts: Set<UUID>) {
        let ids = Set(accounts.map(\.uuidString))
        pruneCursors { ids.contains($0) }
    }

    private func pruneCursors(keeping keep: (String) -> Bool) {
        memoryCursors = memoryCursors.filter { keep($0.key) }
        guard let saved = defaults?.dictionary(forKey: MailboxPreference.cursorsKey) else { return }
        let remaining = saved.filter { keep($0.key) }
        if remaining.isEmpty { defaults?.removeObject(forKey: MailboxPreference.cursorsKey) }
        else if remaining.count != saved.count { defaults?.set(remaining, forKey: MailboxPreference.cursorsKey) }
    }

    func account(_ id: UUID) -> MailAccount? { accounts.first { $0.id == id } }

    func accountForNewMail(in place: MailboxSelection) -> MailAccount? {
        place.accountID.flatMap(account) ?? accounts.first { $0.needsSignIn != true } ?? accounts.first
    }

    func folder(_ selection: MailboxSelection) -> MailFolder? {
        guard case let .folder(accountID, folderID) = selection else { return nil }
        return folders[accountID]?.first { $0.id == folderID }
    }

    func threads(for selection: MailboxSelection) -> [MailThreadSummary] {
        guard case let .folder(accountID, _) = selection else { return threads }
        if folder(selection)?.role == .inbox { return inboxes[accountID] ?? [] }
        return folderLists[selection] ?? []
    }

    var unreadInInboxes: Int {
        folders.values.reduce(0) { sum, list in sum + (list.first { $0.role == .inbox }?.unreadCount ?? 0) }
    }

    func load(_ selection: MailboxSelection) async {
        lastChosen = selection
        await read(selection)
    }

    private func read(_ selection: MailboxSelection, keepsPages: Bool = false) async {
        moreFailures[selection] = nil
        for id in inboxAccounts(of: selection) ?? [] { moreInboxFailures[id] = nil }
        guard let folder = folder(selection), folder.role != .inbox, let accountID = selection.accountID,
              let transport = transports[accountID] else { return }
        let generation = generation
        loadingFolders.insert(selection)
        defer { if generation == self.generation { loadingFolders.remove(selection) } }
        do {
            let page = try await transport.list(folder, pageToken: nil)
            guard generation == self.generation else { return }
            let kept = keepsPages ? folderLists[selection] ?? [] : []
            let list = Self.joined(page, to: kept, next: folderNextPages[selection])
            folderLists[selection] = list.threads
            folderNextPages[selection] = list.next
            listFailures[selection] = nil
        } catch {
            guard generation == self.generation else { return }
            listFailures[selection] = Self.failure(error)
        }
    }

    func hasMore(_ selection: MailboxSelection) -> Bool {
        if let ids = inboxAccounts(of: selection) { return ids.contains(where: hasMoreInbox) }
        return moreFailures[selection] == nil && folderNextPages[selection] != nil
    }

    func moreFailures(in selection: MailboxSelection) -> [UUID: MailFailure] {
        if let ids = inboxAccounts(of: selection) { return moreInboxFailures.filter { ids.contains($0.key) } }
        guard let accountID = selection.accountID, let failure = moreFailures[selection] else { return [:] }
        return [accountID: failure]
    }

    private func inboxAccounts(of selection: MailboxSelection) -> [UUID]? {
        switch selection {
        case .allInboxes: accounts.map(\.id)
        case let .folder(accountID, _): folder(selection)?.role == .inbox ? [accountID] : nil
        }
    }

    private func hasMoreInbox(_ id: UUID) -> Bool {
        inboxNextPages[id] != nil && moreInboxFailures[id] == nil
    }

    func loadMore(_ selection: MailboxSelection) async {
        guard !loadingMore.contains(selection), hasMore(selection) else { return }
        loadingMore.insert(selection)
        defer { loadingMore.remove(selection) }
        let generation = generation
        if let inboxAccounts = inboxAccounts(of: selection) {
            for id in inboxAccounts where hasMoreInbox(id) {
                guard generation == self.generation, let token = inboxNextPages[id], let transport = transports[id] else { continue }
                do {
                    let page = try await transport.inbox(pageToken: token)
                    guard generation == self.generation else { return }
                    let known = Set((inboxes[id] ?? []).map(\.id))
                    inboxes[id, default: []] += page.threads.filter { !known.contains($0.id) }
                    inboxNextPages[id] = page.nextPageToken
                } catch {
                    guard generation == self.generation else { return }
                    moreInboxFailures[id] = Self.failure(error)
                }
            }
            merge()
            return
        }
        guard let folder = folder(selection), let accountID = selection.accountID, let transport = transports[accountID],
              let token = folderNextPages[selection] else { return }
        do {
            let page = try await transport.list(folder, pageToken: token)
            guard generation == self.generation else { return }
            let known = Set((folderLists[selection] ?? []).map(\.id))
            folderLists[selection, default: []] += page.threads.filter { !known.contains($0.id) }
            folderNextPages[selection] = page.nextPageToken
        } catch {
            guard generation == self.generation else { return }
            moreFailures[selection] = Self.failure(error)
        }
    }

    func refresh() async {
        let generation = generation
        isLoading = true
        defer { if generation == self.generation { isLoading = false } }
        await withTaskGroup(of: (UUID, [MailFolder]?).self) { group in
            for (id, transport) in transports {
                group.addTask { (id, try? await transport.folders()) }
            }
            for await (id, list) in group where generation == self.generation {
                if let list { folders[id] = list }
            }
        }
        await withTaskGroup(of: (UUID, Result<MailPage, Error>).self) { group in
            for (id, transport) in transports {
                group.addTask {
                    do { return (id, .success(try await transport.inbox(pageToken: nil))) } catch { return (id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                guard generation == self.generation else { continue }
                switch result {
                case let .success(page):
                    takeFirstPage(page, for: id)
                    failures[id] = nil
                case let .failure(error):
                    failures[id] = Self.failure(error)
                }
            }
        }
        guard generation == self.generation else { return }
        merge()
        if isWatching {
            for (id, transport) in transports where watches[id] == nil && failures[id] == nil { watches[id] = watch(id, transport) }
        }
    }

    private func takeFirstPage(_ page: MailPage, for id: UUID) {
        moreInboxFailures[id] = nil
        for selection in moreFailures.keys where selection.accountID == id { moreFailures[selection] = nil }
        let list = Self.joined(page, to: inboxes[id] ?? [], next: inboxNextPages[id])
        inboxes[id] = list.threads
        inboxNextPages[id] = list.next
    }

    private static func joined(_ page: MailPage, to existing: [MailThreadSummary],
                               next: String?) -> (threads: [MailThreadSummary], next: String?) {
        guard existing.count > page.threads.count, page.nextPageToken != nil, next != page.nextPageToken,
              let oldest = page.threads.last?.date else { return (page.threads, page.nextPageToken) }
        let fresh = Set(page.threads.map(\.id))
        return (page.threads + existing.filter { !fresh.contains($0.id) && $0.date < oldest }, next)
    }

    func networkReturned() async {
        guard !delayedWatches.isEmpty || failures.values.contains(where: { $0.kind == .unavailable }) else { return }
        await catchUp()
    }

    func catchUp() async {
        moreFailures = moreFailures.filter { $0.value.kind != .unavailable }
        moreInboxFailures = moreInboxFailures.filter { $0.value.kind != .unavailable }
        let delayed = delayedWatches, failed = failures.filter { $0.value.kind == .unavailable && !delayed.contains($0.key) }
        delayedWatches = []
        if isWatching {
            for (id, transport) in transports where delayed.contains(id) {
                watches[id]?.cancel()
                watches[id] = watch(id, transport)
            }
        }
        for reader in readers { reader.window?.readMissed(in: self) }
        let lists = Set(listFailures.filter { $0.value.kind == .unavailable }.keys).union(lastChosen.map { [$0] } ?? [])
        await withTaskGroup(of: Void.self) { group in
            for selection in lists { group.addTask { await self.read(selection, keepsPages: true) } }
            for id in failed.keys { group.addTask { await self.readMissed(id) } }
        }
    }

    func search(_ query: String, accountID: UUID? = nil) async -> (threads: [MailThreadSummary], failures: [UUID: MailFailure]) {
        let targets = transports.filter { accountID == nil || $0.key == accountID }
        var found: [MailThreadSummary] = [], failures: [UUID: MailFailure] = [:]
        await withTaskGroup(of: (UUID, Result<[MailThreadSummary], Error>).self) { group in
            for (id, transport) in targets {
                group.addTask {
                    do { return (id, .success(try await transport.search(query, pageToken: nil).threads)) } catch { return (id, .failure(error)) }
                }
            }
            for await (id, result) in group {
                switch result {
                case let .success(threads): found += threads
                case let .failure(error): failures[id] = Self.failure(error)
                }
            }
        }
        return (found.sorted { $0.date > $1.date }, failures)
    }

    func openedThread(_ key: MailThreadKey) -> MailThread? { opened[key] }

    func subject(of key: MailThreadKey) -> String? {
        let listed = summary(key) ?? folderLists.lazy.filter { $0.key.accountID == key.accountID }
            .compactMap { $0.value.first { $0.id == key } }.first
        return listed?.subject ?? opened[key]?.summary.subject
    }

    func open(_ key: MailThreadKey) async throws -> MailThread {
        guard let transport = transports[key.accountID] else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This account is no longer in the mailbox."))
        }
        let generation = generation
        let thread = try await transport.thread(key.threadID)
        guard generation == self.generation else { return thread }
        remember(thread, for: key)
        if MailReadSync.marksOpenedThreadsRead, thread.summary.isUnread || summary(key)?.isUnread == true {
            let previous = state(of: key)
            update(key, with: .read(true))
            Task { [weak self] in try? await self?.send(.read(true), to: key, restoring: previous) }
        }
        return opened[key] ?? thread
    }

    func apply(_ change: MailThreadChange, to key: MailThreadKey) async throws {
        let previous = state(of: key)
        update(key, with: change)
        try await send(change, to: key, restoring: previous)
    }

    private func state(of key: MailThreadKey) -> (isUnread: Bool, isStarred: Bool)? {
        let summary = summary(key) ?? folderLists.values.lazy.compactMap { $0.first { $0.id == key } }.first
            ?? opened[key]?.summary
        return summary.map { ($0.isUnread, $0.isStarred) }
    }

    private func send(_ change: MailThreadChange, to key: MailThreadKey,
                      restoring previous: (isUnread: Bool, isStarred: Bool)?) async throws {
        guard let transport = transports[key.accountID] else { return }
        let generation = generation
        do {
            try await transport.change(key.threadID, change)
        } catch {
            guard generation == self.generation else { throw Self.failure(error) }
            switch change {
            case .read: if let previous { update(key, with: .read(!previous.isUnread)) }
            case .starred: if let previous { update(key, with: .starred(previous.isStarred)) }
            case .archived, .notSpam, .untrash:
                _ = await reread(key.accountID, arrived: [])
                for selection in folderLists.keys where selection.accountID == key.accountID { await read(selection) }
                await recount(key.accountID)
            }
            throw Self.failure(error)
        }
        guard change == .notSpam || change == .untrash else { return }
        Task { [weak self] in
            await self?.reread(key.accountID, arrived: [])
            await self?.recount(key.accountID)
        }
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if !enabled { forget() }
    }

    private func keepUnseen(_ isUnseen: (MailThreadKey) -> Bool) {
        guard hasUnseenMail, !unseenThreads.isEmpty || accounts.isEmpty else { return }
        unseenThreads = unseenThreads.filter(isUnseen)
        if unseenThreads.isEmpty, !writing.waits(for: Set(accounts.map(\.id))) { hasUnseenMail = false }
    }

    func noteNewMail() {
        if !hasUnseenMail { hasUnseenMail = true }
    }

    func save(_ composition: MailComposition) async throws -> MailComposition {
        guard let transport = transports[composition.accountID] else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This account is no longer in the mailbox."))
        }
        var saved = composition
        saved.draftID = try await transport.saveDraft(composition)
        saved.savedFiles = composition.attachments
        return saved
    }

    @discardableResult
    func sendDraft(_ draftID: String, of composition: MailComposition) async throws -> MailThreadKey? {
        guard let transport = transports[composition.accountID] else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This account is no longer in the mailbox."))
        }
        _ = try await transport.sendDraft(draftID)
        return await afterWriting(composition)
    }

    @discardableResult
    func discard(_ composition: MailComposition) async throws -> MailThreadKey? {
        guard let id = composition.draftID else { return composition.threadKey }
        guard let transport = transports[composition.accountID] else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This account is no longer in the mailbox."))
        }
        try await transport.discardDraft(id)
        return await afterWriting(composition, isDiscarded: true)
    }

    func composition(editing message: MailMessage, in thread: MailThread) async throws -> MailComposition {
        let key = thread.summary.id
        guard let transport = transports[key.accountID] else {
            throw MailFailure(kind: .unavailable, message: L10n.string("This account is no longer in the mailbox."))
        }
        let draftID = try await transport.draftID(forMessage: message.id)
        let line = { (addresses: [MailAddress]) in addresses.map(MailComposition.formatted).joined(separator: ", ") }
        let answered = thread.messages.last { !$0.isDraft && $0.date <= message.date }
        let references = [answered?.references, answered?.messageID].compactMap { $0 }.joined(separator: " ")
        let kind: MailComposition.Kind = answered == nil && (message.references ?? "").isEmpty ? .new : .reply
        var composition = MailComposition(accountID: key.accountID, kind: kind, threadID: key.threadID, draftID: draftID,
                                          to: line(message.to), cc: line(message.cc), bcc: line(message.bcc),
                                          subject: message.subject, body: message.text, inReplyTo: answered?.messageID,
                                          references: references.isEmpty ? nil : references)
        composition.keepsDraftFiles = !message.attachments.isEmpty
        composition.originalFiles = message.attachments.map(\.name)
        return composition
    }

    @discardableResult
    func afterWriting(_ composition: MailComposition, keeping draftID: String? = nil,
                      isDiscarded: Bool = false) async -> MailThreadKey? {
        let account = composition.accountID
        var place: MailThreadKey?
        if let key = composition.threadKey {
            place = await readWritten(key, draftID: draftID, isDiscarded: isDiscarded)
            _ = await reread(account, arrived: [])
        }
        Task { [weak self] in await self?.rereadWritten(account, counts: draftID == nil) }
        return place
    }

    private func readWritten(_ key: MailThreadKey, draftID: String?, isDiscarded: Bool) async -> MailThreadKey? {
        guard let transport = transports[key.accountID] else { return key }
        let isAlone = opened[key].map { $0.messages.count == 1 && $0.messages[0].isDraft } ?? false
        if isAlone, isDiscarded {
            replace(key, with: nil)
            return nil
        }
        if let fresh = try? await transport.thread(key.threadID) {
            guard transports[key.accountID] != nil else { return key }
            remember(fresh, for: key)
            tellReaders(key, isNow: key)
            return key
        }
        guard isAlone else { return key }
        guard let draftID else {
            replace(key, with: nil)
            return nil
        }
        guard draftID != key.threadID, let moved = try? await transport.thread(draftID), transports[key.accountID] != nil
        else { return key }
        let next = MailThreadKey(accountID: key.accountID, threadID: draftID)
        replace(key, with: moved.summary)
        remember(moved, for: next)
        tellReaders(key, isNow: next)
        return next
    }

    func tellReaders(_ key: MailThreadKey, isNow place: MailThreadKey) {
        for reader in readers { reader.window?.follow(key, to: place, in: self) }
    }

    func tellReaders(of move: MailMove, besides window: MailWindowState) {
        for reader in readers where reader.window !== window { reader.window?.follow(move, in: self) }
    }

    private func replace(_ key: MailThreadKey, with summary: MailThreadSummary?) {
        opened[key] = nil
        openedOrder.removeAll { $0 == key }
        for (selection, list) in folderLists where list.contains(where: { $0.id == key }) {
            folderLists[selection] = list.compactMap { $0.id == key ? summary : $0.id == summary?.id ? nil : $0 }
        }
    }

    private func rereadWritten(_ account: UUID, counts: Bool) async {
        let roles: [MailFolderRole] = counts ? [.drafts, .sent] : [.drafts]
        for selection in folderLists.keys where selection.accountID == account {
            if let role = folder(selection)?.role, roles.contains(role) { await read(selection, keepsPages: true) }
        }
        if counts { await recount(account) }
    }

    func noteShown() {
        unseenThreads = []
        if hasUnseenMail { hasUnseenMail = false }
    }

    func forget() {
        stopWatching()
        lastChosen = nil
        setAccounts([])
        unseenThreads = []
        hasUnseenMail = false
        memoryCursors = [:]
        defaults?.removeObject(forKey: MailboxPreference.cursorsKey)
    }

    func forgetEverything() {
        for writer in writers { writer.window?.forgetAccounts(keeping: []) }
        writing.forgetAccounts(except: [])
        forget()
    }

    func startWatching() {
        guard !isWatching else { return }
        isWatching = true
        for (id, transport) in transports where watches[id] == nil { watches[id] = watch(id, transport) }
    }

    func stopWatching() {
        isWatching = false
        for watch in watches.values { watch.cancel() }
        watches = [:]
        delayedWatches = []
    }

    private func watch(_ id: UUID, _ transport: any MailAccountTransport) -> Task<Void, Never> {
        let interval = watchInterval
        return Task { [weak self] in
            var wait = interval
            while !Task.isCancelled {
                do {
                    guard let self else { return }
                    if let cursor = self.cursor(for: id) {
                        let changes = try await transport.changes(since: cursor)
                        guard !Task.isCancelled else { return }
                        let read = changes.changed ? await self.reread(id, arrived: changes.arrivedThreadIDs) : true
                        if changes.changed, !Task.isCancelled { await self.recount(id) }
                        if read, !Task.isCancelled { self.setCursor(changes.cursor, for: id) }
                    } else {
                        let cursor = try await transport.changeCursor()
                        guard !Task.isCancelled else { return }
                        self.setCursor(cursor, for: id)
                    }
                    wait = interval
                    self.delayedWatches.remove(id)
                    await self.readMissed(id)
                } catch {
                    guard let self, !Task.isCancelled else { return }
                    if Self.isSignInRefusal(error) {
                        self.failures[id] = Self.failure(error)
                        self.watches[id] = nil
                        self.delayedWatches.remove(id)
                        return
                    }
                    self.delayedWatches.insert(id)
                    wait = min(wait * 2, Self.longestWatchWait)
                }
                try? await Task.sleep(for: wait)
            }
        }
    }

    private func readMissed(_ id: UUID) async {
        guard !isLoading, failures[id] != nil || folders[id] == nil, let transport = transports[id] else { return }
        let generation = generation
        if folders[id] == nil, let list = try? await transport.folders(), generation == self.generation { folders[id] = list }
        if failures[id] != nil { await reread(id, arrived: []) }
    }

    @discardableResult
    private func reread(_ id: UUID, arrived: [String]) async -> Bool {
        guard let transport = transports[id] else { return false }
        let generation = generation
        guard let page = try? await transport.inbox(pageToken: nil) else { return false }
        guard generation == self.generation else { return true }
        takeFirstPage(page, for: id)
        failures[id] = nil
        merge()
        let unread = Set(page.threads.filter(\.isUnread).map(\.id))
        keepUnseen { $0.accountID != id || unread.contains($0) }
        let threads = page.threads.filter { arrived.contains($0.id.threadID) && $0.isUnread }
        guard !threads.isEmpty else { return true }
        if !isShown {
            unseenThreads.formUnion(threads.map(\.id))
            noteNewMail()
        }
        announce?(threads)
        return true
    }

    private func recount(_ id: UUID) async {
        guard let transport = transports[id] else { return }
        let generation = generation
        guard let list = try? await transport.folders(), generation == self.generation, folders[id] != list else { return }
        folders[id] = list
    }

    private func cursor(for id: UUID) -> String? {
        guard let defaults else { return memoryCursors[id.uuidString] }
        return (defaults.dictionary(forKey: MailboxPreference.cursorsKey) as? [String: String])?[id.uuidString]
    }

    private func setCursor(_ cursor: String, for id: UUID) {
        guard let defaults else {
            memoryCursors[id.uuidString] = cursor
            return
        }
        var cursors = defaults.dictionary(forKey: MailboxPreference.cursorsKey) as? [String: String] ?? [:]
        guard cursors[id.uuidString] != cursor else { return }
        cursors[id.uuidString] = cursor
        defaults.set(cursors, forKey: MailboxPreference.cursorsKey)
    }

    private func summary(_ key: MailThreadKey) -> MailThreadSummary? {
        inboxes[key.accountID]?.first { $0.id == key }
    }

    private func remember(_ thread: MailThread, for key: MailThreadKey) {
        opened[key] = thread
        openedOrder.removeAll { $0 == key }
        openedOrder.append(key)
        while openedOrder.count > Self.openedLimit { opened[openedOrder.removeFirst()] = nil }
    }

    private func update(_ key: MailThreadKey, with change: MailThreadChange) {
        func changed(_ list: [MailThreadSummary], leaves: Bool) -> [MailThreadSummary] {
            guard let index = list.firstIndex(where: { $0.id == key }) else { return list }
            var list = list
            if leaves { list.remove(at: index); return list }
            switch change {
            case let .read(read): list[index].isUnread = !read
            case let .starred(starred): list[index].isStarred = starred
            case .archived, .notSpam, .untrash: break
            }
            return list
        }
        func count(_ list: [MailThreadSummary], as updated: [MailThreadSummary], in isFolder: (MailFolder) -> Bool) {
            func isUnread(_ list: [MailThreadSummary]) -> Bool { list.first { $0.id == key }?.isUnread == true }
            guard isUnread(list) != isUnread(updated),
                  let index = folders[key.accountID]?.firstIndex(where: { $0.role != .drafts && isFolder($0) }),
                  let unread = folders[key.accountID]?[index].unreadCount else { return }
            folders[key.accountID]?[index].unreadCount = max(0, unread + (isUnread(updated) ? 1 : -1))
        }
        if let inbox = inboxes[key.accountID] {
            let updated = changed(inbox, leaves: change == .archived)
            inboxes[key.accountID] = updated
            count(inbox, as: updated) { $0.role == .inbox }
            merge()
        }
        for (selection, list) in folderLists where selection.accountID == key.accountID {
            let role = folder(selection)?.role
            let leaves = (change == .notSpam && role == .spam) || (change == .untrash && role == .trash)
                || (change == .archived && role == .inbox) || (change == .starred(false) && role == .starred)
            let updated = changed(list, leaves: leaves)
            guard updated != list else { continue }
            folderLists[selection] = updated
            count(list, as: updated) { selection == .folder(accountID: key.accountID, folderID: $0.id) && $0.role != .inbox }
        }
        if var thread = opened[key] {
            switch change {
            case let .read(read):
                thread.summary.isUnread = !read
                for index in thread.messages.indices { thread.messages[index].isUnread = !read && thread.messages[index].isUnread }
            case let .starred(starred): thread.summary.isStarred = starred
            case .archived, .notSpam, .untrash: break
            }
            opened[key] = thread
        }
    }

    private func merge() {
        var merged = accounts.flatMap { inboxes[$0.id] ?? [] }.sorted { $0.date > $1.date }
        let readTo = accounts.compactMap { hasMoreInbox($0.id) ? inboxes[$0.id]?.last?.date : nil }.max()
        if let readTo { merged.removeAll { $0.date < readTo } }
        if merged != threads { threads = merged }
    }

    static func isSignInRefusal(_ error: Error) -> Bool {
        if case OAuthAPISession.Failure.signInRequired = error { return true }
        return (error as? MailFailure)?.kind == .signInRequired
    }

    static func failure(_ error: Error) -> MailFailure {
        error as? MailFailure ?? MailFailure(kind: isSignInRefusal(error) ? .signInRequired : .unavailable,
                                             message: error.localizedDescription)
    }
}

struct MailMove: Equatable {
    let id = UUID()
    let from: MailThreadKey
    let to: MailThreadKey?
}

@MainActor @Observable
final class MailWindowState {
    var mailbox: MailboxSelection = .allInboxes
    var showsFolders = false
    var toggledAccounts: Set<UUID> = []
    var foldedLabels: Set<UUID> = []
    var selection: MailThreadKey?
    private(set) var moved: MailMove?
    var searchText = ""
    private(set) var searchResults: [MailThreadSummary]?
    private(set) var searchFailures: [UUID: MailFailure] = [:]
    private(set) var isSearching = false
    private(set) var thread: MailThread? {
        didSet { if thread?.summary.id != oldValue?.summary.id { attachments.leave() } }
    }
    @ObservationIgnored let attachments = MailAttachmentViewer()
    private(set) var isOpening = false
    private(set) var failure: MailFailure?

    var composition: MailComposition?
    private(set) var sendsAt: Date?
    private(set) var isSending = false
    private(set) var isSaving = false
    private(set) var writingFailure: String?
    private(set) var draftInHand: String?
    private(set) var isTakingDraftToSend = false
    @ObservationIgnored private var placeInHand: MailThreadKey?

    @ObservationIgnored private var opening: Task<Void, Never>?
    @ObservationIgnored private var searching: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var lastSave: Task<Void, Never>?
    @ObservationIgnored private var saves: [UUID: (accountID: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored private var sendingAccount: UUID?
    @ObservationIgnored private var isAway = false
    @ObservationIgnored private var isResting = false
    @ObservationIgnored private var unsentNote: String?
    private struct DraftState {
        var openedContent: [String]?
        var draftID: String?
        var savedFiles: [URL]?
    }

    @ObservationIgnored private var drafts: [UUID: [UUID: DraftState]] = [:]
    @ObservationIgnored private var movedDrafts: [UUID: String] = [:]
    @ObservationIgnored private var toldOfLoss: [UUID: Bool] = [:]

    @ObservationIgnored var undoWindow: Duration = .seconds(5)

    init() {}

    var isLeaving: Bool { sendsAt != nil || isSending || isTakingDraftToSend }

    func write(_ kind: MailComposition.Kind, account: MailAccount, message: MailMessage? = nil, in thread: MailThread? = nil,
               center: MailboxCenter) {
        guard !isLeaving else { return }
        keepAsDraft(in: center)
        let started = message.flatMap { message in thread.map { MailComposition.answering(message, in: $0, as: kind, from: account) } }
            ?? MailComposition(accountID: account.id)
        open(started, in: center)
    }

    private func open(_ started: MailComposition, in center: MailboxCenter) {
        drafts[started.accountID, default: [:]][started.id] = DraftState(openedContent: started.content, draftID: started.draftID)
        place(started, in: center)
    }

    private func place(_ started: MailComposition, failure: String? = nil, in center: MailboxCenter) {
        isAway = false
        unsentNote = nil
        writingFailure = failure
        composition = started
        center.follow(self)
    }

    func resume(in center: MailboxCenter, draft: MailComposition? = nil) {
        isAway = false
        isResting = false
        guard composition == nil, !isLeaving,
              let kept = center.writing.take(for: Set(center.accounts.map(\.id)), draft: draft) else { return }
        let started = kept.composition
        drafts[started.accountID, default: [:]][started.id] = DraftState(draftID: started.draftID, savedFiles: started.savedFiles)
        let unsent = kept.wasLeaving ? L10n.string("This message has not been sent yet. Check it and send it again.") : nil
        let note = kept.failure ?? unsent
        place(started, failure: note, in: center)
        unsentNote = kept.wasLeaving ? note : nil
    }

    func leave(_ center: MailboxCenter) {
        isAway = true
        attachments.leave()
        if !isLeaving, let composition, unsentNote != nil || isChanged(composition) { putAside(in: center) }
    }

    func rest(in center: MailboxCenter) {
        isResting = true
        attachments.leave()
        guard !isLeaving else { return }
        keepOpen(in: center)
    }

    private func keepOpen(in center: MailboxCenter) {
        guard let composition else { return }
        guard unsentNote != nil || isChanged(composition) else { return center.writing.forget(composition.id) }
        center.writing.keep(composition, failure: unsentNote, wasLeaving: unsentNote != nil, isOpen: true)
    }

    func putAside(in center: MailboxCenter, exceptFor staying: Set<UUID> = []) {
        guard let current = composition, !staying.contains(current.accountID) else { return }
        let waits = sendsAt != nil
        undoSend()
        composition = nil
        writingFailure = nil
        guard waits || isSending || unsentNote != nil || isChanged(current) else { return center.writing.forget(current.id) }
        center.writing.keep(current, failure: isSending ? MailFailure.perhapsSent : unsentNote, wasLeaving: waits || isSending || unsentNote != nil)
    }

    private func comeBack(_ written: MailComposition, _ error: any Error, wasLeaving: Bool, in center: MailboxCenter) {
        let isOpen = composition?.id == written.id
        if isResting || !center.isShown { center.noteNewMail() }
        if isOpen, !isAway, !isResting {
            writingFailure = error.localizedDescription
            if wasLeaving { unsentNote = writingFailure }
            keepOpen(in: center)
            return
        }
        if isOpen { composition = nil }
        center.writing.keep(written, failure: error.localizedDescription, wasLeaving: wasLeaving)
        if !isAway, !isResting { resume(in: center) }
    }

    var losesByDiscarding: Bool {
        composition.map { $0.draftID != nil || isChanged($0) } ?? false
    }

    func keeps(_ draft: MailComposition) -> Bool {
        guard let composition, MailWritingStore.isSame(composition, draft) else { return false }
        guard isAway || isResting, !isLeaving, saves.isEmpty, unsentNote == nil, !isChanged(composition) else { return true }
        self.composition = nil
        writingFailure = nil
        return false
    }

    func isChanged(_ composition: MailComposition) -> Bool {
        drafts[composition.accountID]?[composition.id]?.openedContent.map { $0 != composition.content } ?? true
    }

    private func withDraft(_ message: MailMessage, in thread: MailThread, center: MailboxCenter,
                           _ act: @escaping @MainActor (MailComposition) async throws -> Void) {
        draftInHand = message.id
        placeInHand = thread.summary.id
        failure = nil
        let chosen = selection, account = thread.summary.id.accountID
        let saving = saves.values.contains { $0.accountID == account } ? lastSave : nil
        Task {
            defer {
                draftInHand = nil
                placeInHand = nil
                isTakingDraftToSend = false
            }
            await saving?.value
            let (message, thread) = latest(message, in: thread, center)
            do {
                let draft = try await center.composition(editing: message, in: thread)
                guard center.account(draft.accountID) != nil else { return }
                try await act(draft)
            } catch {
                guard isStill(chosen) else { return }
                failure = MailboxCenter.failure(error)
            }
        }
    }

    private func isStill(_ chosen: MailThreadKey?) -> Bool {
        selection == chosen || (placeInHand != nil && selection == placeInHand)
    }

    private func latest(_ message: MailMessage, in thread: MailThread, _ center: MailboxCenter) -> (MailMessage, MailThread) {
        guard message.isDraft, let fresh = placeInHand.flatMap(center.openedThread) else { return (message, thread) }
        let known = Set(thread.messages.map(\.id)), drafts = fresh.messages.filter(\.isDraft)
        let new = drafts.filter { !known.contains($0.id) }
        let draft = drafts.first { $0.id == message.id } ?? (new.count == 1 ? new[0] : nil)
        return draft.map { ($0, fresh) } ?? (message, thread)
    }

    func edit(_ message: MailMessage, in thread: MailThread, center: MailboxCenter) {
        guard draftInHand == nil, composition == nil else { return }
        let chosen = selection
        withDraft(message, in: thread, center: center) { [self] draft in
            guard composition == nil, isStill(chosen) else { return }
            guard !center.isOpen(draft, besides: self) else { throw MailFailure.openElsewhere }
            if center.writing.holds(draft: draft) {
                guard !isAway, !isResting else { return }
                resume(in: center, draft: draft)
                guard composition == nil else { return }
                guard !center.writing.holds(draft: draft) else { throw MailFailure.openElsewhere }
            }
            open(draft, in: center)
        }
    }

    func save(in center: MailboxCenter) async {
        guard let current = composition, sendsAt == nil, isChanged(current) else { return }
        await enqueueSave(current, in: center).value
    }

    @discardableResult
    private func enqueueSave(_ snapshot: MailComposition, in center: MailboxCenter, closes: Bool = false) -> Task<Void, Never> {
        let previous = lastSave
        let saveID = UUID()
        let task = Task {
            await previous?.value
            defer {
                self.saves[saveID] = nil
                if closes, Task.isCancelled { center.writing.letGo(snapshot.id) }
            }
            guard !Task.isCancelled else { return }
            let snapshot = self.withDraftState(snapshot)
            self.isSaving = true
            defer { if !Task.isCancelled { self.isSaving = false } }
            do {
                let saved = try await center.save(snapshot)
                center.writing.saved(saved)
                guard !Task.isCancelled else { return }
                self.noteSaved(saved)
                self.noteLoss(of: snapshot, savedAs: saved, in: center)
                if self.composition?.id == snapshot.id, self.isResting || self.unsentNote != nil { self.keepOpen(in: center) }
                if self.composition?.id == snapshot.id, self.unsentNote == nil { self.writingFailure = nil }
                self.follow(saved, to: await center.afterWriting(saved, keeping: saved.draftID), in: center)
            } catch {
                guard !Task.isCancelled else { return }
                let snapshot = self.noteUnsaved(snapshot)
                if closes { return self.comeBack(snapshot, error, wasLeaving: false, in: center) }
                if self.composition?.id == snapshot.id { self.writingFailure = error.localizedDescription }
            }
        }
        saves[saveID] = (snapshot.accountID, task)
        lastSave = task
        return task
    }

    private func withDraftState(_ written: MailComposition) -> MailComposition {
        var written = written
        let state = drafts[written.accountID]?[written.id]
        written.draftID = state?.draftID ?? written.draftID
        written.savedFiles = state?.savedFiles
        written.threadID = movedDrafts[written.id] ?? written.threadID
        return written
    }

    private func follow(_ written: MailComposition, to place: MailThreadKey?, in center: MailboxCenter,
                        before: [MailThreadSummary] = []) {
        guard let key = written.threadKey else { return }
        if place != key {
            movedDrafts[written.id] = place?.threadID
            if let place, composition?.id == written.id { composition?.threadID = place.threadID }
        }
        follow(key, to: place, in: center, before: before)
        if place == nil, let moved, moved.from == key { center.tellReaders(of: moved, besides: self) }
    }

    func follow(_ move: MailMove, in center: MailboxCenter) {
        let isShown = selection == move.from
        guard isShown || moved?.from != move.from else { return }
        searchResults = searchResults?.filter { $0.id != move.from }
        moved = move
        guard isShown else { return }
        let isRead = !isAway && !isResting && rows(in: center).contains { $0.id == move.to }
        select(isRead ? move.to : nil, in: center)
    }

    func follow(_ key: MailThreadKey, to place: MailThreadKey?, in center: MailboxCenter, before: [MailThreadSummary] = []) {
        let isShown = selection == key
        if let place, placeInHand == key { placeInHand = place }
        let next = place ?? (isShown && !isAway && !isResting ? Self.readNeighbor(of: key, in: before) : nil)
        if place != key, isShown || moved?.from != key {
            let summary = place.flatMap(center.openedThread)?.summary
            searchResults = searchResults?.compactMap { $0.id == key ? summary : $0 }
            moved = MailMove(from: key, to: next)
        }
        guard isShown else { return }
        guard let place else { return select(next, in: center) }
        if place != key {
            opening?.cancel()
            isOpening = false
            selection = place
        }
        thread = center.openedThread(place) ?? thread
    }

    private static func neighbor(of key: MailThreadKey, in rows: [MailThreadSummary]) -> MailThreadSummary? {
        guard let index = rows.firstIndex(where: { $0.id == key }) else { return nil }
        return rows.indices.contains(index + 1) ? rows[index + 1] : index > 0 ? rows[index - 1] : nil
    }

    private static func readNeighbor(of key: MailThreadKey, in rows: [MailThreadSummary]) -> MailThreadKey? {
        neighbor(of: key, in: rows).flatMap { $0.isUnread ? nil : $0.id }
    }

    private func noteSaved(_ saved: MailComposition) {
        drafts[saved.accountID, default: [:]][saved.id] = DraftState(openedContent: saved.content, draftID: saved.draftID,
                                                                     savedFiles: saved.savedFiles)
        guard composition?.id == saved.id, composition?.accountID == saved.accountID,
              composition?.draftID != saved.draftID || composition?.savedFiles != saved.savedFiles else { return }
        composition?.draftID = saved.draftID
        composition?.savedFiles = saved.savedFiles
    }

    private func noteLoss(of written: MailComposition, savedAs saved: MailComposition, in center: MailboxCenter) {
        guard let earlier = written.draftID, earlier != saved.draftID,
              let account = center.account(written.accountID), account.provider != .imap else { return }
        toldOfLoss[written.id] = toldOfLoss[written.id] == true ? nil : false
    }

    private func takesLoss(of written: MailComposition) -> Bool {
        guard toldOfLoss[written.id] == false else { return false }
        toldOfLoss[written.id] = nil
        return true
    }

    private func noteUnsaved(_ written: MailComposition) -> MailComposition {
        guard written.draftID != nil else { return written }
        var written = written
        written.savedFiles = []
        drafts[written.accountID, default: [:]][written.id] = DraftState(draftID: written.draftID, savedFiles: [])
        if composition?.id == written.id, composition?.accountID == written.accountID { composition?.savedFiles = [] }
        return written
    }

    func close(in center: MailboxCenter) {
        guard composition != nil, !isLeaving else { return }
        keepAsDraft(in: center)
        resume(in: center)
    }

    private func keepAsDraft(in center: MailboxCenter) {
        guard let current = composition else { return }
        composition = nil
        writingFailure = nil
        guard isChanged(current) else { return center.writing.forget(current.id) }
        center.writing.keep(current, isClosing: true)
        enqueueSave(current, in: center, closes: true)
    }

    func discard(in center: MailboxCenter) {
        guard let current = composition, sendsAt == nil, !isSending else { return }
        composition = nil
        writingFailure = nil
        center.writing.forget(current.id)
        let previous = lastSave
        let isSaved = !isChanged(current)
        Task {
            await previous?.value
            var current = current
            current.draftID = drafts[current.accountID]?[current.id]?.draftID ?? current.draftID
            current.threadID = movedDrafts[current.id] ?? current.threadID
            let before = rows(in: center)
            do {
                follow(current, to: try await center.discard(current), in: center, before: before)
            } catch {
                guard center.account(current.accountID) != nil else { return }
                let reason = L10n.format("The draft could not be discarded: %@", error.localizedDescription)
                comeBack(withDraftState(current), MailFailure(kind: .unavailable, message: reason), wasLeaving: false, in: center)
                if isSaved, composition?.id == current.id { drafts[current.accountID]?[current.id]?.openedContent = current.content }
            }
        }
        resume(in: center)
    }

    func send(in center: MailboxCenter) {
        guard let current = composition, sendsAt == nil, !isSending else { return }
        guard !MailComposition.recipients(current.to + "," + current.cc + "," + current.bcc).isEmpty else {
            writingFailure = L10n.string("Add at least one recipient.")
            return
        }
        writingFailure = nil
        unsentNote = nil
        let wait = undoWindow
        sendsAt = .now.addingTimeInterval(Double(wait.components.seconds))
        sendingAccount = current.accountID
        sending = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, self.sendsAt != nil else { return }
            self.sendsAt = nil
            self.isSending = true
            defer { if !Task.isCancelled { self.isSending = false } }
            await self.lastSave?.value
            guard !Task.isCancelled else { return }
            var current = self.withDraftState(current)
            do {
                if current.draftID == nil || self.isChanged(current) {
                    do {
                        let saved = try await center.save(current)
                        center.writing.saved(saved)
                        guard !Task.isCancelled else { return }
                        self.noteSaved(saved)
                        self.noteLoss(of: current, savedAs: saved, in: center)
                        current = saved
                    } catch {
                        if !Task.isCancelled { current = self.noteUnsaved(current) }
                        throw error
                    }
                }
                if self.takesLoss(of: current) { throw MailFailure.draftGone }
                guard let draftID = current.draftID else { return }
                let before = self.rows(in: center)
                let place: MailThreadKey?
                do {
                    place = try await center.sendDraft(draftID, of: current)
                } catch let failure as MailFailure where failure.kind == .gone && !current.keepsDraftFiles {
                    guard !Task.isCancelled else { return }
                    current = self.noteUnsaved(current)
                    self.toldOfLoss[current.id] = true
                    throw MailFailure.draftGone
                }
                center.writing.forget(current.id)
                guard !Task.isCancelled else { return }
                if self.composition?.id == current.id { self.composition = nil }
                self.follow(current, to: place, in: center, before: before)
                self.isSending = false
                if !self.isAway { self.resume(in: center) }
            } catch {
                guard !Task.isCancelled else { return }
                self.isSending = false
                self.comeBack(current, error, wasLeaving: true, in: center)
            }
        }
    }

    func undoSend() {
        guard sendsAt != nil, !isSending else { return }
        sending?.cancel()
        sending = nil
        sendsAt = nil
    }

    func sendDraft(_ message: MailMessage, in thread: MailThread, center: MailboxCenter) {
        guard draftInHand == nil, composition == nil, !isLeaving else { return }
        isTakingDraftToSend = true
        withDraft(message, in: thread, center: center) { [self] draft in
            guard composition == nil else { return }
            guard !center.isOpen(draft, besides: self), !center.writing.isOpen(draft: draft) else { throw MailFailure.openElsewhere }
            guard !center.writing.holds(draft: draft) else {
                throw MailFailure(kind: .unavailable,
                                  message: L10n.string("This message has not been sent yet. Check it and send it again."))
            }
            open(draft, in: center)
            isTakingDraftToSend = false
            send(in: center)
        }
    }

    func discardDraft(_ message: MailMessage, in thread: MailThread, center: MailboxCenter) {
        guard draftInHand == nil else { return }
        withDraft(message, in: thread, center: center) { [self] draft in
            guard !center.isOpen(draft, besides: self) else { throw MailFailure.openElsewhere }
            let before = rows(in: center)
            follow(draft, to: try await center.discard(draft), in: center, before: before)
        }
    }

    func rows(in center: MailboxCenter) -> [MailThreadSummary] {
        let source = searchResults ?? center.threads(for: mailbox)
        let words = searchText.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        guard !words.isEmpty, searchResults == nil else { return source }
        return source.filter { thread in
            let text = ([thread.subject, thread.snippet] + thread.senders.flatMap { [$0.name ?? "", $0.address] })
                .joined(separator: " ").lowercased()
            return words.allSatisfy(text.contains)
        }
    }

    func show(_ mailbox: MailboxSelection, in center: MailboxCenter) {
        self.mailbox = mailbox
        showsFolders = false
        searchText = ""
        clearSearch()
        Task { await center.load(mailbox) }
    }

    func forgetAccounts(keeping kept: Set<UUID>) {
        if let id = selection?.accountID, !kept.contains(id) {
            opening?.cancel()
            opening = nil
            selection = nil
            thread = nil
            failure = nil
            isOpening = false
        }
        if let id = mailbox.accountID, !kept.contains(id) {
            mailbox = .allInboxes
            searchText = ""
            clearSearch()
        }
        searchResults = searchResults?.filter { kept.contains($0.id.accountID) }
        searchFailures = searchFailures.filter { kept.contains($0.key) }
        toggledAccounts.formIntersection(kept)
        foldedLabels.formIntersection(kept)
        drafts = drafts.filter { kept.contains($0.key) }
        for save in saves.values where !kept.contains(save.accountID) { save.task.cancel() }
        if saves.values.allSatisfy({ $0.task.isCancelled }) { isSaving = false }
        if let id = sendingAccount, !kept.contains(id) {
            sending?.cancel()
            sending = nil
            sendingAccount = nil
            sendsAt = nil
            isSending = false
        }
        if let id = composition?.accountID, !kept.contains(id) {
            composition = nil
            writingFailure = nil
        }
    }

    func reset() {
        forgetAccounts(keeping: [])
        for task in [opening, searching, sending, lastSave] { task?.cancel() }
        mailbox = .allInboxes
        showsFolders = false
        selection = nil
        thread = nil
        isOpening = false
        failure = nil
        searchText = ""
        searchResults = nil
        searchFailures = [:]
        isSearching = false
        composition = nil
        sendsAt = nil
        isSending = false
        writingFailure = nil
    }

    func select(_ key: MailThreadKey?, in center: MailboxCenter) {
        guard key != selection || (key != nil && !isOpening) else { return }
        center.noteReading(in: self)
        opening?.cancel()
        selection = key
        failure = nil
        thread = key.flatMap(center.openedThread)
        guard let key else { isOpening = false; return }
        isOpening = thread == nil
        opening = Task { [weak self] in
            do {
                let thread = try await center.open(key)
                guard let self, !Task.isCancelled, self.selection == key else { return }
                self.thread = thread
            } catch {
                guard let self, !Task.isCancelled, self.selection == key else { return }
                self.failure = MailboxCenter.failure(error)
            }
            if let self, self.selection == key { self.isOpening = false }
        }
    }

    func apply(_ change: MailThreadChange, in center: MailboxCenter) {
        guard let key = selection else { return }
        failure = nil
        let before = rows(in: center)
        let next = Self.neighbor(of: key, in: before)?.id
        Task {
            do {
                try await center.apply(change, to: key)
                guard selection == key else { return }
                if !rows(in: center).contains(where: { $0.id == key }), before.contains(where: { $0.id == key }) {
                    select(next, in: center)
                } else {
                    thread = center.openedThread(key)
                }
            } catch {
                guard selection == key else { return }
                failure = MailboxCenter.failure(error)
            }
        }
    }

    func readMissed(in center: MailboxCenter) {
        if let selection, thread == nil, failure?.kind == .unavailable { select(selection, in: center) }
        if searchFailures.values.contains(where: { $0.kind == .unavailable }) { runSearch(in: center) }
    }

    func runSearch(in center: MailboxCenter) {
        center.noteReading(in: self)
        searching?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { clearSearch(); return }
        isSearching = true
        let account = mailbox.accountID
        searching = Task { [weak self] in
            let found = await center.search(query, accountID: account)
            guard let self, !Task.isCancelled, self.searchText.trimmingCharacters(in: .whitespacesAndNewlines) == query else { return }
            self.searchResults = found.threads.filter { center.account($0.id.accountID) != nil }
            self.searchFailures = found.failures.filter { center.account($0.key) != nil }
            self.isSearching = false
        }
    }

    func clearSearch() {
        searching?.cancel()
        searchResults = nil
        searchFailures = [:]
        isSearching = false
    }
}
