import Foundation
import YardletRemote

extension RemoteSchedule {
    var hasFailedItself: Bool { !enabled && lastRun?.outcome == .failed }

    var standIn: ScheduledTask? {
        guard let id = UUID(uuidString: id) else { return nil }
        let trigger: ScheduleTrigger = canResume == true
            ? .daily(ScheduleTime(hour: 0, minute: 0)) : .once(Date(timeIntervalSince1970: 0))
        var schedule = ScheduledTask(
            id: id, name: name, prompt: "", trigger: trigger,
            destination: .init(harness: HarnessCatalog.harness(named: harnessName) ?? .claudeCode),
            isEnabled: enabled, createdAt: Date(timeIntervalSince1970: 0))
        schedule.state.lastRunAt = lastRun.map { Date(timeIntervalSince1970: Double($0.at) / 1000) }
        if section == .finished {
            schedule.state.stopReason = .finished
        } else if hasFailedItself {
            schedule.state.stopReason = .repeatedFailures
        }
        return schedule
    }
}

enum OlderHostSchedule {
    static func status(_ schedule: RemoteSchedule, isStarting: Bool) -> String {
        isStarting ? L10n.string("Starting a run…") : schedule.status ?? schedule.when
    }

    static func subtitle(_ schedule: RemoteSchedule) -> String {
        [schedule.when, schedule.status].compactMap { $0 }.joined(separator: " · ")
    }

    static func help(_ schedule: RemoteSchedule) -> String {
        [schedule.name, schedule.when, schedule.status].compactMap { $0 }.joined(separator: "\n")
    }

    @MainActor
    static func parts(_ schedule: RemoteSchedule, _ state: ScheduleDetailPage.State) -> [KeyedRows<ScheduleDetailPage.Part>.Entry] {
        var entries: [KeyedRows<ScheduleDetailPage.Part>.Entry] = []
        if schedule.hasFailedItself, let line = schedule.lastRun?.line {
            entries.append(.init(id: "notice", row: .notice(.init(kind: .stopped, text: line))))
        }
        let next = state.nextRun.map { ScheduleText.moment($0, relativeTo: state.now, calendar: state.calendar) }
        entries.append(.init(id: "details", row: .details([
            .init(title: L10n.string("Project"), value: schedule.projectName ?? L10n.string("Chats")),
            .init(title: L10n.string("Harness"), value: schedule.harnessName),
            .init(title: L10n.string("Next run"), value: next ?? "—")
        ])))
        if let run = schedule.lastRun, let day = day(of: run, id: RemoteSidebarMirror.sessionID(for: schedule.id), state) {
            entries.append(.init(id: "runs", row: .runs([day])))
        }
        if let elsewhere = state.elsewhere { entries.append(.init(id: "elsewhere", row: .words(elsewhere))) }
        return entries
    }

    @MainActor
    private static func day(of run: RemoteSchedule.Run, id: UUID, _ state: ScheduleDetailPage.State) -> ScheduleDetailPage.RunDay? {
        let session = run.taskId.flatMap { state.context.task(RemoteSidebarMirror.sessionID(for: $0)) }
        let row = ScheduledRunRow(
            id: id, at: Date(timeIntervalSince1970: Double(run.at) / 1000), trigger: .scheduled,
            state: run.outcome == .failed ? .failed : .completed, taskID: session?.id, title: session?.title,
            isUnread: false, switchLine: nil)
        return ScheduledRunRow.groups([row], now: state.now, calendar: state.calendar).first.map { group in
            .init(title: group.title, runs: [.init(
                id: row.id, time: ScheduleText.moment(row.at, relativeTo: state.now, calendar: state.calendar),
                title: row.title ?? run.line, detail: row.title == nil ? "" : run.line, state: row.state, taskID: row.taskID,
                isUnread: false)])
        }
    }
}
