import SwiftUI

struct BackgroundTasksBar: View {
    let projection: BackgroundTasksProjection
    let actions: HarnessActivityActions?
    var tuck: CGFloat = 0
    var startsExpanded = false

    @Environment(\.yardletInterfaceScale) private var interfaceScale
    @State private var isExpanded: Bool?
    @State private var stopAll = BackgroundTasksStopAll()

    func attachedAboveComposer() -> some View {
        var tray = self
        tray.tuck = CodexStatusPanel.composerTuck
        return tray
            .padding(.horizontal, ParitySpace.s12)
            .conversationColumn()
            .padding(.top, 6)
            .padding(.bottom, -CodexStatusPanel.composerTuck)
    }

    private var expanded: Bool { isExpanded ?? startsExpanded }

    private var canStopAll: Bool {
        guard let actions, actions.stop != nil else { return false }
        return !projection.stopAllTargets(isStopping: actions.isStopping).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if expanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(projection.rows) { row in
                            BackgroundTaskRowView(row: row, actions: actions)
                        }
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 96 * interfaceScale)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 4)
                .accessibilityLabel(L10n.string("Background tasks"))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, tuck)
        .background(ParityTheme.subtleFill, in: tray)
        .background(ParityTheme.canvas, in: tray)
        .overlay { tray.stroke(ParityTheme.separator) }
        .clipShape(tray)
        .accessibilityElement(children: .contain)
        .confirmationDialog(
            L10n.string("Stop all running tasks?"),
            isPresented: Binding(get: { stopAll.isConfirming }, set: { if !$0 { stopAll.cancel() } })
        ) {
            Button(L10n.string("Stop all"), role: .destructive) {
                if let actions { stopAll.confirm(projection, actions: actions) }
            }
            Button(L10n.string("Keep running"), role: .cancel) { stopAll.cancel() }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Button { isExpanded = !expanded } label: {
                HStack(spacing: 6) {
                    Image(systemName: "person.2")
                        .font(.system(size: 11 * interfaceScale))
                    Text(projection.countText)
                        .font(.system(size: 13 * interfaceScale))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                }
                .foregroundStyle(.secondaryText)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .parityPointer()
            .accessibilityValue(expanded ? L10n.string("Expanded") : L10n.string("Collapsed"))

            if canStopAll {
                BackgroundTasksGhostButton(action: { stopAll.request() }) {
                    Text(L10n.string("Stop all"))
                        .font(.system(size: 13 * interfaceScale))
                        .foregroundStyle(.secondaryText)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                }
            }
            BackgroundTasksGhostButton(action: { isExpanded = !expanded }) {
                Image(systemName: expanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 10 * interfaceScale, weight: .semibold))
                    .foregroundStyle(.secondaryText)
                    .frame(width: 22, height: 22)
            }
            .accessibilityLabel(L10n.string("Background tasks"))
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .frame(minHeight: 30 * interfaceScale)
    }

    private var tray: UnevenRoundedRectangle {
        UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16)
    }
}

struct BackgroundTaskRowView: View {
    let row: BackgroundTasksProjection.Row
    let actions: HarnessActivityActions?
    var leadingInset: CGFloat = 28
    var openOutput: ((HarnessActivity) -> Void)? = nil
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var isStopping: Bool { actions?.isStopping(row.id) == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                title
                Spacer(minLength: 8)
                Group {
                    if isStopping {
                        Text(L10n.string("Stopping…"))
                    } else {
                        TimelineView(.periodic(from: row.startedAt, by: 1)) { context in
                            Text(BackgroundTasksProjection.elapsedText(since: row.startedAt, now: context.date))
                                .monospacedDigit()
                        }
                    }
                }
                .font(.system(size: 12 * interfaceScale))
                .foregroundStyle(.secondaryText)
                .lineLimit(1)
                .fixedSize()
                if row.canStop, let stop = actions?.stop {
                    BackgroundTasksGhostButton(action: { stop(row.activity) }) {
                        Image(systemName: "stop.circle")
                            .font(.system(size: 12 * interfaceScale))
                            .foregroundStyle(.secondaryText)
                            .frame(width: 22, height: 22)
                    }
                    .disabled(isStopping)
                    .help(L10n.string("Stop this task"))
                    .accessibilityLabel(L10n.string("Stop this task"))
                }
            }
            if let error = actions?.error(row.id) {
                Text(error)
                    .font(.system(size: 11 * interfaceScale))
                    .foregroundStyle(.badTint)
                    .lineLimit(2)
                    .textSelection(.enabled)
            }
        }
        .padding(.leading, leadingInset + CGFloat(row.depth) * 18)
        .padding(.trailing, 8)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var title: some View {
        let label = HStack(spacing: 6) {
            if row.depth > 0 {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9 * interfaceScale))
                    .foregroundStyle(.tertiaryText)
                    .accessibilityHidden(true)
            }
            Image(systemName: row.opensConversation ? "person.crop.circle" : "terminal")
                .font(.system(size: 11 * interfaceScale))
                .foregroundStyle(.secondaryText)
            Text(row.title)
                .font(.system(size: 12 * interfaceScale))
                .lineLimit(1)
                .truncationMode(.tail)
            if row.showsHarnessModel {
                HarnessModelLabel(model: row.activity.subtask?.model)
            }
        }
        if row.opensConversation, let actions {
            Button { actions.open(row.activity) } label: { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .parityPointer()
                .help(L10n.string("Open child task"))
        } else if !row.opensConversation, let openOutput {
            Button { openOutput(row.activity) } label: { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .parityPointer()
                .help(L10n.string("View output"))
        } else {
            label
        }
    }
}

struct BackgroundTasksGhostButton<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            label
                .contentShape(RoundedRectangle(cornerRadius: 6))
                .background(isHovered ? ParityTheme.hoverFill : .clear, in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .parityPointer()
    }
}
