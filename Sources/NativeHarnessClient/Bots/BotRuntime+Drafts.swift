import Foundation

extension BotRuntime {
    func attach(_ gate: BotDraftGate) async {
        drafts = gate
        await gate.deliverOutcomes { [weak self] work in await self?.enqueue(work) }
    }

    func answerSpokenApproval(_ work: BotWork) async -> BotTurnReport? {
        guard work.kind == .person, let gate = drafts, let waiting = try? await gate.waiting(), !waiting.isEmpty else {
            return nil
        }
        let sendByWord = (try? role())?.definition.sendByWord ?? false
        let decision = BotSpokenApproval.decide(work, receivedAt: work.receivedAt ?? now(), waiting: waiting,
                                                sendByWord: sendByWord)
        switch decision {
        case .notApproval:
            return nil
        case let .send(draft):
            guard case .countingDown? = try? await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint,
                                                                by: .word) else {
                try? await gate.showAgain([draft], offerSendByWord: false)
                return answered(work, .showAgain([draft], offerSendByWord: false))
            }
        case let .showAgain(shown, offer):
            try? await gate.showAgain(shown, offerSendByWord: offer)
        }
        return answered(work, decision)
    }

    private func answered(_ work: BotWork, _ decision: BotSpokenApproval.Decision) -> BotTurnReport {
        BotTurnReport(work: work, result: BotTurnResult(outcome: .completed, reply: ""), draftDecision: decision)
    }

    func handOff(_ text: String, to other: BotRuntime, named name: String?) async throws {
        let tainted = turns.current(botID: botID)?.readExternalContent ?? true
        try store.recordDelegation(botID: botID, targetID: other.botID, tainted: tainted)
        let work = BotWork(kind: .completedWork, text: text, senderID: botID, senderName: name)
        await other.enqueue(work.handedOn(from: turns.current(botID: botID)))
    }

    func noteDelegation(toTask taskID: String) throws {
        try store.recordDelegation(botID: botID, targetID: taskID,
                                   tainted: turns.current(botID: botID)?.readExternalContent ?? true)
    }

    func receiveCompletedWork(_ report: String, fromTask taskID: String, named name: String?) {
        var work = BotWork.completedWork(report, fromTask: taskID, named: name)
        work.readsExternalContent = (try? store.delegationIsTainted(targetID: taskID)) ?? true
        enqueue(work)
    }
}
