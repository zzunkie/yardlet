import Foundation

struct MailChangeOutcome: Equatable {
    var done: [MailThreadKey: MailThreadKey] = [:]
    var failed: [MailThreadKey: MailFailure] = [:]
    var unchanged: Set<MailThreadKey> = []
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
        let parts = sources.filter { $0.key != target.id }.sorted { $0.key < $1.key }
            .map { MailChangeRun.Part(accountID: accountID, change: .moved(from: $0.key, to: folderID), keys: $0.value) }
        return await finish(prepare(parts), undoable: undoable)
    }

    @discardableResult
    func change(_ keys: [MailThreadKey], _ change: MailThreadChange, known: [MailThreadSummary] = [],
                undoable: Bool = true) async -> MailChangeOutcome {
        await finish(prepare(keys, change, known: known), undoable: undoable)
    }

    func prepare(_ keys: [MailThreadKey], _ change: MailThreadChange, known: [MailThreadSummary] = []) -> MailChangeRun {
        var byAccount: [UUID: [MailThreadKey]] = [:]
        for key in keys { byAccount[key.accountID, default: []].append(key) }
        return prepare(byAccount.map { MailChangeRun.Part(accountID: $0.key, change: change, keys: $0.value) }, known: known)
    }

    func prepare(_ wanted: [MailChangeRun.Part], known: [MailThreadSummary] = [], isUndo: Bool = false) -> MailChangeRun {
        var changes: [MailThreadKey: MailThreadChange] = [:], refused: [MailThreadKey: MailFailure] = [:]
        var parts: [MailChangeRun.Part] = []
        for var part in wanted {
            let transport = transports[part.accountID]
            guard let transport, transport.abilities.allows(part.change) else {
                for key in part.keys { refused[key] = transport == nil ? .accountGone : .unsupported }
                continue
            }
            part.keys = part.keys.filter { key in
                guard changes[key] == nil else { return false }
                changes[key] = part.change
                return true
            }
            if !part.keys.isEmpty { parts.append(part) }
        }
        let subject = changes.count == 1 ? changes.keys.first.flatMap { key in
            known.first { $0.id == key }?.subject ?? self.subject(of: key)
        } : nil
        let run = MailChangeRun(parts, changes: changes, refused: refused, isUndo: isUndo, generation: generation, regroupings: regroupings,
                                prior: states(of: Set(changes.keys), known: known), before: parts.isEmpty ? nil : snapshot())
        run.subject = subject
        if !parts.isEmpty {
            changeLog.add(run)
            run.unread = update(changes)
        }
        return run
    }

    func finish(_ run: MailChangeRun, undoable: Bool) async -> MailChangeOutcome {
        var outcome = MailChangeOutcome(failed: run.refused)
        guard !run.parts.isEmpty else { return outcome }
        if undoable { undo.begin() }
        let results = await answers(to: run)
        if undoable { undo.end() }
        guard run.generation == generation else {
            changeLog.finish(run, failed: [])
            run.before = nil
            return outcome
        }
        var failed: Set<MailThreadKey> = [], actions: [MailUndoAction] = []
        var made: [UUID: Set<MailThreadChange>] = [:], halfMade: [UUID: Set<MailThreadChange>] = [:]
        var renamed: [MailThreadKey: MailThreadKey] = [:], messages: [MailThreadKey: [String: String]] = [:]
        func note(_ done: MailChangeResult.Done, of key: MailThreadKey) {
            let ids = (done.messages ?? []).reduce(into: [:]) { $0.merge($1.renamed) { _, new in new } }
            if !ids.isEmpty { messages[key] = ids }
        }
        for (part, result) in zip(run.parts, results) {
            for key in part.keys {
                guard let done = result?.done[key.threadID] else {
                    outcome.failed[key] = result?.failed[key.threadID] ?? .unsupported
                    failed.insert(key)
                    if let partly = result?.partly[key.threadID] {
                        note(partly, of: key)
                        forgetOpened(key)
                        halfMade[part.accountID, default: []].insert(part.change)
                    }
                    continue
                }
                note(done, of: key)
                let now = MailThreadKey(accountID: part.accountID, threadID: done.threadID)
                outcome.done[key] = now
                if now != key { renamed[key] = now }
                if done.isUnchanged {
                    outcome.unchanged.insert(key)
                } else {
                    if part.change.movesThread || now != key { forgetOpened(key) }
                    if part.change.movesThread { made[part.accountID, default: []].insert(part.change) }
                }
            }
            if undoable, let result { actions += undoActions(part, result, prior: run.prior) }
        }
        let later = failed.isEmpty ? [] : changeLog.runs(after: run)
        changeLog.finish(run, failed: failed)
        if !failed.isEmpty { restore(failed, of: run, before: later) }
        run.before = nil
        recountLater(run.isCountedAgain.union(failed.map(\.accountID)))
        undo.rename(renamed, messages: messages)
        if let change = run.parts.first?.change { pushUndo(change, actions, subject: run.subject) }
        if run.regroupings != regroupings {
            for accountID in Set(failed.map(\.accountID)) { await reread(accountID, arrived: []) }
        }
        for accountID in Set(made.keys).union(halfMade.keys) {
            await settle(made[accountID] ?? [], halfMade: halfMade[accountID] ?? [], in: accountID, isUndo: run.isUndo)
        }
        return outcome
    }

    private func answers(to run: MailChangeRun) async -> [MailChangeResult?] {
        let isUndo = run.isUndo
        return await withTaskGroup(of: [(Int, MailChangeResult)].self) { group in
            for (accountID, places) in Dictionary(grouping: run.parts.indices, by: { run.parts[$0].accountID }) {
                guard let transport = transports[accountID] else { continue }
                let asked = places.map { ($0, run.parts[$0]) }
                group.addTask {
                    var answers: [(Int, MailChangeResult)] = []
                    for (place, part) in asked {
                        let ids = part.keys.map(\.threadID)
                        answers.append((place, isUndo ? await transport.undo(ids, part.change, messages: part.messages)
                                            : await transport.change(ids, part.change)))
                    }
                    return answers
                }
            }
            var results = [MailChangeResult?](repeating: nil, count: run.parts.count)
            for await answers in group { for (place, result) in answers { results[place] = result } }
            return results
        }
    }

    private func pushUndo(_ change: MailThreadChange, _ actions: [MailUndoAction], subject: String?) {
        guard !actions.isEmpty else { return }
        undo.push(MailUndoStep(change: change, count: actions.reduce(0) { $0 + $1.threadIDs.count }, actions: actions, subject: subject))
    }

    @discardableResult
    func undoLast() async -> MailChangeOutcome? {
        let earlier = undoing
        let task = Task { [weak self] in
            _ = await earlier?.value
            return await self?.takeBackLast()
        }
        undoing = task
        return await task.value
    }

    private func takeBackLast() async -> MailChangeOutcome? {
        await undo.settled()
        guard let step = undo.takeLast() else { return nil }
        let outcome = await finish(prepare(step.actions.map { action in
            MailChangeRun.Part(accountID: action.accountID, change: action.change,
                               keys: action.threadIDs.map { MailThreadKey(accountID: action.accountID, threadID: $0) },
                               messages: action.messages)
        }, isUndo: true), undoable: false)
        let left = step.actions.compactMap { action -> MailUndoAction? in
            var action = action
            action.threadIDs = action.threadIDs.filter {
                outcome.failed[MailThreadKey(accountID: action.accountID, threadID: $0)] != nil
            }
            return action.threadIDs.isEmpty ? nil : action
        }
        if !left.isEmpty {
            undo.putBack(MailUndoStep(change: step.change, count: left.reduce(0) { $0 + $1.threadIDs.count }, actions: left, subject: step.subject))
        }
        return outcome
    }

    private func undoActions(_ part: MailChangeRun.Part, _ result: MailChangeResult,
                             prior: [MailThreadKey: MailThreadState]) -> [MailUndoAction] {
        let accountID = part.accountID
        let done = part.keys.filter { result.done[$0.threadID] != nil }
        switch part.change {
        case let .read(read):
            let changed = done.filter { prior[$0].map { $0.isUnread == read } ?? true }.map(\.threadID)
            return changed.isEmpty ? [] : [MailUndoAction(accountID: accountID, change: .read(!read), threadIDs: changed)]
        case let .starred(starred):
            let changed = done.filter { prior[$0].map { $0.isStarred != starred } ?? true }.map(\.threadID)
            return changed.isEmpty ? [] : [MailUndoAction(accountID: accountID, change: .starred(!starred), threadIDs: changed)]
        default:
            var grouped: [MailThreadChange: MailUndoAction] = [:]
            for key in part.keys {
                guard let entry = result.done[key.threadID] ?? result.partly[key.threadID], !entry.isUnchanged, let undo = entry.undo else { continue }
                grouped[undo, default: MailUndoAction(accountID: accountID, change: undo, threadIDs: [])].threadIDs.append(entry.threadID)
                if let messages = entry.messages {
                    grouped[undo]?.messages[entry.threadID] = messages.map { MailMovedMessages(ids: $0.ids, origin: $0.origin) }
                }
            }
            return grouped.values.sorted { $0.threadIDs.first ?? "" < $1.threadIDs.first ?? "" }
        }
    }

    private func settle(_ made: Set<MailThreadChange>, halfMade: Set<MailThreadChange>, in accountID: UUID, isUndo: Bool) async {
        let changes = made.union(halfMade), known = folderIndex[accountID]?.byID ?? [:]
        func role(_ id: String) -> MailFolderRole? { known[id]?.role }
        let toInbox = !halfMade.isEmpty || changes.contains { change in
            if case let .moved(_, to) = change { return role(to) == .inbox }
            return change == .notSpam || change == .untrash
        }
        let restores = changes.contains { change in
            if case let .moved(from, _) = change { return role(from)?.isSetAside == true }
            return change == .notSpam || change == .untrash
        }
        if toInbox { await reread(accountID, arrived: []) }
        var places = MailChangedPlaces()
        places.add(made, bothEnds: isUndo)
        places.add(halfMade, bothEnds: true)
        for selection in folderLists.keys where selection.accountID == accountID {
            if restores || folder(selection).map(places.contains) == true { await read(selection, keepsPages: true) }
        }
        if toInbox { await recount(accountID) }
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
