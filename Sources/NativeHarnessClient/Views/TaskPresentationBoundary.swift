import SwiftUI

struct TaskPresentationBoundary: View {
    var conversationOnly = false
    var sideChat: AnyView? = nil
    var onOpenSideChat: (() -> Void)? = nil
    var sidePanelTasks: SidePanelTaskServices? = nil
    let session: SessionRecord
    let composerDraft: TaskComposerDraft
    let workspaceState: TaskWorkspaceState
    @Binding var panelState: TaskSurfaceNavigationProjection.PanelState
    var focusedSurface: FocusState<TaskSurface?>.Binding
    let transcript: TaskTranscriptReader
    var isReadingSavedConversation = false
    let errorMessage: String?
    let codexTaskState: TaskCodexStateReader
    let codexHistorySelection: CodexHistorySearchSelection?
    let codexQueue: [CodexQueuedSubmission]
    var isCodexQueuePaused = false
    let codexCapabilities: CodexCapabilityState
    let providerCapabilities: ProviderCapabilityState?
    let providerUsage: HarnessProtocolUsage?
    var restoredCodexTokenUsage: CodexThreadTokenUsage? = nil
    let isProviderAttached: Bool
    let onShowCodexCapabilities: () -> Void
    let conversationActions: ConversationActions
    let composerActions: ComposerActions

    var body: some View {
        TaskDetail(
            conversationOnly: conversationOnly,
            sideChat: sideChat,
            onOpenSideChat: onOpenSideChat,
            sidePanelTasks: sidePanelTasks,
            session: session,
            composerDraft: composerDraft,
            workspaceState: workspaceState,
            panelState: $panelState,
            focusedSurface: focusedSurface,
            transcript: transcript,
            isReadingSavedConversation: isReadingSavedConversation,
            errorMessage: errorMessage,
            codexTaskState: codexTaskState,
            codexHistorySelection: codexHistorySelection,
            codexQueue: codexQueue,
            isCodexQueuePaused: isCodexQueuePaused,
            codexCapabilities: codexCapabilities,
            providerCapabilities: providerCapabilities,
            providerUsage: providerUsage,
            restoredCodexTokenUsage: restoredCodexTokenUsage,
            isProviderAttached: isProviderAttached,
            onShowCodexCapabilities: onShowCodexCapabilities,
            conversationActions: conversationActions,
            composerActions: composerActions
        )
        .id(session.id)
    }
}
