import Foundation

extension MailboxCenter {
    func keepCursors(for accounts: Set<UUID>) {
        let ids = Set(accounts.map(\.uuidString))
        pruneCursors { ids.contains($0) }
    }

    func pruneCursors(keeping keep: (String) -> Bool) {
        memoryCursors = memoryCursors.filter { keep($0.key) }
        guard let saved = defaults?.dictionary(forKey: MailboxPreference.cursorsKey) else { return }
        let remaining = saved.filter { keep($0.key) }
        if remaining.isEmpty { defaults?.removeObject(forKey: MailboxPreference.cursorsKey) }
        else if remaining.count != saved.count { defaults?.set(remaining, forKey: MailboxPreference.cursorsKey) }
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

    func watch(_ id: UUID, _ transport: any MailAccountTransport) -> Task<Void, Never> {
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

    func readMissed(_ id: UUID) async {
        guard !isLoading, failures[id] != nil || promotionFailures[id] != nil || folders[id] == nil, transports[id] != nil else { return }
        if folders[id] == nil { await recount(id) }
        if failures[id] != nil || promotionFailures[id] != nil { await reread(id, arrived: []) }
    }

    @discardableResult
    func reread(_ id: UUID, arrived: [String]) async -> Bool {
        guard let transport = transports[id] else { return false }
        let generation = generation, asked = changeLog.beginReading()
        defer { changeLog.endReading(asked) }
        guard let reading = try? await MailInboxReading.read(inboxPart(for: id), isSplit: splitInboxes.contains(id),
                                                             through: transport) else { return false }
        guard generation == self.generation else { return true }
        guard take(reading, for: id, asked: asked) else { return false }
        let page = reading.page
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
        guard announce != nil, announcesAccount(id) else { return true }
        guard reading.part != .primary, abilities(of: id).supportsPromotionsSplit else {
            announce?(threads)
            return true
        }
        guard let promoted = try? await transport.inbox(.promotions, pageToken: nil) else { return true }
        let promotedIDs = Set(promoted.threads.map(\.id))
        let primary = threads.filter { !promotedIDs.contains($0.id) }
        if !primary.isEmpty { announce?(primary) }
        return true
    }

    func recount(_ id: UUID, leavesMissing: Bool = true) async {
        guard let transport = transports[id] else { return }
        let generation = generation, asked = changeLog.beginReading()
        defer { changeLog.endReading(asked) }
        guard let list = try? await transport.folders(), generation == self.generation else { return }
        takeFolders(list, of: id, asked: asked)
        if leavesMissing { leaveMissingFolders(of: id) }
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
}
