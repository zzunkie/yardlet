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

    var id: String { draft.id }
    var mayOfferSendByWord: Bool { !draft.tainted }

    static func restored(_ draft: BotDraft) -> BotDraftCard? {
        switch draft.status {
        case .waiting, .failed: BotDraftCard(draft: draft, stage: .first)
        case .counting: BotDraftCard(draft: draft, stage: .leaving(until: draft.dispatchAt ?? draft.updatedAt))
        case .sending, .sent, .discarded, .uncertain: nil
        }
    }
}

extension BotCenter {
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

    func send(_ card: BotDraftCard, allowingWord: Bool = false) {
        answer(card, allowingWord ? .sendByWord : .send)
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
        let definitions = services.definitions
        Task { [weak self] in
            guard let gate = await self?.gate(for: botID) else { return }
            do {
                _ = try await gate.answer(action, draftID: card.id, shownFingerprint: card.draft.content.fingerprint,
                                          definitions: definitions)
            } catch {
                self?.markProblem(card, L10n.string("This can't be sent now. Ask the bot to check it again."))
            }
        }
    }

    private func markProblem(_ card: BotDraftCard, _ problem: String) {
        var cards = drafts[card.draft.botID] ?? []
        guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
        cards[index].problem = problem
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
    func approve(_ proposal: BotRuleProposal, keeping kept: BotRuleProposal.Part? = nil) -> Bool {
        let definitions = services.definitions
        do {
            guard let active = try definitions.active(botID: proposal.botID) else { return false }
            let (document, instructions) = kept.map { proposal.keeping($0, from: active.document) }
                ?? (proposal.candidate, proposal.instructions)
            let status = try definitions.save(document, instructions: instructions, botID: proposal.botID)
            if status.outcome == .pendingApproval, let pending = status.pending {
                _ = try definitions.approvePending(botID: proposal.botID, contentHash: pending.snapshot.contentHash)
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
