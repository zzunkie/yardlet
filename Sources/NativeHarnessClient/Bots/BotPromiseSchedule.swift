import Foundation

@MainActor
final class BotPromiseSchedule: ScheduleDueSource {
    typealias Deliver = @MainActor (_ botID: String, _ work: BotWork) async -> Bool
    typealias Notify = @MainActor (BotProactiveNotice) -> Void
    typealias TargetExists = @MainActor (BotPromise) -> Bool
    typealias Target = @MainActor (_ botID: String) -> BotTarget?

    static let missedOutcome = "missed while Yardlet was closed"

    let store: BotStateStore
    private let deliver: Deliver
    private let notify: Notify?
    private let targetExists: TargetExists
    private let target: Target
    private let quota: any BotQuotaAdvisor
    private var handedOver: [String: Int] = [:]
    private var pacedUntil: [String: Date] = [:]

    init(store: BotStateStore, quota: any BotQuotaAdvisor = BotUnreadQuota(), target: @escaping Target = { _ in nil },
         targetExists: @escaping TargetExists = { _ in true }, notify: Notify? = nil, deliver: @escaping Deliver) {
        self.store = store
        self.quota = quota
        self.target = target
        self.targetExists = targetExists
        self.notify = notify
        self.deliver = deliver
    }

    func nextLook(now: Date, calendar: Calendar) -> Date? {
        var speaks: [String: Bool] = [:]
        return ((try? store.openPromises()) ?? []).compactMap { promise -> Date? in
            if speaks[promise.botID] == nil { speaks[promise.botID] = BotUnattended.speaksFirst(promise.botID, in: store) }
            guard speaks[promise.botID] == true else { return nil }
            let paced = pacedUntil[promise.botID].flatMap { $0 > now ? $0 : nil }
            switch decision(promise, now: now, calendar: calendar) {
            case nil: return nil
            case let .wait(next): return next
            case .run: return paced ?? now
            case .expire: return now
            }
        }.min()
    }

    func runDue(now: Date, calendar: Calendar) async {
        var late: [String: [(promise: BotPromise, firing: BotPromiseFiring)]] = [:]
        var onTime: [(BotPromise, BotPromiseFiring)] = []
        var allowed: [String: Bool] = [:]
        var speaks: [String: Bool] = [:]
        func mayWake(_ botID: String) async -> Bool {
            if speaks[botID] == nil { speaks[botID] = BotUnattended.speaksFirst(botID, in: store) }
            guard speaks[botID] == true else { return false }
            if allowed[botID] == nil { allowed[botID] = await paces(botID, now: now) }
            return allowed[botID] == true
        }
        for firing in (try? store.unsettledPromiseFirings()) ?? [] where handedOver[firing.id] != firing.attempts {
            guard let promise = try? store.promise(firing.promiseID), promise.status == .open else { continue }
            if !targetExists(promise) {
                pause(promise, .targetMissing)
                continue
            }
            guard await mayWake(promise.botID) else { continue }
            sort(promise, firing, now: now, late: &late, onTime: &onTime)
        }
        for promise in (try? store.openPromises()) ?? [] {
            if speaks[promise.botID] == nil { speaks[promise.botID] = BotUnattended.speaksFirst(promise.botID, in: store) }
            guard speaks[promise.botID] == true else { continue }
            switch decision(promise, now: now, calendar: calendar) {
            case let .run(slot, _):
                if !targetExists(promise) {
                    pause(promise, .targetMissing)
                    continue
                }
                guard await mayWake(promise.botID),
                      let firing = try? store.claimPromiseFiring(promise.id, slot: slot) else { continue }
                sort(promise, firing, now: now, late: &late, onTime: &onTime)
            case let .expire(slot):
                try? store.expirePromise(promise.id, slot: slot, outcome: Self.missedOutcome)
            case .wait, nil:
                break
            }
        }
        for (promise, firing) in onTime { await hand(.promise(promise, firing: firing), firings: [firing]) }
        for botID in late.keys.sorted() {
            guard let missed = late[botID], !missed.isEmpty else { continue }
            let work: BotWork = missed.count == 1 ? .promise(missed[0].promise, firing: missed[0].firing)
                : .missedPromises(missed, botID: botID)
            await hand(work, firings: missed.map(\.firing))
        }
        askAboutUnopenedDigests()
    }

    private func sort(_ promise: BotPromise, _ firing: BotPromiseFiring, now: Date,
                      late: inout [String: [(promise: BotPromise, firing: BotPromiseFiring)]],
                      onTime: inout [(BotPromise, BotPromiseFiring)]) {
        if now.timeIntervalSince(firing.slot) > BotLimits.lateAfter {
            late[promise.botID, default: []].append((promise, firing))
        } else {
            onTime.append((promise, firing))
        }
    }

    private func paces(_ botID: String, now: Date) async -> Bool {
        if let until = pacedUntil[botID], until > now { return false }
        guard let target = target(botID) else { return true }
        let allowed = await BotPacing.allows(.schedule, on: target, advisor: quota)
        pacedUntil[botID] = allowed ? nil : now.addingTimeInterval(BotLimits.quotaRecheck)
        return allowed
    }

    private func decision(_ promise: BotPromise, now: Date, calendar: Calendar) -> ScheduleRunPolicy.Decision? {
        guard promise.status == .open, let trigger = promise.trigger else { return nil }
        if case let .once(moment) = trigger, let last = promise.lastSlot, last >= moment { return nil }
        return ScheduleRunPolicy.decide(trigger, scanFloor: promise.createdAt, lastSlot: promise.lastSlot, now: now,
                                        calendar: calendar)
    }

    private func hand(_ work: BotWork, firings: [BotPromiseFiring]) async {
        let fresh = firings.filter { handedOver[$0.id] != $0.attempts }
        guard !fresh.isEmpty else { return }
        let earlier = fresh.map { handedOver.updateValue($0.attempts, forKey: $0.id) }
        if await deliver(fresh[0].botID, work) { return }
        for (firing, previous) in zip(fresh, earlier) where handedOver[firing.id] == firing.attempts {
            handedOver[firing.id] = previous
        }
    }

    private func pause(_ promise: BotPromise, _ reason: BotProactiveNotice.PauseReason) {
        guard let paused = try? store.updatePromise(promise.id, { $0.status = .paused; $0.lastOutcome = reason.rawValue })
        else { return }
        if Self.firstAskAboutPause(paused, store: store) { notify?(.promisePaused(paused, reason)) }
    }

    nonisolated static func firstAskAboutPause(_ promise: BotPromise, store: BotStateStore) -> Bool {
        let key = "promise-paused-\(promise.id)-\(promise.revision)"
        return (try? store.recordActivityOnce(botID: promise.botID, kind: BotActivityKind.promisePaused,
                                              summary: promise.title, targetRef: promise.id, idempotencyKey: key)) != nil
    }

    private func askAboutUnopenedDigests() {
        for botID in (try? store.botIDs()) ?? [] {
            for digest in (try? store.unopenedDigests(botID: botID, olderThan: BotLimits.unopenedDigestWindow)) ?? [] {
                guard (try? store.recordActivityOnce(botID: botID, kind: BotActivityKind.digestUnopened, summary: digest.title,
                                                    targetRef: digest.source,
                                                    idempotencyKey: "digest-unopened-" + digest.source)) != nil else { continue }
                notify?(.digestUnopened(botID: botID, source: digest.source, title: digest.title))
            }
        }
    }
}
