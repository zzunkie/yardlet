import Foundation

@MainActor
final class EventWatcher: ScheduleDueSource {
    typealias Wake = @MainActor (EventWake) async -> Bool
    typealias Blocked = @MainActor (EventWatchBlocker) -> Void

    let ledger: EventWatchLedger
    private let sources: [EventWatchKind: any EventWatchSource]
    private let wake: Wake
    private let blocked: Blocked?
    private var registrations: [String: EventWatchRegistration] = [:]
    private var lastChecked: [String: Date] = [:]
    private var failures: [String: Int] = [:]
    private var pendingSince: [String: Date] = [:]
    private var declinedUntil: [String: Date] = [:]
    private var running = false

    init(ledger: EventWatchLedger, sources: [EventWatchKind: any EventWatchSource], wake: @escaping Wake,
         blocked: Blocked? = nil) {
        self.ledger = ledger
        self.sources = sources
        self.wake = wake
        self.blocked = blocked
    }

    var watching: [EventWatchRegistration] { registrations.values.sorted { $0.id < $1.id } }

    func set(_ wanted: [EventWatchRegistration], forActor actor: String) {
        let kept = Dictionary(wanted.filter { $0.actor == actor && sources[$0.spec.kind] != nil }.map { ($0.id, $0) }) { a, _ in a }
        for id in (try? ledger.watchIDs(actor: actor)) ?? [] where kept[id] == nil {
            try? ledger.remove(watch: id)
        }
        for (id, registration) in registrations where registration.actor == actor && kept[id] == nil {
            registrations[id] = nil
            lastChecked[id] = nil
            failures[id] = nil
        }
        for (id, registration) in kept {
            registrations[id] = registration
            let stored = try? ledger.watch(id)
            lastChecked[id] = stored?.lastChecked
            failures[id] = stored?.failures ?? 0
        }
        refreshPending(actor)
    }

    func nextLook(now: Date, calendar: Calendar) -> Date? {
        let checks = registrations.values.map { nextCheck(of: $0, now: now) }
        let flushes = pendingSince.map { actor, since in
            max(since.addingTimeInterval(EventWatchPolicy.burstWindow), declinedUntil[actor] ?? .distantPast)
        }
        return (checks + flushes).min()
    }

    func runDue(now: Date, calendar: Calendar) async {
        guard !running else { return }
        running = true
        defer { running = false }
        for registration in watching where nextCheck(of: registration, now: now) <= now {
            await check(registration, now: now)
        }
        for actor in pendingSince.keys.sorted() {
            guard let since = pendingSince[actor], since.addingTimeInterval(EventWatchPolicy.burstWindow) <= now,
                  (declinedUntil[actor] ?? .distantPast) <= now else { continue }
            await flush(actor, now: now)
        }
    }

    func recordOwnChange(actor: String, reference: String, at time: Date) {
        try? ledger.recordOwnChange(actor: actor, reference: reference, at: time)
    }

    private func nextCheck(of registration: EventWatchRegistration, now: Date) -> Date {
        guard let last = lastChecked[registration.id] else { return now }
        let failed = failures[registration.id] ?? 0
        let wait = failed > 0 ? EventWatchPolicy.backoff(failures: failed, kind: registration.spec.kind)
            : EventWatchPolicy.interval(for: registration.spec.kind)
        return last.addingTimeInterval(wait)
    }

    private func check(_ registration: EventWatchRegistration, now: Date) async {
        guard let source = sources[registration.spec.kind] else { return }
        let id = registration.id
        let baselined = (try? ledger.watch(id))?.baselined ?? false
        let mark = baselined ? (try? ledger.watch(id))?.mark : nil
        do {
            let result = try await source.check(registration.spec, mark: mark, now: now)
            guard registrations[id] == registration else { return }
            if baselined {
                try ledger.record(Array(result.items.prefix(EventWatchPolicy.itemsPerCheck)), for: id,
                                  actor: registration.actor, mark: result.mark, at: now)
            } else {
                try ledger.baseline(id, actor: registration.actor, items: result.items, mark: result.mark, at: now)
            }
            failures[id] = 0
        } catch {
            let failure = error as? EventWatchFailure ?? .unavailable("\(error)")
            if (try? ledger.fail(id, actor: registration.actor, at: now, blocks: failure.blocksWork)) == true {
                blocked?(EventWatchBlocker(registration: registration, message: failure.message))
            }
            failures[id, default: 0] += 1
        }
        lastChecked[id] = now
        refreshPending(registration.actor)
    }

    private func flush(_ actor: String, now: Date) async {
        let pending = ((try? ledger.pending(actor: actor)) ?? []).filter { registrations[$0.watchID] != nil }
        let batch = Array(pending.prefix(EventWatchPolicy.itemsPerWake))
        guard !batch.isEmpty else {
            pendingSince[actor] = nil
            return
        }
        let entries = batch.compactMap { pending -> EventWake.Entry? in
            guard let registration = registrations[pending.watchID] else { return nil }
            return EventWake.Entry(watchID: pending.watchID, name: registration.name, spec: registration.spec,
                                   item: pending.item)
        }
        if await wake(EventWake(actor: actor, entries: entries)) {
            try? ledger.markWoken(batch.map { ($0.watchID, $0.item.fingerprint) })
            declinedUntil[actor] = nil
        } else {
            declinedUntil[actor] = now.addingTimeInterval(EventWatchPolicy.retryAfterDeclined)
        }
        refreshPending(actor)
    }

    private func refreshPending(_ actor: String) {
        let pending = ((try? ledger.pending(actor: actor)) ?? []).filter { registrations[$0.watchID] != nil }
        pendingSince[actor] = pending.map(\.seenAt).min()
    }
}
