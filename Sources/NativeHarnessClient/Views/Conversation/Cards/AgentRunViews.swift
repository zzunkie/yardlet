import SwiftUI

struct AgentRunActions {
    var run: @MainActor (_ agentID: String?, _ prompt: String) -> AgentRun?
    var stop: @MainActor (AgentRun) -> Void
    var open: (@MainActor (AgentRun) -> Void)? = nil
}

private struct AgentRunActionsKey: EnvironmentKey {
    static let defaultValue: AgentRunActions? = nil
}

extension EnvironmentValues {
    var agentRunActions: AgentRunActions? {
        get { self[AgentRunActionsKey.self] }
        set { self[AgentRunActionsKey.self] = newValue }
    }
}

struct AgentRunControls: View {
    let agentID: String?
    let prompt: String

    @Environment(\.agentRunActions) private var actions
    @State private var showsConversation = false

    var body: some View {
        if let actions, let run = actions.run(agentID, prompt) {
            HStack(spacing: 12) {
                if run.state == .waitingForApproval {
                    Label(L10n.string("Needs approval"), systemImage: "exclamationmark.circle")
                        .foregroundStyle(.warningTint)
                        .lineLimit(1)
                } else if run.state == .queued {
                    Text(L10n.string("Pending"))
                        .foregroundStyle(ConversationDesign.secondary)
                        .lineLimit(1)
                } else if let line = run.state.isFinished ? run.answerLine : run.progressLine {
                    Text(TranscriptInlineContent(line: line).attributed)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .foregroundStyle(ConversationDesign.secondary)
                }
                Button {
                    if let open = actions.open { open(run) } else { showsConversation = true }
                } label: {
                    HarnessSubtaskActionLabel(title: "Open conversation", systemName: "text.bubble")
                }
                if !run.state.isFinished {
                    Button { actions.stop(run) } label: {
                        HarnessSubtaskActionLabel(title: "Stop task", systemName: "stop.circle")
                    }
                }
            }
            .sheet(isPresented: $showsConversation) {
                AgentRunConversationSheet(run: run)
            }
        }
    }
}

struct AgentRunConversationSheet: View {
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    let run: AgentRun
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(run.label)
                        .font(.yardlet(.headline, scale: interfaceScale))
                    Text(run.workspaceURL.path(percentEncoded: false))
                        .font(.yardlet(.caption, scale: interfaceScale))
                        .foregroundStyle(ConversationDesign.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer()
                Button(L10n.string("Done")) { dismiss() }
                    .keyboardShortcut(MacShortcut.confirmDialog.binding)
            }
            .padding(12)
            Divider()
            if let state = run.codexState, state.thread?.turns.isEmpty == false {
                ConversationTimeline(source: .codex(state, workspaceURL: run.workspaceURL, historySelection: nil),
                                     placement: .panel)
            } else {
                ConversationTimeline(
                    source: .transcript(entries: run.entries, harness: run.harness,
                                        status: run.state.isFinished ? .ready : .running,
                                        latestTurnIsComplete: run.state == .completed),
                    placement: .panel)
            }
        }
        .frame(minWidth: 560, idealWidth: 720, minHeight: 420, idealHeight: 640)
        .background(ParityTheme.canvas)
        .modalKeyboardScope { dismiss() }
        .imageViewerHost()
    }
}
