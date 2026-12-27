import Foundation

enum DesktopHostID: Hashable, Codable, Sendable {
    case local
    case remote(String)

    var disclosureKey: String {
        switch self {
        case .local: "host:local"
        case let .remote(id): "host:remote:\(id)"
        }
    }
}

struct DesktopTaskKey: Hashable, Codable, Sendable {
    var host: DesktopHostID
    var sessionID: UUID
}

enum DesktopHostOS: String, Codable, Sendable {
    case mac
    case windows
    case linux
    case unknown
}

enum DesktopHostConnectionState: Equatable, Sendable {
    case connected
    case reconnecting
    case offline

    init(_ connection: RemoteHostModel.Connection) {
        switch connection {
        case .connected: self = .connected
        case .connecting: self = .reconnecting
        case .unreachable, .removed, .stopped: self = .offline
        }
    }
}

enum MultiHostSidebarProjection {
    struct LocalHost {
        var name: String
        var os: DesktopHostOS
        var layout: SidebarProjection.Layout
        var sessions: [SessionRecord]
        var details: [UUID: TaskAttentionDetail] = [:]
    }

    struct RemoteHost {
        var id: String
        var name: String
        var os: DesktopHostOS = .unknown
        var connection: DesktopHostConnectionState
        var autoConnect = true
        var capabilities: DesktopHostCapabilities
        var sidebar: RemoteSidebarMirror
        var cachedAt: Date?
        var disclosure = SidebarDisclosure()
        var selection: WindowItem?
    }

    struct Section: Identifiable, Equatable, Sendable {
        var host: DesktopHostID
        var name: String
        var os: DesktopHostOS
        var connection: DesktopHostConnectionState
        var autoConnect: Bool
        var isCollapsed: Bool
        var unreadCount: Int
        var attentionCount: Int
        var canStartTasks: Bool
        var hasHostSettings: Bool
        var cachedAt: Date?
        var layout: SidebarProjection.Layout
        var sessions: [SessionRecord]

        var id: DesktopHostID { host }
        var disclosureKey: String { host.disclosureKey }
        var isConnected: Bool { connection == .connected }
        var offersNewTask: Bool { canStartTasks && isConnected }
        var offersHostSettings: Bool { hasHostSettings && isConnected }
        var hostBadge: String? { host == .local ? nil : name }

        var connectionNote: String? {
            switch connection {
            case .connected: nil
            case .reconnecting: L10n.string("Reconnecting…")
            case .offline: autoConnect ? L10n.string("Offline") : L10n.string("Offline · Auto-connect off")
            }
        }

        func key(for session: SessionRecord) -> DesktopTaskKey {
            DesktopTaskKey(host: host, sessionID: session.id)
        }
    }

    struct TaskRow: Identifiable, Equatable, Sendable {
        var key: DesktopTaskKey
        var session: SessionRecord
        var hostBadge: String?
        var isOffline: Bool

        var id: DesktopTaskKey { key }
    }

    struct HostChoice: Identifiable, Equatable, Sendable {
        enum Unavailable: Equatable, Sendable {
            case offline
            case reconnecting
            case cannotStartTasks
        }

        var host: DesktopHostID
        var name: String
        var os: DesktopHostOS
        var unavailable: Unavailable?

        var id: DesktopHostID { host }
        var isAvailable: Bool { unavailable == nil }
    }

    struct Layout: Equatable, Sendable {
        var sections: [Section] = []

        var showsHostSections: Bool { sections.contains { $0.host != .local } }
        var showsConnectAnotherRow: Bool { showsHostSections }

        func section(_ host: DesktopHostID) -> Section? {
            sections.first { $0.host == host }
        }

        var pinnedRows: [TaskRow] {
            sections.flatMap { section in
                section.layout.pinned.flatMap(\.rowsWithChildren).flatMap(\.sessions).map { row($0, in: section) }
            }
        }

        var newTaskHosts: [HostChoice] {
            sections.map { section in
                let unavailable: HostChoice.Unavailable? = switch section.connection {
                case .offline: .offline
                case .reconnecting: .reconnecting
                case .connected: section.canStartTasks ? nil : .cannotStartTasks
                }
                return HostChoice(host: section.host, name: section.name, os: section.os, unavailable: unavailable)
            }
        }

        private func row(_ session: SessionRecord, in section: Section) -> TaskRow {
            TaskRow(key: section.key(for: session), session: session, hostBadge: section.hostBadge,
                    isOffline: section.connection == .offline)
        }
    }

    static func layout(local: LocalHost, remotes: [RemoteHost], collapsed: [String: Bool] = [:],
                       matching query: String? = nil) -> Layout {
        let capabilities = DesktopHostCapabilities.local
        let localSection = Section(
            host: .local, name: local.name, os: local.os, connection: .connected, autoConnect: true,
            isCollapsed: remotes.isEmpty ? false : collapsed[DesktopHostID.local.disclosureKey] ?? false,
            unreadCount: unreadCount(local.sessions, details: local.details),
            attentionCount: TaskAttentionProjection.waitingCount(in: local.sessions, details: local.details),
            canStartTasks: capabilities.canStartTasks, hasHostSettings: capabilities.offersHostSettings,
            layout: local.layout, sessions: local.sessions)
        return Layout(sections: [localSection] + remotes.map { section(for: $0, collapsed: collapsed, matching: query) })
    }

    private static func unreadCount(_ sessions: [SessionRecord], details: [UUID: TaskAttentionDetail]) -> Int {
        sessions.filter { TaskAttentionProjection.state(of: $0, detail: details[$0.id]) == .unread }.count
    }

    static func section(for remote: RemoteHost, collapsed: [String: Bool], matching query: String? = nil) -> Section {
        let host = DesktopHostID.remote(remote.id)
        let sidebar = remote.sidebar
        let sessions = sidebar.sessions
        let isLive = remote.connection == .connected
        let waiting = Set(sessions.filter {
            TaskAttentionProjection.waitingRequest(of: $0, detail: sidebar.details[$0.id]) != nil
        }.map(\.id))
        let names = Dictionary(sidebar.groups.map { ($0.workspaceURL, $0.displayName) },
                               uniquingKeysWith: { first, _ in first })
        let layout = SidebarProjection.layout(
            visibleGroups: query.map {
                TaskNavigationProjection.filteredGroups(in: sidebar.groups, query: $0, projectNames: names)
            } ?? sidebar.groups,
            allGroups: sidebar.groups,
            chats: query.map { TaskNavigationProjection.filteredSessions(sidebar.chats, query: $0) } ?? sidebar.chats,
            allChats: sidebar.chats, splits: [], isFiltering: query != nil, disclosure: remote.disclosure,
            selection: remote.selection, waiting: isLive ? waiting : [])
        return Section(
            host: host, name: remote.name, os: remote.os, connection: remote.connection, autoConnect: remote.autoConnect,
            isCollapsed: collapsed[host.disclosureKey] ?? (remote.connection == .offline),
            unreadCount: isLive ? unreadCount(sessions, details: sidebar.details) : 0,
            attentionCount: isLive ? TaskAttentionProjection.waitingCount(in: sessions, details: sidebar.details) : 0,
            canStartTasks: remote.capabilities.canStartTasks, hasHostSettings: remote.capabilities.offersHostSettings,
            cachedAt: isLive ? nil : remote.cachedAt, layout: layout, sessions: sessions)
    }
}
