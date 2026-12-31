import Foundation
import YardletAgentTools

extension AgentToolBroker {
    static let botWebTools: [String] = [
        AgentToolCatalog.navigate, AgentToolCatalog.snapshot, AgentToolCatalog.scroll, AgentToolCatalog.waitFor,
        AgentToolCatalog.screenshot, AgentToolCatalog.tabList
    ]

    func botAccess(_ botID: String) -> BotAccess {
        bots?.access(botID: botID) ?? .nothing
    }

    func botConnectorContext(_ sessionID: UUID?, access: BotAccess) -> ConnectorToolContext {
        let harness = sessionID.flatMap { connectorScopes[$0]?.harness } ?? HarnessKind(rawValue: "")
        var scope = ConnectorTaskScope(harness: harness)
        scope.bot = BotConnectorAccess(access: access)
        return ConnectorToolContext(taskID: sessionID, scope: scope)
    }

    func botDraftAccounts(botID: String, kind: BotDraftKind, sessionID: UUID? = nil) -> [String] {
        let access = botAccess(botID)
        let context = botConnectorContext(sessionID, access: access)
        return switch kind {
        case .mail where access.allows(.mail): connectors?.botDraftAccounts(for: context, kind: .mail) ?? []
        case .invite where access.allows(.calendar): connectors?.botDraftAccounts(for: context, kind: .calendar) ?? []
        default: []
        }
    }

    func botDraftChannelCheck(botID: String) -> @Sendable (BotDraftContent) async -> Bool {
        { [weak self] content in
            await self?.botDraftAccounts(botID: botID, kind: content.kind)
                .contains { $0.caseInsensitiveCompare(content.channel) == .orderedSame } ?? false
        }
    }

    func botDraftSender(botID: String, staging: URL) -> BotDraftSender {
        BotDraftSender(mail: { [weak self] account in await self?.botMailChannel(botID: botID, account: account) },
                       calendar: { [weak self] account in await self?.botInviter(botID: botID, account: account) },
                       staging: staging)
    }

    func botMailChannel(botID: String, account: String) -> BotMailChannel? {
        connectors?.botMailChannel(for: botConnectorContext(nil, access: botAccess(botID)), account: account)
    }

    func botInviter(botID: String, account: String) -> (any BotInviteSending)? {
        connectors?.botInviter(for: botConnectorContext(nil, access: botAccess(botID)), account: account)
    }

    func botTools(for sessionID: UUID, botID: String) async -> [ToolJSON] {
        let access = botAccess(botID)
        let context = botConnectorContext(sessionID, access: access)
        let channels = botChannels(access, context: context)
        var tools = BotToolCatalog.tools(drafting: channels.kinds, accounts: channels.accounts)
        if access.readsMailOrCalendar {
            tools += (await connectors?.connectorTools(for: context) ?? []).filter { tool in
                tool["annotations"]?["readOnlyHint"] == .bool(true)
                    && !Self.ownReservedNames.contains(tool["name"]?.stringValue ?? "")
            }
        }
        tools += botWebDefinitions(access).map(\.json)
        tools += botMessageDefinitions().map(\.json)
        return tools
    }

    func botAllowedToolNames(botID: String, sessionID: UUID) async -> [String] {
        let access = botAccess(botID)
        if access.readsMailOrCalendar {
            await connectors?.waitForBotTools(for: botConnectorContext(sessionID, access: access))
        }
        return await botTools(for: sessionID, botID: botID).compactMap { $0["name"]?.stringValue }
    }

    func runBotSessionTool(_ call: AgentToolCall, botID: String, sessionID: UUID) async -> AgentToolResult {
        if BotToolCatalog.definition(named: call.tool) != nil {
            return await runBotTool(call, botID: botID, sessionID: sessionID)
        }
        if Self.botMessageToolNames.contains(call.tool) { return await runBotMessageTool(call, botID: botID) }
        let listed = await botTools(for: sessionID, botID: botID)
        guard let tool = listed.first(where: { $0["name"]?.stringValue == call.tool }) else {
            return Self.notABotTool(call.tool, listed: listed)
        }
        if let schema = tool["inputSchema"],
           let failure = AgentToolArgumentCheck.failure(tool: call.tool, arguments: call.arguments, schema: schema) {
            return failure
        }
        bots?.noteExternalContent(botID: botID)
        if AgentToolCatalog.definition(named: call.tool) != nil {
            return await self.tools.run(tool: call.tool, arguments: JSONValue(call.arguments), sessionID: sessionID)
        }
        let context = botConnectorContext(sessionID, access: botAccess(botID))
        return await connectors?.callConnectorTool(named: call.tool, arguments: call.arguments, for: context)
            ?? Self.notABotTool(call.tool, listed: listed)
    }

    private func runBotTool(_ call: AgentToolCall, botID: String, sessionID: UUID) async -> AgentToolResult {
        guard let definition = BotToolCatalog.definition(named: call.tool), let bots else {
            return Self.notABotTool(call.tool, listed: [])
        }
        if let failure = AgentToolArgumentCheck.failure(tool: call.tool, arguments: call.arguments,
                                                        schema: definition.inputSchema) {
            return failure
        }
        if Self.strings(in: call.arguments).contains(where: carriesVaultValue) {
            return .failure(BotToolText.secretRefusal, .refused, retry: .withChanges)
        }
        var arguments = call.arguments
        if call.tool == BotToolCatalog.draft {
            switch checkedDraftAccount(arguments, botID: botID, sessionID: sessionID) {
            case let .success(checked): arguments = checked
            case let .failure(refusal): return refusal.result
            }
        }
        return await bots.callBotTool(named: call.tool, arguments: arguments, botID: botID)
    }

    private func checkedDraftAccount(_ arguments: ToolJSON, botID: String,
                                     sessionID: UUID) -> Result<ToolJSON, BotToolRefusal> {
        typealias Key = BotToolCatalog.Key
        let action = BotToolCatalog.DraftAction(rawValue: arguments[Key.action]?.stringValue ?? "")
        guard action == .propose || action == .revise else { return .success(arguments) }
        let kind = BotToolCatalog.DraftKind(rawValue: arguments[Key.kind]?.stringValue ?? "")
        let accounts = kind.flatMap { BotDraftKind(rawValue: $0.rawValue) }
            .map { botDraftAccounts(botID: botID, kind: $0, sessionID: sessionID) } ?? []
        guard kind != nil else {
            return .failure(BotToolRefusal(result: .failure("kind is missing; use mail or invite.", .invalidArguments,
                                                            retry: .withChanges)))
        }
        let named = (arguments[Key.account]?.stringValue ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let account = accounts.first(where: { $0.caseInsensitiveCompare(named) == .orderedSame }) else {
            let choices = accounts.isEmpty ? "This bot has no account for that." : "account takes one of: "
                + accounts.joined(separator: ", ") + "."
            return .failure(BotToolRefusal(result: .failure("Nothing was drafted: \(BotConnectorAccess.unavailable) "
                + choices, .refused, retry: accounts.isEmpty ? .no : .withChanges)))
        }
        guard case var .object(fields) = arguments else { return .success(arguments) }
        fields[Key.account] = .string(account)
        return .success(.object(fields))
    }

    private func botChannels(_ access: BotAccess,
                             context: ConnectorToolContext) -> (kinds: [BotToolCatalog.DraftKind], accounts: [String]) {
        var kinds: [BotToolCatalog.DraftKind] = []
        var accounts: [String] = []
        for (kind, draft) in [(BotAccessKind.mail, BotToolCatalog.DraftKind.mail), (.calendar, .invite)]
        where access.allows(kind) {
            let found = connectors?.botDraftAccounts(for: context, kind: kind) ?? []
            guard !found.isEmpty else { continue }
            kinds.append(draft)
            accounts += found.filter { name in !accounts.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        }
        return (kinds, accounts)
    }

    private func botWebDefinitions(_ access: BotAccess) -> [AgentToolDefinition] {
        guard access.opensWebTools, environment.isEnabled() else { return [] }
        return Self.botWebTools.compactMap(AgentToolCatalog.definition(named:))
    }

    private static func notABotTool(_ name: String, listed: [ToolJSON]) -> AgentToolResult {
        let names = listed.compactMap { $0["name"]?.stringValue }
        return .failure("This bot has no tool named \(name). Its tools are \(AgentToolNames.listed(names)).",
                        .unknownTool, retry: .withChanges,
                        details: ["tool": .string(name), "similar": .array(names.map(ToolJSON.string))])
    }

    private nonisolated static func strings(in value: ToolJSON) -> [String] {
        switch value {
        case let .string(text): [text]
        case let .array(items): items.flatMap(strings)
        case let .object(map): map.values.flatMap(strings)
        case .integer, .number, .bool, .null: []
        }
    }
}

struct BotToolRefusal: Error {
    var result: AgentToolResult
}
