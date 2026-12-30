import Foundation
import Observation

enum ScheduleStartResult: Equatable, Sendable {
    case started(taskID: UUID, account: AccountAssignment? = nil)
    case failed(String, taskID: UUID? = nil)
    case offline(String, taskID: UUID? = nil)
    case cancelled
}

@MainActor
protocol ScheduleDueSource: AnyObject {
    func nextLook(now: Date, calendar: Calendar) -> Date?
    func runDue(now: Date, calendar: Calendar) async
}

@MainActor
@Observable
final class ScheduledTaskCenter {
    private(set) var schedules: [ScheduledTask]
    private(set) var startingIDs: Set<UUID> = []
    private struct Starting {
        let slot: Date
        let updatedAt: Date
    }

    @ObservationIgnored private var startingSlots: [UUID: Starting] = [:]
    private(set) var lastCheck = Date()
    private(set) var continuingByTaskID: [UUID: [ScheduledTask]] = [:]

    var displayNow: Date {
        _ = lastCheck
        return now()
    }

    @ObservationIgnored var now: () -> Date = Date.init
    @ObservationIgnored var calendar: () -> Calendar = { Calendar.autoupdatingCurrent }
    @ObservationIgnored var start: ((ScheduledTask, ScheduledTaskRun.Trigger, Date?) async -> ScheduleStartResult)?
    @ObservationIgnored var busyReason: ((ScheduledTask) -> ScheduledTaskRun.SkipReason?)?
    @ObservationIgnored var waitReason: ((ScheduledTask) async -> ScheduleWait.Reason?)?
    @ObservationIgnored var turnsChanged: (() -> Void)?
    @ObservationIgnored var browserProfiles: BrowserTaskProfiles?
    @ObservationIgnored var checkInterval: Duration = .seconds(60)
    @ObservationIgnored var settlingAfterWake: Duration = .seconds(15)
    @ObservationIgnored var timeAsleep: () -> Duration = SleepClock.timeAsleep

    @ObservationIgnored private let repository: any ScheduledTaskRepository
    private struct RunningTurn {
        let scheduleID: UUID
        let start: Date
        var runID: UUID?
        var endedAt: Date?
        var ending: ScheduledTaskRun.Ending?
    }

    @ObservationIgnored private var runningTurns: [UUID: RunningTurn] = [:]
    @ObservationIgnored private var dueSources: [any ScheduleDueSource] = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private var sleeper: Task<Void, Never>?
    @ObservationIgnored private var isUnread = false
    @ObservationIgnored private var isAsleep = false
    @ObservationIgnored private var looksAgain = false
    @ObservationIgnored private var settlesUntil: SuspendingClock.Instant?
    @ObservationIgnored private var asleepAtLastLook: Duration?

    init(repository: any ScheduledTaskRepository = InMemoryScheduledTaskRepository()) {
        self.repository = repository
        let read = Result { try repository.load()?.schedules ?? [] }
        schedules = (try? read.get()) ?? []
        ScheduleNameDirectory.shared.update(schedules)
        indexContinuing()
        if case .failure = read {
            isUnread = true
            takeSavedLater()
        }
    }

    private func takeSavedLater() {
        let repository = repository
        Task { [weak self] in
            await repository.waitUntilReadable()
            self?.takeSaved()
        }
    }

    private func takeSaved() {
        guard isUnread else { return }
        guard let saved = try? Result(catching: { try repository.load()?.schedules ?? [] }).get() else {
            return takeSavedLater()
        }
        isUnread = false
        let added = schedules
        schedules = saved + added
        if added.isEmpty { schedulesChanged() } else { persist() }
    }

    func isRunningScheduledTurn(in taskID: UUID) -> Bool {
        guard let turn = runningTurns[taskID] else { return false }
        return turn.endedAt == nil
    }

    func schedule(id: UUID) -> ScheduledTask? {
        schedules.first { $0.id == id }
    }

    func schedule(startedTask taskID: UUID) -> ScheduledTask? {
        schedules.first { $0.startedTask(taskID) }
    }

    func schedules(continuing taskID: UUID) -> [ScheduledTask] {
        continuingByTaskID[taskID] ?? []
    }

    var scheduledTaskIDs: Set<UUID> {
        Set(schedules.flatMap { schedule in
            schedule.state.runs.compactMap { run in schedule.startedNewTask(run) ? run.taskID : nil }
        })
    }

    static let turnEndGrace: TimeInterval = 2

    func turns(inTasks taskIDs: Set<UUID>, turnStarts: [UUID: Date] = [:]) -> [UUID: [ScheduledTurn]] {
        guard !taskIDs.isEmpty else { return [:] }
        var turns: [UUID: [ScheduledTurn]] = [:]
        for schedule in schedules {
            for run in schedule.state.runs where run.outcome == .started {
                guard let taskID = run.taskID, taskIDs.contains(taskID),
                      run.endedAt != nil || runningTurns[taskID]?.runID == run.id else { continue }
                turns[taskID, default: []].append(ScheduledTurn(scheduleID: schedule.id, start: run.at, end: run.endedAt))
            }
        }
        for (taskID, turn) in runningTurns where turn.runID == nil && taskIDs.contains(taskID) {
            turns[taskID, default: []].append(ScheduledTurn(scheduleID: turn.scheduleID, start: turn.start, end: turn.endedAt))
        }
        for (taskID, list) in turns {
            turns[taskID] = list.map { turn in
                guard let end = turn.end else { return turn }
                var until = end.addingTimeInterval(Self.turnEndGrace)
                for later in list where later.start >= end { until = min(until, later.start) }
                if let started = turnStarts[taskID], started > end { until = min(until, started) }
                var late = turn
                late.lateness = max(0, until.timeIntervalSince(end))
                return late
            }
        }
        return turns
    }

    func runTurnStarted(for scheduleID: UUID, in taskID: UUID) {
        runningTurns[taskID] = RunningTurn(scheduleID: scheduleID, start: now())
        turnsChanged?()
    }

    @discardableResult
    func turnEnded(in taskID: UUID, at date: Date, as ending: ScheduledTaskRun.Ending? = nil) -> Bool {
        guard var turn = runningTurns[taskID], turn.endedAt == nil else { return false }
        guard let runID = turn.runID else {
            turn.endedAt = date
            turn.ending = ending
            runningTurns[taskID] = turn
            turnsChanged?()
            return true
        }
        runningTurns[taskID] = nil
        if let index = schedules.firstIndex(where: { $0.state.runs.contains { $0.id == runID } }),
           let run = schedules[index].state.runs.firstIndex(where: { $0.id == runID }) {
            schedules[index].state.runs[run].endedAt = date
            schedules[index].state.runs[run].ending = ending
            persist()
        }
        turnsChanged?()
        return true
    }

    var enabledCount: Int { schedules.filter(\.isEnabled).count }

    func nextRun(of schedule: ScheduledTask) -> Date? {
        ScheduleRunPolicy.nextRun(of: schedule, now: now(), calendar: calendar())
    }

    func create(_ schedule: ScheduledTask) {
        var schedule = schedule
        let now = now()
        schedule.createdAt = now
        schedule.updatedAt = now
        schedule.state = ScheduleRunState(scanFloor: now)
        schedules.append(schedule)
        persist()
    }

    func update(_ edited: ScheduledTask) {
        guard let index = schedules.firstIndex(where: { $0.id == edited.id }) else { return }
        schedules[index] = ScheduleRunPolicy.edit(schedules[index], to: edited, now: now())
        persist()
    }

    func save(_ edited: ScheduledTask, openedAs start: ScheduledTask) -> Bool {
        guard let present = schedule(id: start.id) else { return false }
        update(ScheduleRunPolicy.edited(edited, openedAs: start, over: present))
        return true
    }

    func delete(_ ids: Set<UUID>) {
        guard schedules.contains(where: { ids.contains($0.id) }) else { return }
        schedules.removeAll { ids.contains($0.id) }
        persist()
    }

    func moveAccount(_ accountID: String, to targetID: String) {
        guard schedules.contains(where: { $0.destination.accountID == accountID }) else { return }
        for index in schedules.indices where schedules[index].destination.accountID == accountID {
            schedules[index].destination.accountID = targetID
        }
        persist()
    }

    func setEnabled(_ enabled: Bool, for id: UUID) {
        guard let index = schedules.firstIndex(where: { $0.id == id }) else { return }
        schedules[index] = ScheduleRunPolicy.setEnabled(enabled, schedules[index], now: now())
        persist()
    }

    @discardableResult
    func add(imported: [ScheduledTask]) -> [ScheduledTask] {
        var origins = Set(schedules.compactMap(\.origin))
        var added: [ScheduledTask] = []
        let now = now()
        for var schedule in imported {
            guard let origin = schedule.origin, origins.insert(origin).inserted else { continue }
            let enabled = schedule.isEnabled
            schedule.createdAt = now
            schedule.updatedAt = now
            schedule.state = ScheduleRunState(scanFloor: now)
            if case let .once(moment) = schedule.trigger, moment <= now {
                schedule = ScheduleRunPolicy.expire(schedule, slot: moment)
            } else {
                schedule.isEnabled = enabled
            }
            schedules.append(schedule)
            added.append(schedule)
        }
        if !added.isEmpty { persist() }
        return added
    }

    func isImported(_ origin: ScheduleOrigin) -> Bool {
        schedules.contains { $0.origin == origin }
    }

    func runNow(_ id: UUID) async {
        guard let schedule = schedule(id: id), !startingIDs.contains(id) else { return }
        await execute(schedule, slot: nil, trigger: .manual)
    }

    func runForEvent(_ id: UUID, wake: EventWake) async -> Bool {
        guard let schedule = schedule(id: id), schedule.isEnabled, schedule.eventTriggers?.isEmpty == false,
              !startingIDs.contains(id), busyReason?(schedule) == nil else { return false }
        return await execute(schedule.startedByEvents(wake), slot: nil, trigger: .event)
    }

    func checkDue() async {
        let now = now()
        let calendar = calendar()
        lastCheck = now
        looksAgain = false
        if isAsleep || hasSlept() { computerWoke() }
        for id in schedules.map(\.id) {
            guard !Task.isCancelled else { return }
            guard !startingIDs.contains(id), let schedule = schedule(id: id) else { continue }
            switch ScheduleRunPolicy.decide(schedule, now: now, calendar: calendar) {
            case .wait:
                setWait(nil, for: schedule.id)
            case let .expire(slot):
                replace(ScheduleRunPolicy.expire(schedule, slot: slot))
            case .run:
                await runWhenReachable(schedule, calendar: calendar)
            }
        }
        for source in dueSources {
            guard !Task.isCancelled else { return }
            await source.runDue(now: self.now(), calendar: calendar)
        }
    }

    func addDueSource(_ source: any ScheduleDueSource) {
        guard !dueSources.contains(where: { $0 === source }) else { return }
        dueSources.append(source)
        sleeper?.cancel()
    }

    func removeDueSource(_ source: any ScheduleDueSource) {
        dueSources.removeAll { $0 === source }
    }

    func dueSourceChanged() {
        sleeper?.cancel()
    }

    private func runWhenReachable(_ due: ScheduledTask, calendar: Calendar) async {
        var asked = due
        while true {
            var reason = settlingLeft == nil ? await waitReason?(asked) : .network
            if isAsleep || hasSlept() { computerWoke() }
            if settlingLeft != nil { reason = .network }
            guard !Task.isCancelled, let current = schedule(id: asked.id) else { return }
            guard case let .run(slot, trigger) = ScheduleRunPolicy.decide(current, now: now(), calendar: calendar) else {
                return setWait(nil, for: asked.id)
            }
            guard current.updatedAt == asked.updatedAt else {
                asked = current
                continue
            }
            setWait(reason, for: asked.id)
            guard reason == nil, !startingIDs.contains(asked.id), let ready = schedule(id: asked.id) else { return }
            await execute(ready, slot: slot, trigger: trigger)
            return
        }
    }

    private func setWait(_ reason: ScheduleWait.Reason?, for id: UUID) {
        guard var current = schedule(id: id), current.state.wait?.reason != reason else { return }
        current.state.wait = reason.map { ScheduleWait(reason: $0, since: now()) }
        replace(current)
    }

    private var settlingLeft: Duration? {
        settlesUntil.map { SuspendingClock.now.duration(to: $0) }.flatMap { $0 > .zero ? $0 : nil }
    }

    private func hasSlept() -> Bool {
        let asleep = timeAsleep()
        defer { asleepAtLastLook = asleep }
        guard let before = asleepAtLastLook else { return false }
        return asleep - before > SleepClock.noticedSleep
    }

    func computerSleeps() {
        isAsleep = true
    }

    func computerWoke() {
        isAsleep = false
        asleepAtLastLook = timeAsleep()
        settlesUntil = SuspendingClock.now + settlingAfterWake
        for schedule in schedules { setWait(nil, for: schedule.id) }
        sleeper?.cancel()
    }

    func networkChanged() {
        if schedules.contains(where: { $0.state.wait != nil }) { sleeper?.cancel() }
    }

    func taskMayBeFree(_ id: UUID) {
        guard schedules(continuing: id).contains(where: { $0.isEnabled && Self.waitsForItsTask($0) }) else { return }
        looksAgain = true
        sleeper?.cancel()
    }

    private static func waitsForItsTask(_ schedule: ScheduledTask) -> Bool {
        schedule.state.runs.contains { $0.outcome == .deferred }
    }

    @discardableResult
    private func execute(_ schedule: ScheduledTask, slot: Date?, trigger: ScheduledTaskRun.Trigger) async -> Bool {
        if let reason = busyReason?(schedule) {
            holdOff(schedule, slot: slot, trigger: trigger, reason: reason)
            return false
        }
        guard let start else { return false }
        startingIDs.insert(schedule.id)
        startingSlots[schedule.id] = slot.map { Starting(slot: $0, updatedAt: schedule.updatedAt) }
        let at = now()
        let result = await start(schedule, trigger, slot)
        startingSlots[schedule.id] = nil
        startingIDs.remove(schedule.id)
        switch result {
        case let .started(taskID, account):
            var run = ScheduledTaskRun(slot: slot, at: at, trigger: trigger, outcome: .started, taskID: taskID,
                                       mode: schedule.destination.mode, account: account)
            if let turn = runningTurns[taskID], turn.scheduleID == schedule.id, turn.runID == nil {
                if let ended = turn.endedAt {
                    run.endedAt = ended
                    run.ending = turn.ending
                    runningTurns[taskID] = nil
                } else {
                    runningTurns[taskID]?.runID = run.id
                }
            }
            record(run, for: schedule.id)
            return true
        case let .failed(message, taskID):
            record(ScheduledTaskRun(slot: slot, at: at, trigger: trigger, outcome: .failed, failure: message,
                                    taskID: taskID), for: schedule.id)
            return false
        case let .offline(message, taskID):
            guard let current = self.schedule(id: schedule.id) else { return false }
            replace(ScheduleRunPolicy.holdOffline(
                ScheduledTaskRun(slot: slot, at: at, trigger: trigger, outcome: .skipped, skipReason: .offline,
                                 failure: message, taskID: taskID),
                in: current, claimedOver: schedule.state.lastSlot, now: now()))
            return false
        case .cancelled:
            guard !Task.isCancelled, let current = self.schedule(id: schedule.id), current.updatedAt == schedule.updatedAt,
                  let reason = busyReason?(current) else { return false }
            holdOff(current, slot: slot, trigger: trigger, reason: reason)
            return false
        }
    }

    private func holdOff(_ schedule: ScheduledTask, slot: Date?, trigger: ScheduledTaskRun.Trigger,
                         reason: ScheduledTaskRun.SkipReason) {
        if let slot, schedule.destination.mode == .continueTask, reason == .targetBusy {
            guard !schedule.state.runs.contains(where: { $0.outcome == .deferred }) else { return }
            if now() < ScheduleRunPolicy.deferralDeadline(of: schedule, slot: slot, calendar: calendar()) {
                record(ScheduledTaskRun(slot: slot, at: now(), trigger: trigger, outcome: .deferred), for: schedule.id)
                return
            }
            if case .once = schedule.trigger {
                record(ScheduledTaskRun(slot: slot, at: now(), trigger: trigger, outcome: .expired), for: schedule.id)
                if let current = self.schedule(id: schedule.id) {
                    replace(ScheduleRunPolicy.expire(current, slot: slot))
                }
                return
            }
        }
        record(ScheduledTaskRun(slot: slot, at: now(), trigger: trigger, outcome: .skipped, skipReason: reason),
               for: schedule.id)
    }

    func claimStartingSlot(of id: UUID) async -> Bool {
        guard var current = schedule(id: id) else { return false }
        let starting = startingSlots.removeValue(forKey: id)
        guard busyReason?(current) == nil else { return false }
        guard let starting else { return true }
        guard current.updatedAt == starting.updatedAt else { return false }
        let slot = starting.slot
        let unclaimed = current.state
        current.state.lastSlot = max(current.state.lastSlot ?? slot, slot)
        current.state.wait = nil
        current.state.runs.removeAll { $0.outcome == .deferred && $0.slot == slot }
        replace(current)
        await repository.settle()
        guard var kept = schedule(id: id) else { return false }
        guard Task.isCancelled || kept.updatedAt != starting.updatedAt || busyReason?(kept) != nil else { return true }
        if kept.state == current.state {
            let isEnabled = kept.isEnabled
            kept.state = unclaimed
            kept.isEnabled = true
            replace(ScheduleRunPolicy.setEnabled(isEnabled, kept, now: kept.updatedAt))
        }
        return false
    }

    private func record(_ run: ScheduledTaskRun, for id: UUID) {
        guard let current = schedule(id: id) else { return }
        replace(ScheduleRunPolicy.record(run, in: current))
    }

    private func replace(_ schedule: ScheduledTask) {
        guard let index = schedules.firstIndex(where: { $0.id == schedule.id }) else { return }
        schedules[index] = schedule
        persist()
    }

    private func persist() {
        if !isUnread { repository.save(ScheduleSnapshot(schedules: schedules)) }
        schedulesChanged()
    }

    private func schedulesChanged() {
        ScheduleNameDirectory.shared.update(schedules)
        indexContinuing()
        sleeper?.cancel()
    }

    private func indexContinuing() {
        var index: [UUID: [ScheduledTask]] = [:]
        for schedule in schedules where schedule.destination.mode == .continueTask {
            guard let target = schedule.destination.targetTaskID else { continue }
            index[target, default: []].append(schedule)
        }
        if index != continuingByTaskID { continuingByTaskID = index }
    }

    var isRunning: Bool { loop != nil }

    func startLoop() {
        guard loop == nil else { return }
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.checkDue()
                let delay = self.delayUntilNextLook()
                await self.sleep(for: delay)
            }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        sleeper?.cancel()
    }

    func delayUntilNextLook() -> Duration {
        guard !looksAgain else { return .milliseconds(10) }
        let now = now()
        let calendar = calendar()
        let longest = min(checkInterval, settlingLeft.map { $0 + .milliseconds(100) } ?? checkInterval)
        let next = (schedules.filter { $0.state.wait == nil }
            .compactMap { ScheduleRunPolicy.nextLook(at: $0, now: now, calendar: calendar) }
            + dueSources.compactMap { $0.nextLook(now: now, calendar: calendar) }).min()
        guard let next else { return longest }
        let seconds = max(1, next.timeIntervalSince(now) + 1)
        return min(longest, .milliseconds(Int(seconds * 1_000)))
    }

    private func sleep(for delay: Duration) async {
        let sleeper = Task { _ = try? await Task.sleep(for: delay) }
        self.sleeper = sleeper
        await sleeper.value
    }
}
