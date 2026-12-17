import Foundation

/// What a scheduled task's page and row say about it, read the same on the Mac and on Windows: the line under its
/// name, the notice above its details, the rows of its details and what each run does.
enum ScheduledTaskDetailProjection {
    struct Notice: Equatable {
        enum Kind: Equatable {
            /// It turned itself off after failed starts.
            case stopped
            /// It came from another app, which may still run the original.
            case imported
        }

        var kind: Kind
        var text: String
    }

    struct Row: Equatable {
        var title: String
        var value: String
    }

    static func subtitle(_ schedule: ScheduledTask, nextRun: Date?, isStarting: Bool, now: Date,
                         calendar: Calendar = .autoupdatingCurrent) -> String {
        "\(ScheduleText.summary(schedule.trigger, calendar: calendar, now: now)) · "
            + ScheduleText.status(schedule, nextRun: nextRun, isStarting: isStarting, now: now, calendar: calendar)
    }

    static func notice(for schedule: ScheduledTask) -> Notice? {
        if schedule.state.stopReason == .repeatedFailures {
            let failure = schedule.state.runs.first { $0.outcome == .failed }?.failure
            let text = L10n.format("Turned off after %lld failed starts", Int64(ScheduleRunPolicy.failureLimit))
                + (failure.map { ": \($0)" } ?? ".")
            return Notice(kind: .stopped, text: text)
        }
        if let origin = schedule.origin {
            return Notice(kind: .imported, text: ScheduleText.origin(origin) + " " + L10n.string(
                "To keep it from running twice, turn the original off in that app or keep that app closed; it runs schedules only while it is open."))
        }
        return nil
    }

    static func rows(for schedule: ScheduledTask, context: ScheduledTaskContext, nextRun: Date?, now: Date,
                     calendar: Calendar = .autoupdatingCurrent) -> [Row] {
        let destination = schedule.destination
        var rows: [Row] = []
        switch destination.mode {
        case .continueTask:
            let title = destination.targetTaskID.flatMap(context.task)?.title
            rows.append(Row(title: L10n.string("Each run"), value: title.map { L10n.format("Continues “%@”", $0) }
                            ?? L10n.string("Continues a task that is no longer in Yardlet")))
        case .newTask:
            rows.append(Row(title: L10n.string("Each run"), value: L10n.string("Starts a new task")))
            rows.append(Row(title: L10n.string("Project"), value: context.projectName(schedule)))
            if destination.workspacePath != nil {
                rows.append(Row(title: L10n.string("Runs in"), value: destination.startsInNewWorktree
                                ? L10n.string("New worktree") : L10n.string("Local")))
            }
            var harness = destination.harness.displayName
            if let account = context.accountName(schedule) { harness += " · " + account }
            rows.append(Row(title: L10n.string("Harness"), value: harness))
            let choice = destination.modelChoice
            let model = [choice?.model, choice?.effort].compactMap { $0 }.joined(separator: " · ")
            rows.append(Row(title: L10n.string("Model"), value: model.isEmpty ? L10n.string("Default") : model))
            if let permission = (choice ?? NewTaskModelChoice(model: nil)).permissionName(for: destination.harness) {
                rows.append(Row(title: L10n.string("Permissions"), value: permission))
            }
        }
        rows.append(Row(title: L10n.string("Next run"),
                        value: nextRun.map { ScheduleText.moment($0, relativeTo: now, calendar: calendar) } ?? "—"))
        rows.append(Row(title: L10n.string("Last run"), value: schedule.state.lastRunAt.map {
            ScheduleText.moment($0, relativeTo: now, calendar: calendar)
        } ?? "—"))
        if let usage = context.usage(schedule) {
            rows.append(Row(title: L10n.string("Usage"), value: TokenUsageFormat.lastWeek(usage)))
        }
        return rows
    }

    /// What each run does, for a row's tooltip and its spoken value.
    static func eachRun(_ schedule: ScheduledTask, continuedTask: String?) -> String {
        if let continuedTask { return L10n.format("Continues “%@”", continuedTask) }
        return L10n.string(schedule.destination.mode == .continueTask
                           ? "Each run continues a task." : "Each run starts a new task.")
    }
}
