import Foundation
import YardletAgentTools

struct ConversationTaskSuggestion: Identifiable, Equatable, Sendable {
    var id: String
    var title: String?
    var tldr: String?
    var prompt: String
    var startsInNewWorktree: Bool
    var cwd: String? = nil
    var parentTaskID: UUID? = nil
    var startsAsChat = false
}

enum ConversationTaskSuggestionProjection {
    static func suggestion(from activity: HarnessActivity) -> ConversationTaskSuggestion? {
        guard activity.outcome != .failed, activity.subtask == nil, activity.diff == nil,
              let result = activity.output, result.utf8.prefix(longestAnswer + 1).count <= longestAnswer,
              TaskSuggestionToolCatalog.taskID(inResult: result) != nil else { return nil }
        return suggestion(arguments: ConversationAgentRunProjection.arguments(in: activity.input), result: result)
    }

    private static let longestAnswer = 16_384

    static func suggestion(from tool: CodexMCPToolItem) -> ConversationTaskSuggestion? {
        guard tool.server == AgentToolEnvironment.serverName, tool.tool == TaskSuggestionToolCatalog.spawnTask,
              tool.error == nil || tool.error == .null else { return nil }
        let result = CodexMCPResultProjection(result: tool.result).blocks.compactMap { block -> String? in
            if case let .text(_, text) = block { return text }
            return nil
        }.joined(separator: "\n")
        return suggestion(arguments: tool.arguments, result: result)
    }

    static func suggestions(in entries: [TranscriptEntry], codexState: CodexTaskState?) -> [ConversationTaskSuggestion] {
        var seen = Set<String>()
        var result: [ConversationTaskSuggestion] = []
        func add(_ suggestion: ConversationTaskSuggestion?) {
            if let suggestion, seen.insert(suggestion.id).inserted { result.append(suggestion) }
        }
        for entry in entries {
            if case let .activity(activity, .completed) = entry.content { add(suggestion(from: activity)) }
        }
        for turn in codexState?.thread?.turns ?? [] {
            for item in turn.items {
                if case let .mcpToolCall(tool) = item.content, tool.status == "completed", tool.errorMessage == nil {
                    add(suggestion(from: tool))
                }
            }
        }
        return result
    }

    static func suggestion(arguments: JSONValue?, result: String?) -> ConversationTaskSuggestion? {
        guard let id = TaskSuggestionToolCatalog.taskID(inResult: result), let arguments,
              case let .success(suggestion) = TaskSuggestionToolCall.suggestion(from: arguments) else { return nil }
        return ConversationTaskSuggestion(
            id: id, title: suggestion.title, tldr: suggestion.tldr, prompt: suggestion.prompt,
            startsInNewWorktree: suggestion.startsInNewWorktree, cwd: suggestion.cwd,
            parentTaskID: suggestion.parentTaskReference.flatMap { UUID(uuidString: $0) },
            startsAsChat: suggestion.startsAsChat
        )
    }
}
