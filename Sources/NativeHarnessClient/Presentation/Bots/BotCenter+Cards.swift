import Foundation

struct BotDraftCard: Identifiable, Equatable, Sendable {
    enum Stage: Equatable, Sendable {
        case first
        case again
        case leaving(until: Date)
    }

    var draft: BotDraft
    var stage: Stage
    var changed = false
    var problem: String?
    var allowsWord = false
    var isAnswering = false

    var id: String { draft.id }
    var isLeaving: Bool { if case .leaving = stage { true } else { false } }
    var mayOfferSendByWord: Bool { !draft.tainted }

    static func restored(_ draft: BotDraft) -> BotDraftCard? {
        switch draft.status {
        case .waiting, .failed: BotDraftCard(draft: draft, stage: .first)
        case .counting: BotDraftCard(draft: draft, stage: .leaving(until: draft.dispatchAt ?? draft.updatedAt))
        case .sending, .sent, .discarded, .uncertain: nil
        }
    }
}

enum BotCardKey: Equatable, Sendable {
    case rule
    case draft(String)
}

extension BotCenter {
    func returnTarget(_ botID: String) -> BotCardKey? {
        if rules[botID] != nil { return .rule }
        return drafts[botID]?.first { !$0.isLeaving && !$0.isAnswering }.map { .draft($0.id) }
    }

    func escapeTarget(_ botID: String) -> BotCardKey? {
        if let leaving = drafts[botID]?.first(where: \.isLeaving) { return .draft(leaving.id) }
        return rules[botID] != nil ? .rule : nil
    }

    func pressReturn(_ botID: String) {
        switch returnTarget(botID) {
        case .rule: if let rule = rules[botID] { approve(rule) }
        case let .draft(id): if let card = drafts[botID]?.first(where: { $0.id == id }) { send(card) }
        case nil: break
        }
    }

    func received(_ notice: BotDraftNotice, botID: String) {
        var cards = drafts[botID] ?? []
        func put(_ card: BotDraftCard) {
            if let index = cards.firstIndex(where: { $0.id == card.id }) { cards[index] = card } else { cards.append(card) }
        }
        switch notice {
        case let .shown(draft, offer):
            put(BotDraftCard(draft: draft, stage: offer && !draft.tainted ? .again : .first))
        case let .countingDown(draft, until):
            put(BotDraftCard(draft: draft, stage: .leaving(until: until)))
        case let .changedSinceShown(draft):
            put(BotDraftCard(draft: draft, stage: .first, changed: true))
        case let .outcome(draft):
            cards.removeAll { $0.id == draft.id }
        }
        setDrafts(cards, for: botID)
        noteReply(botID)
        if case .outcome = notice { Task { await reload(botID) } }
    }

    func send(_ card: BotDraftCard) {
        let current = drafts[card.draft.botID]?.first { $0.id == card.id } ?? card
        let byWord = current.allowsWord && current.stage == .again && current.mayOfferSendByWord
        answer(current, byWord ? .sendByWord : .send)
    }

    func allowWord(_ isOn: Bool, on card: BotDraftCard) {
        changeCard(card) { $0.allowsWord = isOn }
    }

    func dontSend(_ card: BotDraftCard) {
        answer(card, .dontSend)
    }

    func stopSending(_ card: BotDraftCard) {
        let botID = card.draft.botID
        Task { [weak self] in
            guard let gate = await self?.gate(for: botID) else { return }
            _ = try? await gate.cancel(card.id)
        }
    }

    func gate(for botID: String) async -> BotDraftGate? {
        if let gate = gates[botID] { return gate }
        _ = await runtime(for: botID)
        return gates[botID]
    }

    private func answer(_ card: BotDraftCard, _ action: BotDraftCardAction) {
        let botID = card.draft.botID
        let current = drafts[botID]?.first { $0.id == card.id } ?? card
        guard !current.isAnswering, !current.isLeaving else { return }
        changeCard(card) { $0.isAnswering = true }
        let definitions = services.definitions
        Task { [weak self] in
            guard let gate = await self?.gate(for: botID) else {
                self?.changeCard(card) { $0.isAnswering = false }
                return
            }
            do {
                _ = try await gate.answer(action, draftID: card.id, shownFingerprint: card.draft.content.fingerprint,
                                          definitions: definitions)
                self?.changeCard(card) { $0.isAnswering = false }
            } catch BotDraftRefusal.notOpen(let status) where status != .waiting && status != .failed {
                self?.changeCard(card) { $0.isAnswering = false }
            } catch {
                self?.changeCard(card) {
                    $0.isAnswering = false
                    $0.problem = L10n.string("This can't be sent now. Ask the bot to check it again.")
                }
            }
        }
    }

    private func changeCard(_ card: BotDraftCard, _ change: (inout BotDraftCard) -> Void) {
        var cards = drafts[card.draft.botID] ?? []
        guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
        change(&cards[index])
        setDrafts(cards, for: card.draft.botID)
    }

    func proposed(_ proposal: BotRuleProposal) -> Bool {
        guard bot(proposal.botID) != nil else { return false }
        setRule(proposal, for: proposal.botID)
        noteReply(proposal.botID)
        return true
    }

    func refreshRules(_ botID: String) {
        guard rules[botID] == nil || rules[botID]?.fromFile == true,
              let status = try? services.definitions.refresh(botID: botID) else { return }
        if status.outcome == .applied { reloadBots() }
        guard let pending = status.pending, let active = status.active else {
            if rules[botID]?.fromFile == true { setRule(nil, for: botID) }
            return
        }
        setRule(BotRuleProposal.pending(pending, active: active), for: botID)
    }

    @discardableResult
    func approve(_ proposal: BotRuleProposal, onlySafeParts: Bool = false) -> Bool {
        let definitions = services.definitions
        do {
            guard let active = try definitions.active(botID: proposal.botID),
                  active.document == proposal.active, active.instructions == proposal.beforeInstructions else {
                setRule(nil, for: proposal.botID)
                refreshRules(proposal.botID)
                return false
            }
            let shown = onlySafeParts ? proposal.narrowed : proposal
            guard let shown else { return false }
            let status = try definitions.save(shown.candidate, instructions: shown.instructions, botID: proposal.botID)
            if status.outcome == .pendingApproval, let pending = status.pending {
                guard !onlySafeParts else {
                    try definitions.rejectPending(botID: proposal.botID)
                    return false
                }
                _ = try definitions.approvePending(botID: proposal.botID, contentHash: pending.snapshot.contentHash)
            } else if proposal.fromFile {
                try definitions.refresh(botID: proposal.botID)
            }
            setRule(nil, for: proposal.botID)
            reloadBots()
            Task { await reload(proposal.botID) }
            return true
        } catch {
            return false
        }
    }

    func cancel(_ proposal: BotRuleProposal) {
        if proposal.fromFile { try? services.definitions.rejectPending(botID: proposal.botID) }
        setRule(nil, for: proposal.botID)
    }
}
