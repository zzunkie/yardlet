import Foundation
import YardletAgentTools

extension AgentToolBroker {
    func unreadCallContext(for localSessionID: UUID) -> TaskCallContext? {
        botMessaging?.unreadCallContext(forTask: localSessionID.uuidString)
    }

    func callsWereRead(_ context: TaskCallContext) {
        botMessaging?.noteTaskRead(context.ids, taskID: context.taskID)
    }

    func taskRemoved(_ localSessionID: UUID, discarded: Bool) {
        botMessaging?.closeCalls(in: .task(localSessionID.uuidString, name: ""), deletes: discarded)
    }

    func stopBotsForQuit() async {
        await botMessaging?.shutdown()
    }

    static let botMessageToolNames: Set<String> = [SessionToolCatalog.sendMessageToTask, SessionToolCatalog.sendMessageToDots]

    func botMessageDefinitions() -> [AgentToolDefinition] {
        guard botMessaging != nil else { return [] }
        return Self.botMessageTools
    }

    static var botMessageTools: [AgentToolDefinition] {
        [SessionToolCatalog.definition(named: SessionToolCatalog.sendMessageToTask), SessionToolCatalog.dotsTool]
            .compactMap { $0 }
    }

    func routeTaskMessage(_ call: AgentToolCall, sessionID: UUID) async -> AgentToolResult? {
        guard Self.botMessageToolNames.contains(call.tool) else { return nil }
        guard let messaging = botMessaging, let caller = sessions?.sessionToolSender(sessionID) else {
            return call.tool == SessionToolCatalog.sendMessageToDots ? BotMessageText.dotsUnavailable : nil
        }
        let sender = BotParty.task(caller.taskID, name: caller.title)
        if Self.strings(in: call.arguments).contains(where: carriesVaultValue) {
            return .failure(BotToolText.secretRefusal, .refused, retry: .withChanges)
        }
        let reference = call.arguments[call.tool == SessionToolCatalog.sendMessageToDots ? "agent" : "task_id"]?.stringValue ?? ""
        let askPerson: (String, String) async -> Bool = { [weak self] title, detail in
            await self?.approvals?.askPerson(title: title, detail: detail, callerID: sessionID) ?? false
        }
        if call.tool == SessionToolCatalog.sendMessageToDots {
            return await sendToDots(call.arguments, to: reference, from: sender, messaging: messaging, approve: askPerson)
        }
        let named = reference.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !named.isEmpty else { return nil }
        guard let target = messaging.messageTarget(named, from: sender) else {
            guard UUID(uuidString: named) == nil, messaging.dotsAgent(named) != nil else { return nil }
            return await sendToDots(call.arguments, to: reference, from: sender, messaging: messaging, approve: askPerson)
        }
        guard target.kind != .task else { return nil }
        switch Self.checkedMessage(call.arguments) {
        case let .failure(refusal): return refusal.result
        case let .success(text):
            return BotMessageText.outcome(await messaging.message(text, from: sender, to: target, chainID: sender.key,
                                                            readsExternalContent: false, returnsReply: true), to: target)
        }
    }

    func runBotMessageTool(_ call: AgentToolCall, botID: String) async -> AgentToolResult {
        guard let messaging = botMessaging,
              let definition = Self.botMessageTools.first(where: { $0.name == call.tool }) else {
            return .failure("This bot has no tool named \(call.tool).", .unknownTool, retry: .withChanges)
        }
        if let failure = AgentToolArgumentCheck.failure(tool: call.tool, arguments: call.arguments,
                                                        schema: definition.inputSchema) {
            return failure
        }
        if Self.strings(in: call.arguments).contains(where: carriesVaultValue) {
            return .failure(BotToolText.secretRefusal, .refused, retry: .withChanges)
        }
        let sender = messaging.botParty(botID)
        let text: String
        switch Self.checkedMessage(call.arguments) {
        case let .failure(refusal): return refusal.result
        case let .success(checked): text = checked
        }
        if call.tool == SessionToolCatalog.sendMessageToDots {
            guard let agent = messaging.dotsAgent(call.arguments["agent"]?.stringValue ?? "") else {
                return BotMessageText.dotsUnavailable
            }
            switch await messaging.proposeDots(text, to: agent, botID: botID) {
            case .success: return BotMessageText.dotsDrafted(agent.name)
            case let .failure(refusal): return .failure(BotToolText.draftRefusal(refusal), .refused, retry: .withChanges)
            }
        }
        guard let target = messaging.messageTarget(call.arguments["task_id"]?.stringValue ?? "", from: sender) else {
            return BotMessageText.unknownTarget
        }
        let turn = BotTurnContexts.shared.current(botID: botID)
        return BotMessageText.outcome(await messaging.message(text, from: sender, to: target,
                                                        chainID: turn?.chainID ?? sender.key,
                                                        readsExternalContent: turn?.readExternalContent ?? true,
                                                        returnsReply: true), to: target)
    }

    private func sendToDots(_ arguments: ToolJSON, to reference: String, from sender: BotParty, messaging: any BotMessaging,
                            approve: (String, String) async -> Bool) async -> AgentToolResult {
        let text: String
        switch Self.checkedMessage(arguments) {
        case let .failure(refusal): return refusal.result
        case let .success(checked): text = checked
        }
        guard let agent = messaging.dotsAgent(reference) else { return BotMessageText.dotsUnavailable }
        let title = L10n.format("Send this to %@?", agent.name)
        let detail = L10n.format("%@ → %@", sender.name, agent.name) + "\n\n" + text
        guard await approve(title, detail) else { return BotMessageText.dotsDeclined }
        guard await messaging.sendToDots(text, to: agent) else {
            return .failure("Not sent: Dots could not take the message. Try again later.", .unreachable, retry: .later)
        }
        return BotMessageText.dotsSent(agent.name)
    }

    private static func checkedMessage(_ arguments: ToolJSON) -> Result<String, BotToolRefusal> {
        let text = (arguments["message"]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            return .failure(BotToolRefusal(result: .failure("Not sent: message is required.", .invalidArguments,
                                                            retry: .withChanges)))
        }
        guard text.count <= SessionToolCatalog.maximumMessageLength else {
            return .failure(BotToolRefusal(result: .failure(
                "Not sent: the message is longer than \(SessionToolCatalog.maximumMessageLength) characters.",
                .invalidArguments, retry: .withChanges)))
        }
        guard !text.hasPrefix("/") else {
            return .failure(BotToolRefusal(result: .failure(
                "Not sent: slash commands are not sent. Send the request in words instead.", .invalidArguments,
                retry: .withChanges)))
        }
        return .success(text)
    }
}
