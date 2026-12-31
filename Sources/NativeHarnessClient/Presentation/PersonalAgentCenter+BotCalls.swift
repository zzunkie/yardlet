import Foundation

@MainActor
protocol BotCallPersonalAgents: AnyObject {
    func botCallParties(of provider: PersonalAgentProviderID) -> [BotParty]
    func botCallSend(_ text: String, to party: BotParty) async -> Bool
    func botCallReply(of party: BotParty, after date: Date) async -> String?
}

extension PersonalAgentCenter: BotCallPersonalAgents {
    static let botCallReplyWait: Duration = .seconds(10 * 60)

    func botCallParties(of provider: PersonalAgentProviderID) -> [BotParty] {
        agents.filter { $0.provider == provider && $0.connection == .online }
            .map { BotParty(kind: .personalAgent, id: $0.id.reference, name: $0.name) }
    }

    func botCallSend(_ text: String, to party: BotParty) async -> Bool {
        guard let agent = botCallAgent(party) else { return false }
        return await send(text, to: agent.id)
    }

    func botCallReply(of party: BotParty, after date: Date) async -> String? {
        guard let agent = botCallAgent(party) else { return nil }
        let clock = ContinuousClock()
        let deadline = clock.now + Self.botCallReplyWait
        while clock.now < deadline, !Task.isCancelled {
            if selectedID == agent.id {
                await refreshConversation()
                if let reply = conversation?.visibleMessages.last(where: { message in
                    message.author == .agent && (message.createdAt ?? .distantPast) > date && !message.text.isEmpty
                }) { return reply.text }
            }
            try? await Task.sleep(for: .seconds(2))
        }
        return nil
    }

    private func botCallAgent(_ party: BotParty) -> PersonalAgent? {
        guard party.kind == .personalAgent else { return nil }
        return agents.first { $0.id.reference == party.id }
    }
}
