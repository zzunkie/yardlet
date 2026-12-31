import Foundation

extension BotCenter {
    func otherAIChoices() -> [BotOtherAI] {
        (tasks?.botCallOtherAIs() ?? []).filter { otherAIs.canCall($0.harnessID) }
    }

    func otherAIModel(_ party: BotParty) -> String? {
        guard party.kind == .otherAI else { return nil }
        return otherAIChoices().first { $0.harnessID == party.id }?.model
    }

    func callParties(in conversation: BotParty?) -> [BotParty] {
        let others = otherAIChoices().map(\.party)
        let bots = bots.filter(\.isOnline).map { BotParty.bot($0.id, name: $0.name) }
        let agents = personalAgents?.botCallParties(of: .hermes) ?? []
        var tasks = self.tasks?.botCallTaskParties() ?? []
        if let conversation, conversation.kind == .task, !tasks.contains(where: conversation.sameParty),
           !conversation.name.isEmpty {
            tasks.insert(conversation, at: 0)
        }
        return others + bots + agents + tasks
    }

    @discardableResult
    func call(_ text: String, in conversation: BotParty) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let callees = BotGroupCalls.callees(in: text, among: callParties(in: conversation), owner: conversation)
        guard !callees.isEmpty else { return false }
        try? services.state.resetExchanges(conversation.key)
        start(BotCall(conversation: conversation, caller: nil, text: text, chainID: conversation.key,
                      createdAt: services.now(), callees: callees.map { BotCallee(party: $0) }))
        return true
    }

    func request(for callee: BotCallee, in call: BotCall) -> String {
        guard call.isFromPerson else { return call.text }
        if callee.round == BotGroupCalls.crossReadRound { return BotGroupCalls.crossRead(call, for: callee.party) }
        guard callee.party.kind == .otherAI else {
            return BotGroupCalls.firstRequest(call, for: callee.party, context: context(for: call))
        }
        let key = BotOtherAISessions.Key(conversation: call.conversation.key, harnessID: callee.party.id)
        let lines = otherAIs.isOpen(key) ? otherAIs.unheard(context(for: call), in: key) : []
        return BotGroupCalls.firstRequest(call, for: callee.party, context: lines)
    }

    func advance(_ call: BotCall) {
        let next = BotGroupCalls.crossReadCallees(of: call)
        guard !next.isEmpty, (try? services.state.addCallees(next, toCall: call.id)) != nil,
              let current = try? services.state.call(call.id) else { return }
        refreshParties(of: current)
        run(current, readsExternalContent: false, returnsReply: false)
    }

    func retry(_ callee: BotCallee) {
        guard callee.status == .failed,
              let call = try? services.state.reopenCallee(callID: callee.callID, party: callee.party, round: callee.round)
        else { return }
        refreshParties(of: call)
        run(call, readsExternalContent: false, returnsReply: false)
    }

    func stopCall(_ id: String) {
        guard let call = try? services.state.call(id) else { return }
        let open = call.callees.filter { $0.status == .waiting }
        guard let stopped = try? services.state.stopOpenCallees(callID: id) else { return }
        for callee in open {
            callRuns.removeValue(forKey: Self.runKey(id, callee))?.cancel()
            if callee.party.kind == .otherAI {
                Task { await otherAIs.stop(callee.party.id, in: call.conversation) }
            }
        }
        refreshParties(of: stopped)
    }

    func leadsWaiting(_ callee: BotCallee) -> Bool {
        guard callee.status == .waiting, !callee.callID.isEmpty,
              let call = calls.values.lazy.compactMap({ $0.first { $0.id == callee.callID } }).first,
              call.isFromPerson else { return false }
        return call.callees.first { $0.status == .waiting }.map { $0.party.sameParty(callee.party) && $0.round == callee.round }
            ?? false
    }

    func closeCalls(in conversation: BotParty) {
        for call in calls(in: conversation) where call.callees.contains(where: { $0.status == .waiting }) {
            stopCall(call.id)
        }
        Task { await otherAIs.close(conversation) }
    }

    func askOtherAI(_ party: BotParty, text: String, for call: BotCall) async -> BotTurnResult {
        let conversation = call.conversation
        let folder = conversation.kind == .task ? tasks?.botCallFolder(ofTask: conversation.id) : nil
        let lines = call.isFromPerson ? context(for: call) : []
        let reply = await otherAIs.ask(text, heard: lines, of: party, in: conversation, folder: folder) { [weak self] in
            await self?.seed(conversation) ?? ""
        }
        return reply.result
    }

    private func seed(_ conversation: BotParty) async -> String {
        let id: UUID? = switch conversation.kind {
        case .task: UUID(uuidString: conversation.id)
        case .bot: Self.conversationID(conversation.id)
        case .personalAgent, .otherAI: nil
        }
        guard let id, let items = try? await services.archive.loadItems(for: id) else { return "" }
        return ContextBundleBuilder.build(from: items).renderedText
    }
}
