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

enum WindowTabProjection {
    static func tabs(
        _ items: [WindowItem],
        sessions: [SessionRecord],
        splits: [SplitGroup],
        details: [UUID: TaskAttentionDetail] = [:],
        shellBusy: Set<UUID> = [],
        pinned: Set<WindowItem> = [],
        agentNames: [PersonalAgentIdentity: String] = [:],
        unreadAgents: Set<PersonalAgentIdentity> = []
    ) -> [WindowTab] {
        let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let agents = Agents(names: agentNames, unread: unreadAgents)
        return items.compactMap { item -> WindowTab? in
            var tab = self.tab(item, byID: byID, splits: splits, details: details, shellBusy: shellBusy, agents: agents)
            tab?.isPinned = pinned.contains(item)
            return tab
        }
    }

    private struct Agents {
        let names: [PersonalAgentIdentity: String]
        let unread: Set<PersonalAgentIdentity>

        func name(_ agent: PersonalAgentIdentity) -> String { names[agent] ?? L10n.string("Personal agent") }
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
            guard !members.isEmpty || split.agent != nil else { return nil }
            var isVertical = false
            if case let .branch(axis, _, _) = split.root { isVertical = axis == .vertical }
            let titles = split.panes.compactMap { pane in
                pane.sessionID.flatMap { byID[$0]?.title } ?? pane.agent.map(agents.name)
            }
            return WindowTab(
                id: item,
                title: split.customName ?? titles.joined(separator: " + "),
                kind: .split(isVertical: isVertical),
                status: members.isEmpty ? nil
                    : SidebarTaskIndicatorProjection.summary(of: members, details: details, shellBusy: shellBusy),
                hasUnreadUpdate: members.contains(where: \.hasUnreadUpdate) || split.agent.map(agents.unread.contains) == true)
        case let .personalAgent(agent):
            return WindowTab(id: item, title: agents.name(agent), kind: .personalAgent, status: nil,
                             hasUnreadUpdate: agents.unread.contains(agent))
        }
    }
}
