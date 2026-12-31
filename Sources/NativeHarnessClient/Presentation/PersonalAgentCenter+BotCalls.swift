import Foundation

@MainActor
protocol BotCallPersonalAgents: AnyObject {
    var botCallConnected: Bool { get }
    func botCallParties(of provider: PersonalAgentProviderID) -> [BotParty]
    func botCallSend(_ text: String, to party: BotParty) async -> Bool
    func botCallReply(of party: BotParty, after date: Date) async -> String?
}

extension PersonalAgentCenter: BotCallPersonalAgents {
    static let botCallReplyWait: Duration = .seconds(10 * 60)

    var botCallConnected: Bool { client != nil }

    func botCallParties(of provider: PersonalAgentProviderID) -> [BotParty] {
        agents.filter { $0.provider == provider && $0.connection == .online }
            .map { BotParty(kind: .personalAgent, id: $0.id.reference, name: $0.name) }
    }

    func botCallSend(_ text: String, to party: BotParty) async -> Bool {
        guard let agent = botCallAgent(party), let client else { return false }
        do {
            _ = try await client.send(PersonalAgentSubmission(text: text), to: agent)
        } catch {
            return false
        }
        if selectedID == agent.id { _ = await refreshConversation() }
        return true
    }

    func botCallReply(of party: BotParty, after date: Date) async -> String? {
        guard let agent = botCallAgent(party) else { return nil }
        let clock = ContinuousClock()
        let deadline = clock.now + Self.botCallReplyWait
        while clock.now < deadline, !Task.isCancelled {
            if let client, let page = try? await client.messages(for: agent, before: nil),
               let reply = page.messages.last(where: { message in
                   message.author == .agent && (message.createdAt ?? .distantPast) > date && !message.text.isEmpty
               }) {
                return reply.text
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
