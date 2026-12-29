import SwiftUI

struct SessionRailInfoWork: View {
    let content: SessionRailContent
    let actions: SessionRailActions

    var body: some View {
        if let progress = content.progress, !progress.plan.steps.isEmpty {
            SessionRailInfoProgress(progress: progress, isWorking: content.isWorking)
        }
        if let host = content.environment.hostName {
            SessionRailInfoRow(systemName: "laptopcomputer", title: host)
        }
        SessionRailInfoPlace(environment: content.environment, actions: actions)
        if let changes = content.changes { SessionRailInfoChanges(changes: changes, actions: actions) }
    }
}

private struct SessionRailInfoChanges: View {
    let changes: SessionRailContent.Changes
    let actions: SessionRailActions

    var body: some View {
        if let summary = changes.summary, !summary.isEmpty {
            SessionRailInfoRow(systemName: "plusminus",
                               title: summary.fileCount == 1 ? L10n.string("1 file")
                                   : L10n.format("%lld files", Int64(summary.fileCount)),
                               action: actions.openChanges, help: L10n.string("Review changes")) {
                SessionRailInfoChange(additions: summary.additions, deletions: summary.deletions)
            }
            .accessibilityLabel(L10n.string("Review changes"))
        }
        if let pullRequest = changes.pullRequest {
            SessionRailInfoPullRequestRow(pullRequest: changes.detail?.summary ?? pullRequest) {
                SessionRailPullRequestView(pullRequest: pullRequest, state: changes.pullRequestState,
                                           autoFix: changes.autoFix, asksAboutAutoFix: changes.asksAboutAutoFix,
                                           actions: actions)
            }
        }
        ForEach(changes.otherPullRequests, id: \.pullRequest.url) { other in
            SessionRailInfoPullRequestRow(pullRequest: other.settled ?? other.state?.detail?.summary ?? other.pullRequest) {
                if let settled = other.settled {
                    SessionRailSettledPullRequestRow(pullRequest: settled,
                                                     title: other.state?.detail?.title ?? other.pullRequest.title,
                                                     onOpen: actions.openURL)
                } else {
                    SessionRailPullRequestView(pullRequest: other.pullRequest, state: other.state, autoFix: other.autoFix,
                                               asksAboutAutoFix: false, actions: actions.acting(on: other.pullRequest))
                }
            }
        }
    }
}

private struct SessionRailInfoPullRequestRow<Detail: View>: View {
    let pullRequest: TaskPullRequest
    @ViewBuilder let detail: () -> Detail
    @State private var showsDetail = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var badge: TaskPullRequestBadge { TaskPullRequestBadge(pullRequest) }

    private var status: (text: String, tint: Color)? {
        let isOpen = pullRequest.state == .open || pullRequest.state == .draft
        if isOpen, let checks = pullRequest.checks {
            let tint = switch checks {
            case .passing: ParityTheme.statusSuccess
            case .failing: ParityTheme.statusBad
            case .pending: ParityTheme.text2
            }
            return (TaskPullRequestBadge.label(checks), tint)
        }
        return pullRequest.state.map { (TaskPullRequestBadge.label($0), ParityTheme.text2) }
    }

    var body: some View {
        SessionRailInfoRow(systemName: badge.glyph.systemName, title: badge.title, action: { showsDetail.toggle() },
                           help: badge.help) {
            if let status { SessionRailInfoValue(text: status.text, tint: status.tint) }
        }
        .accessibilityLabel(badge.accessibilityLabel)
        .accessibilityValue(badge.accessibilityValue)
        .popover(isPresented: $showsDetail, arrowEdge: .leading) {
            ScrollView(.vertical) {
                detail()
                    .font(.parity(.control, scale: interfaceScale))
                    .padding(ParitySpace.s16)
            }
            .frame(width: 340)
            .frame(maxHeight: 560)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SessionRailInfoProgress: View {
    let progress: SessionRailContent.Progress
    let isWorking: Bool
    @State private var showsSteps = false
    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var focusID: String? { progress.currentStepID ?? progress.plan.steps.last?.id }

    var body: some View {
        Button {
            withAnimation(ParityMotion.settle(reduceMotion: reduceMotion)) { showsSteps.toggle() }
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                if showsSteps {
                    if let explanation = progress.plan.explanation, !explanation.isEmpty {
                        Text(explanation)
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(ParityTheme.text2)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, ParitySpace.s12)
                            .padding(.vertical, 6)
                    }
                    ForEach(progress.plan.steps) { step in stepRow(step) }
                } else if let step = progress.plan.steps.first(where: { $0.id == focusID }) {
                    stepRow(step)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .parityPointer()
        .accessibilityLabel(L10n.string("Progress"))
        .accessibilityValue([progress.summary, progress.plan.steps.first { $0.id == focusID }?.text].compactMap { $0 }
            .joined(separator: ", "))
        .accessibilityHint(L10n.string(showsSteps ? "Expanded" : "Collapsed"))
    }

    private func stepRow(_ step: ConversationPlan.Step) -> some View {
        let isFocus = step.id == focusID
        return SessionRailInfoFace {
            mark(step, isCurrent: step.id == progress.currentStepID)
        } title: {
            Text(step.text)
                .lineLimit(showsSteps ? nil : 1)
                .fixedSize(horizontal: false, vertical: showsSteps)
                .foregroundStyle(showsSteps && !isFocus ? ParityTheme.text2 : ParityTheme.text)
        } trailing: {
            if isFocus { SessionRailInfoValue(text: progress.summary) }
        }
        .padding(.vertical, showsSteps ? 2 : 0)
    }

    @ViewBuilder
    private func mark(_ step: ConversationPlan.Step, isCurrent: Bool) -> some View {
        if step.status == .completed {
            SessionRailInfoSymbol(systemName: "checkmark")
        } else if isCurrent, isWorking {
            DesignSpinner(size: 13 * interfaceScale)
        } else {
            Circle().strokeBorder(ParityTheme.strongSeparator, lineWidth: 1.5)
                .frame(width: 12 * interfaceScale, height: 12 * interfaceScale)
        }
    }
}
