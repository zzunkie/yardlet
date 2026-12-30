import SwiftUI

struct SessionRailInfoAgentRow: View {
    let agent: SessionRailAgents.Agent
    let actions: SessionRailAgentActions?
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private var isStopping: Bool { actions?.isStopping(agent) == true }

    private var isChildTask: Bool {
        if case .childTask = agent.kind { return true }
        return false
    }

    private var open: (() -> Void)? {
        guard let actions, actions.canOpen(agent), isChildTask || agent.opensPanel else { return nil }
        return { actions.open(agent) }
    }

    private var stop: (() -> Void)? {
        guard agent.canStop, agent.status.isUnderWay, !isStopping, let stop = actions?.stop else { return nil }
        return { stop(agent) }
    }

    private var symbol: String {
        if agent.depth > 0 { return "arrow.turn.down.right" }
        return isChildTask ? "bubble.left.and.text.bubble.right" : "person.crop.circle"
    }

    @ViewBuilder private var icon: some View {
        if agent.depth == 0, let descriptor = agent.harness.flatMap(HarnessCatalog.descriptor(for:)) {
            HarnessLogoView(descriptor: descriptor, size: 17 * interfaceScale)
        } else {
            SessionRailInfoSymbol(systemName: symbol)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ParitySpace.s4) {
            SessionRailInfoActivityRow(title: agent.title, isStrong: agent.status == .waiting, open: open, stop: stop,
                                       stopHelp: L10n.string("Stop agent"), icon: { icon }, trailing: { status })
            let answers = requestActions
            ForEach(agent.requests) { request in
                ConversationRequestCard(request: request, actions: answers).padding(.horizontal, ParitySpace.s12)
            }
            if !agent.questions.isEmpty {
                CodexQuestionOptions(questions: agent.questions,
                                     onAnswer: answers.answerQuestionWhileWorking ?? answers.answerQuestion)
                    .padding(.horizontal, ParitySpace.s12)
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
    private var status: some View {
        switch agent.status {
        case .pending:
            SessionRailInfoValue(text: L10n.string("Pending"))
        case .running:
            if isStopping {
                SessionRailInfoValue(text: L10n.string("Stopping…"))
            } else if let startedAt = agent.startedAt {
                SessionRailInfoElapsed(since: startedAt)
            } else {
                SessionRailInfoValue(text: L10n.string("Working"))
            }
        case .waiting:
            Text(L10n.string(agent.waitingFor == .input ? "Needs input" : "Needs approval"))
                .font(.parity(.caption, weight: .semibold, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text)
        case .completed:
            SessionRailInfoValue(text: L10n.string("Completed"))
        case .failed:
            SessionRailInfoValue(text: L10n.string("Failed"), tint: ParityTheme.statusBad)
        case .stopped:
            SessionRailInfoValue(text: L10n.string("Stopped"))
        case .idle:
            EmptyView()
        }
    }
}
