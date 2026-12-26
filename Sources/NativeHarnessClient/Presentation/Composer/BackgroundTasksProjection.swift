import Foundation

struct BackgroundTasksProjection: Equatable {
    struct Row: Identifiable, Equatable {
        let activity: HarnessActivity
        let startedAt: Date
        var depth = 0
        var id: String { activity.id }
        var showsHarnessModel: Bool { opensConversation }
        var title: String { activity.title }
        var opensConversation: Bool { activity.subtask?.hasConversation == true }
        var canStop: Bool { activity.subtask?.taskID != nil }
    }

    let rows: [Row]

    init(entries: [TranscriptEntry], includesAgents: Bool = true, includesTasks: Bool = true) {
        var seen = Set<String>()
        let running = entries.compactMap { entry -> Row? in
            guard case let .activity(activity, .running) = entry.content,
                  let subtask = activity.subtask, activity.isBackground == true,
                  subtask.isAgent ? includesAgents : includesTasks,
                  seen.insert(activity.id).inserted else { return nil }
            return Row(activity: activity, startedAt: entry.createdAt)
        }
        let listedTaskIDs = Set(running.compactMap { $0.activity.subtask?.taskID })
        func isChild(_ row: Row) -> Bool {
            row.activity.subtask?.parentTaskID.map(listedTaskIDs.contains) == true
        }
        var ordered: [Row] = []
        func append(_ row: Row, depth: Int) {
            var row = row
            row.depth = depth
            ordered.append(row)
            guard let taskID = row.activity.subtask?.taskID, depth == 0 else { return }
            for child in running where child.activity.subtask?.parentTaskID == taskID {
                append(child, depth: 1)
            }
        }
        for row in running where !isChild(row) { append(row, depth: 0) }
        rows = ordered
    }

    var isShown: Bool { !rows.isEmpty }

    var countText: String {
        rows.count == 1 ? L10n.string("1 running task") : L10n.format("%lld running tasks", rows.count)
    }

    static func elapsedText(since start: Date, now: Date) -> String {
        let seconds = max(0, Int64(saturating: now.timeIntervalSince(start)))
        if seconds < 60 { return L10n.format("%llds", seconds) }
        if seconds < 3_600 { return L10n.format("%lldm %llds", seconds / 60, seconds % 60) }
        return L10n.format("%lldh %lldm", seconds / 3_600, seconds % 3_600 / 60)
    }

    func stopAllTargets(isStopping: (String) -> Bool) -> [HarnessActivity] {
        rows.filter { $0.canStop && !isStopping($0.id) }.map(\.activity)
    }
}

struct BackgroundTasksStopAll: Equatable {
    private(set) var isConfirming = false

    mutating func request() { isConfirming = true }

    mutating func cancel() { isConfirming = false }

    @MainActor
    @discardableResult
    mutating func confirm(_ projection: BackgroundTasksProjection, actions: HarnessActivityActions) -> [String] {
        isConfirming = false
        guard let stop = actions.stop else { return [] }
        let targets = projection.stopAllTargets(isStopping: actions.isStopping)
        for activity in targets { stop(activity) }
        return targets.map(\.id)
    }
}
