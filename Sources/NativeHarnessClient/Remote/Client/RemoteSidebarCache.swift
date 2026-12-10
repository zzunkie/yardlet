import Foundation
import YardletRemote

struct RemoteSidebarSnapshot: Equatable {
    static let maxTasks = 1000

    let savedAt: Date?
    let mirror: RemoteSidebarMirror

    init(hostID: String, projects: [RemoteProject], tasks: [RemoteTask], savedAt: Date?) {
        self.savedAt = savedAt
        let kept = tasks.sorted { $0.lastActivityAt > $1.lastActivityAt }.prefix(Self.maxTasks).map(Self.listed)
        mirror = RemoteSidebarMirror(hostID: hostID, projects: projects, tasks: kept)
    }

    private static func listed(_ task: RemoteTask) -> RemoteTask {
        var task = task
        task.pendingRequest = nil
        task.pendingSummary = nil
        task.pendingKind = nil
        task.codeField = nil
        task.answerLine = nil
        task.notices = nil
        task.running = false
        if task.attention == .waiting || task.attention == .active { task.attention = .idle }
        if task.indicator != .failed, task.indicator != .unread { task.indicator = nil }
        return task
    }
}

enum RemoteSidebarCache {
    static func load(in root: URL, hostIDs: [String]) async -> [String: RemoteSidebarSnapshot] {
        let lists = await withCheckedContinuation { continuation in
            RemoteHostCache.disk.async { continuation.resume(returning: read(in: root, hostIDs: hostIDs)) }
        }
        return lists.reduce(into: [:]) { snapshots, entry in
            snapshots[entry.key] = RemoteSidebarSnapshot(hostID: entry.key, projects: entry.value.projects,
                                                         tasks: entry.value.tasks, savedAt: entry.value.savedAt)
        }
    }

    private static func read(in root: URL, hostIDs: [String]) -> [String: RemoteHostCache.List] {
        var lists: [String: RemoteHostCache.List] = [:]
        for hostID in hostIDs {
            guard let folder = RemoteHostCache.folder(in: root, hostID: hostID),
                  let list = RemoteHostCache.readList(folder),
                  !list.tasks.isEmpty || !list.projects.isEmpty else { continue }
            lists[hostID] = list
        }
        return lists
    }
}
