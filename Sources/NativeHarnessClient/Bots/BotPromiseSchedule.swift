import Foundation

@MainActor
final class BotPromiseSchedule: ScheduleDueSource {
    typealias Deliver = @MainActor (_ botID: String, _ work: BotWork) async -> Bool

    static let missedOutcome = "missed while Yardlet was closed"

    let store: BotStateStore
    private let deliver: Deliver
    private var handedOver: [String: Int] = [:]

    init(store: BotStateStore, deliver: @escaping Deliver) {
        self.store = store
        self.deliver = deliver
    }

    func nextLook(now: Date, calendar: Calendar) -> Date? {
        ((try? store.openPromises()) ?? []).compactMap { promise -> Date? in
            switch decision(promise, now: now, calendar: calendar) {
            case nil: nil
            case let .wait(next): next
            case .run, .expire: now
            }
        }.min()
    }

    func runDue(now: Date, calendar: Calendar) async {
        for firing in (try? store.unsettledPromiseFirings()) ?? [] where handedOver[firing.id] != firing.attempts {
            await hand(firing)
        }
        for promise in (try? store.openPromises()) ?? [] {
            switch decision(promise, now: now, calendar: calendar) {
            case let .run(slot, _):
                if let firing = try? store.claimPromiseFiring(promise.id, slot: slot) { await hand(firing) }
            case let .expire(slot):
                try? store.expirePromise(promise.id, slot: slot, outcome: Self.missedOutcome)
            case .wait, nil:
                break
            }
        }
    }

    private func decision(_ promise: BotPromise, now: Date, calendar: Calendar) -> ScheduleRunPolicy.Decision? {
        guard promise.status == .open, let trigger = promise.trigger else { return nil }
        if case let .once(moment) = trigger, let last = promise.lastSlot, last >= moment { return nil }
        return ScheduleRunPolicy.decide(trigger, scanFloor: promise.createdAt, lastSlot: promise.lastSlot, now: now,
                                        calendar: calendar)
    }

    private func hand(_ firing: BotPromiseFiring) async {
        guard handedOver[firing.id] != firing.attempts, let promise = try? store.promise(firing.promiseID),
              promise.status == .open else { return }
        let earlier = handedOver.updateValue(firing.attempts, forKey: firing.id)
        if await deliver(firing.botID, .promise(promise, firing: firing)) { return }
        if handedOver[firing.id] == firing.attempts { handedOver[firing.id] = earlier }
    }
}
