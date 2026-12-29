import SwiftUI

struct SessionRailInfoGroupBody: View {
    let group: SessionRailInfoGroup
    let content: SessionRailContent
    let actions: SessionRailActions

    var body: some View {
        switch group {
        case .changes:
            if let changes = content.changes { SessionRailInfoChanges(changes: changes, actions: actions) }
        case .progress:
            if let progress = content.progress { SessionRailInfoProgress(progress: progress, isWorking: content.isWorking) }
        case .running:
            SessionRailInfoRunning(content: content, actions: actions)
        case .suggestions:
            SessionRailLimitedList(items: content.suggestions, limit: 5) { TaskSuggestionRailRow(suggestion: $0) }
                .sessionRailInfoInset()
        case .outputs:
            SessionRailInfoOutputs(content: content, actions: actions)
        case .place:
            SessionRailInfoPlace(environment: content.environment, actions: actions)
        case .settings:
            SessionRailInfoSettings(content: content, actions: actions)
        case .usage:
            SessionRailInfoUsageBody(content: content, actions: actions)
        }
    }
}

private struct SessionRailInfoInset: ViewModifier {
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    func body(content: Content) -> some View {
        content
            .font(.parity(.caption, scale: interfaceScale))
            .padding(.horizontal, ParitySpace.s12)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func sessionRailInfoInset() -> some View { modifier(SessionRailInfoInset()) }
}

private struct SessionRailInfoChanges: View {
    let changes: SessionRailContent.Changes
    let actions: SessionRailActions

    var body: some View {
        if let summary = changes.summary, !summary.isEmpty {
            SessionRailInfoRow(systemName: "plusminus",
                               title: summary.fileCount == 1 ? L10n.string("1 file")
                                   : L10n.format("%lld files", Int64(summary.fileCount)),
                               opens: true, action: actions.openChanges, help: L10n.string("Review changes")) {
                SessionRailInfoChange(additions: summary.additions, deletions: summary.deletions)
            }
            .accessibilityLabel(L10n.string("Review changes"))
        }
        if changes.pullRequest != nil || !changes.otherPullRequests.isEmpty {
            SessionRailChangesCard(changes: SessionRailContent.Changes(
                pullRequest: changes.pullRequest, otherPullRequests: changes.otherPullRequests,
                pullRequestState: changes.pullRequestState, autoFix: changes.autoFix,
                asksAboutAutoFix: changes.asksAboutAutoFix), actions: actions)
                .sessionRailInfoInset()
        }
    }
}

private struct SessionRailInfoProgress: View {
    let progress: SessionRailContent.Progress
    let isWorking: Bool
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    var body: some View {
        let current = progress.currentStepID
        let markLift = 4 * interfaceScale
        if let explanation = progress.plan.explanation, !explanation.isEmpty {
            Text(explanation)
                .foregroundStyle(ParityTheme.text2)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, ParitySpace.s12)
                .padding(.vertical, 6)
        }
        ForEach(progress.plan.steps) { step in
            let isCurrent = step.id == current
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                mark(step, isCurrent: isCurrent)
                    .frame(width: 17 * interfaceScale)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + markLift }
                Text(step.text)
                    .fontWeight(isCurrent ? .medium : .regular)
                    .foregroundStyle(isCurrent ? ParityTheme.text : ParityTheme.text2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, ParitySpace.s12)
            .padding(.vertical, 6)
            .frame(minHeight: 30 * interfaceScale)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(step.text)
            .accessibilityValue(isCurrent ? L10n.string("In progress")
                                : step.status == .completed ? L10n.string("Completed") : L10n.string("Pending"))
        }
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func mark(_ step: ConversationPlan.Step, isCurrent: Bool) -> some View {
        if step.status == .completed {
            Image(systemName: "checkmark").font(.system(size: 10.5 * interfaceScale, weight: .bold))
                .foregroundStyle(ParityTheme.text2)
        } else if isCurrent, isWorking {
            DesignSpinner(size: 11 * interfaceScale)
        } else {
            Circle().strokeBorder(ParityTheme.strongSeparator, lineWidth: 1.5)
                .frame(width: 10 * interfaceScale, height: 10 * interfaceScale)
        }
    }
}

private struct SessionRailInfoRunning: View {
    let content: SessionRailContent
    let actions: SessionRailActions

    private var hasBackground: Bool {
        content.backgroundTasks != nil || !content.backgroundTerminals.isEmpty || !content.sessionJobs.isEmpty
            || !content.schedules.isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            if let agents = content.agents {
                SessionRailAgentsCard(agents: agents, actions: actions.agents)
            }
            if hasBackground {
                SessionRailBackgroundTasksCard(
                    projection: content.backgroundTasks ?? BackgroundTasksProjection(entries: []),
                    terminals: content.backgroundTerminals, jobs: content.sessionJobs, schedules: content.schedules,
                    actions: actions.backgroundTasks, openOutput: actions.openTaskOutput,
                    terminalActions: actions.terminals, openSchedule: actions.openSchedule)
            }
        }
        .sessionRailInfoInset()
    }
}

private struct SessionRailInfoOutputs: View {
    let content: SessionRailContent
    let actions: SessionRailActions
    @Environment(\.openURL) private var openURL

    var body: some View {
        if let preview = content.preview {
            SessionRailPreviewCard(preview: preview, openBrowser: actions.openBrowser).sessionRailInfoInset()
        }
        SessionRailLimitedList(items: content.outputs, limit: 5, moreInset: ParitySpace.s12) { output in
            SessionRailInfoRow(systemName: SessionRailOutputsCard.symbol(output.url), title: output.name, opens: true,
                               action: { openURL(output.url) }, help: output.url.path(percentEncoded: false))
                .contextMenu {
                    Button(L10n.string("Open in its app")) { actions.openURL(output.url) }
                    Button(L10n.string("Show in Finder")) { actions.revealInFinder(output.url) }
                    Button(L10n.string("Copy path")) { FileMenuActions.copyPath(output.url) }
                }
        }
    }
}
