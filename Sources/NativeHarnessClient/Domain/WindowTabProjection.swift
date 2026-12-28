import Foundation

struct WindowTab: Identifiable, Equatable {
    enum Kind: Equatable {
        case newTask
        case task(HarnessKind)
        case split(isVertical: Bool)
        case personalAgent
    }

    let id: WindowItem
    let title: String
    let kind: Kind
    let status: SidebarTaskStatus?
    let hasUnreadUpdate: Bool
    var isPinned = false
}

struct RemoteTabTask: Equatable {
    let session: SessionRecord
    let detail: TaskAttentionDetail?

    init(_ session: SessionRecord, detail: TaskAttentionDetail? = nil) {
        self.session = session
        self.detail = detail
    }

    init?(_ taskID: UUID, in sidebar: RemoteSidebarMirror) {
        guard let session = sidebar.sessions.first(where: { $0.id == taskID }) else { return nil }
        self.init(session, detail: sidebar.details[taskID])
    }

    var status: SidebarTaskStatus? { SidebarTaskIndicatorProjection.status(of: session, detail: detail) }
}

enum WindowTabProjection {
    static func tabs(
        _ items: [WindowItem],
        sessions: [SessionRecord],
        splits: [SplitGroup],
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = [],
        pinned: Set<WindowItem> = [],
        agentNames: [PersonalAgentIdentity: String] = [:],
        unreadAgents: Set<PersonalAgentIdentity> = [],
        remoteTasks: [RemoteTaskRef: RemoteTabTask] = [:]
    ) -> [WindowTab] {
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let agents = Agents(names: agentNames, unread: unreadAgents, remoteTasks: remoteTasks)
        return items.compactMap { item -> WindowTab? in
            var tab = self.tab(item, byID: byID, splits: splits, details: details, shellBusy: shellBusy, agents: agents)
            tab?.isPinned = pinned.contains(item)
            return tab
        }
    }

    private struct Agents {
        let names: [PersonalAgentIdentity: String]
        let unread: Set<PersonalAgentIdentity>
        var remoteTasks: [RemoteTaskRef: RemoteTabTask] = [:]

        func name(_ agent: PersonalAgentIdentity) -> String { names[agent] ?? L10n.string("Personal agent") }

        func title(_ remote: RemoteTaskRef) -> String { remoteTasks[remote]?.session.title ?? L10n.string("Task") }
    }

    private static func tab(_ item: WindowItem, byID: [UUID: SessionRecord], splits: [SplitGroup],
                            details: [UUID: TaskAttentionDetail], shellBusy: Set<UUID>, agents: Agents) -> WindowTab? {
        switch item {
        case .home:
            return WindowTab(id: item, title: L10n.string("New task"), kind: .newTask,
                             status: nil, hasUnreadUpdate: false)
        case let .session(id):
            guard let session = byID[id] else { return nil }
            return WindowTab(
                id: item, title: session.title, kind: .task(session.harness),
                status: SidebarTaskIndicatorProjection.status(of: session, detail: details[id],
                                                              isShellBusy: shellBusy.contains(id)),
                hasUnreadUpdate: session.hasUnreadUpdate)
        case let .split(id):
            guard let split = splits.first(where: { $0.id == id }) else { return nil }
            let members = split.sessionIDs.compactMap { byID[$0] }
            guard !members.isEmpty || split.agent != nil || !split.remoteTasks.isEmpty else { return nil }
            let titles = split.panes.compactMap { pane in
                pane.sessionID.flatMap { byID[$0]?.title } ?? pane.agent.map(agents.name) ?? pane.remote.map(agents.title)
            }
            let remotes = split.remoteTasks.compactMap { agents.remoteTasks[$0] }
            let statuses = [SidebarTaskIndicatorProjection.summary(of: members, details: details, shellBusy: shellBusy)]
                + remotes.map(\.status)
            return WindowTab(
                id: item,
                title: split.customName ?? titles.joined(separator: " + "),
                kind: .split(isVertical: split.isVertical),
                status: statuses.compactMap(\.self).min { $0.urgency < $1.urgency },
                hasUnreadUpdate: (members + remotes.map(\.session)).contains(where: \.hasUnreadUpdate)
                    || split.agent.map(agents.unread.contains) == true)
        case let .personalAgent(agent):
            return WindowTab(id: item, title: agents.name(agent), kind: .personalAgent, status: nil,
                             hasUnreadUpdate: agents.unread.contains(agent))
        case let .remoteTask(remote):
            guard let task = agents.remoteTasks[remote] else {
                return WindowTab(id: item, title: agents.title(remote), kind: .task(.codex), status: nil, hasUnreadUpdate: false)
            }
            return WindowTab(id: item, title: task.session.title, kind: .task(task.session.harness), status: task.status,
                             hasUnreadUpdate: task.session.hasUnreadUpdate)
        }
    }
}
