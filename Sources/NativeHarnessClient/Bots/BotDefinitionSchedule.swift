import Foundation

enum BotScheduleWhen {
    private static let dayNames: [String: ScheduleWeekday] = [
        "sun": .sunday, "sunday": .sunday, "mon": .monday, "monday": .monday, "tue": .tuesday, "tues": .tuesday,
        "tuesday": .tuesday, "wed": .wednesday, "wednesday": .wednesday, "thu": .thursday, "thur": .thursday,
        "thurs": .thursday, "thursday": .thursday, "fri": .friday, "friday": .friday, "sat": .saturday,
        "saturday": .saturday
    ]

    static func trigger(_ text: String, anchor: Date) -> ScheduleTrigger? {
        let words = text.lowercased().split { $0 == " " || $0 == "," || $0 == "\t" }.map(String.init)
            .filter { !["at", "on", "and"].contains($0) }
        guard !words.isEmpty else { return nil }
        if words.first == "every", let unit = words.last, unit == "hour" || unit == "hours" {
            let hours = words.count == 2 ? 1 : (words.count == 3 ? Int(words[1]) : nil)
            guard let hours, ScheduleTrigger.intervalHours.contains(hours) else { return nil }
            return .interval(hours: hours, anchor: anchor, days: ScheduleWeekday.everyDay)
        }
        var days: Set<ScheduleWeekday> = []
        var times: [ScheduleTime] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            if let time = ScheduleTime(text: word) {
                times.append(time)
            } else if word == "every", index + 1 < words.count, words[index + 1] == "day" {
                days = ScheduleWeekday.everyDay
                index += 1
            } else if word == "daily" || word == "everyday" {
                days = ScheduleWeekday.everyDay
            } else if word == "weekdays" {
                days.formUnion(ScheduleWeekday.weekdays)
            } else if word == "weekends" {
                days.formUnion([.saturday, .sunday])
            } else if let day = dayNames[word] ?? dayNames[String(word.dropLast())] {
                days.insert(day)
            } else {
                return nil
            }
            index += 1
        }
        let ordered = ScheduleTime.ordered(times)
        guard !ordered.isEmpty else { return nil }
        let trigger: ScheduleTrigger = days.isEmpty || days == ScheduleWeekday.everyDay
            ? .daily(ordered) : .weekly(days: days, times: ordered)
        return trigger.isValid ? trigger : nil
    }
}

@MainActor
final class BotDefinitionSchedule: ScheduleDueSource {
    typealias Deliver = @MainActor (_ botID: String, _ work: BotWork) async -> Bool
    typealias Capabilities = @MainActor (_ botID: String) -> HarnessBotCapabilities?
    typealias Target = @MainActor (_ botID: String) -> BotTarget?

    private struct Entry {
        var key: String
        var trigger: BotTrigger
        var when: ScheduleTrigger
    }

    let store: BotStateStore
    private let quota: any BotQuotaAdvisor
    private let capabilities: Capabilities
    private let target: Target
    private let deliver: Deliver
    private var handedOver: Set<String> = []
    private var pacedUntil: [String: Date] = [:]

    init(store: BotStateStore, quota: any BotQuotaAdvisor = BotUnreadQuota(), capabilities: @escaping Capabilities,
         target: @escaping Target = { _ in nil }, deliver: @escaping Deliver) {
        self.store = store
        self.quota = quota
        self.capabilities = capabilities
        self.target = target
        self.deliver = deliver
    }

    static func key(_ trigger: BotTrigger) -> String { String(BotContentHash.of(trigger.contentKey).prefix(24)) }

    func nextLook(now: Date, calendar: Calendar) -> Date? {
        var looks: [Date] = []
        for botID in (try? store.botIDs()) ?? [] {
            let paced = pacedUntil[botID].flatMap { $0 > now ? $0 : nil }
            for entry in entries(botID, now: now) {
                let state = try? store.scheduleState(botID: botID, key: entry.key)
                guard state?.paused != true else { continue }
                switch ScheduleRunPolicy.decide(entry.when, scanFloor: state?.scanFloor ?? now, lastSlot: state?.lastSlot,
                                                now: now, calendar: calendar) {
                case let .wait(next): if let next { looks.append(next) }
                case .run: looks.append(paced ?? now)
                case .expire: looks.append(now)
                }
            }
        }
        return looks.min()
    }

    func runDue(now: Date, calendar: Calendar) async {
        for run in (try? store.unsettledScheduleRuns()) ?? [] where !handedOver.contains(run.id) {
            guard let entry = entries(run.botID, now: now).first(where: { $0.key == run.key }) else { continue }
            await hand(run, entry)
        }
        for botID in (try? store.botIDs()) ?? [] {
            let running = entries(botID, now: now)
            try? store.forgetSchedules(botID: botID, keeping: Set(running.map(\.key)))
            for entry in running {
                guard let state = try? store.scheduleState(botID: botID, key: entry.key), !state.paused else { continue }
                switch ScheduleRunPolicy.decide(entry.when, scanFloor: state.scanFloor, lastSlot: state.lastSlot, now: now,
                                                calendar: calendar) {
                case let .run(slot, _):
                    guard await paces(botID, now: now),
                          let run = try? store.claimScheduleRun(botID: botID, key: entry.key, slot: slot) else { continue }
                    await hand(run, entry)
                case let .expire(slot):
                    try? store.skipScheduleSlot(botID: botID, key: entry.key, slot: slot)
                case .wait:
                    break
                }
            }
        }
    }

    private func entries(_ botID: String, now: Date) -> [Entry] {
        guard let revision = try? store.activeRevision(botID: botID),
              case let .success(document) = BotDefinitionDocument.parse(revision.snapshot.definitionText) else { return [] }
        let capabilities = capabilities(botID)
        return document.definition.schedules.compactMap { trigger in
            guard BotUnattended.runs(trigger, on: capabilities) else { return nil }
            let key = Self.key(trigger)
            let anchor = (try? store.scheduleState(botID: botID, key: key))?.scanFloor ?? now
            return BotScheduleWhen.trigger(trigger.when, anchor: anchor).map { Entry(key: key, trigger: trigger, when: $0) }
        }
    }

    private func paces(_ botID: String, now: Date) async -> Bool {
        if let until = pacedUntil[botID], until > now { return false }
        guard let target = target(botID) else { return true }
        let allowed = await BotPacing.allows(.schedule, on: target, advisor: quota)
        pacedUntil[botID] = allowed ? nil : now.addingTimeInterval(BotLimits.quotaRecheck)
        return allowed
    }

    private func hand(_ run: BotScheduleRun, _ entry: Entry) async {
        guard handedOver.insert(run.id).inserted else { return }
        let name = entry.trigger.name ?? entry.trigger.when
        let work = BotWork.schedule(entry.trigger.task ?? name, botID: run.botID, name: name, runID: run.id)
        if !(await deliver(run.botID, work)) { handedOver.remove(run.id) }
    }
}
