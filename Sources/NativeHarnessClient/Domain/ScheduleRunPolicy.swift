import Foundation

enum ScheduleRunPolicy {
    static let busyDeferralWindow: TimeInterval = 24 * 3_600
    static let catchUpWindow: TimeInterval = 7 * 24 * 3_600
    static let onTimeTolerance: TimeInterval = 120
    static let failureLimit = 3
    static let offlineRetryLimit = 3
    static let localModelNetworkWait: TimeInterval = 600
    private static let modelHostingHarnesses: Set<HarnessKind> = [.openCode, .pi]
    private static let localModelProviders: Set<String> = ["ollama", "lmstudio", "llama.cpp", "llamacpp", "llama-cpp", "vllm", "mlx"]
    static let runHistoryLimit = 50

    enum Decision: Equatable, Sendable {
        case wait(next: Date?)
        case run(slot: Date, trigger: ScheduledTaskRun.Trigger)
        case expire(slot: Date)
    }

    static func decide(_ schedule: ScheduledTask, now: Date, calendar: Calendar) -> Decision {
        guard schedule.isEnabled else { return .wait(next: nil) }
        let state = schedule.state
        if let pending = state.runs.first(where: { $0.outcome == .deferred }), let slot = pending.slot {
            return now >= deferralDeadline(of: schedule, slot: slot, calendar: calendar)
                ? .expire(slot: slot) : .run(slot: slot, trigger: .missed)
        }
        return decide(schedule.trigger, scanFloor: state.scanFloor, lastSlot: state.lastSlot, now: now, calendar: calendar)
    }

    static func decide(_ trigger: ScheduleTrigger, scanFloor: Date, lastSlot: Date?, now: Date,
                       calendar: Calendar) -> Decision {
        let floor = max(lastSlot ?? .distantPast, scanFloor, now.addingTimeInterval(-catchUpWindow))
        if let slot = trigger.latestSlot(after: floor, notAfter: now, calendar: calendar) {
            return .run(slot: slot, trigger: now.timeIntervalSince(slot) > onTimeTolerance ? .missed : .scheduled)
        }
        if case let .once(moment) = trigger, moment <= now {
            return .expire(slot: moment)
        }
        return .wait(next: trigger.nextSlot(after: now, calendar: calendar))
    }

    static func nextRun(of schedule: ScheduledTask, now: Date, calendar: Calendar) -> Date? {
        switch decide(schedule, now: now, calendar: calendar) {
        case let .wait(next): next
        case .run: now
        case let .expire(slot):
            schedule.trigger.isRecurring ? nextRun(of: expire(schedule, slot: slot), now: now, calendar: calendar) : nil
        }
    }

    static func nextLook(at schedule: ScheduledTask, now: Date, calendar: Calendar) -> Date? {
        guard schedule.isEnabled, let slot = schedule.state.runs.first(where: { $0.outcome == .deferred })?.slot else {
            return nextRun(of: schedule, now: now, calendar: calendar)
        }
        return deferralDeadline(of: schedule, slot: slot, calendar: calendar)
    }

    static func waitsForNetwork(_ schedule: ScheduledTask, harness: HarnessKind, model: String?, now: Date) -> Bool {
        guard modelHostingHarnesses.contains(harness) else { return true }
        if let provider = model?.split(separator: "/").first, localModelProviders.contains(provider.lowercased()) { return false }
        guard schedule.trigger.isRecurring, let wait = schedule.state.wait, wait.reason == .network else { return true }
        return now.timeIntervalSince(wait.since) < localModelNetworkWait
    }

    static func deferralDeadline(of schedule: ScheduledTask, slot: Date, calendar: Calendar) -> Date {
        let window = slot.addingTimeInterval(busyDeferralWindow)
        guard schedule.trigger.isRecurring, let next = schedule.trigger.nextSlot(after: slot, calendar: calendar) else {
            return window
        }
        return min(window, next)
    }

    static func record(_ run: ScheduledTaskRun, in schedule: ScheduledTask) -> ScheduledTask {
        var schedule = schedule
        var state = schedule.state
        if let index = state.runs.firstIndex(where: { $0.outcome == .deferred && $0.slot == run.slot }) {
            state.runs.remove(at: index)
        }
        state.wait = nil
        if let slot = run.slot, run.outcome != .deferred { state.lastSlot = max(state.lastSlot ?? slot, slot) }
        if run.outcome == .started || run.outcome == .failed { state.lastRunAt = run.at }
        state.runs.insert(run, at: 0)
        while state.runs.count > runHistoryLimit,
              let index = state.runs.lastIndex(where: { $0.outcome != .deferred }) {
            state.runs.remove(at: index)
        }
        switch run.outcome {
        case .started:
            state.consecutiveFailures = 0
        case .failed:
            state.consecutiveFailures += 1
            if state.consecutiveFailures >= failureLimit {
                schedule.isEnabled = false
                state.stopReason = .repeatedFailures
            }
        case .skipped, .deferred, .expired:
            break
        }
        if case .once = schedule.trigger, run.slot != nil, run.outcome != .deferred, state.stopReason == nil {
            schedule.isEnabled = false
            state.stopReason = run.outcome == .failed ? .expired : .finished
        }
        schedule.state = state
        return schedule
    }

    static func holdOffline(_ run: ScheduledTaskRun, in schedule: ScheduledTask, claimedOver earlier: Date?,
                            now: Date) -> ScheduledTask {
        guard let slot = run.slot else { return record(run, in: schedule) }
        let holds = schedule.state.runs.filter { $0.slot == slot && $0.isOffline == true }.count
        guard holds < offlineRetryLimit else {
            var failed = run
            failed.outcome = .failed
            failed.isOffline = nil
            return record(failed, in: schedule)
        }
        var schedule = schedule
        if schedule.state.lastSlot == slot { schedule.state.lastSlot = earlier }
        schedule.state.runs.insert(run, at: 0)
        if schedule.state.runs.count > runHistoryLimit,
           let index = schedule.state.runs.lastIndex(where: { $0.outcome != .deferred }) {
            schedule.state.runs.remove(at: index)
        }
        schedule.state.wait = ScheduleWait(reason: .network, since: now)
        return schedule
    }

    static func expire(_ schedule: ScheduledTask, slot: Date) -> ScheduledTask {
        var schedule = schedule
        schedule.state.wait = nil
        guard case .once = schedule.trigger else {
            schedule.state.lastSlot = max(schedule.state.lastSlot ?? slot, slot)
            for index in schedule.state.runs.indices where schedule.state.runs[index].outcome == .deferred {
                schedule.state.runs[index].outcome = .skipped
                schedule.state.runs[index].skipReason = .targetBusy
            }
            return schedule
        }
        if let claimed = schedule.state.lastSlot, claimed >= slot, !schedule.state.runs.contains(where: { $0.slot == slot }) {
            schedule.state.runs.insert(ScheduledTaskRun(
                slot: slot, at: slot, trigger: .scheduled, outcome: .failed, failure: ScheduleText.cutOff,
                mode: schedule.destination.mode, isCutOff: true), at: 0)
        }
        schedule.isEnabled = false
        schedule.state.lastSlot = slot
        for index in schedule.state.runs.indices where schedule.state.runs[index].outcome == .deferred {
            schedule.state.runs[index].outcome = .expired
        }
        schedule.state.stopReason = .expired
        return schedule
    }

    static func setEnabled(_ enabled: Bool, _ schedule: ScheduledTask, now: Date) -> ScheduledTask {
        var schedule = schedule
        guard schedule.isEnabled != enabled else { return schedule }
        schedule.isEnabled = enabled
        schedule.state.wait = nil
        for index in schedule.state.runs.indices where schedule.state.runs[index].outcome == .deferred {
            schedule.state.runs[index].outcome = .skipped
            schedule.state.runs[index].skipReason = .targetBusy
        }
        schedule.updatedAt = now
        if enabled {
            schedule.state.scanFloor = now
            schedule.state.consecutiveFailures = 0
            schedule.state.stopReason = nil
        }
        return schedule
    }

    static func edited(_ edited: ScheduledTask, openedAs start: ScheduledTask, over present: ScheduledTask) -> ScheduledTask {
        var result = present
        if edited.name != start.name { result.name = edited.name }
        if edited.prompt != start.prompt {
            result.prompt = edited.prompt
            result.agentTaskID = edited.agentTaskID
        }
        if edited.trigger != start.trigger { result.trigger = edited.trigger }
        if edited.destination != start.destination {
            result.destination = Self.destination(edited.destination, openedAs: start.destination, over: present.destination)
        }
        if edited.eventTriggers != start.eventTriggers { result.eventTriggers = edited.eventTriggers }
        return result
    }

    private static func destination(_ edited: ScheduleDestination, openedAs start: ScheduleDestination,
                                    over present: ScheduleDestination) -> ScheduleDestination {
        func place(_ destination: ScheduleDestination) -> ScheduleDestination {
            var place = destination
            place.accountID = nil
            place.modelChoice = nil
            place.startsInNewWorktree = false
            place.browserProfile = nil
            return place
        }
        guard place(edited) == place(start), present.harness == start.harness else { return edited }
        var result = present
        if edited.accountID != start.accountID { result.accountID = edited.accountID }
        if edited.modelChoice != start.modelChoice { result.modelChoice = edited.modelChoice }
        if edited.startsInNewWorktree != start.startsInNewWorktree { result.startsInNewWorktree = edited.startsInNewWorktree }
        if edited.browserProfile != start.browserProfile { result.browserProfile = edited.browserProfile }
        return result
    }

    static func edited(_ edited: ScheduledTask, openedAs start: ScheduledTask, over present: ScheduledTask,
                       picks: [String: String], hasPicked: Bool) -> (schedule: ScheduledTask, picks: [String: String]) {
        var edited = edited
        if let project = edited.destination.projectID, project == start.destination.projectID,
           edited.destination.mode == start.destination.mode {
            edited.destination.workspacePath = start.destination.workspacePath
        }
        var result = Self.edited(edited, openedAs: start, over: present)
        guard hasPicked || edited.destination != start.destination else { return (result, [:]) }
        result.destination = edited.destination
        return (result, picks)
    }

    static func edit(_ schedule: ScheduledTask, to edited: ScheduledTask, now: Date) -> ScheduledTask {
        var result = edited
        result.id = schedule.id
        result.createdAt = schedule.createdAt
        result.origin = schedule.origin
        result.updatedAt = now
        result.state = schedule.state
        result.state.wait = nil
        if edited.trigger != schedule.trigger || edited.destination != schedule.destination {
            result.state.runs.removeAll { $0.outcome == .deferred }
        }
        if edited.trigger != schedule.trigger {
            result.state.scanFloor = now
            result.state.lastSlot = nil
            if result.state.stopReason == .finished || result.state.stopReason == .expired {
                result.state.stopReason = nil
                result.isEnabled = true
            }
        }
        return result
    }
}
