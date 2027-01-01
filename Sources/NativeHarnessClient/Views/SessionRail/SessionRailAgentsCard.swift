import SwiftUI

@MainActor
struct SessionRailAgentActions {
    var open: (SessionRailAgents.Agent) -> Void = { _ in }
    var canOpen: (SessionRailAgents.Agent) -> Bool = { _ in true }
    var stop: ((SessionRailAgents.Agent) -> Void)? = nil
    var isStopping: (SessionRailAgents.Agent) -> Bool = { _ in false }
    var requests: ConversationActions = ConversationActions()
    var childRequests: (UUID) -> ConversationActions = { _ in ConversationActions() }
}

struct SessionRailAgentsCard: View {
    let agents: SessionRailAgents
    let actions: SessionRailAgentActions?

    var body: some View {
        SessionRailLimitedList(items: agents.agents, limit: 5) { agent in
            SessionRailAgentRow(agent: agent, actions: actions)
        }
    }
}

struct SessionRailAgentRow: View {
    let agent: SessionRailAgents.Agent
    let actions: SessionRailAgentActions?
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var isStopping: Bool { actions?.isStopping(agent) == true }
    private var opens: Bool {
        guard let actions, actions.canOpen(agent) else { return false }
        if case .childTask = agent.kind { return true }
        return agent.opensPanel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s8) {
            HStack(spacing: ParitySpace.s8) {
                title
                Spacer(minLength: ParitySpace.s8)
                status
                if agent.canStop, agent.status.isUnderWay, let stop = actions?.stop {
                    BackgroundTasksGhostButton(action: { stop(agent) }) {
                        Image(systemName: "stop.circle")
                            .font(.parity(.caption, scale: interfaceScale))
                            .foregroundStyle(.secondaryText)
                            .frame(width: 22, height: 22)
                    }
                    .disabled(isStopping)
                    .help(L10n.string("Stop agent"))
                    .accessibilityLabel(L10n.string("Stop agent"))
                }
            }
            .frame(minHeight: 24)
            let answers = requestActions
            ForEach(agent.requests) { request in
                ConversationRequestCard(request: request, actions: answers)
                    .font(.parity(.caption, scale: interfaceScale))
            }
            if !agent.questions.isEmpty {
                CodexQuestionOptions(questions: agent.questions,
                                     onAnswer: answers.answerQuestionWhileWorking ?? answers.answerQuestion)
                    .font(.parity(.caption, scale: interfaceScale))
            }
        }
        .padding(.leading, CGFloat(agent.depth) * ParitySpace.s16)
        .accessibilityElement(children: .contain)
    }

    private var requestActions: ConversationActions {
        guard let actions, !agent.requests.isEmpty || !agent.questions.isEmpty else { return ConversationActions() }
        if case let .childTask(id) = agent.kind { return actions.childRequests(id) }
        return actions.requests
    }

    @ViewBuilder
    private var title: some View {
        let label = HStack(spacing: ParitySpace.s8) {
            Image(systemName: symbol)
                .font(.system(size: 11 * interfaceScale))
                .foregroundStyle(.secondaryText)
                .frame(width: 16 * interfaceScale)
                .accessibilityHidden(true)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: ParitySpace.s8) {
                    name.fixedSize()
                    harnessModel
                }
                name
            }
        }
        .help(agent.title)
        if opens, let actions {
            Button { actions.open(agent) } label: { label.contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .parityPointer()
                .accessibilityHint(L10n.string(isChildTask ? "Open task" : "Open conversation"))
        } else {
            label
        }
    }

    private var name: some View {
        Text(agent.title)
            .lineLimit(1)
            .truncationMode(.tail)
            .foregroundStyle(agent.status.isUnderWay || agent.status == .idle ? AnyShapeStyle(.primary)
                                                                            : AnyShapeStyle.secondaryText)
    }

    @ViewBuilder
    private var harnessModel: some View {
        if let label = agent.harnessLabel {
            Text(label)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(.tertiaryText)
                .lineLimit(1)
                .fixedSize()
        } else {
            HarnessModelLabel(model: agent.model)
        }
    }

    private var isChildTask: Bool {
        if case .childTask = agent.kind { return true }
        return false
    }

    private var symbol: String {
        if agent.depth > 0 { return "arrow.turn.down.right" }
        switch agent.kind {
        case .childTask: return "bubble.left.and.text.bubble.right"
        default: return "person.crop.circle"
        }
    }

    @ViewBuilder
    private var status: some View {
        Group {
            switch agent.status {
            case .pending:
                Text(L10n.string("Pending"))
            case .running:
                if isStopping {
                    Text(L10n.string("Stopping…"))
                } else if let startedAt = agent.startedAt {
                    TimelineView(.periodic(from: startedAt, by: 1)) { context in
                        Text(BackgroundTasksProjection.elapsedText(since: startedAt, now: context.date))
                            .monospacedDigit()
                    }
                } else {
                    Text(L10n.string("Working"))
                }
            case .waiting:
                Text(L10n.string(agent.waitingFor == .input ? "Needs input" : "Needs approval")).foregroundStyle(.warningTint)
            case .completed:
                Text(L10n.string("Completed")).foregroundStyle(.tertiaryText)
            case .failed:
                Text(L10n.string("Failed")).foregroundStyle(.badTint.opacity(0.8))
            case .stopped:
                Text(L10n.string("Stopped")).foregroundStyle(.tertiaryText)
            case .idle:
                EmptyView()
            }
        }
        .font(.parity(.caption, scale: interfaceScale))
        .foregroundStyle(.secondaryText)
        .lineLimit(1)
        .fixedSize()
    }
}
