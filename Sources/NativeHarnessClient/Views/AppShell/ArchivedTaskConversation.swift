import SwiftUI

struct ArchivedTaskConversation: View {
    let reading: ArchivedTaskReading
    let isUnarchiving: Bool
    let onUnarchive: () -> Void
    let onReadEarlier: () -> Void

    private var session: SessionRecord { reading.session }

    var body: some View {
        VStack(spacing: 0) {
            switch reading.outcome {
            case .reading, .shown:
                TaskConversationView(
                    harness: session.harness,
                    workspaceURL: session.workspaceURL,
                    transcript: reading.transcript,
                    sessionStatus: .ready,
                    latestTurnIsComplete: session.completionState == .completed,
                    latestTurnWasCutOff: session.completionState == .interrupted,
                    codexTaskState: reading.codexState,
                    providerSessionID: session.providerSessionID,
                    actions: actions,
                    isReadingSavedConversation: reading.outcome == .reading,
                    placement: .archivedTask,
                    sessionChain: session.sessionChain
                )
                .environment(\.transcriptWorkspaceURL, session.workspaceURL)
                .environment(\.harnessSwitch, NewDesign.isOn ? .readOnly(session) : nil)
            case .unsupported, .unavailable:
                Text(unreadableMessage)
                    .font(.callout)
                    .foregroundStyle(.secondaryText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 380)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            ArchivedTaskNote(isUnarchiving: isUnarchiving, onUnarchive: onUnarchive)
        }
        .id(session.id)
    }

    private var actions: ConversationActions {
        ConversationActions(loadMoreCodexTurns: onReadEarlier,
                            readEarlierHistory: reading.hasEarlierHistory ? onReadEarlier : nil)
    }

    private var unreadableMessage: String {
        reading.outcome == .unsupported
            ? L10n.format("Yardlet can't show archived %@ conversations. Unarchive the task to open it.",
                          session.harness.displayName)
            : L10n.format("This conversation could not be read from %@'s history.", session.harness.displayName)
    }
}

struct ArchivedTaskNote: View {
    let isUnarchiving: Bool
    let onUnarchive: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "archivebox")
                .foregroundStyle(.secondaryText)
                .accessibilityHidden(true)
            Text(L10n.string("This task is archived. Unarchive it to keep working in it."))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if isUnarchiving {
                ProgressView()
                    .controlSize(.small)
            }
            Button(L10n.string("Unarchive"), action: onUnarchive)
                .disabled(isUnarchiving)
                .parityPointer()
        }
        .padding(.leading, 14)
        .padding(.trailing, 10)
        .padding(.vertical, 10)
        .background(ParityTheme.input, in: RoundedRectangle(cornerRadius: ParityTheme.composerCornerRadius))
        .overlay {
            RoundedRectangle(cornerRadius: ParityTheme.composerCornerRadius)
                .stroke(ParityTheme.separator)
        }
        .conversationColumn()
        .padding(.top, 6)
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
        .accessibilitySortPriority(ParityAccessibility.composer)
    }
}
