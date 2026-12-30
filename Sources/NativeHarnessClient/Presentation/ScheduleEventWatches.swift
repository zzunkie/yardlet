import Foundation

@MainActor
enum ScheduleEventWatches {
    static let actorPrefix = "schedule:"

    static func actor(_ id: UUID) -> String { actorPrefix + id.uuidString }

    static func scheduleID(of actor: String) -> UUID? {
        actor.hasPrefix(actorPrefix) ? UUID(uuidString: String(actor.dropFirst(actorPrefix.count))) : nil
    }

    static func registrations(_ schedule: ScheduledTask) -> [EventWatchRegistration] {
        guard schedule.isEnabled else { return [] }
        return (schedule.eventTriggers ?? []).filter(isWatchable).map {
            EventWatchRegistration(actor: actor(schedule.id), name: schedule.name, spec: $0)
        }
    }

    static func sync(_ center: ScheduledTaskCenter, into watcher: EventWatcher) {
        let present = Set(center.schedules.map { actor($0.id) })
        for registration in watcher.watching where scheduleID(of: registration.actor) != nil
            && !present.contains(registration.actor) {
            watcher.set([], forActor: registration.actor)
        }
        for schedule in center.schedules { watcher.set(registrations(schedule), forActor: actor(schedule.id)) }
    }

    static func wake(_ wake: EventWake, in center: ScheduledTaskCenter) async -> Bool {
        guard let id = scheduleID(of: wake.actor) else { return false }
        return await center.runForEvent(id, wake: wake)
    }

    private static func isWatchable(_ spec: EventWatchSpec) -> Bool {
        switch spec.kind {
        case .mail, .calendar: true
        case .pullRequest, .issue, .check: spec.repository.map(GitHubEventSource.isRepository) ?? false
        case .webPage: WebPageEventSource.publicAddress(spec.url) != nil
        }
    }
}
