import Foundation
import YardletRemote

@MainActor
final class RemoteScheduleSaving {
    private struct Attempt {
        var schedule: ScheduledTask
        var settings: [String: String]

        func isSame(as other: Attempt) -> Bool {
            schedule.name == other.schedule.name && schedule.prompt == other.schedule.prompt
                && schedule.trigger == other.schedule.trigger && schedule.destination == other.schedule.destination
                && settings == other.settings
        }

        func stands(in listed: RemoteSchedule) -> Bool {
            guard let shown = listed.localDefinition, shown.trigger == schedule.trigger,
                  shown.destination.mode == schedule.destination.mode else { return false }
            let runsAlike = schedule.destination.mode == .continueTask
                ? shown.destination.targetTaskID == schedule.destination.targetTaskID
                : shown.destination.harness == schedule.destination.harness
            return runsAlike && RemoteHiddenText.couldShow(schedule.name, as: shown.name)
                && RemoteHiddenText.couldShow(schedule.prompt, as: shown.prompt)
        }
    }

    private let model: RemoteHostModel
    private var savedID: String?
    private var unanswered: [Attempt] = []
    private var known: Set<String>?

    init(model: RemoteHostModel, existing: ScheduledTask?) {
        self.model = model
        savedID = existing?.id.uuidString
    }

    func save(_ schedule: ScheduledTask, settings: [String: String], confirmed: Bool) async -> RemoteResponse {
        guard let definition = try? JSONEncoder().encode(schedule),
              let sent = try? JSONDecoder().decode(ScheduledTask.self, from: definition) else {
            return RemoteResponse(re: "", ok: false, error: RemoteError(.badRequest))
        }
        let attempt = Attempt(schedule: sent, settings: settings)
        if savedID == nil, unanswered.isEmpty {
            known = model.schedules.list.map { Set($0.map(\.id)) }
        } else if savedID == nil {
            var list = await model.responseToRead(.scheduledTasks)
            guard list.ok else { return list }
            if let made = created(in: list.schedules ?? []) {
                if made.attempt.isSame(as: attempt) {
                    unanswered = []
                    list.scheduleId = made.id
                    return list
                }
                savedID = made.id
                unanswered = []
            }
        }
        let answer = await model.response(to: .saveScheduledTask(scheduleID: savedID, definition: definition,
                                                                 settings: settings, confirmed: confirmed))
        if answer.ok {
            unanswered = []
        } else if answer.error == RemoteHostModel.notConnected {
            unanswered.append(attempt)
        }
        return answer
    }

    private func created(in list: [RemoteSchedule]) -> (id: String, attempt: Attempt)? {
        guard let known else { return nil }
        for schedule in list where !known.contains(schedule.id) {
            if let attempt = unanswered.last(where: { $0.stands(in: schedule) }) { return (schedule.id, attempt) }
        }
        return nil
    }
}
