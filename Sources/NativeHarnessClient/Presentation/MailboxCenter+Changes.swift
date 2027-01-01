import Foundation

struct MailChangeOutcome: Equatable {
    var done: [MailThreadKey: MailThreadKey] = [:]
    var failed: [MailThreadKey: MailFailure] = [:]

    mutating func merge(_ other: MailChangeOutcome) {
        done.merge(other.done) { _, new in new }
        failed.merge(other.failed) { _, new in new }
    }
}

extension MailboxCenter {
    func subject(of key: MailThreadKey) -> String? {
        let listed = summary(key) ?? folderLists.lazy.filter { $0.key.accountID == key.accountID }
            .compactMap { $0.value.first { $0.id == key } }.first
        return listed?.subject ?? opened[key]?.summary.subject
    }

    func open(_ key: MailThreadKey) async throws -> MailThread {
        guard let transport = transports[key.accountID] else { throw MailFailure.accountGone }
        let generation = generation
        let thread = try await transport.thread(key.threadID)
        guard generation == self.generation else { return thread }
        remember(thread, for: key)
        if MailReadSync.marksOpenedThreadsRead, thread.summary.isUnread || summary(key)?.isUnread == true {
            let prepared = prepare([key], .read(true))
            Task { [weak self] in await self?.finish(prepared, undoable: false) }
        }
        return opened[key] ?? thread
    }

    func apply(_ change: MailThreadChange, to key: MailThreadKey) async throws {
        let outcome = await self.change([key], change, undoable: false)
        if let failure = outcome.failed[key] { throw failure }
    }

    func move(_ keys: [MailThreadKey], from source: MailboxSelection?, to destination: MailboxSelection,
              undoable: Bool = true) async throws -> MailChangeOutcome {
        guard let accountID = destination.accountID, folder(destination) != nil else {
            throw MailFailure.noSuchFolder
        }
        let from = source.flatMap { $0.accountID == accountID ? folder($0)?.id : nil }
            ?? folder(of: accountID, role: .inbox)?.id ?? MailFolderRole.inbox.defaultID(for: account(accountID)?.provider)
        return try await move([from: keys], to: destination, undoable: undoable)
    }

    func move(_ sources: [String: [MailThreadKey]], to destination: MailboxSelection,
              undoable: Bool = true) async throws -> MailChangeOutcome {
        guard case let .folder(accountID, folderID) = destination, let target = folder(destination) else {
            throw MailFailure.noSuchFolder
        }
        guard sources.values.allSatisfy({ $0.allSatisfy { $0.accountID == accountID } }) else { throw MailFailure.otherAccount }
        guard target.role != .sent, target.role != .drafts else { throw MailFailure.unsupported }
        let prepared = sources.filter { $0.key != target.id }.sorted { $0.key < $1.key }
            .map { prepare($0.value, .moved(from: $0.key, to: folderID)) }
        var outcome = MailChangeOutcome(), actions: [MailUndoAction] = []
        for change in prepared {
            let (done, undo) = await settle(change, undoable: undoable)
            outcome.merge(done)
            actions += undo
        }
        if let change = prepared.first?.change { pushUndo(change, actions) }
        return outcome
    }

    struct PreparedChange {
        var change: MailThreadChange
        var outcome = MailChangeOutcome()
        var byAccount: [UUID: [MailThreadKey]] = [:]
        var before: ListSnapshot?
        var prior: [MailThreadKey: MailThreadState] = [:]
        var generation = 0
        var regroupings = 0
    }

    @discardableResult
    func change(_ keys: [MailThreadKey], _ change: MailThreadChange, known: [MailThreadSummary] = [],
                undoable: Bool = true) async -> MailChangeOutcome {
        await finish(prepare(keys, change, known: known), undoable: undoable)
    }

    func prepare(_ keys: [MailThreadKey], _ change: MailThreadChange, known: [MailThreadSummary] = []) -> PreparedChange {
        var prepared = PreparedChange(change: change, generation: generation, regroupings: regroupings)
        for key in keys.withoutRepeats() {
            guard let transport = transports[key.accountID] else { prepared.outcome.failed[key] = .accountGone; continue }
            guard transport.abilities.allows(change) else { prepared.outcome.failed[key] = .unsupported; continue }
            prepared.byAccount[key.accountID, default: []].append(key)
        }
        let sending = prepared.byAccount.values.flatMap { $0 }
        guard !sending.isEmpty else { return prepared }
        prepared.before = snapshot()
        let changed = Set(sending)
        prepared.prior = states(of: changed, known: known)
        update(changed, with: change)
        return prepared
    }

    func finish(_ prepared: PreparedChange, undoable: Bool) async -> MailChangeOutcome {
        let (outcome, actions) = await settle(prepared, undoable: undoable)
        pushUndo(prepared.change, actions)
        return outcome
    }

    private func pushUndo(_ change: MailThreadChange, _ actions: [MailUndoAction]) {
        guard !actions.isEmpty else { return }
        undo.push(MailUndoStep(change: change, count: actions.reduce(0) { $0 + $1.threadIDs.count }, actions: actions))
    }

    private func settle(_ prepared: PreparedChange, undoable: Bool) async -> (MailChangeOutcome, [MailUndoAction]) {
        var outcome = prepared.outcome
        guard var before = prepared.before else { return (outcome, []) }
        let change = prepared.change
        let results = await withTaskGroup(of: (UUID, MailChangeResult).self) { group in
            for (accountID, keys) in prepared.byAccount {
                guard let transport = transports[accountID] else { continue }
                let ids = keys.map(\.threadID)
                group.addTask { (accountID, await transport.change(ids, change)) }
            }
            var results: [UUID: MailChangeResult] = [:]
            for await (accountID, result) in group { results[accountID] = result }
            return results
        }
        guard prepared.generation == generation else { return (outcome, []) }
        var failed: Set<MailThreadKey> = []
        var actions: [MailUndoAction] = []
        for (accountID, result) in results {
            let sent = prepared.byAccount[accountID] ?? []
            for key in sent {
                if let done = result.done[key.threadID] {
                    let now = MailThreadKey(accountID: accountID, threadID: done.threadID)
                    outcome.done[key] = now
                    if change.movesThread || now != key { forgetOpened(key) }
                } else {
                    outcome.failed[key] = result.failed[key.threadID] ?? .unsupported
                    failed.insert(key)
                }
            }
            if undoable { actions += undoActions(change, accountID: accountID, sent: sent, result: result, prior: prepared.prior) }
        }
        let isRegrouped = prepared.regroupings != regroupings
        if isRegrouped {
            before.inboxes = [:]
            before.promotions = [:]
            update(Set(outcome.done.keys), with: change)
        }
        if !failed.isEmpty { restore(before, failed) }
        if isRegrouped { for accountID in Set(failed.map(\.accountID)) { await reread(accountID, arrived: []) } }
        if change.movesThread {
            for accountID in Set(outcome.done.keys.map(\.accountID)) { await settle(change, in: accountID) }
        }
        return (outcome, actions)
    }

    @discardableResult
    func undoLast() async -> MailChangeOutcome? {
        guard let step = undo.takeLast() else { return nil }
        var outcome = MailChangeOutcome()
        var left: [MailUndoAction] = []
        for action in step.actions {
            let keys = action.threadIDs.map { MailThreadKey(accountID: action.accountID, threadID: $0) }
            let result = await change(keys, action.change, undoable: false)
            outcome.merge(result)
            let failed = keys.filter { result.failed[$0] != nil }.map(\.threadID)
            if !failed.isEmpty { left.append(MailUndoAction(accountID: action.accountID, change: action.change, threadIDs: failed)) }
        }
        if !left.isEmpty {
            undo.putBack(MailUndoStep(change: step.change, count: left.reduce(0) { $0 + $1.threadIDs.count }, actions: left))
        }
        return outcome
    }

    private func undoActions(_ change: MailThreadChange, accountID: UUID, sent: [MailThreadKey], result: MailChangeResult,
                             prior: [MailThreadKey: MailThreadState]) -> [MailUndoAction] {
        let done = sent.filter { result.done[$0.threadID] != nil }
        switch change {
        case let .read(read):
            let changed = done.filter { prior[$0].map { $0.isUnread == read } ?? true }.map(\.threadID)
            return changed.isEmpty ? [] : [MailUndoAction(accountID: accountID, change: .read(!read), threadIDs: changed)]
        case let .starred(starred):
            let changed = done.filter { prior[$0].map { $0.isStarred != starred } ?? true }.map(\.threadID)
            return changed.isEmpty ? [] : [MailUndoAction(accountID: accountID, change: .starred(!starred), threadIDs: changed)]
        default:
            var grouped: [MailThreadChange: [String]] = [:]
            for key in done {
                guard let entry = result.done[key.threadID], let undo = entry.undo else { continue }
                grouped[undo, default: []].append(entry.threadID)
            }
            return grouped.map { MailUndoAction(accountID: accountID, change: $0.key, threadIDs: $0.value) }
                .sorted { $0.threadIDs.first ?? "" < $1.threadIDs.first ?? "" }
        }
    }

    private func settle(_ change: MailThreadChange, in accountID: UUID) async {
        let destination: MailFolderRole? = switch change {
        case .notSpam, .untrash: .inbox
        case .trashed: .trash
        case .spam: .spam
        case .archived: .archive
        case let .moved(_, to): folders[accountID]?.first { $0.id == to }?.role == .inbox ? .inbox : nil
        case .read, .starred: nil
        }
        if destination == .inbox { await reread(accountID, arrived: []) }
        let restores = if case let .moved(from, _) = change {
            folders[accountID]?.first { $0.id == from }?.role.isSetAside == true
        } else {
            change == .untrash || change == .notSpam
        }
        for selection in folderLists.keys where selection.accountID == accountID {
            let folder = folder(selection)
            let isTarget = if restores {
                true
            } else if case let .moved(_, to) = change {
                folder?.id == to
            } else {
                destination != nil && folder?.role == destination
            }
            if isTarget { await read(selection, keepsPages: true) }
        }
        if destination == .inbox { await recount(accountID) }
    }

    func forgetOpened(_ key: MailThreadKey) {
        opened[key] = nil
        openedOrder.removeAll { $0 == key }
    }

    typealias MailThreadState = (isUnread: Bool, isStarred: Bool)

    func states(of keys: Set<MailThreadKey>, known: [MailThreadSummary] = []) -> [MailThreadKey: MailThreadState] {
        var found: [MailThreadKey: MailThreadState] = [:]
        func take(_ list: [MailThreadSummary]) {
            guard found.count < keys.count else { return }
            for summary in list where found[summary.id] == nil && keys.contains(summary.id) {
                found[summary.id] = (summary.isUnread, summary.isStarred)
            }
        }
        let accounts = Set(keys.map(\.accountID))
        for account in accounts {
            take(inboxes[account] ?? [])
            take(promotions[account] ?? [])
        }
        for (selection, list) in folderLists where selection.accountID.map(accounts.contains) == true { take(list) }
        take(opened.values.map(\.summary))
        take(known)
        return found
    }
}

extension MailFolderRole {
    func defaultID(for provider: MailProvider?) -> String {
        switch (provider, self) {
        case (.gmail?, .inbox): "INBOX"
        case (.gmail?, .trash): "TRASH"
        case (.gmail?, .spam): "SPAM"
        case (.gmail?, .archive): GmailMailTransport.allMail
        case (.outlook?, .inbox): "inbox"
        case (.outlook?, .trash): "deleteditems"
        case (.outlook?, .spam): "junkemail"
        case (.outlook?, .archive): "archive"
        default: "INBOX"
        }
    }
}
