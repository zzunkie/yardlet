import Foundation
import Observation

@MainActor @Observable
final class MailWindowState {
    var mailbox: MailboxSelection = .allInboxes
    var showsFolders = false
    var toggledAccounts: Set<UUID> = []
    var foldedLabels: Set<UUID> = []
    var selection: MailThreadKey?
    var moved: MailMove?
    var searchText = ""
    var searchResults: [MailThreadSummary]?
    var searchFailures: [UUID: MailFailure] = [:]
    var isSearching = false
    var thread: MailThread? {
        didSet { if thread?.summary.id != oldValue?.summary.id { attachments.leave() } }
    }
    @ObservationIgnored let attachments = MailAttachmentViewer()
    var isOpening = false
    var failure: MailFailure?
    var changeFailures = 0
    var changeFailureReason: String?

    var picks = MailListPicks()
    var filter = MailListFilter()
    var person: MailFavorite?
    var folds = MailFolderFolds()
    @ObservationIgnored var dragging: [MailThreadKey] = []

    var composition: MailComposition?
    var sendsAt: Date?
    var isSending = false
    var isSaving = false
    var writingFailure: String?
    var draftInHand: String?
    var isTakingDraftToSend = false
    @ObservationIgnored var placeInHand: MailThreadKey?

    @ObservationIgnored var opening: Task<Void, Never>?
    @ObservationIgnored var searching: Task<Void, Never>?
    @ObservationIgnored var sending: Task<Void, Never>?
    @ObservationIgnored var lastSave: Task<Void, Never>?
    @ObservationIgnored var saves: [UUID: (accountID: UUID, task: Task<Void, Never>)] = [:]
    @ObservationIgnored var sendingAccount: UUID?
    @ObservationIgnored var isAway = false
    @ObservationIgnored var isResting = false
    @ObservationIgnored var unsentNote: String?
    struct DraftState {
        var openedContent: [String]?
        var draftID: String?
        var savedFiles: [URL]?
    }

    @ObservationIgnored var drafts: [UUID: [UUID: DraftState]] = [:]
    @ObservationIgnored var movedDrafts: [UUID: String] = [:]
    @ObservationIgnored var toldOfLoss: [UUID: Bool] = [:]

    @ObservationIgnored var undoWindow: Duration = .seconds(5)

    init() {}

    var isLeaving: Bool { sendsAt != nil || isSending || isTakingDraftToSend }

    func follow(_ written: MailComposition, to place: MailThreadKey?, in center: MailboxCenter,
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

    static func neighbor(of key: MailThreadKey, in rows: [MailThreadSummary]) -> MailThreadSummary? {
        guard let index = rows.firstIndex(where: { $0.id == key }) else { return nil }
        return rows.indices.contains(index + 1) ? rows[index + 1] : index > 0 ? rows[index - 1] : nil
    }

    static func readNeighbor(of key: MailThreadKey, in rows: [MailThreadSummary]) -> MailThreadKey? {
        neighbor(of: key, in: rows).flatMap { $0.isUnread ? nil : $0.id }
    }

    func rows(in center: MailboxCenter) -> [MailThreadSummary] {
        var source = searchResults ?? center.threads(for: mailbox)
        let words = searchText.split(whereSeparator: \.isWhitespace).map { $0.lowercased() }
        if filter.isActive {
            let open = selection
            source = source.filter { filter.admits($0) || $0.id == open }
        }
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
        person = nil
        clearSearch()
        picks.clear()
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
        folds.forgetAccounts(keeping: kept)
        picks.keep(kept)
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
        person = nil
        picks.clear()
        filter = MailListFilter()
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
        act(on: [key], change, in: center) { await center.change([key], change) }
    }

    func apply(_ change: MailThreadChange, to keys: [MailThreadKey], in center: MailboxCenter) {
        act(on: keys, change, in: center) { await center.change(keys, change) }
    }

    func move(_ keys: [MailThreadKey], to destination: MailboxSelection, in center: MailboxCenter) {
        let source = mailbox
        act(on: keys, nil, in: center) {
            do { return try await center.move(keys, from: source, to: destination) } catch {
                return MailChangeOutcome(failed: Dictionary(keys.map { ($0, MailboxCenter.failure(error)) },
                                                            uniquingKeysWith: { first, _ in first }))
            }
        }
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
        failure = nil
        changeFailures = 0
        let chosen = selection
        let before = rows(in: center)
        let next = chosen.flatMap { Self.neighbor(of: $0, in: before.filter { !keys.contains($0.id) || $0.id == chosen }) }?.id
        let results = NewDesign.isOn ? searchResults : nil
        if results != nil { reflect(change ?? .archived, on: keys) }
        Task {
            let outcome = await work()
            note(outcome)
            if change?.movesThread != false { picks.drop(outcome.done.keys) }
            if let results, let shown = searchResults, !outcome.failed.isEmpty {
                searchResults = MailboxCenter.restoring(shown, results, Set(outcome.failed.keys))
            }
            guard let chosen, selection == chosen, keys.contains(chosen) else { return }
            if let failure = outcome.failed[chosen] {
                self.failure = failure
            } else if !rows(in: center).contains(where: { $0.id == chosen }), before.contains(where: { $0.id == chosen }) {
                select(next, in: center)
            } else {
                thread = center.openedThread(outcome.done[chosen] ?? chosen) ?? thread
            }
        }
    }

    func readMissed(in center: MailboxCenter) {
        if let selection, thread == nil, failure?.kind == .unavailable { select(selection, in: center) }
        if searchFailures.values.contains(where: { $0.kind == .unavailable }) {
            if let address = person?.address { readMail(with: address, in: center) } else { runSearch(in: center) }
        }
    }

    func runSearch(in center: MailboxCenter) {
        center.noteReading(in: self)
        searching?.cancel()
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { clearSearch(); return }
        person = nil
        picks.clear()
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
