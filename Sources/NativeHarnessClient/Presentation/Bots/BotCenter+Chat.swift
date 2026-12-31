import Foundation

extension BotCenter {
    static func conversationID(_ botID: String) -> UUID {
        if let id = UUID(uuidString: botID) { return id }
        var bytes = [UInt8](repeating: 0, count: 16)
        for (index, byte) in botID.utf8.enumerated() { bytes[index % 16] = bytes[index % 16] &* 31 &+ byte }
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    func runtime(for botID: String) async -> BotRuntime? {
        if let runtime = runtimes[botID] { return runtime }
        guard let active = try? services.definitions.active(botID: botID),
              let agent = active.definition.agent, let folder = workingFolder(botID) else { return nil }
        let log = BotArchiveConversationLog(conversationID: Self.conversationID(botID), store: services.archive)
        let runtime = BotRuntime(botID: botID, store: services.state, runner: services.runner, log: log,
                                 workingFolder: folder, target: BotTarget(harnessID: agent, accountID: nil),
                                 now: services.now)
        let allowed = services.channelAllowed(botID)
        let sender = BotMessageDraftSender(base: services.draftSender(botID)) { [weak self] content, sendID in
            await self?.sendDraftMessage(content, sendID: sendID, botID: botID) ?? false
        }
        let gate = BotDraftGate(botID: botID, store: services.state, sender: sender, now: services.now,
                                channelAllowed: { [weak self] content in
                                    guard content.kind == .message else { return await allowed(content) }
                                    return await self?.takesDraftMessage(content, botID: botID) ?? false
                                },
                                notify: { [weak self] notice in
                                    Task { @MainActor in self?.received(notice, botID: botID) }
                                })
        runtimes[botID] = runtime
        gates[botID] = gate
        await runtime.attach(gate)
        await runtime.setNotify { [weak self] _ in
            Task { @MainActor in
                await self?.reload(botID)
                self?.noteReply(botID)
            }
        }
        try? await gate.recoverAfterLaunch()
        return runtime
    }

    func workingFolder(_ botID: String) -> URL? {
        if let saved = try? services.state.workingFolder(botID: botID) { return saved }
        guard let name = bot(botID)?.name,
              let folder = try? BotWorkingFolders.allocate(named: name, in: services.workingRoot) else { return nil }
        try? services.state.setWorkingFolder(folder, botID: botID)
        return folder
    }

    func send(_ text: String, to botID: String) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let bot = bot(botID) else { return }
        if call(text, in: botParty(botID)) { return }
        guard bot.isOnline else {
            outbox.add(BotOutboxItem(id: UUID().uuidString, botID: botID, text: text, date: services.now()))
            Task { await reload(botID) }
            return
        }
        deliver([text], to: botID)
    }

    func deliver(_ texts: [String], to botID: String, from waiting: [BotOutboxItem] = []) {
        let now = services.now()
        let added = texts.map { BotChatRow(id: "sending-" + UUID().uuidString, date: now, kind: .person($0)) }
        sending[botID, default: []] += added
        outboxInFlight.formUnion(waiting.map(\.id))
        setRows((rows[botID] ?? []).filter { row in !waiting.contains { "outbox-" + $0.id == row.id } } + added, for: botID)
        setWorking(true, botID)
        failures[botID] = nil
        Task { [weak self] in
            guard let self else { return }
            guard let runtime = await self.runtime(for: botID) else {
                self.failures[botID] = (now, L10n.string("This bot has no agent to reply with."))
                self.finishSending(added, waiting: waiting, delivered: [], botID: botID)
                await self.reload(botID)
                return
            }
            var works: [BotWork] = []
            for text in texts {
                var work = BotWork.person(text)
                work.receivedAt = now
                works.append(work)
                await runtime.enqueue(work)
            }
            await runtime.untilIdle()
            let reports = await runtime.reports
            if let last = reports.last, case let .failed(message) = last.result.outcome {
                self.failures[botID] = (self.services.now(), self.failureText(message, botID: botID))
            }
            let done = Set(reports.filter(\.result.succeeded).map(\.work.id))
            let delivered = zip(waiting, works).filter { done.contains($0.1.id) }.map(\.0.id)
            self.finishSending(added, waiting: waiting, delivered: Set(delivered), botID: botID)
            await self.reload(botID)
            self.noteReply(botID)
        }
    }

    private func finishSending(_ rows: [BotChatRow], waiting: [BotOutboxItem], delivered: Set<String>, botID: String) {
        sending[botID]?.removeAll { row in rows.contains { $0.id == row.id } }
        if sending[botID]?.isEmpty == true { sending[botID] = nil }
        outboxInFlight.subtract(waiting.map(\.id))
        outbox.remove(ids: delivered)
        setWorking(sending[botID] != nil, botID)
    }

    func deliverScheduled(_ botID: String, _ work: BotWork) async -> Bool {
        guard bot(botID)?.isOnline == true, let runtime = await runtime(for: botID) else { return false }
        await runtime.enqueue(work)
        Task { [weak self] in
            await runtime.untilIdle()
            await self?.reload(botID)
            self?.noteReply(botID)
        }
        return true
    }

    func devicesChanged() {
        reloadBots()
    }

    func deliverWaiting() {
        for bot in bots where bot.isOnline {
            let waiting = outbox.items(for: bot.id).filter { !outboxInFlight.contains($0.id) }
            if !waiting.isEmpty { deliver(waiting.map(\.text), to: bot.id, from: waiting) }
        }
    }

    func notSent(_ botID: String) -> [BotOutboxItem] { outbox.items(for: botID) }

    func reload(_ botID: String) async {
        let conversation = Self.conversationID(botID)
        let items = (try? await services.archive.loadItems(for: conversation)) ?? []
        let state = services.state
        refreshCalls(botParty(botID))
        let built = BotChatRows.build(items: items, memories: (try? state.memories(forBot: botID)) ?? [],
                                      promises: (try? state.promises(botID: botID)) ?? [],
                                      activity: (try? state.activity(botID: botID)) ?? [],
                                      outbox: outbox.items(for: botID).filter { !outboxInFlight.contains($0.id) },
                                      conversation: conversation.uuidString, failure: failures[botID],
                                      calls: calls(in: botParty(botID)), botID: botID)
        setRows(built + stillSending(botID, besides: built), for: botID)
        if drafts[botID] == nil, let open = try? state.drafts(botID: botID).filter(\.status.isOpen), !open.isEmpty {
            setDrafts(open.compactMap(BotDraftCard.restored), for: botID)
        }
        refreshRules(botID)
    }

    private func stillSending(_ botID: String, besides built: [BotChatRow]) -> [BotChatRow] {
        var logged = built.compactMap { row -> (String, Date)? in
            if case let .person(text) = row.kind { (text, row.date) } else { nil }
        }
        return (sending[botID] ?? []).filter { row in
            guard case let .person(text) = row.kind else { return false }
            guard let index = logged.firstIndex(where: { $0.0 == text && $0.1 >= row.date.addingTimeInterval(-1) }) else {
                return true
            }
            logged.remove(at: index)
            return false
        }
    }

    func undo(_ memory: BotMemory, in botID: String) {
        try? services.state.undoLastMemoryChange(memory.id)
        Task { await reload(botID) }
    }
}
