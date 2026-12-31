import Foundation

struct BotOtherAI: Equatable, Sendable {
    var harnessID: String
    var name: String
    var model: String?

    var party: BotParty { BotParty(kind: .otherAI, id: harnessID, name: name) }
}

enum BotGroupCalls {
    static let maximumCallees = 3
    static let crossReadRound = 2
    static let otherAIBotID = "other-ai"

    static func callees(in text: String, among parties: [BotParty], owner: BotParty) -> [BotParty] {
        let found = Array(BotMentions.callees(in: text, among: parties, owner: nil).prefix(maximumCallees))
        return found.contains { !$0.sameParty(owner) } ? found : []
    }

    static func isQuiet(_ reply: String) -> Bool {
        let trimmed = reply.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(["`", "."]))
        return trimmed == BotProactive.quietReply
    }

    static func shown(_ reply: String) -> String {
        isQuiet(reply) ? "" : reply.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func crossReadCallees(of call: BotCall) -> [BotCallee] {
        let first = call.callees(in: 1)
        guard call.isFromPerson, first.count > 1, call.callees(in: crossReadRound).isEmpty,
              !call.callees.contains(where: { $0.status.isOpen || $0.status == .stopped }) else { return [] }
        let answered = first.filter { $0.status == .answered && !($0.reply ?? "").isEmpty }
        guard answered.count > 1 else { return [] }
        return answered.map { BotCallee(party: $0.party, round: crossReadRound) }
    }

    static func firstRequest(_ call: BotCall, for party: BotParty, context: [BotCallLine]) -> String {
        let base = BotCallText.request(call, from: "The person", context: context)
        let others = call.callees(in: 1).map(\.party).filter { !$0.sameParty(party) }
        guard !others.isEmpty else { return base }
        return base + "\n\n" + "The person called \(names(others)) at the same time. Answer on your own; you will not see "
            + "their replies before you answer."
    }

    static func crossRead(_ call: BotCall, for party: BotParty) -> String {
        let others = call.callees(in: 1).filter { !$0.party.sameParty(party) && $0.status == .answered }
        let replies = others.compactMap { callee -> String? in
            let reply = shown(callee.reply ?? "")
            return reply.isEmpty ? nil : "\(BotCallText.clean(callee.party.name)) replied:\n" + reply
        }
        return "The others the person called answered the same question:\n\n" + replies.joined(separator: "\n\n")
            + "\n\nIf you have something to add or correct after reading them, reply briefly; this is your last turn on "
            + "this question. If you have nothing to add, reply with only " + BotProactive.quietReply
            + " and nothing is shown."
    }

    static func otherAIRole(_ name: String, conversation: String, readsFolder: Bool) -> String {
        let files = readsFolder
            ? "You may read the files in your working folder, but you cannot change them, run commands that change "
                + "anything, or reach the web."
            : "You get the conversation only: your working folder is empty, and you cannot change files or reach the web."
        return "You are \(name), consulted from Yardlet in the person's conversation \"\(BotCallText.clean(conversation))\". "
            + "Another agent owns that conversation and makes any changes; you only give your view when called. "
            + files + " Reply in the person's language, briefly and to the point."
    }

    static func seeded(_ bundle: String, request: String) -> String {
        let context = bundle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !context.isEmpty else { return request }
        return "The conversation you were called into, as Yardlet summarizes it:\n\n" + context + "\n\n" + request
    }

    private static func names(_ parties: [BotParty]) -> String {
        let names = parties.map { BotCallText.clean($0.name) }
        guard names.count > 1, let last = names.last else { return names.first ?? "" }
        return names.dropLast().joined(separator: ", ") + " and " + last
    }
}
