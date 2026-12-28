import Foundation

@MainActor
final class SidebarHostHolds {
    @MainActor
    private struct Hold {
        let order = SidebarOrderHold()
        var isLive = false
        var isEmpty = true
    }

    private var holds: [String: Hold] = [:]

    func hold(_ hosts: [MultiHostSidebarProjection.RemoteHost], all: Bool, showing shown: RemoteTaskRef?) {
        var kept: [String: Hold] = [:]
        for host in hosts {
            var hold = holds[host.id] ?? Hold()
            let sessions = host.sidebar.sessions
            let isLive = host.connection == .connected && host.cachedAt == nil
            let shownIDs: Set<UUID> = shown.map { $0.hostID == host.id ? [$0.taskID] : [] } ?? []
            if all {
                if hold.isEmpty || hold.isLive != isLive { hold.order.hold(sessions, listing: sessions) }
                hold.order.holdAll(showing: shownIDs, listing: sessions)
            } else {
                hold.order.hold(sessions.filter { shownIDs.contains($0.id) }, listing: sessions)
            }
            hold.isLive = isLive
            hold.isEmpty = sessions.isEmpty
            kept[host.id] = hold
        }
        holds = kept
    }

    func listing(_ host: MultiHostSidebarProjection.RemoteHost) -> MultiHostSidebarProjection.RemoteHost {
        guard let hold = holds[host.id] else { return host }
        var listed = host
        listed.sidebar = hold.order.listing(host.sidebar)
        return listed
    }
}
