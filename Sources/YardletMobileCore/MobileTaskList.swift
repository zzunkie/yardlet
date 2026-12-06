import YardletRemote

public enum MobileTaskList {
    public static let maxDepth = 8

    public struct Row: Equatable, Sendable {
        public var task: RemoteTask
        public var depth: Int
        public var children: Int
        public var latestActivityAt: Int64

        public init(task: RemoteTask, depth: Int, children: Int, latestActivityAt: Int64) {
            self.task = task
            self.depth = depth
            self.children = children
            self.latestActivityAt = latestActivityAt
        }
    }

    public struct Home: Equatable, Sendable {
        public var waiting: [RemoteTask]
        public var pinned: [Row]
        public var recent: [Row]
    }

    public static func home(_ tasks: [RemoteTask], expanded: Set<String>) -> Home {
        let rest = tasks.filter { $0.attention != .waiting }
        let pinned = Array(trees(rest.filter(\.pinned), expanded: expanded).joined())
        let recent = trees(rest.filter { !$0.pinned }, expanded: expanded)
            .sorted { $0[0].latestActivityAt > $1[0].latestActivityAt }
        return Home(waiting: tasks.filter { $0.attention == .waiting }, pinned: pinned, recent: Array(recent.joined()))
    }

    public static func projects(_ tasks: [RemoteTask], projects: [RemoteProject], expanded: Set<String>,
                                otherName: String) -> [(project: RemoteProject, rows: [Row])] {
        let listed = tasks.filter { !$0.pinned && $0.attention != .waiting }
        var projects = projects
        for task in listed where !projects.contains(where: { $0.id == (task.projectId ?? "") }) {
            projects.append(RemoteProject(id: task.projectId ?? "", name: otherName, kind: .folder))
        }
        return projects.compactMap { project in
            let rows = Array(trees(listed.filter { ($0.projectId ?? "") == project.id }, expanded: expanded).joined())
            return rows.isEmpty ? nil : (project, rows)
        }
    }

    public static func trees(_ tasks: [RemoteTask], expanded: Set<String>) -> [[Row]] {
        let ids = Set(tasks.map(\.id))
        var children: [String: [RemoteTask]] = [:]
        for task in tasks {
            if let parent = task.parentTaskId, ids.contains(parent) { children[parent, default: []].append(task) }
        }
        func latest(_ task: RemoteTask, depth: Int) -> Int64 {
            guard depth < maxDepth else { return task.lastActivityAt }
            return (children[task.id] ?? []).reduce(task.lastActivityAt) { max($0, latest($1, depth: depth + 1)) }
        }
        func add(_ task: RemoteTask, depth: Int, to rows: inout [Row]) {
            let kids = children[task.id] ?? []
            rows.append(Row(task: task, depth: depth, children: kids.count,
                            latestActivityAt: depth == 0 ? latest(task, depth: 0) : task.lastActivityAt))
            guard expanded.contains(task.id), depth < maxDepth else { return }
            for child in kids { add(child, depth: depth + 1, to: &rows) }
        }
        return tasks.filter { !($0.parentTaskId.map(ids.contains) ?? false) }.map { task in
            var rows: [Row] = []
            add(task, depth: 0, to: &rows)
            return rows
        }
    }

    public enum Badge: String, Equatable, Sendable {
        case awaitingApproval
        case needsInput
        case usageLimit
        case failed
        case unread
    }

    public static func badge(_ tasks: [RemoteTask]) -> Badge? {
        if tasks.contains(where: { $0.indicator == .awaitingApproval }) { return .awaitingApproval }
        if tasks.contains(where: { $0.indicator == .needsInput }) { return .needsInput }
        if tasks.contains(where: { $0.indicator == .usageLimit }) { return .usageLimit }
        if tasks.contains(where: { $0.indicator == .failed }) { return .failed }
        if tasks.contains(where: { $0.attention == .waiting || $0.unread }) { return .unread }
        return nil
    }
}
