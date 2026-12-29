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
}

actor BotDraftGate {
    typealias Sleep = @Sendable (TimeInterval) async -> Void

    nonisolated let botID: String
    let store: BotStateStore
    let turns: BotTurnContexts
    let sender: (any BotDraftSending)?
    let now: @Sendable () -> Date
    private let sleep: Sleep
    private let notify: @Sendable (BotDraftNotice) -> Void
    private var deliver: (@Sendable (BotWork) async -> Void)?
    private var timers: [String: Task<Void, Never>] = [:]

    init(botID: String, store: BotStateStore, sender: (any BotDraftSending)?, turns: BotTurnContexts = .shared,
         now: @escaping @Sendable () -> Date = Date.init,
         sleep: @escaping Sleep = { try? await Task.sleep(for: .seconds($0)) },
         notify: @escaping @Sendable (BotDraftNotice) -> Void = { _ in }) {
        self.botID = botID
        self.store = store
        self.sender = sender
        self.turns = turns
        self.now = now
        self.sleep = sleep
        self.notify = notify
    }

    func deliverOutcomes(to deliver: @escaping @Sendable (BotWork) async -> Void) {
        self.deliver = deliver
    }

    func propose(_ content: BotDraftContent) throws -> BotDraft {
        let content = try Self.checked(content)
        let context = turns.current(botID: botID)
        let shown = now()
        let draft = BotDraft(id: UUID().uuidString, botID: botID, content: content, createdAt: shown, updatedAt: shown,
                             shownAt: shown, sendID: UUID().uuidString, tainted: context?.readExternalContent ?? true,
                             source: context?.source,
                             firstTimeRecipients: try store.firstTimeRecipients(botID: botID, among: content.recipients))
        try store.insertDraft(draft)
        notify(.shown(draft, offerSendByWord: false))
        return draft
    }

    func revise(_ id: String, to content: BotDraftContent) throws -> BotDraft {
        let content = try Self.checked(content)
        let tainted = turns.current(botID: botID)?.readExternalContent ?? true
        let firstTime = try store.firstTimeRecipients(botID: botID, among: content.recipients)
        let shown = now()
        let draft = try store.changeDraft(id) { draft in
            guard draft.botID == botID else { throw BotDraftRefusal.notFound(id) }
            guard draft.status == .waiting || draft.status == .counting || draft.status == .failed else {
                throw BotDraftRefusal.notOpen(draft.status)
            }
            draft.content = content
            draft.tainted = draft.tainted || tainted
            draft.firstTimeRecipients = firstTime
            draft.status = .waiting
            draft.shownAt = shown
            Self.clearApproval(&draft)
        }
        stopTimer(id)
        notify(.shown(draft, offerSendByWord: false))
        return draft
    }

    func waiting() throws -> [BotDraft] {
        try store.drafts(botID: botID, statuses: [.waiting])
    }

    func approve(_ id: String, shownFingerprint: String, by approver: BotDraftApprover = .button) throws -> BotDraftApproval {
        let current = try owned(id)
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

    func showAgain(_ drafts: [BotDraft], offerSendByWord: Bool) throws {
        for draft in drafts where draft.botID == botID && draft.status == .waiting {
            notify(.shown(try reshow(draft.id), offerSendByWord: offerSendByWord))
        }
    }

    @discardableResult
    func cancel(_ id: String) throws -> Bool {
        guard try owned(id).status == .counting else { return false }
        stopTimer(id)
        let draft = try store.changeDraft(id) {
            guard $0.status == .counting else { return }
            $0.status = .waiting
            Self.clearApproval(&$0)
        }
        guard draft.status == .waiting else { return false }
        notify(.shown(draft, offerSendByWord: false))
        return true
    }

    func discard(_ id: String) throws {
        stopTimer(id)
        _ = try store.changeDraft(id) { draft in
            guard draft.status != .sending, draft.status != .sent else { throw BotDraftRefusal.notOpen(draft.status) }
            draft.status = .discarded
            Self.clearApproval(&draft)
        }
    }

    func dispatchDue() async {
        let due = (try? store.drafts(botID: botID, statuses: [.counting]))?
            .filter { Self.isDue($0, at: now()) } ?? []
        for draft in due { await dispatch(draft.id) }
    }

    func resolveUncertain(_ id: String, wentOut: Bool) async throws {
        let draft = try owned(id)
        guard draft.status == .uncertain else { throw BotDraftRefusal.notOpen(draft.status) }
        if wentOut {
            let sent = try store.recordSent(id, reference: draft.sentReference, summary: Self.summary(draft.content))
            await report(sent)
        } else {
            let shown = try store.changeDraft(id) {
                $0.status = .waiting
                $0.shownAt = now()
                $0.outcome = nil
                Self.clearApproval(&$0)
            }
            notify(.shown(shown, offerSendByWord: false))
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

    private func dispatch(_ id: String) async {
        timers[id] = nil
        let claimed: BotDraft
        do {
            claimed = try store.changeDraft(id) { draft in
                guard draft.status == .counting, Self.isDue(draft, at: now()) else {
                    throw BotDraftRefusal.notOpen(draft.status)
                }
                guard draft.approvedFingerprint == draft.content.fingerprint else {
                    draft.status = .waiting
                    draft.shownAt = now()
                    Self.clearApproval(&draft)
                    return
                }
                draft.status = .sending
            }
        } catch {
            return
        }
        guard claimed.status == .sending else {
            notify(.changedSinceShown(claimed))
            return
        }
        let result: BotDraftSendResult
        if let sender {
            do { result = try await sender.send(claimed.content, sendID: claimed.sendID) } catch {
                result = .unknown("\(error)")
            }
        } else {
            result = .notSent("Yardlet has no way to send this yet")
        }
        let settled: BotDraft?
        switch result {
        case let .sent(reference):
            settled = try? store.recordSent(id, reference: reference, summary: Self.summary(claimed.content))
        case let .notSent(reason):
            settled = try? store.changeDraft(id) {
                $0.status = .failed
                $0.outcome = reason
                $0.dispatchAt = nil
            }
        case let .unknown(reason):
            settled = try? store.changeDraft(id) {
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
        try store.changeDraft(id) {
            $0.status = .waiting
            $0.shownAt = now()
            Self.clearApproval(&$0)
        }
    }

    private func stopTimer(_ id: String) {
        timers.removeValue(forKey: id)?.cancel()
    }

    private static func isDue(_ draft: BotDraft, at time: Date) -> Bool {
        guard let dispatchAt = draft.dispatchAt else { return false }
        return dispatchAt.timeIntervalSince(time) < 0.001
    }

    private static func clearApproval(_ draft: inout BotDraft) {
        draft.approvedFingerprint = nil
        draft.approvedBy = nil
        draft.dispatchAt = nil
    }

    static func checked(_ content: BotDraftContent) throws -> BotDraftContent {
        var content = content
        content.recipients = content.recipients.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if content.kind.needsRecipients, content.recipients.isEmpty { throw BotDraftRefusal.noRecipients }
        if content.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, content.attachments.isEmpty {
            throw BotDraftRefusal.empty
        }
        return content
    }

    static func summary(_ content: BotDraftContent) -> String {
        let to = content.recipients.isEmpty ? content.channel : content.recipients.joined(separator: ", ")
        let what = content.subject.isEmpty ? String(content.body.prefix(80)) : content.subject
        return "Sent \(content.kind.rawValue) to \(to): \(what)"
    }
}
