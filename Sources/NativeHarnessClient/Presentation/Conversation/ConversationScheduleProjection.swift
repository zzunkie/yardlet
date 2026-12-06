import Foundation
import YardletAgentTools

struct ConversationScheduleCreation: Equatable, Sendable {
    var scheduleID: UUID
    var name: String
}

enum ConversationScheduleProjection {
    static func creation(from activity: HarnessActivity) -> ConversationScheduleCreation? {
        guard activity.outcome != .failed, activity.subtask == nil, activity.diff == nil else { return nil }
        return creation(result: activity.output)
    }

    static func creation(from tool: CodexMCPToolItem) -> ConversationScheduleCreation? {
        guard tool.server == AgentToolEnvironment.serverName, tool.tool == ScheduleToolCatalog.create,
              tool.error == nil || tool.error == .null else { return nil }
        let result = CodexMCPResultProjection(result: tool.result).blocks.compactMap { block -> String? in
            if case let .text(_, text) = block { return text }
            return nil
        }.joined(separator: "\n")
        return creation(result: result)
    }

    static func creation(result: String?) -> ConversationScheduleCreation? {
        guard let created = ScheduleToolCatalog.created(inResult: result),
              let id = UUID(uuidString: created.scheduleID) else { return nil }
        return ConversationScheduleCreation(scheduleID: id, name: created.name)
    }
}
