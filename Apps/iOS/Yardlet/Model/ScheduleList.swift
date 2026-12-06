import Foundation
import Observation
import YardletRemote

@MainActor
@Observable
final class ScheduleList {
    private struct Pick {
        var enabled: Bool
        var settledBy: Int?
    }

    let session: HostSession
    private(set) var isLoaded = false
    private(set) var failedToLoad = false
    private(set) var starting: Set<String> = []
    private var listed: [RemoteSchedule] = []
    private var picks: [String: Pick] = [:]

    @ObservationIgnored private var reads = 0
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var readsAgain = false

    init(session: HostSession) {
        self.session = session
    }

    var schedules: [RemoteSchedule] {
        listed.map { schedule in
            guard let pick = picks[schedule.id] else { return schedule }
            var shown = schedule
            shown.enabled = pick.enabled
            return shown
        }
    }

    func read() {
        guard reading == nil else {
            readsAgain = true
            return
        }
        reading = Task {
            repeat {
                readsAgain = false
                await fetch()
            } while readsAgain
            reading = nil
        }
    }

    func refresh() async {
        guard session.isConnected else { return session.reconnectNow() }
        read()
        await reading?.value
    }

    private func fetch() async {
        reads += 1
        let read = reads
        let response = await session.response(to: .scheduledTasks)
        guard response.ok else {
            failedToLoad = !isLoaded
            return
        }
        listed = response.schedules ?? []
        isLoaded = true
        failedToLoad = false
        picks = picks.filter { $0.value.settledBy.map { $0 > read } ?? true }
    }

    func setEnabled(_ scheduleID: String, _ enabled: Bool) {
        picks[scheduleID] = Pick(enabled: enabled)
        Task {
            let response = await session.response(to: .setScheduledTaskEnabled(scheduleID: scheduleID, enabled: enabled))
            if let pick = picks[scheduleID], pick.enabled == enabled, pick.settledBy == nil {
                picks[scheduleID] = response.ok ? Pick(enabled: enabled, settledBy: reads + 1) : nil
            }
            if !response.ok { session.commandError = message(for: response.error) }
            read()
        }
    }

    func runNow(_ scheduleID: String) {
        guard !starting.contains(scheduleID) else { return }
        starting.insert(scheduleID)
        Task {
            let response = await session.response(to: .runScheduledTask(scheduleID: scheduleID))
            starting.remove(scheduleID)
            if !response.ok { session.commandError = message(for: response.error) }
            read()
        }
    }

    private func message(for error: RemoteError?) -> String {
        let host = session.name
        guard error?.reason == nil else { return HostSession.message(for: error, host: host) }
        switch error?.code {
        case .notFound?: return String(localized: "\(host) no longer has this scheduled task.")
        case .busy?: return String(localized: "A run of it is already starting.")
        case .notAllowed?: return String(localized: "This scheduled task can't be resumed. Edit it on \(host).")
        default: return HostSession.message(for: error, host: host)
        }
    }
}
