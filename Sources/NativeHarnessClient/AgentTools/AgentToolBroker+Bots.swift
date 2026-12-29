import Foundation
import YardletAgentTools

extension AgentToolBroker {
    func runBotTool(_ call: AgentToolCall, botID: String) async -> AgentToolResult {
        guard let definition = BotToolCatalog.definition(named: call.tool), let bots else {
            return .failure("A bot has only Yardlet's \(AgentToolNames.listed(BotToolCatalog.names)) tools; there is "
                + "no \(call.tool) here.", .unknownTool, retry: .withChanges,
                details: ["tool": .string(call.tool), "similar": .array(BotToolCatalog.names.map(ToolJSON.string))])
        }
        if let failure = AgentToolArgumentCheck.failure(tool: call.tool, arguments: call.arguments,
                                                        schema: definition.inputSchema) {
            return failure
        }
        if Self.strings(in: call.arguments).contains(where: carriesVaultValue) {
            return .failure(BotToolText.secretRefusal, .refused, retry: .withChanges)
        }
        return await bots.callBotTool(named: call.tool, arguments: call.arguments, botID: botID)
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
