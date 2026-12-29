import Foundation

extension BotRuntime {
    func attach(_ gate: BotDraftGate) async {
        drafts = gate
        await gate.deliverOutcomes { [weak self] work in await self?.enqueue(work) }
    }

    func answerSpokenApproval(_ work: BotWork) async -> BotTurnReport? {
        guard work.kind == .person, let gate = drafts, let open = try? await gate.open(), !open.isEmpty else {
            return nil
        }
        let sendByWord = (try? role())?.definition.sendByWord ?? false
        var decision = BotSpokenApproval.decide(work, receivedAt: work.receivedAt ?? now(), open: open,
                                                sendByWord: sendByWord)
        switch decision {
        case .notApproval:
            return nil
        case let .send(draft):
            if case .countingDown? = try? await gate.approve(draft.id, shownFingerprint: draft.content.fingerprint,
                                                             by: .word) {
                break
            }
            decision = .showAgain([draft], offerSendByWord: false)
            try? await gate.showAgain([draft], offerSendByWord: false)
        case let .showAgain(shown, offer):
            try? await gate.showAgain(shown, offerSendByWord: offer)
        }
        let link = try? store.currentSession(botID: botID)
        try? await log.record(sent: work.text, reply: nil, compacted: false, harnessID: link?.harnessID ?? target.harnessID,
                              sessionID: link?.sessionID, at: work.receivedAt ?? now())
        return BotTurnReport(work: work, result: BotTurnResult(outcome: .completed, reply: ""), draftDecision: decision)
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
        work.readsExternalContent = (try? store.delegationIsTainted(botID: botID, targetID: taskID)) ?? true
        enqueue(work)
    }
}
