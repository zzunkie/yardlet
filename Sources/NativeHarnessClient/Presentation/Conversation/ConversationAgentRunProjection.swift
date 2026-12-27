import Foundation
import YardletAgentTools

enum ConversationAgentRunProjection {
    static let agentIDLabel = "agent_id: "
    static let startedLabel = "Started agent "
    static let queuedLabel = "Queued agent "

    static func subagent(from activity: HarnessActivity, phase: ConversationItemPhase,
                         isApproved: Bool) -> ConversationSubagent? {
        guard isRunAgentCall(activity) else { return nil }
        return subagent(arguments: arguments(in: activity.input), result: activity.output, isApproved: isApproved)
    }

    static func isRunAgentCall(_ activity: HarnessActivity) -> Bool {
        activity.subtask == nil && activity.diff == nil && (isRunAgent(activity.kind) || isRunAgent(activity.title))
    }

    static func subagent(from tool: CodexMCPToolItem) -> ConversationSubagent? {
        guard tool.server == AgentToolEnvironment.serverName, tool.tool == SessionToolCatalog.runAgent else {
            return nil
        }
        let result = CodexMCPResultProjection(result: tool.result).blocks.compactMap { block -> String? in
            if case let .text(_, text) = block { return text }
            return nil
        }.joined(separator: "\n")
        return subagent(arguments: tool.arguments, result: result.isEmpty ? nil : result, isApproved: false)
    }

    static func subagent(arguments: JSONValue?, result: String?, isApproved: Bool) -> ConversationSubagent? {
        guard let prompt = arguments?["prompt"]?.stringValue, !prompt.isEmpty else { return nil }
        let harness = arguments?["harness"]?.stringValue.map(harness(named:))
        let model = arguments?["model"]?.stringValue
        return ConversationSubagent(
            title: ConversationSubagent.name(asked: prompt) ?? AgentRun.label(harness: harness, model: model),
            status: nil, detail: nil,
            routes: [.yardletAgent(agentID: agentID(inResult: result), prompt: prompt)],
            isApproved: isApproved, kind: SessionToolCatalog.runAgent, input: prompt,
            output: result.map(answer(inResult:)), isBackground: false, model: model,
            harnessLabel: AgentRun.harnessLabel(harness: harness, model: model))
    }

    static func harness(named name: String) -> HarnessKind {
        HarnessCatalog.harness(named: name) ?? HarnessKind(rawValue: name)
    }

    static func agentID(inResult result: String?) -> String? {
        guard let result else { return nil }
        let words = [startedLabel, queuedLabel].first(where: result.hasPrefix)
        guard let start = words.map({ result.index(result.startIndex, offsetBy: $0.count) })
            ?? result.range(of: agentIDLabel)?.upperBound else { return nil }
        let id = result[start...].prefix(36)
        return UUID(uuidString: String(id)) == nil ? nil : String(id)
    }

    static func answer(inResult result: String) -> String {
        guard result.hasPrefix(agentIDLabel), let newline = result.firstIndex(of: "\n") else { return result }
        return String(result[result.index(after: newline)...])
    }

    private static func isRunAgent(_ name: String) -> Bool {
        name == "mcp__\(AgentToolEnvironment.serverName)__\(SessionToolCatalog.runAgent)"
            || name == SessionToolCatalog.runAgent
            || name.hasSuffix(": \(SessionToolCatalog.runAgent)")
            || ConnectorToolLabels.yardletToolName(fromHarnessTool: name) == SessionToolCatalog.runAgent
    }

    static func arguments(in input: String?) -> JSONValue? {
        guard let input, let start = input.firstIndex(of: "{"), let end = input.lastIndex(of: "}"), start < end else {
            return nil
        }
        let value = try? JSONDecoder().decode(JSONValue.self, from: Data(input[start...end].utf8))
        guard case .object = value else { return nil }
        return value
    }
}
