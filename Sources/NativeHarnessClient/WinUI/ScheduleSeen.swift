import Foundation
import YardletRemote

struct ScheduleSeen: Equatable {
    struct Task: Equatable {
        let id: UUID
        let title: String
        let status: SessionStatus
        let completion: SessionCompletionState
        let isUnread: Bool
    }

    struct Job: Equatable {
        let job: ClaudeSessionJob
        let task: UUID
        let title: String
        let harness: HarnessKind
    }

    struct Chosen: Equatable {
        var schedule: UUID
        var tasks: [Task] = []
        var project = ""
        var account: String?
        var browserProfile: String?
        var usage: TokenUsageAmount?
    }

    let schedules: [ScheduledTask]
    let nextRuns: [UUID: Date]
    let starting: Set<UUID>
    let minute: Int
    let timeZone: TimeZone
    let jobs: [Job]
    let titles: [UUID: String]
    let note: String?
    let problem: String?
    let canEdit: Bool
    let older: [UUID: RemoteSchedule]
    let elsewhere: String?
    let expanded: Set<ScheduleListSections.Section>
    let chosen: Chosen?

    @MainActor
    init(_ state: ScheduleSource.State, source: ScheduleSource, selection: UUID?, expanded: Set<ScheduleListSections.Section>) {
        schedules = state.schedules
        nextRuns = state.nextRuns
        starting = state.starting
        minute = Int((state.now.timeIntervalSince1970 / 60).rounded(.down))
        timeZone = source.calendar().timeZone
        jobs = state.jobs.map { Job(job: $0.job, task: $0.session.id, title: $0.session.title, harness: $0.session.harness) }
        titles = source.titles(state.schedules)
        note = state.note
        problem = state.problem
        canEdit = state.canEdit
        older = state.older
        elsewhere = state.elsewhere
        self.expanded = expanded
        chosen = state.schedules.first { $0.id == selection }.map { schedule in
            let context = source.context()
            let tasks = [schedule.destination.targetTaskID] + schedule.state.runs.map(\.taskID)
                + [state.older[schedule.id]?.lastRun?.taskId.map(RemoteSidebarMirror.sessionID)]
            var asked = Set<UUID>()
            return Chosen(
                schedule: schedule.id,
                tasks: tasks.compactMap(\.self).filter { asked.insert($0).inserted }.compactMap(context.task).map {
                    Task(id: $0.id, title: $0.title, status: $0.status, completion: $0.completionState, isUnread: $0.hasUnreadUpdate)
                },
                project: context.projectName(schedule), account: context.accountName(schedule),
                browserProfile: context.browserProfileName(schedule), usage: context.usage(schedule))
        }
    }
}

@MainActor
final class HostScheduleDefinitions {
    private var list: [RemoteSchedule] = []
    private var definitions: [ScheduledTask] = []
    private(set) var unread: [UUID: RemoteSchedule] = [:]

    func read(_ next: [RemoteSchedule]) -> [ScheduledTask] {
        if next != list {
            list = next
            unread = [:]
            definitions = next.compactMap { item in
                if let definition = item.localDefinition { return definition }
                guard let standIn = item.standIn else { return nil }
                unread[standIn.id] = item
                return standIn
            }
        }
        return definitions
    }
}
