import Foundation
import YardletAgentTools

extension BotCenter: BotMessaging {
    func botParty(_ botID: String) -> BotParty { .bot(botID, name: bot(botID)?.name ?? "") }

    func messageTarget(_ reference: String, from sender: BotParty) -> BotParty? {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reference.isEmpty else { return nil }
        let bare = reference.hasPrefix("@") ? String(reference.dropFirst()) : reference
        let named = bare.hasPrefix("bot:") ? String(bare.dropFirst(4)) : bare
        if let bot = bots.first(where: { $0.id == named })
            ?? bots.first(where: { $0.name.caseInsensitiveCompare(named) == .orderedSame }) {
            return .bot(bot.id, name: bot.name)
        }
        let hermes = personalAgents?.botCallParties(of: .hermes) ?? []
        if let agent = hermes.first(where: { $0.id == bare || $0.name.caseInsensitiveCompare(bare) == .orderedSame })
            ?? (bare.caseInsensitiveCompare(PersonalAgentProviderID.hermes.rawValue) == .orderedSame ? hermes.first : nil) {
            return agent
        }
        guard sender.kind == .bot else { return nil }
        return tasks?.botCallTaskParty(bare)
    }

    func message(_ text: String, from sender: BotParty, to target: BotParty, chainID: String,
                 readsExternalContent: Bool, returnsReply: Bool) -> BotMessageOutcome {
        if sender.kind == .bot, target.kind == .task {
            try? services.state.recordDelegation(botID: sender.id, targetID: target.id, tainted: readsExternalContent)
        }
        return message(text, from: sender, to: target, chainID: chainID, outside: readsExternalContent,
                       returnsReply: returnsReply)
    }

    func dotsAgent(_ reference: String) -> BotParty? {
        let reference = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        let dots = personalAgents?.botCallParties(of: .dots) ?? []
        return dots.first { $0.id == reference || $0.name.caseInsensitiveCompare(reference) == .orderedSame }
            ?? (reference.isEmpty || reference.caseInsensitiveCompare(BotMessageText.dotsChannel) == .orderedSame
                ? (dots.count == 1 ? dots.first : nil) : nil)
    }

    func sendToDots(_ text: String, to agent: BotParty) async -> Bool {
        guard let personalAgents, dotsAgent(agent.id) != nil else { return false }
        return await personalAgents.botCallSend(text, to: agent)
    }

    func proposeDots(_ text: String, to agent: BotParty, botID: String) async -> Result<BotDraft, BotDraftRefusal> {
        guard let gate = await gate(for: botID) else { return .failure(.channelUnavailable) }
        let content = BotDraftContent(kind: .message, channel: BotMessageText.dotsChannel, recipients: [agent.id],
                                      subject: agent.name, body: text)
        do { return .success(try await gate.propose(content)) } catch let refusal as BotDraftRefusal {
            return .failure(refusal)
        } catch {
            return .failure(.channelUnavailable)
        }
    }

    func takesDraftMessage(_ content: BotDraftContent) -> Bool {
        content.channel == BotMessageText.dotsChannel && content.recipients.count == 1
            && dotsAgent(content.recipients[0]) != nil
    }

    func sendDraftMessage(_ content: BotDraftContent) async -> Bool {
        guard takesDraftMessage(content), let agent = dotsAgent(content.recipients[0]) else { return false }
        return await sendToDots(content.body, to: agent)
    }

    func mentionFolder(_ botID: String) -> URL? {
        try? services.state.workingFolder(botID: botID)
    }

    func callParties(excluding owner: BotParty?) -> [BotParty] {
        let bots = bots.filter(\.isOnline).map { BotParty.bot($0.id, name: $0.name) }
        let agents = personalAgents?.botCallParties(of: .hermes) ?? []
        let tasks = self.tasks?.botCallTaskParties() ?? []
        return (bots + agents + tasks).filter { party in owner.map { !party.sameParty($0) } ?? true }
    }

    func calls(in conversation: BotParty) -> [BotCall] { calls[conversation.key] ?? [] }

    func held(in conversation: BotParty) -> Int { heldCalls[conversation.key] ?? 0 }

    @discardableResult
    func call(_ text: String, in conversation: BotParty) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let callee = BotMentions.callees(in: text, among: callParties(excluding: conversation),
                                               owner: conversation).first else { return false }
        try? services.state.resetExchanges(conversation.key)
        let call = BotCall(conversation: conversation, caller: nil, text: text, chainID: conversation.key,
                           createdAt: services.now(), callees: [BotCallee(party: callee)])
        start(call)
        return true
    }

    private func message(_ text: String, from sender: BotParty, to target: BotParty, chainID: String,
                         outside readsExternalContent: Bool, returnsReply: Bool) -> BotMessageOutcome {
        guard !sender.sameParty(target) else { return .refused("that is this conversation.") }
        guard target.kind != .personalAgent || target.id.hasPrefix(PersonalAgentProviderID.hermes.rawValue + ":") else {
            return .refused("Dots takes messages only through send_message_to_dots, which the person approves.")
        }
        renewTaskChain(chainID)
        let call = BotCall(conversation: sender, caller: sender, text: text, chainID: chainID, createdAt: services.now(),
                           callees: [BotCallee(party: target)])
        let opened = start(call, readsExternalContent: readsExternalContent, returnsReply: returnsReply)
        return opened.callees.contains { $0.status == .held } ? .held(opened) : .sent(opened)
    }

    func continueChain(in conversation: BotParty) {
        let chain = conversation.key
        try? services.state.resetExchanges(chain)
        for call in (try? services.state.heldCalls(inChain: chain)) ?? [] {
            for callee in call.callees where callee.status == .held {
                _ = try? services.state.settleCallee(callID: call.id, party: callee.party, round: callee.round, status: .waiting)
            }
            if let reopened = try? services.state.call(call.id) { claimAndRun(reopened) }
        }
        refreshCalls(conversation)
    }

    func stopChain(in conversation: BotParty) {
        let stopped = (try? services.state.stopHeldCalls(inChain: conversation.key)) ?? []
        refreshCalls(conversation)
        stopped.forEach { refreshCalls($0.conversation) }
    }

    func refreshCalls(_ conversation: BotParty) {
        let state = services.state
        var all = (try? state.calls(in: conversation)) ?? []
        if conversation.kind == .bot {
            let answered = ((try? state.calls(answeredBy: conversation)) ?? []).filter { !$0.conversation.sameParty(conversation) }
            all = (all + answered).sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        }
        calls[conversation.key] = all
        heldCalls[conversation.key] = ((try? state.heldCalls(inChain: conversation.key)) ?? []).count
    }

    func unreadCallContext(forTask taskID: String) -> (envelope: YardletContextEnvelope, ids: [String])? {
        let conversation = BotParty.task(taskID, name: "")
        guard let unread = try? services.state.unreadCalls(in: conversation),
              let section = BotCallText.section(for: unread) else { return nil }
        return (YardletContextEnvelope(source: BotCallText.contextSource, sections: [section]), unread.map(\.id))
    }

    func noteTaskRead(_ ids: [String], taskID: String) {
        try? services.state.markCallsRead(ids)
        try? services.state.resetExchanges(BotParty.task(taskID, name: "").key)
        refreshCalls(.task(taskID, name: ""))
    }

    @discardableResult
    private func start(_ call: BotCall, readsExternalContent: Bool = false, returnsReply: Bool = false) -> BotCall {
        var call = call
        for index in call.callees.indices where !call.isFromPerson {
            if case .paused = (try? services.state.claimExchange(call.chainID)) ?? .paused {
                call.callees[index].status = .held
            }
        }
        try? services.state.insertCall(call)
        refreshParties(of: call)
        run(call, readsExternalContent: readsExternalContent, returnsReply: returnsReply)
        return call
    }

    private func claimAndRun(_ call: BotCall) {
        var waiting = false
        for callee in call.callees where callee.status == .waiting {
            if case .paused = (try? services.state.claimExchange(call.chainID)) ?? .paused {
                _ = try? services.state.settleCallee(callID: call.id, party: callee.party, round: callee.round, status: .held)
            } else {
                waiting = true
            }
        }
        guard waiting, let current = try? services.state.call(call.id) else { return }
        let returnsReply = current.caller.map { !$0.sameParty(current.conversation) } != true
        run(current, readsExternalContent: current.caller.map(readsOutside) ?? false, returnsReply: returnsReply)
    }

    private func run(_ call: BotCall, readsExternalContent: Bool, returnsReply: Bool) {
        for callee in call.callees where callee.status == .waiting {
            let key = call.id + "\u{0}" + callee.party.key
            callRuns[key] = Task { [weak self] in
                await self?.answer(callee, of: call, readsExternalContent: readsExternalContent,
                                   returnsReply: returnsReply)
                self?.callRuns[key] = nil
            }
        }
    }

    private func answer(_ callee: BotCallee, of call: BotCall, readsExternalContent: Bool, returnsReply: Bool) async {
        let reply = await wake(callee.party, for: call, readsExternalContent: readsExternalContent)
        let text = reply?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        _ = try? services.state.settleCallee(callID: call.id, party: callee.party, round: callee.round,
                                         status: reply == nil ? .failed : .answered, reply: text)
        refreshParties(of: call)
        if returnsReply, let caller = call.caller, !text.isEmpty, text != BotProactive.quietReply {
            returnReply(text, from: callee.party, to: caller, chainID: call.chainID)
        }
    }

    private func returnReply(_ text: String, from sender: BotParty, to caller: BotParty, chainID: String) {
        guard case .allowed = (try? services.state.claimExchange(chainID)) ?? .paused else {
            let held = BotCall(conversation: caller, caller: sender, text: text, chainID: chainID,
                               createdAt: services.now(), callees: [BotCallee(party: caller, status: .held)])
            try? services.state.insertCall(held)
            refreshParties(of: held)
            return
        }
        Task { [weak self] in
            _ = await self?.wake(caller, for: BotCall(conversation: caller, caller: sender, text: text, chainID: chainID,
                                                     createdAt: self?.services.now() ?? Date(), callees: []),
                                 readsExternalContent: self?.readsOutside(sender) ?? true, awaitsReply: false)
            if caller.kind == .bot { await self?.reload(caller.id) }
        }
    }

    private func wake(_ party: BotParty, for call: BotCall, readsExternalContent: Bool,
                      awaitsReply: Bool = true) async -> String? {
        let sender = call.caller ?? BotParty(kind: call.conversation.kind, id: BotChatRows.callSenderPrefix + call.id,
                                             name: call.conversation.name)
        let text = call.isFromPerson
            ? BotCallText.request(call, from: "The person", context: context(of: call.conversation))
            : call.text
        switch party.kind {
        case .bot:
            guard bot(party.id)?.isOnline == true, let runtime = await runtime(for: party.id) else { return nil }
            var work = BotWork.call(text, from: sender.kind == .bot && sender.name.isEmpty ? botParty(sender.id) : sender,
                                    callID: call.id + "-" + UUID().uuidString, chainID: call.chainID)
            work.readsExternalContent = readsExternalContent || outsideMark(from: sender, to: party.id)
            setWorking(true, party.id)
            await runtime.enqueue(work)
            await runtime.untilIdle()
            setWorking(sending[party.id] != nil, party.id)
            await reload(party.id)
            noteReply(party.id)
            guard let report = await runtime.reports.last(where: { $0.work.id == work.id }), report.result.succeeded
            else { return nil }
            return report.result.reply
        case .task:
            guard let tasks else { return nil }
            if await tasks.botCallDeliver(text, from: sender, toTask: party.id) != nil { return nil }
            return awaitsReply ? await tasks.botCallReply(ofTask: party.id) : ""
        case .personalAgent:
            guard let agents = personalAgents else { return nil }
            let sent = services.now()
            guard await agents.botCallSend(TaskMessage(senderID: sender.id, senderName: sender.name, body: text)
                .text(in: .yardlet), to: party) else { return nil }
            return awaitsReply ? await agents.botCallReply(of: party, after: sent) : ""
        case .otherAI:
            return nil
        }
    }

    private func outsideMark(from sender: BotParty, to botID: String) -> Bool {
        switch sender.kind {
        case .task:
            guard !sender.id.hasPrefix(BotChatRows.callSenderPrefix) else { return false }
            return (try? services.state.delegationIsTainted(botID: botID, targetID: sender.id)) ?? true
        case .personalAgent, .otherAI: return true
        case .bot: return false
        }
    }

    private func readsOutside(_ party: BotParty) -> Bool {
        guard party.kind == .bot else { return true }
        guard let definition = (try? services.definitions.active(botID: party.id))?.definition else { return true }
        let access = BotAccess(definition)
        return access.readsMailOrCalendar || access.opensWebTools
    }

    private func context(of conversation: BotParty) -> [BotCallLine] {
        switch conversation.kind {
        case .bot:
            let name = bot(conversation.id)?.name ?? conversation.name
            return (rows[conversation.id] ?? []).suffix(12).compactMap { row in
                switch row.kind {
                case let .person(text): BotCallLine(speaker: "The person", text: text)
                case let .bot(text): BotCallLine(speaker: name, text: text)
                case let .guest(callee): callee.reply.map { BotCallLine(speaker: callee.party.name, text: $0) }
                default: nil
                }
            }
        case .task: return tasks?.botCallContext(ofTask: conversation.id) ?? []
        case .personalAgent, .otherAI: return []
        }
    }

    private func renewTaskChain(_ chainID: String) {
        guard chainID.hasPrefix(BotParty.Kind.task.rawValue + ":") else { return }
        let taskID = String(chainID.dropFirst(BotParty.Kind.task.rawValue.count + 1))
        guard let said = tasks?.botCallLastPersonMessage(ofTask: taskID),
              let chain = try? services.state.exchangeChain(chainID), said > chain.updatedAt else { return }
        try? services.state.resetExchanges(chainID)
    }

    private func refreshParties(of call: BotCall) {
        var parties = [call.conversation] + call.callees.map(\.party)
        if let caller = call.caller { parties.append(caller) }
        for party in parties where party.kind == .bot || party.kind == .task {
            refreshCalls(party)
            if party.kind == .bot { Task { await reload(party.id) } }
        }
    }
}
