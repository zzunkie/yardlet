import Foundation
import YardletAgentTools

enum BotMessageOutcome: Equatable, Sendable {
    case sent(BotCall)
    case held(BotCall)
    case drafted(String)
    case refused(String)
}

@MainActor
protocol BotMessaging: AnyObject {
    func botParty(_ botID: String) -> BotParty
    func messageTarget(_ reference: String, from sender: BotParty) -> BotParty?
    func message(_ text: String, from sender: BotParty, to target: BotParty, chainID: String,
                 readsExternalContent: Bool, returnsReply: Bool) async -> BotMessageOutcome
    func dotsAgent(_ reference: String) -> BotParty?
    func sendToDots(_ text: String, to agent: BotParty) async -> Bool
    func proposeDots(_ text: String, to agent: BotParty, botID: String) async -> Result<BotDraft, BotDraftRefusal>
    func unreadCallContext(forTask taskID: String) -> TaskCallContext?
    func noteTaskRead(_ ids: [String], taskID: String)
    func closeCalls(in conversation: BotParty, deletes: Bool)
    func shutdown() async
}

extension BotMessaging {
    func unreadCallContext(forTask taskID: String) -> TaskCallContext? { nil }
    func noteTaskRead(_ ids: [String], taskID: String) {}
    func closeCalls(in conversation: BotParty, deletes: Bool) {}
    func shutdown() async {}
}

struct BotMessageDraftSender: BotDraftSending {
    var base: (any BotDraftSending)?
    var message: @Sendable (BotDraftContent, String) async -> Bool

    func send(_ content: BotDraftContent, sendID: String) async throws -> BotDraftSendResult {
        guard content.kind == .message else {
            guard let base else { return .notSent("Yardlet has no way to send this yet") }
            return try await base.send(content, sendID: sendID)
        }
        return await message(content, sendID) ? .sent(reference: nil) : .notSent("It could not be delivered")
    }
}

enum BotMessageText {
    static let dotsChannel = "dots"
    static let taskChannel = "task"

    static func outcome(_ outcome: BotMessageOutcome, to target: BotParty) -> AgentToolResult {
        switch outcome {
        case .sent:
            return .text("Sent to \(target.name). Its reply comes back to this conversation as a message; do not "
                + "wait for it or send it again.")
        case .held:
            return .text("Not sent yet: \(BotLimits.exchangesWithoutPerson) messages went between bots and tasks "
                + "without the person, so Yardlet paused and asked the person whether to continue. It goes once they "
                + "agree; do not send it again.")
        case let .drafted(name):
            return .text("Not sent yet: shown to the person as a message to \(name), because that task runs without "
                + "asking or this turn read outside content. It goes only when they send it; the reply comes back "
                + "here as a message.")
        case let .refused(reason):
            return .failure("Not sent: \(reason)", .refused, retry: .no)
        }
    }

    static func dotsSent(_ agent: String) -> AgentToolResult {
        .text("Sent to \(agent) after the person read and approved it. Its reply arrives in Dots, not here.")
    }

    static let dotsDeclined = AgentToolResult.failure(
        "Not sent: the person did not approve sending it to Dots.", .refused, retry: .no)

    static let dotsUnavailable = AgentToolResult.failure(
        "Not sent: no connected Dots agent has that name. Ask the person to open Personal agents.", .notFound,
        retry: .withChanges)

    static func dotsDrafted(_ agent: String) -> AgentToolResult {
        .text("Shown to the person as a message to \(agent); nothing goes until they read and approve it, and the "
            + "result comes back as a later message.")
    }

    static let unknownTarget = AgentToolResult.failure(
        "Not sent: no task, bot or personal agent has that id or name. Use list_tasks for tasks, or a bot's name.",
        .notFound, retry: .withChanges)
}
