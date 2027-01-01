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

    func inboxPart(for id: UUID) -> MailInboxPart {
        groupsPromotions && abilities(of: id).supportsPromotionsSplit ? .primary : .all
    }

    var splitsPromotions: Bool { accounts.contains { inboxPart(for: $0.id) == .primary } }

    func setGroupsPromotions(_ groups: Bool) async {
        guard groups != groupsPromotions else { return }
        if let defaults { defaults.set(groups, forKey: MailboxPreference.promotionsKey) }
        generation += 1
        groupsPromotions = groups
        moreFailures[.promotions] = nil
        inboxNextPages = [:]
        promotions = [:]
        promotionNextPages = [:]
        inboxes = [:]
        merge()
        await refresh()
    }

    func load(_ selection: MailboxSelection) async {
        lastChosen = selection
        await read(selection)
    }

    func read(_ selection: MailboxSelection, keepsPages: Bool = false) async {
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
        let generation = generation
        if selection == .promotions {
            for (id, token) in promotionNextPages {
                guard generation == self.generation, let transport = transports[id] else { continue }
                do {
                    let page = try await transport.inbox(.promotions, pageToken: token)
                    guard generation == self.generation else { return }
                    let known = Set((promotions[id] ?? []).map(\.id))
                    promotions[id, default: []] += page.threads.filter { !known.contains($0.id) }
                    promotionNextPages[id] = page.nextPageToken
                } catch {
                    guard generation == self.generation else { return }
                    moreFailures[.promotions] = Self.failure(error)
                }
            }
            merge()
            return
        }
        if let inboxAccounts = inboxAccounts(of: selection) {
            for id in inboxAccounts where hasMoreInbox(id) {
                guard generation == self.generation, let token = inboxNextPages[id], let transport = transports[id] else { continue }
                do {
                    let page = try await transport.inbox(inboxPart(for: id), pageToken: token)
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
        let parts = Dictionary(transports.keys.map { ($0, inboxPart(for: $0)) }, uniquingKeysWith: { first, _ in first })
        await withTaskGroup(of: (UUID, Result<MailPage, Error>, MailPage?).self) { group in
            for (id, transport) in transports {
                let part = parts[id] ?? .all
                group.addTask {
                    let promotions = part == .primary ? try? await transport.inbox(.promotions, pageToken: nil) : nil
                    do {
                        return (id, .success(try await transport.inbox(part, pageToken: nil)), promotions)
                    } catch {
                        return (id, .failure(error), promotions)
                    }
                }
            }
            for await (id, result, promotions) in group {
                guard generation == self.generation else { continue }
                switch result {
                case let .success(page):
                    takeFirstPage(page, for: id)
                    failures[id] = nil
                case let .failure(error):
                    failures[id] = Self.failure(error)
                }
                takePromotions(promotions, for: id)
            }
        }
        guard generation == self.generation else { return }
        merge()
        if isWatching {
            for (id, transport) in transports where watches[id] == nil && failures[id] == nil { watches[id] = watch(id, transport) }
        }
    }

    func takeFirstPage(_ page: MailPage, for id: UUID) {
        moreInboxFailures[id] = nil
        for selection in moreFailures.keys where selection.accountID == id { moreFailures[selection] = nil }
        let list = Self.joined(page, to: inboxes[id] ?? [], next: inboxNextPages[id])
        inboxes[id] = list.threads
        inboxNextPages[id] = list.next
    }

    func takePromotions(_ page: MailPage?, for id: UUID) {
        guard let page else {
            if inboxPart(for: id) != .primary, promotions[id] != nil { promotions[id] = nil; promotionNextPages[id] = nil }
            return
        }
        let list = Self.joined(page, to: promotions[id] ?? [], next: promotionNextPages[id])
        promotions[id] = list.threads
        promotionNextPages[id] = list.next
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
