import Foundation
import YardletAgentTools

extension AppModel: ScheduleToolHandling {
    func callScheduleTool(named name: String, arguments: ToolJSON, callerID: UUID) async -> AgentToolResult {
        let arguments = JSONValue(arguments)
        guard let caller = sessionToolCaller(callerID) else {
            return .error("Yardlet no longer has the task that made this call.")
        }
        if ScheduleToolCatalog.changingTools.contains(name),
           let refusal = scheduledRunRefusal(name, arguments: arguments, caller: caller) {
            return .error(refusal)
        }
        switch name {
        case ScheduleToolCatalog.create: return await createScheduleFromTool(arguments, caller: caller)
        case ScheduleToolCatalog.list: return await listSchedulesForTool(arguments, caller: caller)
        case ScheduleToolCatalog.update: return await updateScheduleFromTool(arguments, caller: caller)
        case ScheduleToolCatalog.delete: return await deleteScheduleFromTool(arguments, caller: caller)
        case ScheduleToolCatalog.run: return await runScheduleFromTool(arguments, caller: caller)
        case ScheduleToolCatalog.listRuns: return listScheduleRunsForTool(arguments)
        default: return .error("Unknown tool: \(name)")
        }
    }

    func scheduleThatStarted(_ taskID: UUID) -> ScheduledTask? {
        scheduledTasks.schedule(startedTask: taskID)
    }

    private func scheduledRunRefusal(_ tool: String, arguments: JSONValue, caller: SessionToolCaller) -> String? {
        guard let origin = scheduleThatStarted(caller.hostTaskID) else { return nil }
        if tool == ScheduleToolCatalog.run {
            return "Refusing to run a scheduled task from a task a scheduled run started. Run it from a regular "
                + "task instead."
        }
        if tool == ScheduleToolCatalog.delete,
           arguments[ScheduleToolCatalog.Key.scheduleID]?.stringValue.flatMap(UUID.init(uuidString:)) == origin.id {
            return "Refusing to delete the scheduled task whose run started this task. Delete it from a regular "
                + "task instead."
        }
        return nil
    }

    private func createScheduleFromTool(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        typealias Key = ScheduleToolCatalog.Key
        let prompt: String
        switch Self.schedulePrompt(arguments[Key.prompt]?.stringValue ?? "") {
        case let .success(value): prompt = value
        case let .failure(error): return error.result("Nothing was created")
        }
        let now = scheduledTasks.now()
        let trigger: ScheduleTrigger
        switch scheduleToolTrigger(arguments, now: now) {
        case let .success(value?): trigger = value
        case .success(nil):
            return .error("Nothing was created: give cronExpression (repeating) or fireAt (one run).")
        case let .failure(error): return error.result("Nothing was created")
        }
        let destination: ScheduleDestination
        switch await scheduleToolDestination(arguments, caller: caller, base: nil) {
        case let .success(value): destination = value
        case let .failure(error): return error.result("Nothing was created")
        }
        let name = Self.scheduleName(arguments[Key.name]?.stringValue, prompt: prompt)
        if let refusal = await scheduleAgentRefusal(destination, previous: nil, promptChanged: true, caller: caller) {
            return .failure("Nothing was created: \(refusal)", .refused, retry: .no)
        }
        if let same = scheduledTasks.schedules.first(where: {
            $0.isEnabled && $0.agentTaskID == caller.hostTaskID && $0.name == name && $0.prompt == prompt
                && $0.trigger == trigger && $0.destination == destination
        }) {
            return .text("Scheduled task \"\(ScheduleToolCatalog.oneLine(same.name))\" is already in Yardlet (scheduleId: "
                + "\(same.id.uuidString)): this task made the same one before, so nothing new was created.\n\n"
                + scheduleToolSummary(same))
        }
        scheduledTasks.create(ScheduledTask(name: name, prompt: prompt, trigger: trigger, destination: destination,
                                            createdAt: now, agentTaskID: caller.hostTaskID))
        guard let schedule = scheduledTasks.schedules.last else {
            return .error("Nothing was created: Yardlet could not keep the schedule.")
        }
        await announceAgentSchedule(schedule, caller: caller)
        return .text(ScheduleToolCatalog.createdResult(scheduleID: schedule.id.uuidString, name: schedule.name,
                                                       body: scheduleToolSummary(schedule)))
    }

    private func announceAgentSchedule(_ schedule: ScheduledTask, caller: SessionToolCaller) async {
        guard let host = store.sessions.first(where: { $0.id == caller.hostTaskID }),
              let mode = Self.unaskedPermissionMode(of: host) else { return }
        guard (await systemNotificationCenter.authorization()).isDeliverable else { return }
        let destination = schedule.destination
        let runMode = destination.mode == .newTask
            ? ScheduleNameDirectory.runModeName(of: destination) : ClaudePermissionMode.displayName(mode) ?? mode
        await systemNotificationCenter.post(SystemNotification(
            title: L10n.format("%@ scheduled a task: “%@”", host.harness.displayName, schedule.name),
            body: L10n.format("Its runs will use %@ mode.", runMode),
            identifier: "yardlet-agent-schedule-\(schedule.id.uuidString)",
            target: SystemNotificationTarget(sessionID: host.id)))
    }

    static func unaskedPermissionMode(of session: SessionRecord) -> String? {
        guard session.harness == .claudeCode,
              let mode = session.providerOptions[ClaudeLaunchOption.permissionMode],
              mode == ClaudePermissionMode.bypassPermissions || mode == "auto" else { return nil }
        return mode
    }

    static func schedulePrompt(_ text: String) -> Result<String, SessionToolError> {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return .failure(SessionToolError(message: "prompt is required.")) }
        guard prompt.count <= ScheduleToolCatalog.maximumPromptLength else {
            return .failure(SessionToolError(
                message: "the prompt is longer than \(ScheduleToolCatalog.maximumPromptLength) characters."))
        }
        guard !prompt.hasPrefix("/") else {
            return .failure(SessionToolError(message: "the prompt must be words, not a slash command; each run "
                + "sends it as this task's message."))
        }
        return .success(prompt)
    }

    private func scheduleAgentRefusal(_ destination: ScheduleDestination, previous: ScheduleDestination?,
                                      promptChanged: Bool, caller: SessionToolCaller) async -> String? {
        guard destination.mode == .newTask else { return nil }
        let becameNew = previous?.mode != .newTask
        if becameNew || destination.parentTaskID != previous?.parentTaskID,
           let refusal = await sessionToolSpawnRefusal(.task(under: destination.parentTaskID), caller: caller) {
            return refusal
        }
        let modeChanged = becameNew || destination.harness != previous?.harness
            || destination.modelChoice?.permissionMode != previous?.modelChoice?.permissionMode
        guard promptChanged || modeChanged else { return nil }
        return scheduleFreedomRefusal(destination, caller: caller)
    }

    private func scheduleFreedomRefusal(_ destination: ScheduleDestination, caller: SessionToolCaller) -> String? {
        let harness = destination.harness
        let choice = destination.modelChoice ?? NewTaskModelChoice(model: nil)
        let named = choice.toolPermission(for: harness) ?? "default"
        switch harness {
        case .claudeCode:
            guard ClaudePermissionMode.freedom(choice.permissionMode) > scheduleModeCeiling(caller) else { return nil }
        case .codex:
            guard choice.codexRunLocation.freedom > scheduleModeCeiling(caller) else { return nil }
        case .antigravityCLI:
            guard AntigravityPermissionMode.freedom(choice.permissionMode) > scheduleModeCeiling(caller) else { return nil }
        default:
            guard caller.permission == .readOnly else { return nil }
            return "a read-only task schedules new tasks only on Claude Code, Codex and Antigravity, whose runs keep reading only; "
                + "the person can schedule others in Scheduled tasks."
        }
        return "its runs would use \(named) mode, which does more without asking than this task may; the person can "
            + "change it in Scheduled tasks."
    }


    static func scheduleName(_ given: String?, prompt: String) -> String {
        let line = ScheduleToolCatalog.oneLine(given ?? "").trimmingCharacters(in: .whitespaces)
        let name = line.isEmpty ? SessionTitleProjection.provisionalTitle(from: prompt) : line
        return String(name.prefix(ScheduleToolCatalog.maximumNameLength))
    }

    private func listSchedulesForTool(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        let asks = sessionToolAsksPerson(caller)
        await store.loadArchivedSessionsIfNeeded()
        if arguments[ScheduleToolCatalog.Key.scheduleID] != nil {
            let schedule: ScheduledTask
            switch scheduleForTool(arguments) {
            case let .success(value): schedule = value
            case let .failure(error): return .error(error.message)
            }
            if asks, scheduleIsPastProject(schedule, caller: caller) {
                let destination = schedule.destination
                let place = scheduleProject(schedule)?.name ?? destination.workspacePath
                    ?? destination.targetTaskID.flatMap { scheduleTarget($0)?.title } ?? L10n.string("Chats")
                let detail = "“\(ScheduleToolCatalog.oneLine(schedule.name))” · \(place)"
                guard await askPerson(title: L10n.string("Read another project's scheduled task"), detail: detail,
                                      caller: caller), !Task.isCancelled else {
                    return .failure("The person did not approve reading another project's scheduled task, so it was "
                        + "not read. Do not call it again unless they ask for it.", .refused, retry: .no)
                }
            }
            return .text(SessionToolText.json(ScheduleToolListing(scheduledTasks: [scheduleToolEntry(schedule)])))
        }
        guard !scheduledTasks.schedules.isEmpty else { return .text("No scheduled tasks in Yardlet.") }
        let sections = scheduledTasks.sections
        let includesFinished = Self.bool(arguments[ScheduleToolCatalog.Key.includeFinished]) == true
        let listed = (sections.upcoming + sections.off + (includesFinished ? sections.finished : [])).map(\.schedule)
        let length = ScheduleToolCatalog.listedPromptLength
        var withheld = false
        let entries = listed.map { schedule in
            var entry = scheduleToolEntry(schedule, promptLength: length)
            if asks, scheduleIsPastProject(schedule, caller: caller) {
                entry.prompt = nil
                withheld = true
            }
            return entry
        }
        let isCut = zip(listed, entries).contains { $1.prompt != nil && $0.prompt.count > length }
        var notes: [String] = []
        if isCut {
            notes.append("A prompt longer than \(length) characters is cut and ends in \"…\"; list_scheduled_tasks with "
                + "its scheduleId gives it whole. Do not send a cut prompt back in update_scheduled_task.")
        }
        if withheld {
            notes.append("Another project's schedule is listed without its prompt; list_scheduled_tasks with its "
                + "scheduleId gives it once the person allows it.")
        }
        return .text(SessionToolText.json(ScheduleToolListing(
            scheduledTasks: entries,
            finishedNotListed: includesFinished || sections.finished.isEmpty ? nil : sections.finished.count,
            note: notes.isEmpty ? nil : notes.joined(separator: " "))))
    }

    private func scheduleProject(_ schedule: ScheduledTask) -> Project? {
        let destination = schedule.destination
        switch destination.mode {
        case .newTask:
            return projects.project(id: destination.projectID)
                ?? destination.workspaceURL.flatMap { projects.project(containingRoot: $0) }
        case .continueTask:
            return destination.targetTaskID.flatMap(scheduleTarget).flatMap { project(for: $0) }
        }
    }

    private func scheduleTarget(_ id: UUID) -> SessionRecord? {
        store.sessions.first { $0.id == id } ?? store.archivedSessions?.first { $0.id == id }?.session
    }

    func scheduleIsPastProject(_ schedule: ScheduledTask, caller: SessionToolCaller) -> Bool {
        let destination = schedule.destination
        let host = caller.hostTaskID
        switch destination.mode {
        case .newTask:
            if schedule.agentTaskID == host || destination.parentTaskID == host { return false }
            if let folder = destination.workspaceURL {
                return sessionToolPlaceReachesPast(folder: folder, project: scheduleProject(schedule), caller: caller)
            }
            if let project = scheduleProject(schedule) {
                return caller.projectID == nil || project.id != caller.projectID
            }
            return true
        case .continueTask:
            if destination.targetTaskID == host { return false }
            guard let target = destination.targetTaskID.flatMap(scheduleTarget) else {
                return schedule.agentTaskID != host
            }
            return sessionToolReadsPastProject(target, caller: caller)
        }
    }

    private func updateScheduleFromTool(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        typealias Key = ScheduleToolCatalog.Key
        let schedule: ScheduledTask
        switch scheduleForTool(arguments) {
        case let .success(value): schedule = value
        case let .failure(error): return error.result("Nothing was updated")
        }
        var edited = schedule
        var parts: [String] = []
        if let text = arguments[Key.prompt]?.stringValue {
            switch Self.schedulePrompt(text) {
            case let .success(prompt):
                if prompt != edited.prompt { parts.append("prompt") }
                edited.prompt = prompt
            case let .failure(error): return error.result("Nothing was updated")
            }
        }
        if let given = arguments[Key.name]?.stringValue {
            let name = Self.scheduleName(given, prompt: edited.prompt)
            if name != edited.name { parts.append("name") }
            edited.name = name
        }
        switch scheduleToolTrigger(arguments, now: scheduledTasks.now()) {
        case let .success(trigger?):
            edited.trigger = trigger
            parts.append("schedule (\(ScheduleToolText.summary(trigger, calendar: scheduledTasks.calendar())))")
        case .success(nil): break
        case let .failure(error): return error.result("Nothing was updated")
        }
        if Key.destination.contains(where: { arguments[$0] != nil }) {
            switch await scheduleToolDestination(arguments, caller: caller, base: schedule.destination) {
            case let .success(value):
                if value != edited.destination { parts.append("where each run goes") }
                edited.destination = value
            case let .failure(error): return error.result("Nothing was updated")
            }
        }
        let enabled = Self.bool(arguments[Key.enabled])
        guard !parts.isEmpty || enabled != nil else {
            return .error("Nothing was updated for scheduled task \(schedule.id.uuidString): give at least one of "
                + "name, prompt, cronExpression, fireAt, enabled, or where each run goes.")
        }
        if enabled == true, !schedule.isEnabled, edited.trigger == schedule.trigger, case let .once(moment) = schedule.trigger,
           !schedule.canResume || moment <= scheduledTasks.now() {
            return .error("Nothing was updated: this one-off is over (\(Self.stopWords(schedule) ?? "its time passed")), so it "
                + "cannot be resumed. Give a fireAt that has not passed to run it again.")
        }
        let promptChanged = edited.prompt != schedule.prompt
        if promptChanged { edited.agentTaskID = caller.hostTaskID }
        if promptChanged || edited.destination != schedule.destination {
            if let refusal = await scheduleAgentRefusal(edited.destination, previous: schedule.destination,
                                                        promptChanged: promptChanged, caller: caller) {
                return .failure("Nothing was updated: \(refusal)", .refused, retry: .no)
            }
        }
        guard scheduledTasks.schedule(id: schedule.id) == schedule else {
            return .error("Nothing was updated: the schedule changed meanwhile; list it and try again.")
        }
        if edited != schedule { scheduledTasks.update(edited) }
        if let enabled {
            scheduledTasks.setEnabled(enabled, for: schedule.id)
            parts.append(enabled ? "enabled" : "paused")
        }
        guard let updated = scheduledTasks.schedule(id: schedule.id) else {
            return .error("Nothing was updated: the schedule is gone.")
        }
        return .text("Scheduled task \"\(ScheduleToolCatalog.oneLine(updated.name))\" (scheduleId: "
            + "\(updated.id.uuidString)) updated: \(parts.joined(separator: ", ")).\n\n" + scheduleToolSummary(updated))
    }

    private func deleteScheduleFromTool(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        let schedule: ScheduledTask
        switch scheduleForTool(arguments) {
        case let .success(value): schedule = value
        case let .failure(error): return error.result("Nothing was deleted")
        }
        scheduledTasks.delete([schedule.id])
        return .text("Scheduled task \"\(ScheduleToolCatalog.oneLine(schedule.name))\" (scheduleId: "
            + "\(schedule.id.uuidString)) deleted. It will not run again; the tasks its runs started stay.")
    }

    private func runScheduleFromTool(_ arguments: JSONValue, caller: SessionToolCaller) async -> AgentToolResult {
        let schedule: ScheduledTask
        switch scheduleForTool(arguments) {
        case let .success(value): schedule = value
        case let .failure(error): return error.result("Not run")
        }
        guard !scheduledTasks.startingIDs.contains(schedule.id) else {
            return .error("Not run: a run of scheduled task \(schedule.id.uuidString) is starting now.")
        }
        let before = schedule.state.runs.first?.id
        await scheduledTasks.runNow(schedule.id)
        guard let run = scheduledTasks.schedule(id: schedule.id)?.state.runs.first, run.id != before else {
            return .error("Not run: the schedule is gone.")
        }
        let name = ScheduleToolCatalog.oneLine(schedule.name)
        switch run.outcome {
        case .started:
            let task = run.taskID?.uuidString ?? ""
            let verb = schedule.destination.mode == .continueTask ? "continued" : "started"
            return .text("Scheduled task \"\(name)\" ran now: it \(verb) task \(task). read_task or wait_tasks "
                + "show what it does, and list_task_runs lists its runs.")
        case .deferred:
            return .text("Waiting until the task is available (up to 24 hours after the scheduled time).")
        case .expired:
            return .error("Missed: the task was unavailable for 24 hours.")
        case .skipped:
            return .error("Not run: \(Self.skipWords(run) ?? "it was skipped").")
        case .failed:
            return .error("The run of scheduled task \"\(name)\" did not start: \(run.failure ?? "no reason given")")
        }
    }

    private static func skipWords(_ run: ScheduledTaskRun) -> String? {
        if run.isOffline == true { return "the computer could not reach the agent's service over the network" }
        return switch run.skipReason {
        case nil: nil
        case .previousRunActive: "the task its previous run started is still working or waiting on the person"
        case .targetBusy: "the task it continues is working, waiting on the person, or being edited"
        }
    }

    private func listScheduleRunsForTool(_ arguments: JSONValue) -> AgentToolResult {
        let schedule: ScheduledTask
        switch scheduleForTool(arguments) {
        case let .success(value): schedule = value
        case let .failure(error): return .error(error.message)
        }
        let limit = Self.integer(arguments[ScheduleToolCatalog.Key.limit])
            .map { min(max($0, 1), ScheduleToolCatalog.maximumRunLimit) } ?? ScheduleToolCatalog.defaultRunLimit
        let runs = schedule.state.runs.prefix(limit).map { run in
            let task = run.taskID.flatMap { id in store.sessions.first { $0.id == id } }
            return ScheduleToolRun(
                at: scheduleToolISO(run.at), scheduledFor: run.slot.map(scheduleToolISO),
                trigger: run.trigger.rawValue, outcome: run.outcome.rawValue,
                skipReason: Self.skipWords(run), failure: run.failure,
                taskId: run.taskID?.uuidString, taskTitle: task?.title,
                taskLink: task.map { SessionToolText.link(title: $0.title, taskID: $0.id) })
        }
        return .text(SessionToolText.json(ScheduleToolRuns(
            scheduleId: schedule.id.uuidString, totalRuns: schedule.state.runs.count, runs: Array(runs))))
    }

    struct ScheduleToolEntry: Encodable, Equatable {
        var scheduleId: String
        var name: String
        var schedule: String
        var cronExpression: String?
        var fireAt: String?
        var enabled: Bool
        var nextRunAt: String?
        var lastRunAt: String?
        var waitingFor: String?
        var stoppedBecause: String?
        var eachRun: String
        var continuesTaskId: String?
        var harness: String
        var folder: String?
        var project: String?
        var useWorktree: Bool?
        var nestedUnderTaskId: String?
        var model: String?
        var effort: String?
        var permissionMode: String?
        var prompt: String?
    }

    struct ScheduleToolListing: Encodable, Equatable {
        var scheduledTasks: [ScheduleToolEntry]
        var finishedNotListed: Int?
        var note: String?
    }

    struct ScheduleToolRun: Encodable, Equatable {
        var at: String
        var scheduledFor: String?
        var trigger: String
        var outcome: String
        var skipReason: String?
        var failure: String?
        var taskId: String?
        var taskTitle: String?
        var taskLink: String?
    }

    struct ScheduleToolRuns: Encodable, Equatable {
        var scheduleId: String
        var totalRuns: Int
        var runs: [ScheduleToolRun]
    }

    func scheduleToolEntry(_ schedule: ScheduledTask, promptLength: Int? = nil) -> ScheduleToolEntry {
        let destination = schedule.destination
        let calendar = scheduledTasks.calendar()
        var fireAt: String?
        if case let .once(moment) = schedule.trigger { fireAt = scheduleToolISO(moment) }
        let isNew = destination.mode == .newTask
        return ScheduleToolEntry(
            scheduleId: schedule.id.uuidString, name: schedule.name,
            schedule: ScheduleToolText.summary(schedule.trigger, calendar: calendar),
            cronExpression: ScheduleToolText.cronExpression(schedule.trigger, calendar: calendar), fireAt: fireAt,
            enabled: schedule.isEnabled,
            nextRunAt: scheduledTasks.nextRun(of: schedule).map(scheduleToolISO),
            lastRunAt: schedule.state.lastRunAt.map(scheduleToolISO),
            waitingFor: schedule.state.wait.map { $0.reason == .network ? "the network" : "the drive of its folder" },
            stoppedBecause: Self.stopWords(schedule),
            eachRun: isNew ? "new task" : "continues a task",
            continuesTaskId: isNew ? nil : destination.targetTaskID?.uuidString,
            harness: destination.harness.rawValue,
            folder: isNew ? destination.workspacePath.map { PathRules.current.nativePath($0) } ?? "(a new chat folder)" : nil,
            project: isNew ? projects.project(id: destination.projectID)?.name : nil,
            useWorktree: isNew && destination.workspacePath != nil ? destination.startsInNewWorktree : nil,
            nestedUnderTaskId: isNew ? destination.parentTaskID?.uuidString : nil,
            model: isNew ? destination.modelChoice?.model : nil,
            effort: isNew ? destination.modelChoice?.effort : nil,
            permissionMode: isNew
                ? (destination.modelChoice ?? NewTaskModelChoice(model: nil)).toolPermission(for: destination.harness) : nil,
            prompt: promptLength.map { schedule.prompt.count > $0 ? String(schedule.prompt.prefix($0)) + "…" : schedule.prompt }
                ?? schedule.prompt)
    }

    func scheduleToolSummary(_ schedule: ScheduledTask) -> String {
        let calendar = scheduledTasks.calendar()
        let destination = schedule.destination
        var lines: [String] = []
        if case let .once(moment) = schedule.trigger {
            lines.append("**Will run once at:** \(scheduleToolISO(moment))")
        } else {
            lines.append("**Schedule:** \(ScheduleToolText.summary(schedule.trigger, calendar: calendar))")
        }
        if let stopped = Self.stopWords(schedule) {
            lines.append("**Off:** \(stopped)")
        } else if !schedule.isEnabled {
            lines.append("**Paused**")
        } else if let next = scheduledTasks.nextRun(of: schedule), !schedule.trigger.isOnce {
            lines.append("**Next run:** \(scheduleToolISO(next))")
        }
        switch destination.mode {
        case .continueTask:
            let title = destination.targetTaskID.flatMap { id in store.sessions.first { $0.id == id }?.title }
            lines.append("**Each run:** the next message of task \(destination.targetTaskID?.uuidString ?? "")"
                + (title.map { " (\(ScheduleToolCatalog.oneLine($0)))" } ?? ""))
        case .newTask:
            var place = destination.workspacePath.map { "in \($0)" } ?? "in a new chat folder"
            if destination.startsInNewWorktree { place += ", in a new worktree" }
            var words = "a new \(destination.harness.displayName) task \(place)"
            if let model = destination.modelChoice?.model { words += ", on \(model)" }
            if Self.permissionKey(for: destination.harness) != nil {
                let mode = (destination.modelChoice ?? NewTaskModelChoice(model: nil)).toolPermission(for: destination.harness)
                words += mode.map { ", in \($0) mode" } ?? ", in the default permission mode"
            }
            words += destination.parentTaskID.map { ", nested under task \($0.uuidString)" } ?? ", as a top-level task"
            lines.append("**Each run:** \(words)")
        }
        lines.append("")
        lines.append("It runs while Yardlet is open; a run missed while Yardlet was closed runs once when it opens "
            + "again, within \(Int(ScheduleRunPolicy.catchUpWindow / 86_400)) days. The person changes, pauses or "
            + "deletes it in Scheduled tasks in Yardlet's sidebar.")
        return lines.joined(separator: "\n")
    }

    private static func stopWords(_ schedule: ScheduledTask) -> String? {
        switch schedule.state.stopReason {
        case .repeatedFailures?: "its runs failed to start \(ScheduleRunPolicy.failureLimit) times in a row"
        case .finished?: "it ran once"
        case .expired? where schedule.wasCutOff: "Yardlet closed while its run was starting, so it may not have run"
        case .expired?: "its time passed while it could not run"
        case nil: nil
        }
    }

    func scheduleToolISO(_ date: Date) -> String {
        ScheduleToolText.iso(date, calendar: scheduledTasks.calendar())
    }

    private func scheduleForTool(_ arguments: JSONValue) -> Result<ScheduledTask, SessionToolError> {
        let key = ScheduleToolCatalog.Key.scheduleID
        guard let reference = arguments[key]?.stringValue?.trimmingCharacters(in: .whitespaces),
              !reference.isEmpty else {
            return .failure(SessionToolError(message: "\(key) is required."))
        }
        guard let id = UUID(uuidString: reference), let schedule = scheduledTasks.schedule(id: id) else {
            return .failure(SessionToolError(
                message: "scheduled task \(reference) not found; list_scheduled_tasks gives the ids."))
        }
        return .success(schedule)
    }

    func scheduleToolTrigger(_ arguments: JSONValue, now: Date) -> Result<ScheduleTrigger?, SessionToolError> {
        typealias Key = ScheduleToolCatalog.Key
        let cron = arguments[Key.cronExpression]?.stringValue?.trimmingCharacters(in: .whitespaces)
        let fireAt = arguments[Key.fireAt]?.stringValue?.trimmingCharacters(in: .whitespaces)
        let calendar = scheduledTasks.calendar()
        switch (cron.flatMap { $0.isEmpty ? nil : $0 }, fireAt.flatMap { $0.isEmpty ? nil : $0 }) {
        case (nil, nil):
            return .success(nil)
        case (_?, _?):
            return .failure(SessionToolError(
                message: "give either cronExpression (repeating) or fireAt (one run), not both."))
        case let (cron?, nil):
            guard let trigger = OtherAppScheduleImport.cronTrigger(cron, calendar: calendar) else {
                return .failure(SessionToolError(message: ScheduleToolCatalog.unsupportedCron(cron)))
            }
            return .success(trigger)
        case let (nil, text?):
            guard let moment = ScheduleToolText.moment(text, calendar: calendar) else {
                return .failure(SessionToolError(message: "invalid fireAt \"\(text)\": give an ISO 8601 time "
                    + "such as \"2026-10-18T09:00:00+09:00\"."))
            }
            guard moment > now else {
                return .failure(SessionToolError(message: "fireAt must be in the future; \"\(text)\" is "
                    + "\(scheduleToolISO(moment)) and it is now \(scheduleToolISO(now))."))
            }
            return .success(.once(moment))
        }
    }

    func scheduleToolDestination(_ arguments: JSONValue, caller: SessionToolCaller,
                                 base: ScheduleDestination?) async -> Result<ScheduleDestination, SessionToolError> {
        typealias Key = ScheduleToolCatalog.Key
        let host = store.sessions.first { $0.id == caller.hostTaskID }
        if let reference = arguments[Key.continueTaskID]?.stringValue?.trimmingCharacters(in: .whitespaces),
           !reference.isEmpty {
            let target: SessionRecord
            switch await sessionToolTask(reference, caller: caller) {
            case let .success(found): target = found
            case let .failure(error): return .failure(error)
            }
            for key in [Key.harness, Key.project, Key.chat, Key.model, Key.effort, Key.permissionMode, Key.useWorktree,
                        Key.topLevel] where arguments[key] != nil {
                return .failure(SessionToolError(message: "\(key) is for a new task each run; a run that "
                    + "continues a task uses that task's own."))
            }
            var destination = ScheduleDestination(mode: .continueTask, harness: target.harness)
            destination.targetTaskID = target.id
            return .success(destination)
        }

        let fallbackHarness = base.flatMap { $0.mode == .newTask ? $0.harness : nil } ?? caller.harness
        let harness: HarnessKind
        switch sessionToolHarness(arguments[Key.harness], default: fallbackHarness) {
        case let .success(value): harness = value
        case let .failure(error): return .failure(error)
        }
        let keepsBase = base?.mode == .newTask
        var destination = keepsBase ? base! : ScheduleDestination(harness: harness)
        let harnessChanged = keepsBase && destination.harness != harness
        destination.mode = .newTask
        destination.targetTaskID = nil
        destination.harness = harness

        let chat = Self.bool(arguments[Key.chat])
        if let place = arguments[Key.project]?.stringValue, !place.trimmingCharacters(in: .whitespaces).isEmpty {
            guard chat != true else {
                return .failure(SessionToolError(message: "chat starts each run with no project, so it takes no project."))
            }
            switch sessionToolPlace(place, caller: caller) {
            case let .success(value):
                destination.workspacePath = ProjectSidebarPresentation.normalizedPath(for: value.folder)
                destination.projectID = value.project?.id
            case let .failure(error): return .failure(error)
            }
        } else if chat == true {
            destination.workspacePath = nil
            destination.projectID = nil
            destination.startsInNewWorktree = false
        } else if !keepsBase || (chat == false && destination.workspacePath == nil) {
            let folder = host?.originWorkspaceURL ?? caller.workspaceURL
            destination.workspacePath = ProjectSidebarPresentation.normalizedPath(for: folder)
            destination.projectID = caller.projectID
        }
        if let worktree = Self.bool(arguments[Key.useWorktree]) {
            guard destination.workspacePath != nil || !worktree else {
                return .failure(SessionToolError(message: "a chat has no repository for a worktree."))
            }
            destination.startsInNewWorktree = worktree
        }

        if !keepsBase || harnessChanged {
            if let host, host.harness == harness {
                destination.accountID = host.connection?.id ?? AccountChoice.nativeID(for: harness)
            } else {
                destination.accountID = nil
            }
        }

        var choice = (keepsBase && !harnessChanged ? destination.modelChoice : nil) ?? NewTaskModelChoice(model: nil)
        if !keepsBase || harnessChanged {
            choice.permissionMode = Self.permissionKey(for: harness).flatMap { key in
                (harness == .claudeCode ? host.flatMap(Self.unaskedPermissionMode) : nil)
                    ?? Self.permissionOptions(for: harness, level: caller.permission)[key]
            }
        }
        if let model = arguments[Key.model]?.stringValue?.trimmingCharacters(in: .whitespaces) {
            choice.model = model.isEmpty ? nil : model
        }
        if let effort = arguments[Key.effort]?.stringValue?.trimmingCharacters(in: .whitespaces) {
            choice.effort = effort.isEmpty ? nil : effort
        }
        if let mode = arguments[Key.permissionMode]?.stringValue?.trimmingCharacters(in: .whitespaces) {
            switch sessionToolPermission(mode, harness: harness, caller: caller, subject: "each run",
                                         personChooses: "Scheduled tasks") {
            case let .success(value): choice.permissionMode = value
            case let .failure(error): return .failure(error)
            }
        }
        if harness == .codex, choice.model == nil, choice.effort != nil {
            return .failure(SessionToolError(message: "Codex takes an effort only with its model."))
        }
        let hasChoice = choice.model != nil || choice.effort != nil || choice.permissionMode != nil
        if hasChoice, choice.providerOptions(for: harness).isEmpty {
            return .failure(SessionToolError(
                message: "Yardlet does not choose a model or permission mode for \(harness.displayName) here."))
        }
        destination.modelChoice = hasChoice ? choice : nil
        if !keepsBase, let profiles = scheduledTasks.browserProfiles {
            switch profiles.effectiveChoice(for: caller.hostTaskID) {
            case .shared: break
            case .temporary: destination.browserProfile = "temporary"
            case .named(let id): destination.browserProfile = id.uuidString
            }
        }
        if let topLevel = Self.bool(arguments[Key.topLevel]) {
            destination.parentTaskID = topLevel ? nil : caller.hostTaskID
        } else if !keepsBase {
            destination.parentTaskID = caller.hostTaskID
        }
        return .success(destination)
    }
}

extension AppModel {
    func scheduleModeCeiling(_ caller: SessionToolCaller) -> Int {
        let own = sessionToolCallerOptions(caller)
        if caller.harness == .claudeCode, let own {
            return ClaudePermissionMode.freedom(own[ClaudeLaunchOption.permissionMode])
        }
        let ceiling = Self.freedom(of: caller.permission)
        if caller.harness == .codex, caller.permission != .readOnly, let own,
           case let location = CodexRunLocation.restored(from: own), location != .custom {
            return max(ceiling, location.freedom)
        }
        if caller.harness == .antigravityCLI, caller.permission != .readOnly, let own {
            return max(ceiling, AntigravityPermissionMode.freedom(AntigravityPermissionMode.saved(in: own)))
        }
        return ceiling
    }

    func scheduleCardTask(_ id: UUID) -> ScheduleToolApproval.ContinuedTask? {
        guard let session = store.sessions.first(where: { $0.id == id }) else { return nil }
        let mode = session.harness == .antigravityCLI ? AntigravityPermissionMode.saved(in: session.providerOptions)
            : Self.permissionKey(for: session.harness).flatMap { session.providerOptions[$0] }
        return ScheduleToolApproval.ContinuedTask(
            title: session.title,
            mode: ScheduleNameDirectory.modeName(NewTaskModelChoice(model: nil, permissionMode: mode), harness: session.harness))
    }

    static func freedom(of level: TaskPermissionLevel) -> Int {
        switch level {
        case .readOnly: ClaudePermissionMode.freedom(ClaudePermissionMode.plan)
        case .standard: ClaudePermissionMode.freedom(ClaudePermissionMode.acceptEdits)
        case .elevated: ClaudePermissionMode.freedom(ClaudePermissionMode.bypassPermissions)
        }
    }
}

private extension ScheduleTrigger {
    var isOnce: Bool {
        if case .once = self { return true }
        return false
    }
}

enum ScheduleToolText {
    static func summary(_ trigger: ScheduleTrigger, calendar: Calendar) -> String {
        let names = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
        func days(_ set: Set<ScheduleWeekday>) -> String {
            set.sorted().map { names[$0.rawValue - 1] }.joined(separator: ", ")
        }
        func times(_ list: [ScheduleTime]) -> String {
            ScheduleTime.ordered(list).map(\.text).joined(separator: ", ")
        }
        switch trigger {
        case let .daily(list):
            return "every day at \(times(list))"
        case let .weekly(set, list):
            if set == ScheduleWeekday.weekdays { return "weekdays at \(times(list))" }
            return "every \(days(set)) at \(times(list))"
        case let .interval(hours, _, set):
            let every = hours == 1 ? "every hour" : "every \(hours) hours"
            return set.isEmpty || set == ScheduleWeekday.everyDay ? every : "\(every) on \(days(set))"
        case let .once(moment):
            return "once at \(iso(moment, calendar: calendar))"
        }
    }

    static func cronExpression(_ trigger: ScheduleTrigger, calendar: Calendar) -> String? {
        func dayField(_ set: Set<ScheduleWeekday>) -> String {
            set.isEmpty || set == ScheduleWeekday.everyDay
                ? "*" : set.sorted().map { String($0.rawValue - 1) }.joined(separator: ",")
        }
        func timeFields(_ list: [ScheduleTime]) -> String? {
            let times = ScheduleTime.ordered(list)
            guard let minute = times.first?.minute, times.allSatisfy({ $0.minute == minute }) else { return nil }
            return "\(minute) \(times.map { String($0.hour) }.joined(separator: ","))"
        }
        switch trigger {
        case let .daily(list):
            return timeFields(list).map { "\($0) * * *" }
        case let .weekly(set, list):
            return timeFields(list).map { "\($0) * * \(dayField(set))" }
        case let .interval(hours, anchor, set):
            let parts = calendar.dateComponents([.hour, .minute], from: anchor)
            guard 24 % hours == 0, let hour = parts.hour, let minute = parts.minute, hour % hours == 0 else { return nil }
            return "\(minute) \(hours == 1 ? "*" : "*/\(hours)") * * \(dayField(set))"
        case .once:
            return nil
        }
    }

    private final class FormatterCache: @unchecked Sendable {
        static let shared = FormatterCache()

        private struct LocalKey: Hashable {
            let calendarIdentifier: Calendar.Identifier
            let timeZone: TimeZone
        }

        private static let maxCachedTimeZones = 16
        private static let localFormats = [
            "yyyy-MM-dd'T'HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm"
        ]

        private let lock = NSLock()
        private var isoByTimeZone: [TimeZone: ISO8601DateFormatter] = [:]
        private lazy var parseWithOffset: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime]
            return formatter
        }()
        private lazy var parseWithFractional: ISO8601DateFormatter = {
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return formatter
        }()
        private var localParsers: [LocalKey: [DateFormatter]] = [:]

        private static func resolvedTimeZone(_ timeZone: TimeZone) -> TimeZone {
            timeZone == .autoupdatingCurrent ? (TimeZone(identifier: timeZone.identifier) ?? timeZone) : timeZone
        }

        func formatISO(_ date: Date, timeZone: TimeZone) -> String {
            let key = Self.resolvedTimeZone(timeZone)
            lock.lock()
            defer { lock.unlock() }
            let formatter: ISO8601DateFormatter
            if let cached = isoByTimeZone[key] {
                formatter = cached
            } else {
                if isoByTimeZone.count >= Self.maxCachedTimeZones {
                    isoByTimeZone.removeAll(keepingCapacity: true)
                }
                let created = ISO8601DateFormatter()
                created.formatOptions = [.withInternetDateTime]
                created.timeZone = key
                isoByTimeZone[key] = created
                formatter = created
            }
            return formatter.string(from: date)
        }

        func parseMoment(_ text: String, calendar: Calendar) -> Date? {
            let zone = Self.resolvedTimeZone(calendar.timeZone)
            let localKey = LocalKey(calendarIdentifier: calendar.identifier, timeZone: zone)
            lock.lock()
            defer { lock.unlock() }
            if let date = parseWithOffset.date(from: text) { return date }
            if let date = parseWithFractional.date(from: text) { return date }
            let formatters: [DateFormatter]
            if let cached = localParsers[localKey] {
                formatters = cached
            } else {
                if localParsers.count >= Self.maxCachedTimeZones {
                    localParsers.removeAll(keepingCapacity: true)
                }
                var localCalendar = Calendar(identifier: calendar.identifier)
                localCalendar.timeZone = zone
                let posix = Locale(identifier: "en_US_POSIX")
                let created = Self.localFormats.map { format -> DateFormatter in
                    let formatter = DateFormatter()
                    formatter.calendar = localCalendar
                    formatter.timeZone = zone
                    formatter.locale = posix
                    formatter.dateFormat = format
                    return formatter
                }
                localParsers[localKey] = created
                formatters = created
            }
            for formatter in formatters {
                if let date = formatter.date(from: text) { return date }
            }
            return nil
        }
    }

    static func iso(_ date: Date, calendar: Calendar) -> String {
        FormatterCache.shared.formatISO(date, timeZone: calendar.timeZone)
    }

    static func moment(_ text: String, calendar: Calendar) -> Date? {
        FormatterCache.shared.parseMoment(text, calendar: calendar)
    }
}
