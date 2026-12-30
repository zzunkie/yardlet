import SwiftUI

struct SessionRailInfoRunning: View {
    let content: SessionRailContent
    let actions: SessionRailActions
    @State private var stopAll = BackgroundTasksStopAll()
    @Environment(\.yardletInterfaceScale) private var interfaceScale

    private enum Item: Identifiable {
        case agent(SessionRailAgents.Agent)
        case job(ClaudeSessionJob)
        case schedule(ScheduledTask)
        case task(BackgroundTasksProjection.Row)
        case terminal(CodexBackgroundTerminal)

        var id: String {
            switch self {
            case let .agent(agent): "agent:\(agent.id)"
            case let .job(job): "job:\(job.id)"
            case let .schedule(schedule): "schedule:\(schedule.id)"
            case let .task(row): "task:\(row.id)"
            case let .terminal(terminal): "terminal:\(terminal.id)"
            }
        }
    }

    private var projection: BackgroundTasksProjection {
        content.backgroundTasks ?? BackgroundTasksProjection(entries: [])
    }

    private var items: [Item] {
        let now = Date()
        let calendar = Calendar.autoupdatingCurrent
        let timed = content.sessionJobs.map { ($0.nextRun(after: now)?.date, Item.job($0)) }
            + content.schedules.map { (ScheduleRunPolicy.nextRun(of: $0, now: now, calendar: calendar), Item.schedule($0)) }
        let soonest = timed.enumerated().sorted { a, b in
            let x = a.element.0 ?? .distantFuture, y = b.element.0 ?? .distantFuture
            return x != y ? x < y : a.offset < b.offset
        }
        return (content.agents?.agents ?? []).map(Item.agent) + soonest.map(\.element.1)
            + projection.rows.map(Item.task) + content.backgroundTerminals.map(Item.terminal)
    }

    private var stoppableCount: Int {
        let tasks = actions.backgroundTasks.flatMap { actions in
            actions.stop == nil ? nil : projection.stopAllTargets(isStopping: actions.isStopping).count
        } ?? 0
        let terminals = actions.terminals.map { terminals in
            content.backgroundTerminals.filter { !terminals.isStopping($0.id) }.count
        } ?? 0
        return tasks + terminals
    }

    var body: some View {
        SessionRailInfoLabel(text: SessionRailInfoGroup.running.title)
        SessionRailLimitedList(items: items, limit: 6, moreInset: ParitySpace.s12) { item in
            switch item {
            case let .agent(agent): SessionRailInfoAgentRow(agent: agent, actions: actions.agents)
            case let .job(job): SessionJobRailRow(job: job).padding(.horizontal, ParitySpace.s12)
            case let .schedule(schedule):
                ScheduleRailRow(schedule: schedule, open: actions.openSchedule).padding(.horizontal, ParitySpace.s12)
            case let .task(row): taskRow(row)
            case let .terminal(terminal): terminalRow(terminal)
            }
        }
        .font(.parity(.caption, scale: interfaceScale))
        if stoppableCount > 1 {
            Button(L10n.string("Stop all")) { stopAll.request() }
                .buttonStyle(.plain)
                .font(.parity(.caption, scale: interfaceScale))
                .foregroundStyle(ParityTheme.text2)
                .parityPointer()
                .padding(.horizontal, ParitySpace.s12)
                .padding(.top, ParitySpace.s4)
                .help(L10n.string("Stop all running tasks?"))
                .confirmationDialog(
                    L10n.string("Stop all running tasks?"),
                    isPresented: Binding(get: { stopAll.isConfirming }, set: { if !$0 { stopAll.cancel() } })
                ) {
                    Button(L10n.string("Stop all"), role: .destructive) {
                        if let tasks = actions.backgroundTasks { stopAll.confirm(projection, actions: tasks) } else { stopAll.cancel() }
                        if !content.backgroundTerminals.isEmpty { actions.terminals?.stopAll() }
                    }
                    Button(L10n.string("Keep running"), role: .cancel) { stopAll.cancel() }
                }
        }
    }

    private func taskRow(_ row: BackgroundTasksProjection.Row) -> some View {
        let tasks = actions.backgroundTasks
        let isStopping = tasks?.isStopping(row.id) == true
        let open: (() -> Void)? = if row.opensConversation, let tasks {
            { tasks.open(row.activity) }
        } else if !row.opensConversation, let output = actions.openTaskOutput {
            { output(row.activity) }
        } else {
            nil
        }
        return VStack(alignment: .leading, spacing: 0) {
            SessionRailInfoActivityRow(
                systemName: row.depth > 0 ? "arrow.turn.down.right" : row.opensConversation ? "person.crop.circle" : "terminal",
                title: row.title, open: open,
                stop: row.canStop && !isStopping ? tasks?.stop.map { stop in { stop(row.activity) } } : nil,
                stopHelp: L10n.string("Stop this task")) {
                    if isStopping {
                        SessionRailInfoValue(text: L10n.string("Stopping…"))
                    } else {
                        SessionRailInfoElapsed(since: row.startedAt)
                    }
                }
            if let error = tasks?.error(row.id) {
                Text(error)
                    .foregroundStyle(ParityTheme.statusBad)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .padding(.leading, SessionRailInfoLayout.titleLeading(interfaceScale))
                    .padding(.trailing, ParitySpace.s12)
            }
        }
        .padding(.leading, CGFloat(row.depth) * ParitySpace.s16)
    }

    private func terminalRow(_ terminal: CodexBackgroundTerminal) -> some View {
        let terminals = actions.terminals
        let isStopping = terminals?.isStopping(terminal.id) == true
        return SessionRailInfoActivityRow(
            systemName: "terminal",
            title: terminal.command.isEmpty ? L10n.string("Background terminal") : terminal.command,
            open: terminals?.canOpen == true ? { terminals?.open(terminal) } : nil,
            stop: isStopping ? nil : terminals.map { terminals in { terminals.stop(terminal) } },
            stopHelp: L10n.string("Stop process")) {
                if isStopping { SessionRailInfoValue(text: L10n.string("Stopping…")) }
            }
    }
}

struct SessionRailInfoElapsed: View {
    let since: Date

    var body: some View {
        TimelineView(.periodic(from: since, by: 1)) { context in
            SessionRailInfoValue(text: BackgroundTasksProjection.elapsedText(since: since, now: context.date))
        }
    }
}

struct SessionRailInfoActivityRow<Icon: View, Trailing: View>: View {
    let title: String
    var isStrong = false
    var open: (() -> Void)?
    var stop: (() -> Void)?
    var stopHelp = L10n.string("Stop")
    @ViewBuilder var icon: () -> Icon
    @ViewBuilder var trailing: () -> Trailing

    @State private var isHovering = false
    @FocusState private var isStopFocused: Bool

    private var showsStop: Bool { stop != nil && (isHovering || isStopFocused) }

    var body: some View {
        Group {
            if let open {
                Button(action: open) { face(isHovering: isHovering).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .parityPointer()
            } else {
                face(isHovering: false)
            }
        }
        .overlay(alignment: .trailing) {
            if let stop {
                DesignIconButton(systemName: "stop.fill", help: stopHelp, size: 22, action: stop)
                    .focused($isStopFocused)
                    .opacity(showsStop ? 1 : 0)
                    .padding(.trailing, ParitySpace.s12 - 3)
            }
        }
        .onHover { isHovering = $0 }
        .help(title)
    }

    private func face(isHovering: Bool) -> some View {
        SessionRailInfoFace(isHovering: isHovering) {
            icon()
        } title: {
            Text(title).fontWeight(isStrong ? .semibold : .regular)
        } trailing: {
            trailing().fixedSize().opacity(showsStop ? 0 : 1)
        }
        .accessibilityElement(children: .combine)
    }
}

extension SessionRailInfoActivityRow where Icon == SessionRailInfoSymbol {
    init(systemName: String, title: String, isStrong: Bool = false, open: (() -> Void)? = nil, stop: (() -> Void)? = nil,
         stopHelp: String = L10n.string("Stop"), @ViewBuilder trailing: @escaping () -> Trailing) {
        self.init(title: title, isStrong: isStrong, open: open, stop: stop, stopHelp: stopHelp,
                  icon: { SessionRailInfoSymbol(systemName: systemName) }, trailing: trailing)
    }
}
