import Foundation

struct NewTaskHomeActivity {
    var sessions: [SessionRecord] = []
    var details: [UUID: TaskAttentionDetail] = [:]
    var shellBusy: Set<UUID> = []
    var placeName: (SessionRecord) -> String = { $0.workspaceURL.lastPathComponent }
    var groups: [WorkspaceGroup] = []
    var chats: [SessionRecord] = []
    var agents: (UUID) -> Int = { _ in 0 }
    var schedules: [(schedule: ScheduledTask, nextRun: Date)] = []
    var stoppedSchedules: [ScheduledTask] = []
    var isSuggestionOpen: (TaskAttentionSuggestion, UUID) -> Bool = { _, _ in true }
    var notices: () -> [NewTaskHomeNotice] = { [] }
    var usage: (() -> TokenUsageOverview)? = nil
    var onOpenUsage: () -> Void = {}
    var now = Date()
    var windowHeight: CGFloat? = nil
    var onMarkRead: ([UUID]) -> Void = { _ in }
    var onOpenSchedule: (UUID) -> Void = { _ in }
    var onOpenEvent: (CalendarEvent) -> Void = { _ in }
    var onSetAside: ((UUID, Date) -> Void)?
    var answerLine: (UUID) -> String? = { _ in nil }
    var latestTurn: (UUID) -> TaskLatestTurn? = { _ in nil }
    var archivedParents: Set<UUID> = []
    var requestLine: (SessionRecord) -> NewTaskHomeRequestLine? = { _ in nil }
    var pullRequest: ((UUID) -> TaskPullRequest?)?
    var approves: (SessionRecord) -> Bool = { _ in false }
    var onApprove: (SessionRecord, Bool) -> Void = { _, _ in }
}

extension AppModel {
    func newTaskHomeActivity() -> NewTaskHomeActivity {
        let sidebarSessions = sidebarSessions
        return NewTaskHomeActivity(
            sessions: sidebarSessions, details: taskAttentionDetails,
            shellBusy: shellBusySessionIDs, placeName: taskPlaceNames(),
            groups: projects.visibleGroups(sessions: sidebarSessions),
            chats: projects.chats(sessions: sidebarSessions),
            agents: { self.railAgentRuns(hostedBy: $0).filter { !$0.state.isFinished }.count },
            schedules: scheduledTasks.schedules.compactMap { schedule in
                self.scheduledTasks.nextRun(of: schedule).map { (schedule, $0) }
            },
            stoppedSchedules: scheduledTasks.schedules.filter(\.hasStoppedItself),
            isSuggestionOpen: { self.taskSuggestions.resolution(of: $0.id, in: $1) == nil },
            now: scheduledTasks.displayNow,
            onMarkRead: { ids in Task { await self.store.markRead(ids: ids) } },
            onSetAside: { self.projects.setAside($0, through: $1) },
            answerLine: { self.answerLineBySessionID[$0] },
            latestTurn: { self.latestTurnBySessionID[$0] },
            archivedParents: store.archivedParentTaskIDs,
            requestLine: { AppModelRemoteBridge.requestLine(of: $0, in: self) },
            approves: { self.homeApproval(in: $0) != nil },
            onApprove: { self.answerHomeApproval(in: $0, allowing: $1) })
    }
}

extension NewTaskHomeActivity {
    func notices(besides conditions: [NewTaskHomeNotice], showsUsage: Bool) -> [NewTaskHomeNotice] {
        notices().filter { notice in
            if case .usage = notice { return showsUsage } else { return true }
        } + conditions
    }
}

struct NewTaskHomeRequestLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case command
        case approval
        case question
    }

    let text: String
    let kind: Kind
    var reason: String?
}

extension SidebarTaskStatus {
    func asking(_ request: NewTaskHomeRequestLine?) -> SidebarTaskStatus {
        self == .awaitingApproval && request?.kind == .question ? .needsInput : self
    }
}
