import Foundation

struct ScheduledRunRow: Identifiable, Equatable {
    enum State: Equatable {
        case deferred, expired, running, waiting, completed, failed, cutOff, skipped(ScheduledTaskRun.SkipReason), notStarted(String), gone
    }

    let id: UUID
    let at: Date
    let trigger: ScheduledTaskRun.Trigger
    let state: State
    let taskID: UUID?
    let title: String?
    let isUnread: Bool
    let switchLine: String?

    static func rows(for schedule: ScheduledTask, task: (UUID) -> SessionRecord?) -> [ScheduledRunRow] {
        schedule.state.runs.map { run in
            let session = run.taskID.flatMap(task)
            let state: State
            switch run.outcome {
            case .deferred: state = .deferred
            case .expired: state = .expired
            case .skipped: state = .skipped(run.skipReason ?? .previousRunActive)
            case .failed where run.isCutOff == true: state = .cutOff
            case .failed: state = .notStarted(run.failure ?? "")
            case .started:
                switch session?.status {
                case nil: state = .gone
                case .running?: state = .running
                case .waitingForApproval?: state = .waiting
                case .failed?: state = .failed
                case .completed?, .ready?: state = .completed
                }
            }
            return ScheduledRunRow(id: run.id, at: run.at, trigger: run.trigger, state: state,
                                   taskID: session?.id, title: session?.title,
                                   isUnread: session?.hasUnreadUpdate == true, switchLine: run.account?.switchLine)
        }
    }

    static func groups(_ rows: [ScheduledRunRow], now: Date, calendar: Calendar = .autoupdatingCurrent)
        -> [(title: String, rows: [ScheduledRunRow])] {
        let today = calendar.startOfDay(for: now)
        func group(_ row: ScheduledRunRow) -> Int {
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: row.at), to: today).day ?? 0
            switch days {
            case ...0: return 0
            case 1: return 1
            case 2...7: return 2
            default: return 3
            }
        }
        let titles = [L10n.string("Today"), L10n.string("Yesterday"), L10n.string("Previous 7 days"), L10n.string("Older")]
        let grouped = Dictionary(grouping: rows, by: group)
        return (0..<4).compactMap { index in grouped[index].map { (titles[index], $0) } }
    }

    var stateText: String {
        switch state {
        case .deferred: L10n.string("Waiting until the task is available")
        case .expired: L10n.string("Missed: the task was unavailable for 24 hours")
        case .running: L10n.string("Running now")
        case .waiting: L10n.string("Needs your attention")
        case .completed: L10n.string("Run completed")
        case .failed: L10n.string("Run failed")
        case .cutOff: ScheduleText.cutOff
        case let .skipped(reason): ScheduleText.skipReason(reason)
        case let .notStarted(message): ScheduleText.couldNotStart(message)
        case .gone: L10n.string("Its task is no longer in the sidebar")
        }
    }

    var detailText: String {
        ([title == nil ? nil : stateText, ScheduleText.trigger(trigger), switchLine].compactMap { $0 })
            .joined(separator: " · ")
    }
}
