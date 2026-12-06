import Foundation
import YardletAgentTools

struct ConversationSettingChange: Equatable, Sendable {
    var settingID: String
    var title: String
    var from: String
    var to: String
}

enum ConversationSettingProjection {
    static func change(from activity: HarnessActivity) -> ConversationSettingChange? {
        guard activity.outcome != .failed, activity.subtask == nil, activity.diff == nil else { return nil }
        return change(result: activity.output)
    }

    static func change(from tool: CodexMCPToolItem) -> ConversationSettingChange? {
        guard tool.server == AgentToolEnvironment.serverName, tool.tool == SettingsToolCatalog.update,
              tool.error == nil || tool.error == .null else { return nil }
        let result = CodexMCPResultProjection(result: tool.result).blocks.compactMap { block -> String? in
            if case let .text(_, text) = block { return text }
            return nil
        }.joined(separator: "\n")
        return change(result: result)
    }

    static func change(result: String?) -> ConversationSettingChange? {
        SettingsToolCatalog.changed(inResult: result).map {
            ConversationSettingChange(settingID: $0.id, title: $0.title, from: $0.from, to: $0.to)
        }
    }
}
