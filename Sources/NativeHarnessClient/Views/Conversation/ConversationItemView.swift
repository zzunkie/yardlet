import SwiftUI

struct ConversationItemContext {
    let harness: HarnessKind
    let workspaceURL: URL
    let actions: ConversationActions
    var limitCardEntryID: UUID? = nil
    var docksRequests = false
    var dockedPlanTurnID: String? = nil
}

struct ConversationItemView: View {
    let item: ConversationItem
    let isTurnFinished: Bool
    let context: ConversationItemContext

    var body: some View {
        switch item.kind {
        case let .userMessage(text, images):
            ConversationSentMessage(itemID: item.id, text: text, images: images, attachments: item.promptAttachments,
                                    sentFromTask: item.taskMessage, backgroundTaskNotice: item.backgroundTaskNotice,
                                    isSystemNotice: item.isSystemNotice, phase: item.phase, isHistoryMatch: item.isHistoryMatch, recordedAt: item.recordedAt)
        case let .scheduledTaskMessage(message):
            ConversationSentMessage(itemID: item.id, text: message.instructions, images: [],
                                    isSentByScheduledTask: true, claudeSchedule: message.claudeSchedule,
                                    phase: item.phase, isHistoryMatch: item.isHistoryMatch, recordedAt: item.recordedAt)
        case let .shellCommand(message, entryID):
            ClaudeBashCommandRow(entryID: entryID, message: message, runInTerminal: context.actions.runInTerminal)
        case let .answer(text, isStreaming):
            agentMessage(text: text, isCommentary: false, isStreaming: isStreaming)
        case let .commentary(text, isStreaming):
            agentMessage(text: text, isCommentary: true, isStreaming: isStreaming)
        case .reasoning, .command, .fileChange, .tool:
            ConversationWorkLine(item: item, harness: context.harness, workspaceURL: context.workspaceURL,
                                 runInTerminal: context.actions.runInTerminal,
                                 subtaskControls: context.actions.subtaskControls,
                                 loadDetail: context.actions.loadLineDetail)
                .equatable()
                .environment(\.connectorViews, context.actions.connectorViews)
        case let .subagent(subagent):
            ConversationSubagentCard(subagent: subagent, phase: item.phase, actions: context.actions,
                                     copyDetails: item.copyDetails, isHistoryMatch: item.isHistoryMatch)
        case .taskSuggestion:
            TaskSuggestionCard(items: [item])
        case let .scheduleCreated(creation):
            ScheduledTaskCreatedRow(creation: creation)
        case let .settingChanged(change):
            SettingChangedRow(change: change)
        case .proposedPlan, .notice, .compaction, .request, .outcome:
            sourceCard
        }
    }

    private func agentMessage(text: String, isCommentary: Bool, isStreaming: Bool) -> some View {
        ConversationAgentMessage(
            itemID: item.id, harness: context.harness, text: text, isCommentary: isCommentary,
            isStreaming: isStreaming, providerPhase: providerPhase, isSummary: item.isSummary, phase: item.phase,
            copyDetails: item.copyDetails, isHistoryMatch: item.isHistoryMatch, recordedAt: item.recordedAt
        )
    }

    private var providerPhase: String? {
        guard case let .codex(codexItem, _) = item.source, case let .agentMessage(message) = codexItem.content,
              case let .unknown(phase) = message.phase else { return nil }
        return phase
    }

    @ViewBuilder
    private var sourceCard: some View {
        if case let .codex(codexItem, _) = item.source {
            CodexItemCard(item: codexItem, isTurnFinished: isTurnFinished, historyMatch: item.isHistoryMatch)
        }
    }
}
