import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class RemoteHostSchedules {
    private(set) var list: [RemoteSchedule]?
    var canEdit = false
    var timeZone: String?
    var sessionJobs: [ScheduledSessionJob] = []
    var window = ScheduledTasksWindowState()
    private(set) var starting: Set<String> = []
    @ObservationIgnored private(set) var isFollowing = false
    @ObservationIgnored weak var model: RemoteHostModel?

    func schedule(_ id: String) -> RemoteSchedule? {
        list?.first { $0.id == id }
    }

    func load() {
        isFollowing = true
        model?.request(.scheduledTasks) { [weak self] response in
            guard let self else { return }
            refused(response)
            guard response.ok else { return }
            canEdit = response.scheduleEditing == true
            timeZone = response.scheduleTimeZone
            sessionJobs = (response.sessionSchedules ?? []).compactMap { item in
                guard let session = model?.sidebar.sessions.first(where: { $0.id.uuidString == item.taskId }),
                      let job = try? JSONDecoder().decode(ClaudeSessionJob.self, from: item.job) else { return nil }
                return ScheduledSessionJob(session: session, job: job)
            }
            let schedules = response.schedules ?? []
            if schedules != list { list = schedules }
        }
    }

    func runNow(_ id: String) {
        guard !starting.contains(id) else { return }
        starting.insert(id)
        let wentOut = model?.isConnected == true
        model?.requestOnceBack(.runScheduledTask(scheduleID: id)) { [weak self] response in
            guard let self else { return }
            starting.remove(id)
            guard wentOut, response.error == RemoteHostModel.notConnected, let model else { return refused(response) }
            model.commandError = model.mayHaveStarted
        }
    }

    func setEnabled(_ id: String, _ enabled: Bool) {
        model?.requestOnceBack(.setScheduledTaskEnabled(scheduleID: id, enabled: enabled)) { [weak self] response in
            self?.refused(response)
        }
    }

    func refused(_ response: RemoteResponse) {
        guard !response.ok, let model else { return }
        model.commandError = response.error?.code == .busy
            ? L10n.string("This scheduled task is starting already.")
            : RemoteHostModel.message(for: response.error, host: model.name)
    }
}

extension RemoteSchedule {
    var section: ScheduleListSections.Section {
        if enabled { return .upcoming }
        return canResume == true || lastRun == nil ? .off : .finished
    }
}
