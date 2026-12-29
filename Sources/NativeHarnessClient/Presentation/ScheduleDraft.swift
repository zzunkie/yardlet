import Foundation

struct ScheduleAccountOption: Equatable, Identifiable {
    var id: String
    var title: String
}

extension ProviderConnectionStore {
    func scheduleAccounts(for harness: HarnessKind, saved: String?) -> [ScheduleAccountOption] {
        let offered = choices(for: [harness]).filter(\.canSelect).map { ScheduleAccountOption(id: $0.id, title: $0.title) }
        guard let saved = saved ?? selection[harness], !offered.contains(where: { $0.id == saved }) else { return offered }
        let known = choices(for: [harness], includingMoving: true).first { $0.id == saved }?.title
        return [ScheduleAccountOption(id: saved, title: known ?? L10n.string("Account unavailable"))] + offered
    }
}

struct ScheduleDraft: Equatable {
    enum Kind: String, CaseIterable, Identifiable {
        case daily, weekly, interval, once
        var id: String { rawValue }

        var title: String {
            switch self {
            case .daily: L10n.string("Daily")
            case .weekly: L10n.string("Weekly schedule")
            case .interval: L10n.string("Every few hours")
            case .once: L10n.string("Once")
            }
        }
    }

    enum Place: Hashable {
        case project(UUID)
        case folder(String)
        case chat
    }

    struct TimeRow: Identifiable, Equatable {
        let id: Int
        var time: ScheduleTime
    }

    var name = ""
    var prompt = ""
    var kind = Kind.daily
    private(set) var timeRows = [TimeRow(id: 0, time: ScheduleTime(hour: 9, minute: 0))]
    private var nextTimeRowID = 1
    var days = ScheduleWeekday.weekdays
    var intervalDays = ScheduleWeekday.everyDay
    var intervalHours = 1
    var intervalAnchor: Date?
    var onceAt: Date
    var mode = ScheduleDestination.Mode.newTask
    var targetTaskID: UUID?
    var harness: HarnessKind?
    var accountID: String?
    var modelChoice: NewTaskModelChoice?
    var place = Place.chat
    var startsInNewWorktree = false
    var parentTaskID: UUID?
    var browserProfile: String?

    func isWritten(over start: ScheduleDraft) -> Bool {
        var typed = self
        typed.harness = start.harness
        typed.accountID = start.accountID
        typed.modelChoice = start.modelChoice
        typed.startsInNewWorktree = start.startsInNewWorktree
        typed.browserProfile = start.browserProfile
        if timeRows.map(\.time) == start.timeRows.map(\.time) { typed.timeRows = start.timeRows }
        typed.nextTimeRowID = start.nextTimeRowID
        return typed != start
    }

    init(now: Date, calendar: Calendar = .autoupdatingCurrent, place: Place = .chat, harness: HarnessKind? = nil,
         accountID: String? = nil, modelChoice: NewTaskModelChoice? = nil, startsInNewWorktree: Bool = false) {
        let nextHour = calendar.nextDate(after: now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime) ?? now
        onceAt = nextHour
        self.place = place
        self.harness = harness
        self.accountID = accountID
        self.modelChoice = modelChoice
        self.startsInNewWorktree = startsInNewWorktree
    }

    @MainActor
    init(now: Date, like task: NewTaskDraft, in projects: ProjectStore, harnesses: [HarnessKind], accounts: [HarnessKind: String]) {
        let place: Place
        if let id = task.projectID, projects.project(id: id) != nil {
            place = .project(id)
        } else if let folder = task.workspaceURL {
            place = projects.project(containingRoot: folder).map { .project($0.id) }
                ?? .folder(ProjectSidebarPresentation.normalizedPath(for: folder))
        } else if task.startsChat {
            place = .chat
        } else {
            place = projects.projects.first { !$0.isHidden }.map { .project($0.id) } ?? .chat
        }
        let harness = task.harness.flatMap { harnesses.contains($0) ? $0 : nil } ?? harnesses.first
        var worktree = false
        if case let .project(id) = place { worktree = task.startsInNewWorktree(projectID: id) }
        self.init(now: now, place: place, harness: harness, accountID: harness.flatMap { accounts[$0] },
                  modelChoice: harness.flatMap { task.modelChoices[$0] }, startsInNewWorktree: worktree)
    }

    mutating func moveNew(to place: Place) {
        guard place != self.place else { return }
        self.place = place
        startsInNewWorktree = false
    }

    init(editing schedule: ScheduledTask, now: Date, calendar: Calendar = .autoupdatingCurrent) {
        self.init(now: now, calendar: calendar)
        name = schedule.name
        prompt = schedule.prompt
        switch schedule.trigger {
        case let .daily(times):
            kind = .daily
            self.times = times
        case let .weekly(days, times):
            kind = .weekly
            self.days = days
            self.times = times
        case let .interval(hours, anchor, days):
            kind = .interval
            intervalHours = hours
            intervalAnchor = anchor
            intervalDays = days.isEmpty ? ScheduleWeekday.everyDay : days
        case let .once(moment):
            kind = .once
            onceAt = moment
        }
        let destination = schedule.destination
        mode = destination.mode
        targetTaskID = destination.targetTaskID
        harness = destination.harness
        accountID = destination.accountID
        modelChoice = destination.modelChoice
        if let id = destination.projectID {
            place = .project(id)
        } else if let path = destination.workspacePath {
            place = .folder(path)
        } else {
            place = .chat
        }
        startsInNewWorktree = destination.startsInNewWorktree
        parentTaskID = destination.parentTaskID
        browserProfile = destination.browserProfile
    }

    var times: [ScheduleTime] {
        get { timeRows.map(\.time) }
        set {
            timeRows = newValue.enumerated().map { TimeRow(id: $0.offset, time: $0.element) }
            nextTimeRowID = newValue.count
        }
    }

    var nextTime: ScheduleTime? {
        guard times.count < ScheduleTrigger.maxTimes else { return nil }
        guard let latest = times.max() else { return ScheduleTime(hour: 9, minute: 0) }
        return (1...23).lazy.map { ScheduleTime(hour: (latest.hour + $0) % 24, minute: latest.minute) }
            .first { next in times.allSatisfy { $0.minutes(from: next) >= ScheduleTrigger.minutesBetweenTimes } }
    }

    mutating func addTime() {
        guard let next = nextTime else { return }
        timeRows.append(TimeRow(id: nextTimeRowID, time: next))
        nextTimeRowID += 1
    }

    mutating func removeTime(_ id: TimeRow.ID) {
        guard timeRows.count > 1 else { return }
        timeRows.removeAll { $0.id == id }
    }

    mutating func setTime(_ time: ScheduleTime, of id: TimeRow.ID) {
        guard let index = timeRows.firstIndex(where: { $0.id == id }) else { return }
        timeRows[index].time = time
    }

    func trigger(now: Date, calendar: Calendar = .autoupdatingCurrent) -> ScheduleTrigger {
        switch kind {
        case .daily:
            return .daily(ScheduleTime.ordered(times))
        case .weekly:
            let times = ScheduleTime.ordered(times)
            return days == ScheduleWeekday.everyDay ? .daily(times) : .weekly(days: days, times: times)
        case .interval:
            let anchor = intervalAnchor ?? calendar.startOfDay(for: now)
            return .interval(hours: intervalHours, anchor: anchor,
                             days: intervalDays == ScheduleWeekday.everyDay ? [] : intervalDays)
        case .once:
            return .once(onceAt)
        }
    }

    func problem(now: Date, calendar: Calendar = .autoupdatingCurrent) -> String? {
        if prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return L10n.string("Write what each run asks.") }
        switch mode {
        case .newTask:
            if harness == nil { return L10n.string("Choose a harness.") }
        case .continueTask:
            if targetTaskID == nil { return L10n.string("Choose the task to continue.") }
        }
        switch kind {
        case .weekly where days.isEmpty, .interval where intervalDays.isEmpty:
            return L10n.string("Choose at least one day.")
        case .daily where times.isEmpty, .weekly where times.isEmpty:
            return L10n.string("Choose a time.")
        case .daily where !ScheduleTrigger.timesAreValid(times), .weekly where !ScheduleTrigger.timesAreValid(times),
             .interval where !ScheduleTrigger.intervalHours.contains(intervalHours):
            return L10n.string("Schedules run at most once an hour.")
        case .once where onceAt <= now:
            return L10n.string("Choose a time that has not passed.")
        default:
            return nil
        }
    }

    func nextRun(now: Date, calendar: Calendar = .autoupdatingCurrent) -> Date? {
        trigger(now: now, calendar: calendar).nextSlot(after: now, calendar: calendar)
    }

    static func projects(_ all: [Project], for existing: ScheduledTask?) -> [Project] {
        all.filter { !$0.isHidden || $0.id == existing?.destination.projectID }
    }

    private static func keptPath(of existing: ScheduledTask?, in id: UUID, project: Project?) -> String? {
        guard let destination = existing?.destination, destination.projectID == id, let folder = destination.workspaceURL,
              project?.roots.contains(where: { PathRules.current.isInside(folder, folder: $0) }) != false else { return nil }
        return destination.workspacePath
    }

    func schedule(projects: [Project], existing: ScheduledTask?, now: Date,
                  calendar: Calendar = .autoupdatingCurrent, targetHarness: HarnessKind? = nil) -> ScheduledTask {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        var destination = ScheduleDestination(mode: mode, harness: targetHarness ?? harness ?? .claudeCode)
        switch mode {
        case .continueTask:
            destination.targetTaskID = targetTaskID
        case .newTask:
            destination.accountID = accountID
            destination.modelChoice = modelChoice
            destination.parentTaskID = parentTaskID
            switch place {
            case let .project(id):
                let project = projects.first { $0.id == id }
                destination.projectID = id
                destination.workspacePath = Self.keptPath(of: existing, in: id, project: project)
                    ?? project.map { ProjectSidebarPresentation.normalizedPath(for: $0.primaryRoot) }
            case let .folder(path):
                destination.workspacePath = path
            case .chat:
                break
            }
            destination.startsInNewWorktree = destination.workspacePath != nil && startsInNewWorktree
            destination.browserProfile = browserProfile
        }
        var schedule = existing ?? ScheduledTask(name: "", prompt: "", trigger: trigger(now: now, calendar: calendar),
                                                 destination: destination, createdAt: now)
        schedule.name = trimmedName.isEmpty ? SessionTitleProjection.provisionalTitle(from: prompt) : trimmedName
        if schedule.prompt != prompt { schedule.agentTaskID = nil }
        schedule.prompt = prompt
        schedule.trigger = trigger(now: now, calendar: calendar)
        schedule.destination = destination
        return schedule
    }
}
