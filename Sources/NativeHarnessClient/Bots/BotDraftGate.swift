import Foundation

enum BotDraftNotice: Equatable, Sendable {
    case shown(BotDraft, offerSendByWord: Bool)
    case countingDown(BotDraft, until: Date)
    case changedSinceShown(BotDraft)
    case outcome(BotDraft)
}

enum BotDraftApproval: Equatable, Sendable {
    case countingDown(until: Date)
    case changedSinceShown(BotDraft)
    case discarded
}

actor BotDraftGate {
    typealias Sleep = @Sendable (TimeInterval) async -> Void

    nonisolated let botID: String
    let store: BotStateStore
    let turns: BotTurnContexts
    let sender: (any BotDraftSending)?
    let now: @Sendable () -> Date
    private let channelAllowed: @Sendable (BotDraftContent) async -> Bool
    private let preparation: BotDraftPreparation
    private let sleep: Sleep
    private let notify: @Sendable (BotDraftNotice) -> Void
    private var deliver: (@Sendable (BotWork) async -> Void)?
    private var ownChange: (@Sendable (String) async -> Void)?
    private var timers: [String: Task<Void, Never>] = [:]

    init(botID: String, store: BotStateStore, sender: (any BotDraftSending)?, turns: BotTurnContexts = .shared,
         files: any BotDraftFileReading = BotDraftLocalFiles(), now: @escaping @Sendable () -> Date = Date.init,
         sleep: @escaping Sleep = { try? await Task.sleep(for: .seconds($0)) },
         channelAllowed: @escaping @Sendable (BotDraftContent) async -> Bool,
         notify: @escaping @Sendable (BotDraftNotice) -> Void = { _ in }) {
        self.botID = botID
        self.store = store
        self.sender = sender
        self.turns = turns
        self.preparation = BotDraftPreparation(files: files)
        self.now = now
        self.sleep = sleep
        self.channelAllowed = channelAllowed
        self.notify = notify
    }

    func recordOwnChanges(with record: @escaping @Sendable (String) async -> Void) {
        ownChange = record
    }

    func deliverOutcomes(to deliver: @escaping @Sendable (BotWork) async -> Void) {
        self.deliver = deliver
    }

    func propose(_ content: BotDraftContent) async throws -> BotDraft {
        let tainted = turns.current(botID: botID)?.readExternalContent ?? true
        let source = turns.current(botID: botID)?.source
        let content = try await preparation.prepared(content)
        let shown = now()
        let draft = BotDraft(id: UUID().uuidString, botID: botID, content: content, createdAt: shown, updatedAt: shown,
                             shownAt: shown, sendID: UUID().uuidString, tainted: tainted, source: source,
                             firstTimeRecipients: try store.firstTimeRecipients(botID: botID, among: content.everyone))
        try store.insertDraft(draft)
        notify(.shown(draft, offerSendByWord: false))
        return draft
    }

    func revise(_ id: String, to content: BotDraftContent) async throws -> BotDraft {
        let tainted = turns.current(botID: botID)?.readExternalContent ?? true
        let content = try await preparation.prepared(content)
        let firstTime = try store.firstTimeRecipients(botID: botID, among: content.everyone)
        let shown = now()
        let draft = try store.changeDraft(id) { draft in
            guard draft.botID == botID else { throw BotDraftRefusal.notFound(id) }
            guard draft.status == .waiting || draft.status == .counting || draft.status == .failed else {
                throw BotDraftRefusal.notOpen(draft.status)
            }
            draft.content = content
            draft.tainted = draft.tainted || tainted
            draft.firstTimeRecipients = firstTime
            Self.showAgain(&draft, at: shown)
        }
        stopTimer(id)
        notify(.shown(draft, offerSendByWord: false))
        return draft
    }

    func open() throws -> [BotDraft] {
        try store.drafts(botID: botID).filter(\.status.isOpen)
    }

    func approve(_ id: String, shownFingerprint: String,
                 by approver: BotDraftApprover = .button) async throws -> BotDraftApproval {
        let checked = try owned(id).content
        guard approver == .button || !checked.kind.sendsOnlyByButton else { throw BotDraftRefusal.needsCheck }
        guard await channelAllowed(checked) else { throw BotDraftRefusal.channelUnavailable }
        let current = try owned(id)
        guard current.content.channel == checked.channel else { throw BotDraftRefusal.channelUnavailable }
        guard current.status != .uncertain else { throw BotDraftRefusal.needsCheck }
        guard current.status == .waiting || current.status == .failed else { throw BotDraftRefusal.notOpen(current.status) }
        guard current.content.fingerprint == shownFingerprint else {
            let shown = try reshow(id)
            notify(.changedSinceShown(shown))
            return .changedSinceShown(shown)
        }
        let until = now().addingTimeInterval(BotLimits.sendUndoSeconds)
        let draft = try store.changeDraft(id) {
            $0.status = .counting
            $0.approvedFingerprint = shownFingerprint
            $0.approvedBy = approver
            $0.dispatchAt = until
            $0.attempts += 1
            if $0.attempts > 1 { $0.sendID = UUID().uuidString }
        }
        notify(.countingDown(draft, until: until))
        let sleep = sleep
        stopTimer(id)
        timers[id] = Task { [weak self] in
            await sleep(BotLimits.sendUndoSeconds)
            guard !Task.isCancelled else { return }
            await self?.dispatchDue()
        }
        return .countingDown(until: until)
    }

    func answer(_ action: BotDraftCardAction, draftID: String, shownFingerprint: String,
                definitions: BotDefinitionStore?) async throws -> BotDraftApproval {
        switch action {
        case .dontSend:
            try await discard(draftID)
            return .discarded
        case .sendByWord:
            let current = try owned(draftID)
            guard !current.tainted else { throw BotDraftRefusal.fromOutsideContent }
            guard let definitions else { throw BotDefinitionStoreError.noPendingChange }
            guard current.status != .uncertain else { throw BotDraftRefusal.needsCheck }
            guard current.status == .waiting || current.status == .failed else {
                throw BotDraftRefusal.notOpen(current.status)
            }
            guard current.content.fingerprint == shownFingerprint else {
                return try await approve(draftID, shownFingerprint: shownFingerprint, by: .button)
            }
            guard await channelAllowed(current.content) else { throw BotDraftRefusal.channelUnavailable }
            let after = try owned(draftID)
            guard after.status == .waiting || after.status == .failed else { throw BotDraftRefusal.notOpen(after.status) }
            guard after.content == current.content else {
                return try await approve(draftID, shownFingerprint: shownFingerprint, by: .button)
            }
            try definitions.turnOnSendByWord(botID: botID)
            return try await approve(draftID, shownFingerprint: shownFingerprint, by: .button)
        case .send:
            return try await approve(draftID, shownFingerprint: shownFingerprint, by: .button)
        }
    }

    func showAgain(_ drafts: [BotDraft], offerSendByWord: Bool) throws {
        for draft in drafts where draft.botID == botID {
            switch try owned(draft.id).status {
            case .waiting, .failed: notify(.shown(try reshow(draft.id), offerSendByWord: offerSendByWord))
            case .uncertain: notify(.outcome(try owned(draft.id)))
            case .counting, .sending, .sent, .discarded: break
            }
        }
    }

    @discardableResult
    func cancel(_ id: String) throws -> Bool {
        guard try owned(id).status == .counting else { return false }
        stopTimer(id)
        let shown = now()
        let draft = try store.changeDraft(id) {
            guard $0.status == .counting else { return }
            Self.showAgain(&$0, at: shown)
        }
        guard draft.status == .waiting else { return false }
        notify(.shown(draft, offerSendByWord: false))
        return true
    }

    func discard(_ id: String) async throws {
        let current = try owned(id)
        guard current.status != .uncertain else { throw BotDraftRefusal.needsCheck }
        stopTimer(id)
        let draft = try store.changeDraft(id) { draft in
            guard draft.status == .waiting || draft.status == .counting || draft.status == .failed else {
                throw BotDraftRefusal.notOpen(draft.status)
            }
            draft.status = .discarded
            Self.clearApproval(&draft)
        }
        notify(.outcome(draft))
        await report(draft)
    }

    func dispatchDue() async {
        let due = (try? store.drafts(botID: botID, statuses: [.counting]))?
            .filter { Self.isDue($0, at: now()) } ?? []
        for draft in due { await dispatch(draft) }
    }

    func resolveUncertain(_ id: String, wentOut: Bool) async throws {
        let draft = try owned(id)
        guard draft.status == .uncertain else { throw BotDraftRefusal.notOpen(draft.status) }
        if wentOut {
            let sent = try store.recordSent(id, reference: draft.sentReference, summary: Self.summary(draft.content))
            notify(.outcome(sent))
            await report(sent)
        } else {
            let shown = now()
            let waiting = try store.changeDraft(id) {
                Self.showAgain(&$0, at: shown)
                $0.outcome = nil
            }
            notify(.shown(waiting, offerSendByWord: false))
        }
    }

    func recoverAfterLaunch() async throws {
        for draft in try store.settleInterruptedDrafts(botID: botID) {
            if draft.status == .uncertain {
                notify(.outcome(draft))
                await report(draft)
            } else {
                notify(.shown(draft, offerSendByWord: false))
            }
        }
    }

    private func dispatch(_ due: BotDraft) async {
        let id = due.id
        timers[id] = nil
        let allowed = await channelAllowed(due.content)
        var files: Result<[BotDraftAttachment], Error>?
        if !allowed {
            files = .failure(BotDraftRefusal.channelUnavailable)
        } else if await !preparation.attachmentsUnchanged(due.content) {
            do { files = .success(try await preparation.reread(due.content.attachments)) } catch { files = .failure(error) }
        }
        let claimed: BotDraft
        do {
            claimed = try store.changeDraft(id) { draft in
                guard draft.status == .counting, Self.isDue(draft, at: now()) else {
                    throw BotDraftRefusal.notOpen(draft.status)
                }
                switch files {
                case .failure:
                    Self.showAgain(&draft, at: now())
                    draft.status = .failed
                    draft.outcome = allowed ? "An attachment changed and can no longer be read"
                        : "That account is no longer available to this bot"
                case let .success(fresh):
                    draft.content.attachments = fresh
                    Self.showAgain(&draft, at: now())
                case nil:
                    guard draft.content == due.content, draft.approvedFingerprint == draft.content.fingerprint else {
                        Self.showAgain(&draft, at: now())
                        return
                    }
                    draft.status = .sending
                }
            }
        } catch {
            return
        }
        switch claimed.status {
        case .sending:
            await settle(claimed, await send(claimed))
        case .failed:
            notify(.outcome(claimed))
            await report(claimed)
        default:
            notify(.changedSinceShown(claimed))
        }
    }

    private func send(_ draft: BotDraft) async -> BotDraftSendResult {
        guard let sender else { return .notSent("Yardlet has no way to send this yet") }
        do { return try await sender.send(draft.content, sendID: draft.sendID) } catch { return .unknown("\(error)") }
    }

    private func settle(_ draft: BotDraft, _ result: BotDraftSendResult) async {
        let settled: BotDraft?
        switch result {
        case let .sent(reference):
            settled = try? store.recordSent(draft.id, reference: reference, summary: Self.summary(draft.content))
            for change in [draft.sendID, reference].compactMap({ $0 }) { await ownChange?(change) }
        case let .notSent(reason):
            settled = try? store.changeDraft(draft.id) {
                $0.status = .failed
                $0.outcome = reason
                $0.dispatchAt = nil
            }
        case let .unknown(reason):
            settled = try? store.changeDraft(draft.id) {
                $0.status = .uncertain
                $0.outcome = reason
                $0.dispatchAt = nil
            }
        }
        guard let settled else { return }
        notify(.outcome(settled))
        await report(settled)
    }

    private func report(_ draft: BotDraft) async {
        await deliver?(.draftOutcome(draft))
    }

    private func owned(_ id: String) throws -> BotDraft {
        guard let draft = try store.draft(id), draft.botID == botID else { throw BotDraftRefusal.notFound(id) }
        return draft
    }

    private func reshow(_ id: String) throws -> BotDraft {
        let shown = now()
        return try store.changeDraft(id) { Self.showAgain(&$0, at: shown) }
    }

    private func stopTimer(_ id: String) {
        timers.removeValue(forKey: id)?.cancel()
    }

    private static func isDue(_ draft: BotDraft, at time: Date) -> Bool {
        guard let dispatchAt = draft.dispatchAt else { return false }
        return dispatchAt.timeIntervalSince(time) < 0.001
    }

    static func showAgain(_ draft: inout BotDraft, at time: Date) {
        draft.status = .waiting
        draft.shownAt = time
        clearApproval(&draft)
    }

    private static func clearApproval(_ draft: inout BotDraft) {
        draft.approvedFingerprint = nil
        draft.approvedBy = nil
        draft.dispatchAt = nil
    }

    static func summary(_ content: BotDraftContent) -> String {
        let to = content.everyone.isEmpty ? content.channel : content.everyone.joined(separator: ", ")
        let what = content.subject.isEmpty ? String(content.body.prefix(80)) : content.subject
        return "Sent \(content.kind.rawValue) to \(to): \(what)"
    }
}
