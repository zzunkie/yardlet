import Foundation

extension MailboxCenter {
    func threads(for selection: MailboxSelection) -> [MailThreadSummary] {
        switch selection {
        case .allInboxes: return threads
        case .promotions: return promotionThreads
        case let .folder(accountID, _):
            if folder(selection)?.role == .inbox { return inboxes[accountID] ?? [] }
            return folderLists[selection] ?? []
        }
    }

    func load(_ selection: MailboxSelection) async {
        lastChosen = selection
        stalledMore.remove(selection)
        await read(selection)
    }

    func read(_ selection: MailboxSelection, keepsPages: Bool = false) async {
        moreFailures[selection] = nil
        for id in inboxAccounts(of: selection) ?? [] { moreInboxFailures[id] = nil }
        guard let folder = folder(selection), folder.role != .inbox, let accountID = selection.accountID,
              let transport = transports[accountID] else { return }
        let generation = generation, asked = changeLog.beginReading()
        loadingFolders.insert(selection)
        defer { changeLog.endReading(asked) }
        defer { if generation == self.generation { loadingFolders.remove(selection) } }
        do {
            let page = try await transport.list(folder, pageToken: nil)
            guard generation == self.generation, changeLog.takes(asked, for: .folder(selection)) else { return }
            let kept = keepsPages ? folderLists[selection] ?? [] : []
            let list = Self.joined(page, to: kept, next: folderNextPages[selection])
            var replay = MailListReplay(list.threads, role: folder.role, folderID: folder.id)
            changeLog.replay(&replay, in: accountID, since: asked) { run, list in
                run.rebase(selection, list, asked: asked, besides: changeLog.settled(after: run, by: asked))
            }
            folderLists[selection] = replay.threads
            folderNextPages[selection] = list.next
            listFailures[selection] = nil
        } catch {
            guard generation == self.generation else { return }
            listFailures[selection] = Self.failure(error)
        }
    }

    func hasMore(_ selection: MailboxSelection) -> Bool {
        if selection == .promotions { return !promotionNextPages.isEmpty && moreFailures[.promotions] == nil }
        if let ids = inboxAccounts(of: selection) { return ids.contains(where: hasMoreInbox) }
        return moreFailures[selection] == nil && folderNextPages[selection] != nil
    }

    func moreFailures(in selection: MailboxSelection) -> [UUID: MailFailure] {
        if let ids = inboxAccounts(of: selection) { return moreInboxFailures.filter { ids.contains($0.key) } }
        guard let accountID = selection.accountID, let failure = moreFailures[selection] else { return [:] }
        return [accountID: failure]
    }

    func inboxAccounts(of selection: MailboxSelection) -> [UUID]? {
        switch selection {
        case .allInboxes: accounts.map(\.id)
        case .promotions: nil
        case let .folder(accountID, _): folder(selection)?.role == .inbox ? [accountID] : nil
        }
    }

    func hasMoreInbox(_ id: UUID) -> Bool {
        inboxNextPages[id] != nil && moreInboxFailures[id] == nil
    }

    func loadMore(_ selection: MailboxSelection) async {
        guard !loadingMore.contains(selection), hasMore(selection) else { return }
        loadingMore.insert(selection)
        defer { loadingMore.remove(selection) }
        stalledMore.remove(selection)
        var wanted: Set<UUID>?
        for _ in 0..<Self.mostPageTries {
            let replaced = await readMore(selection, only: wanted)
            guard !replaced.isEmpty, hasMore(selection) else { return }
            guard !Task.isCancelled else { break }
            wanted = replaced
        }
        stalledMore.insert(selection)
    }

    static let mostPageTries = 3

    private func readMore(_ selection: MailboxSelection, only wanted: Set<UUID>?) async -> Set<UUID> {
        let generation = generation, asked = changeLog.beginReading()
        defer { changeLog.endReading(asked) }
        var replaced: Set<UUID> = []
        func isWanted(_ id: UUID) -> Bool { wanted?.contains(id) ?? true }
        func settled(_ page: MailPage, role: MailFolderRole, folderID: String?, in id: UUID,
                     _ list: WritableKeyPath<ListSnapshot, [MailThreadSummary]?>) -> [MailThreadSummary] {
            var replay = MailListReplay(page.threads, role: role, folderID: folderID)
            changeLog.replay(&replay, in: id, since: asked) { run, page in
                guard let old = run.before?[keyPath: list] else { return }
                let known = Set(old.map(\.id))
                run.before?[keyPath: list] = old + page.threads.filter { !known.contains($0.id) }
            }
            return replay.threads
        }
        if selection == .promotions {
            for id in Array(promotionNextPages.keys) where isWanted(id) {
                guard generation == self.generation, let token = promotionNextPages[id], let transport = transports[id] else { continue }
                let version = changeLog.version(of: .inbox(id))
                do {
                    let page = try await transport.inbox(.promotions, pageToken: token)
                    guard generation == self.generation else { return [] }
                    guard version == changeLog.version(of: .inbox(id)) else { replaced.insert(id); continue }
                    let known = Set((promotions[id] ?? []).map(\.id))
                    let more = settled(page, role: .inbox, folderID: self.folder(of: id, role: .inbox)?.id, in: id, \.promotions[id])
                    promotions[id, default: []] += more.filter { !known.contains($0.id) }
                    promotionNextPages[id] = page.nextPageToken
                } catch {
                    guard generation == self.generation else { return [] }
                    guard version == changeLog.version(of: .inbox(id)) else { replaced.insert(id); continue }
                    moreFailures[.promotions] = Self.failure(error)
                }
            }
            merge()
            return replaced
        }
        if let inboxAccounts = inboxAccounts(of: selection) {
            for id in inboxAccounts where isWanted(id) && hasMoreInbox(id) {
                guard generation == self.generation, let token = inboxNextPages[id], let transport = transports[id] else { continue }
                let version = changeLog.version(of: .inbox(id))
                do {
                    let page = try await transport.inbox(splitInboxes.contains(id) ? .primary : .all, pageToken: token)
                    guard generation == self.generation else { return [] }
                    guard version == changeLog.version(of: .inbox(id)) else { replaced.insert(id); continue }
                    let known = Set((inboxes[id] ?? []).map(\.id))
                    let more = settled(page, role: .inbox, folderID: self.folder(of: id, role: .inbox)?.id, in: id, \.inboxes[id])
                    inboxes[id, default: []] += more.filter { !known.contains($0.id) }
                    inboxNextPages[id] = page.nextPageToken
                } catch {
                    guard generation == self.generation else { return [] }
                    guard version == changeLog.version(of: .inbox(id)) else { replaced.insert(id); continue }
                    moreInboxFailures[id] = Self.failure(error)
                }
            }
            merge()
            return replaced
        }
        guard let folder = folder(selection), let accountID = selection.accountID, let transport = transports[accountID],
              let token = folderNextPages[selection] else { return [] }
        let version = changeLog.version(of: .folder(selection))
        do {
            let page = try await transport.list(folder, pageToken: token)
            guard generation == self.generation else { return [] }
            guard version == changeLog.version(of: .folder(selection)) else { return [accountID] }
            let known = Set((folderLists[selection] ?? []).map(\.id))
            let more = settled(page, role: folder.role, folderID: folder.id, in: accountID, \.folderLists[selection])
            folderLists[selection, default: []] += more.filter { !known.contains($0.id) }
            folderNextPages[selection] = page.nextPageToken
        } catch {
            guard generation == self.generation else { return [] }
            guard version == changeLog.version(of: .folder(selection)) else { return [accountID] }
            moreFailures[selection] = Self.failure(error)
        }
        return []
    }

    func refresh() async {
        let generation = generation
        isLoading = true
        defer { if generation == self.generation { isLoading = false } }
        let counted = changeLog.beginReading()
        await withTaskGroup(of: (UUID, [MailFolder]?).self) { group in
            for (id, transport) in transports {
                group.addTask { (id, try? await transport.folders()) }
            }
            for await (id, list) in group where generation == self.generation {
                guard let list else { continue }
                takeFolders(list, of: id, asked: counted)
                leaveMissingFolders(of: id)
            }
        }
        changeLog.endReading(counted)
        let asked = changeLog.beginReading()
        defer { changeLog.endReading(asked) }
        await withTaskGroup(of: (UUID, Result<MailInboxReading, Error>).self) { group in
            for (id, transport) in transports {
                let part = inboxPart(for: id), isSplit = splitInboxes.contains(id)
                group.addTask {
                    do {
                        return (id, .success(try await MailInboxReading.read(part, isSplit: isSplit, through: transport)))
                    } catch {
                        return (id, .failure(error))
                    }
                }
            }
            for await (id, result) in group where generation == self.generation {
                switch result {
                case let .success(reading): if take(reading, for: id, asked: asked) { failures[id] = nil }
                case let .failure(error): failures[id] = Self.failure(error)
                }
            }
        }
        guard generation == self.generation else { return }
        merge()
        if isWatching {
            for (id, transport) in transports where watches[id] == nil && failures[id] == nil { watches[id] = watch(id, transport) }
        }
    }

    static func joined(_ page: MailPage, to existing: [MailThreadSummary],
                       next: String?) -> (threads: [MailThreadSummary], next: String?) {
        guard existing.count > page.threads.count, page.nextPageToken != nil, next != page.nextPageToken,
              let oldest = page.threads.last?.date else { return (page.threads, page.nextPageToken) }
        let fresh = Set(page.threads.map(\.id))
        return (page.threads + existing.filter { !fresh.contains($0.id) && $0.date < oldest }, next)
    }

    func merge() {
        var merged = accounts.flatMap { inboxes[$0.id] ?? [] }.sorted { $0.date > $1.date }
        let readTo = accounts.compactMap { hasMoreInbox($0.id) ? inboxes[$0.id]?.last?.date : nil }.max()
        if let readTo { merged.removeAll { $0.date < readTo } }
        if merged != threads { threads = merged }
        let promoted = accounts.flatMap { promotions[$0.id] ?? [] }.sorted { $0.date > $1.date }
        if promoted != promotionThreads { promotionThreads = promoted }
        recipientDirectory.harvest(summaries: merged)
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
}
