import Foundation

extension MailWindowState {
    func apply(_ change: MailThreadChange, in center: MailboxCenter) {
        guard let key = selection else { return }
        apply(change, to: [key], in: center)
    }

    func apply(_ change: MailThreadChange, to keys: [MailThreadKey], in center: MailboxCenter) {
        guard NewDesign.isOn, searchResults != nil else {
            return act(on: keys, change, in: center) { await center.change(keys, change) }
        }
        let threads = fitting(change, summaries(of: keys), in: center)
        let fitted = threads.map(\.id)
        act(on: fitted, change, in: center) { await center.change(fitted, change, known: threads) }
    }

    func move(_ keys: [MailThreadKey], to destination: MailboxSelection, in center: MailboxCenter) {
        move(origins(of: keys, in: center), to: destination, in: center)
    }

    func move(_ origins: MailOrigins, to destination: MailboxSelection, in center: MailboxCenter) {
        let target = center.folder(destination)?.id
        let keys = origins.mailbox == nil ? origins.keys.filter { origins.places[$0].map { $0 != target } ?? false } : origins.keys
        act(on: keys, nil, in: center) {
            do {
                if let source = origins.mailbox { return try await center.move(keys, from: source, to: destination) }
                return try await center.move(Dictionary(grouping: keys) { origins.places[$0] ?? "" }, to: destination)
            } catch {
                return MailChangeOutcome(failed: Dictionary(keys.map { ($0, MailboxCenter.failure(error)) },
                                                            uniquingKeysWith: { first, _ in first }))
            }
        }
    }

    func carry(_ threads: [MailThreadSummary], in center: MailboxCenter) -> MailCarriedThreads {
        MailCarriedThreads(origins: origins(of: threads, in: center), listing: listing)
    }

    func takes(_ carried: MailCarriedThreads?, on destination: MailboxSelection, in center: MailboxCenter) -> Bool {
        guard let carried, carried.listing == listing else { return false }
        return MailDrop.admits(carried.origins, into: destination, in: center)
    }

    @discardableResult
    func drop(_ carried: MailCarriedThreads, on destination: MailboxSelection, in center: MailboxCenter) -> Bool {
        guard takes(carried, on: destination, in: center) else { return false }
        let wanted = Set(carried.origins.keys)
        let origins = origins(of: rows(in: center).filter { wanted.contains($0.id) }, in: center)
        guard MailDrop.admits(origins, into: destination, in: center) else { return false }
        switch center.folder(destination)?.role {
        case .trash?: apply(.trashed, to: origins.keys, in: center)
        case .spam?: apply(.spam, to: origins.keys, in: center)
        default: move(origins, to: destination, in: center)
        }
        return true
    }

    func undo(in center: MailboxCenter) {
        failure = nil
        changeFailures = 0
        Task {
            guard let outcome = await center.undoLast() else { return }
            note(outcome)
            if let failed = outcome.failed.values.first { failure = failed }
            if NewDesign.isOn, searchResults != nil { reload(in: center) }
            if let key = selection { thread = center.openedThread(key) ?? thread }
        }
    }

    private func note(_ outcome: MailChangeOutcome) {
        changeFailures = outcome.failed.count
        changeFailureReason = outcome.failed.values.first?.message
    }

    private func act(on keys: [MailThreadKey], _ change: MailThreadChange?, in center: MailboxCenter,
                     _ work: @escaping @MainActor () async -> MailChangeOutcome) {
        guard !keys.isEmpty else { return }
        failure = nil
        changeFailures = 0
        let chosen = selection, chosenAt = choosing, started = listing, acted = Set(keys)
        let before = rows(in: center)
        let next = chosen.flatMap { Self.neighbor(of: $0, in: before.filter { !acted.contains($0.id) || $0.id == chosen }) }?.id
        let results = NewDesign.isOn ? searchResults : nil
        if results != nil { reflect(change ?? .archived, on: keys) }
        Task {
            let outcome = await work()
            note(outcome)
            let isSameList = !NewDesign.isOn || listing == started
            if isSameList, change?.movesThread != false { picks.drop(outcome.done.keys) }
            let staying = outcome.unchanged.union(outcome.failed.keys)
            if isSameList, let results, let shown = searchResults, !staying.isEmpty {
                searchResults = Self.takingBack(change, in: shown, to: results, staying)
            }
            guard let chosen, selection == chosen, acted.contains(chosen) else { return }
            if let failure = outcome.failed[chosen] {
                self.failure = failure
            } else if !isSameList {
                let isLeft = change?.movesThread != false && choosing == chosenAt && !rows(in: center).contains { $0.id == chosen }
                if isLeft { select(nil, in: center) } else { thread = center.openedThread(chosen) ?? thread }
            } else if !rows(in: center).contains(where: { $0.id == chosen }), before.contains(where: { $0.id == chosen }) {
                select(next, in: center)
            } else {
                thread = center.openedThread(outcome.done[chosen] ?? chosen) ?? thread
            }
        }
    }

    private static func takingBack(_ change: MailThreadChange?, in shown: [MailThreadSummary], to results: [MailThreadSummary],
                                   _ staying: Set<MailThreadKey>) -> [MailThreadSummary] {
        guard let change, !change.movesThread else { return MailboxCenter.restoring(shown, results, staying) }
        let old = Dictionary(results.filter { staying.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return shown.map { thread in old[thread.id].map { change.takingBack(thread, to: $0) } ?? thread }
    }
}
