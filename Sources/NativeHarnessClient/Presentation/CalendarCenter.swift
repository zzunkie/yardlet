import Foundation
import Observation

enum CalendarPreference {
    static let key = "YardletCalendar"
    static let choicesKey = "Yardlet.calendarChoices"
    static let schedulesKey = "Yardlet.calendarSchedules"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        SidebarTabReading.isOn(.calendar, legacyKey: key, in: defaults)
    }
}

@MainActor @Observable
final class CalendarCenter {
    private(set) var isEnabled = false
    private(set) var accounts: [CalendarAccount] = []
    var accountsReading = AccountsReading.known
    @ObservationIgnored var readAccountsAgain: (@MainActor () -> Void)?
    private(set) var accountCalendars: [UUID: [CalendarInfo]] = [:]
    private(set) var failures: [UUID: CalendarFailure] = [:]
    private(set) var eventFailures: [UUID: String] = [:]
    private(set) var calendars: [CalendarInfo] = []
    private(set) var shownEvents: [DateInterval: [CalendarEvent]] = [:]
    private(set) var loading: Set<DateInterval> = []
    private(set) var choices: [String: Bool] = [:]
    private(set) var showsSchedules = true

    @ObservationIgnored private var transports: [UUID: any CalendarAccountTransport] = [:]
    @ObservationIgnored private var copies: [CalendarKey: CalendarKey] = [:]
    @ObservationIgnored private var reads: [DateInterval: RangeRead] = [:]
    @ObservationIgnored private var viewers: [UUID: DateInterval] = [:]
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var calendarsByKey: [CalendarKey: CalendarInfo] = [:]
    @ObservationIgnored private var answered: [(event: CalendarEventKey, response: CalendarResponse)] = []
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored var refreshInterval: Duration = .seconds(300)

    static let keptUnshownRanges = 4

    private struct RangeRead {
        var events: [CalendarKey: [CalendarEvent]] = [:]
        var failed: Set<CalendarKey> = []
        var reasons: [CalendarKey: String] = [:]
        var readAt: ContinuousClock.Instant
    }

    init(defaults: UserDefaults? = .yardlet) {
        self.defaults = defaults
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled else { return }
        isEnabled = enabled
        if enabled {
            choices = defaults?.dictionary(forKey: CalendarPreference.choicesKey) as? [String: Bool] ?? [:]
            showsSchedules = defaults?.object(forKey: CalendarPreference.schedulesKey) as? Bool ?? true
        } else {
            forget()
        }
    }

    func setAccounts(_ entries: [(CalendarAccount, any CalendarAccountTransport)]) {
        let keptIDs = Set(entries.map { $0.0.id.uuidString })
        pruneChoices { key in
            guard let id = key.split(separator: " ", maxSplits: 1).first else { return false }
            return keptIDs.contains(String(id))
        }
        guard isEnabled else { return }
        generation += 1
        let earlier = Dictionary(accounts.map { ($0.id, $0.needsSignIn) }, uniquingKeysWith: { $1 })
        accounts = entries.map(\.0)
        transports = Dictionary(entries.map { ($0.0.id, $0.1) }, uniquingKeysWith: { $1 })
        let kept = Set(accounts.map(\.id))
        accountCalendars = accountCalendars.filter { kept.contains($0.key) }
        let asBefore = Set(accounts.filter { earlier[$0.id] == .some($0.needsSignIn) }.map(\.id))
        failures = failures.filter { asBefore.contains($0.key) }
        reads = [:]
        answered = []
        noteEventFailures()
        shownEvents = shownEvents.mapValues { events in events.filter { kept.contains($0.id.calendar.accountID) } }
        loading = []
        mergeCalendars()
        if !viewers.isEmpty { Task { await refresh() } }
    }

    func forgetAccount(_ accountID: UUID) {
        pruneChoices { !$0.hasPrefix(accountID.uuidString + " ") }
        if transports[accountID] != nil {
            setAccounts(accounts.compactMap { account in
                guard account.id != accountID, let transport = transports[account.id] else { return nil }
                return (account, transport)
            })
        }
    }

    private func pruneChoices(keeping keep: (String) -> Bool) {
        choices = choices.filter { keep($0.key) }
        guard let saved = defaults?.dictionary(forKey: CalendarPreference.choicesKey) else { return }
        let remaining = saved.filter { keep($0.key) }
        if remaining.isEmpty { defaults?.removeObject(forKey: CalendarPreference.choicesKey) }
        else if remaining.count != saved.count { defaults?.set(remaining, forKey: CalendarPreference.choicesKey) }
    }

    func account(_ id: UUID) -> CalendarAccount? { accounts.first { $0.id == id } }

    func transport(for accountID: UUID) -> (any CalendarAccountTransport)? { transports[accountID] }

    func adopt(choices: [String: Bool], showsSchedules: Bool) {
        guard isEnabled else { return }
        self.choices = choices
        self.showsSchedules = showsSchedules
    }

    func show(_ range: DateInterval, for viewer: UUID) {
        guard isEnabled else { return }
        viewers[viewer] = range
        prune()
        noteEventFailures()
        if !isFresh(range) { Task { await read([range]) } }
        startRefreshing()
    }

    func stopShowing(for viewer: UUID) {
        guard viewers.removeValue(forKey: viewer) != nil else { return }
        prune()
        noteEventFailures()
        if viewers.isEmpty {
            refreshing?.cancel()
            refreshing = nil
        }
        let missing = Set(viewers.values).filter { !isFresh($0) }
        if !missing.isEmpty { Task { await read(Array(missing)) } }
    }

    func events(in range: DateInterval) -> [CalendarEvent] {
        if let events = shownEvents[range] { return events }
        guard let holding = shownEvents.keys.filter({ $0.contains(range) }).min(by: { $0.duration < $1.duration }) else { return [] }
        return (shownEvents[holding] ?? []).filter { $0.overlaps(range) }
    }

    func refresh() async {
        guard isEnabled else { return }
        await readCalendars(of: accounts.map(\.id))
        let shown = Set(viewers.values)
        await read(shown.filter { range in !shown.contains { $0 != range && $0.contains(range) } }.sorted { $0.start < $1.start },
                   asksAgain: false)
    }

    func isShown(_ calendar: CalendarInfo) -> Bool {
        let shown = copies[calendar.id].flatMap { calendarsByKey[$0] } ?? calendar
        return choices[Self.choiceKey(shown.id)] ?? shown.isShownByDefault
    }

    func setShown(_ shown: Bool, for calendar: CalendarInfo) {
        guard isEnabled, isShown(calendar) != shown else { return }
        let key = copies[calendar.id] ?? calendar.id
        choices[Self.choiceKey(key)] = shown
        defaults?.set(choices, forKey: CalendarPreference.choicesKey)
        for range in Array(reads.keys) { mergeEvents(range) }
        noteEventFailures()
        if shown { Task { await read(Array(reads.keys), only: [key] + copies.filter { $0.value == key }.map(\.key)) } }
    }

    func setShowsSchedules(_ shows: Bool) {
        guard isEnabled, shows != showsSchedules else { return }
        showsSchedules = shows
        defaults?.set(shows, forKey: CalendarPreference.schedulesKey)
    }

    private static func choiceKey(_ key: CalendarKey) -> String {
        key.accountID.uuidString + " " + key.calendarID
    }

    func respond(to event: CalendarEvent, _ response: CalendarResponse) async throws {
        let accountID = event.id.calendar.accountID
        guard let transport = transports[accountID], let account = account(accountID) else {
            throw CalendarFailure(kind: .unavailable, message: L10n.string("This account is no longer in the calendar."))
        }
        guard account.provider.answersInvitations, response != .needsAction else {
            throw CalendarFailure(kind: .unavailable, message: L10n.string("Answer this invitation in Calendar."))
        }
        let generation = generation
        do {
            try await transport.respond(to: event, response)
        } catch {
            let failure = Self.failure(error)
            if generation == self.generation, failure.kind == .signInRequired { failures[accountID] = failure }
            throw failure
        }
        guard generation == self.generation else { return }
        answered.append((event.id, response))
        for range in Array(reads.keys) {
            guard var list = reads[range]?.events[event.id.calendar],
                  let index = list.firstIndex(where: { $0.id == event.id }) else { continue }
            list[index].response = response
            reads[range]?.events[event.id.calendar] = list
            mergeEvents(range)
        }
    }

    private func readCalendars(of accountIDs: [UUID]) async {
        let generation = generation
        let transports = transports.filter { accountIDs.contains($0.key) }
        await withTaskGroup(of: (UUID, Result<[CalendarInfo], Error>).self) { group in
            for (id, transport) in transports {
                group.addTask {
                    do { return (id, .success(try await transport.calendars())) } catch { return (id, .failure(error)) }
                }
            }
            for await (id, result) in group where generation == self.generation {
                switch result {
                case let .success(list):
                    accountCalendars[id] = list
                    failures[id] = nil
                case let .failure(error):
                    failures[id] = Self.failure(error)
                }
            }
        }
        guard generation == self.generation else { return }
        mergeCalendars()
    }

    private func read(_ ranges: [DateInterval], only: [CalendarKey]? = nil, asksAgain: Bool = true) async {
        let ranges = only == nil ? ranges.filter { !loading.contains($0) } : ranges
        guard isEnabled, !ranges.isEmpty else { return }
        let generation = generation
        if only == nil { loading.formUnion(ranges) }
        defer { if generation == self.generation, only == nil { loading.subtract(ranges) } }
        let unlisted = accounts.map(\.id).filter {
            guard let failure = failures[$0] else { return accountCalendars[$0] == nil }
            return asksAgain && only == nil && failure.kind == .unavailable
        }
        if !unlisted.isEmpty { await readCalendars(of: unlisted) }
        guard generation == self.generation else { return }
        let targets = calendarsToRead().filter { only?.contains($0.0.id) ?? true }
        let unreadable = accounts.filter { failures[$0.id] != nil }
            .flatMap { accountCalendars[$0.id] ?? [] }.map(\.id)
        var refused = false
        for range in ranges {
            let startedAt = ContinuousClock.now, earlierAnswers = answered.count
            var events: [CalendarKey: [CalendarEvent]] = [:]
            var failed: Set<CalendarKey> = []
            var reasons: [CalendarKey: String] = [:]
            await withTaskGroup(of: (CalendarKey, Result<[CalendarEvent], Error>).self) { group in
                for (calendar, transport) in targets {
                    group.addTask {
                        do {
                            return (calendar.id, .success(try await transport.events(in: calendar, from: range.start, to: range.end)))
                        } catch {
                            return (calendar.id, .failure(error))
                        }
                    }
                }
                for await (key, result) in group {
                    switch result {
                    case let .success(list):
                        events[key] = list.filter { $0.overlaps(range) }
                    case let .failure(error):
                        failed.insert(key)
                        let failure = Self.failure(error)
                        if failure.kind != .signInRequired {
                            reasons[key] = failure.message
                        } else if generation == self.generation {
                            failures[key.accountID] = failure
                            refused = true
                        }
                    }
                }
            }
            guard generation == self.generation else { return }
            for (id, response) in answered.dropFirst(earlierAnswers) {
                guard let index = events[id.calendar]?.firstIndex(where: { $0.id == id }) else { continue }
                events[id.calendar]?[index].response = response
            }
            let present = reads[range]
            if only != nil, present == nil { continue }
            var read = present ?? RangeRead(readAt: startedAt)
            if only == nil {
                let missed = Set(missedCalendars(targets))
                read = RangeRead(events: read.events.filter { missed.contains($0.key) || isOutOfReach($0.key, reasons) },
                                 failed: read.failed.intersection(missed).union(unreadable),
                                 reasons: read.reasons.filter { missed.contains($0.key) }, readAt: startedAt)
            }
            read.events.merge(events) { $1 }
            read.failed = read.failed.subtracting(events.keys).union(failed)
            read.reasons = read.reasons.filter { events[$0.key] == nil && !failed.contains($0.key) }.merging(reasons) { $1 }
            reads[range] = read
            mergeEvents(range)
            noteEventFailures()
        }
        if refused { mergeCalendars() }
        let missed = missedCalendars(targets)
        if only == nil, !missed.isEmpty { await self.read(ranges, only: missed) }
    }

    private func isOutOfReach(_ key: CalendarKey, _ reasons: [CalendarKey: String]) -> Bool {
        failures[key.accountID].map { $0.kind == .unavailable } ?? (reasons[key] != nil)
    }

    private func missedCalendars(_ asked: [(CalendarInfo, any CalendarAccountTransport)]) -> [CalendarKey] {
        let asked = Set(asked.map(\.0.id))
        return calendarsToRead().map(\.0.id).filter { !asked.contains($0) }
    }

    func failure(of accountID: UUID) -> String? { failures[accountID]?.message ?? eventFailures[accountID] }

    private func noteEventFailures() {
        let used = Set(viewers.values.compactMap { range in
            reads.keys.filter { $0.contains(range) }.min { $0.duration < $1.duration }
        })
        let reasons = used.sorted { $0.start < $1.start }.compactMap { reads[$0]?.reasons }
            .reduce(into: [CalendarKey: String]()) { all, reasons in all.merge(reasons) { first, _ in first } }
        var next: [UUID: String] = [:]
        for account in accounts {
            let read = (accountCalendars[account.id] ?? []).filter(isShown)
            let failed = read.filter { reasons[$0.id] != nil }
            guard let first = failed.first, let reason = reasons[first.id] else { continue }
            next[account.id] = failed.count == read.count ? reason : "\(first.name): \(reason)"
        }
        if next != eventFailures { eventFailures = next }
    }

    private func calendarsToRead() -> [(CalendarInfo, any CalendarAccountTransport)] {
        accounts.filter { failures[$0.id] == nil }.flatMap { account -> [(CalendarInfo, any CalendarAccountTransport)] in
            guard let transport = transports[account.id] else { return [] }
            return (accountCalendars[account.id] ?? []).filter(isShown).map { ($0, transport) }
        }
    }

    private func mergeCalendars() {
        copies = Self.copies(in: accounts, calendars: accountCalendars)
        calendarsByKey = Dictionary(accountCalendars.values.flatMap { $0 }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let merged = accounts.flatMap { account in
            (accountCalendars[account.id] ?? []).filter { calendar in
                guard let direct = copies[calendar.id] else { return true }
                return failures[direct.accountID] != nil
            }
        }
        if merged != calendars { calendars = merged }
    }

    private func mergeEvents(_ range: DateInterval) {
        guard let read = reads[range] else {
            shownEvents[range] = nil
            return
        }
        let standsIn = Set(copies.filter { read.events[$0.key] != nil && !read.failed.contains($0.key) }.map(\.value))
        var events: [CalendarEvent] = []
        for (key, list) in read.events {
            let isKept = read.failed.contains(key)
            if let direct = copies[key], !read.failed.contains(direct) || (isKept && read.events[direct] != nil) { continue }
            if isKept, standsIn.contains(key) { continue }
            guard calendarsByKey[key].map(isShown) ?? false else { continue }
            events += list
        }
        events.sort { first, second in
            if first.start != second.start { return first.start < second.start }
            if first.isAllDay != second.isAllDay { return first.isAllDay }
            return first.title.localizedStandardCompare(second.title) == .orderedAscending
        }
        if shownEvents[range] != events { shownEvents[range] = events }
    }

    static func copies(in accounts: [CalendarAccount], calendars: [UUID: [CalendarInfo]]) -> [CalendarKey: CalendarKey] {
        var direct: [String: [String: [CalendarKey]]] = [:]
        for account in accounts where account.provider != .apple {
            guard let address = account.address?.lowercased() else { continue }
            for calendar in calendars[account.id] ?? [] {
                for name in Set([calendar.name, calendar.serviceName].compactMap { $0 }) {
                    direct[address, default: [:]][name, default: []].append(calendar.id)
                }
            }
        }
        var copies: [CalendarKey: CalendarKey] = [:]
        for account in accounts where account.provider == .apple {
            for calendar in calendars[account.id] ?? [] {
                guard let source = calendar.source?.lowercased(),
                      let matches = direct[source]?[calendar.name], matches.count == 1 else { continue }
                copies[calendar.id] = matches[0]
            }
        }
        return copies
    }

    private func isFresh(_ range: DateInterval) -> Bool {
        if loading.contains(where: { $0.contains(range) }) { return true }
        return reads.contains {
            $0.key.contains(range) && $0.value.reasons.isEmpty && $0.value.readAt.duration(to: .now) < refreshInterval && isWhole($0.value)
        }
    }

    private func isWhole(_ read: RangeRead) -> Bool {
        accounts.allSatisfy { account in
            if failures[account.id]?.kind == .signInRequired { return true }
            return accountCalendars[account.id]?.filter(isShown).allSatisfy {
                read.events[$0.id] != nil && !read.failed.contains($0.id)
            } ?? false
        }
    }

    private func prune() {
        let shown = Set(viewers.values)
        let unshown = reads.filter { entry in !shown.contains { entry.key.contains($0) } }.sorted { $0.value.readAt > $1.value.readAt }
        for (index, entry) in unshown.enumerated()
        where index >= Self.keptUnshownRanges || entry.value.readAt.duration(to: .now) >= refreshInterval {
            reads[entry.key] = nil
            shownEvents[entry.key] = nil
        }
    }

    private func startRefreshing() {
        guard refreshing == nil else { return }
        let interval = refreshInterval
        refreshing = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled, let self else { return }
                await self.refresh()
            }
        }
    }

    private func forget() {
        generation += 1
        refreshing?.cancel()
        refreshing = nil
        accounts = []
        transports = [:]
        accountCalendars = [:]
        failures = [:]
        eventFailures = [:]
        calendars = []
        copies = [:]
        reads = [:]
        shownEvents = [:]
        loading = []
        viewers = [:]
        calendarsByKey = [:]
        choices = [:]
        showsSchedules = true
        defaults?.removeObject(forKey: CalendarPreference.choicesKey)
        defaults?.removeObject(forKey: CalendarPreference.schedulesKey)
    }

    static func failure(_ error: Error) -> CalendarFailure {
        if case OAuthAPISession.Failure.signInRequired = error {
            return CalendarFailure(kind: .signInRequired, message: L10n.string("Sign in to this account again in Settings › Connectors."))
        }
        return error as? CalendarFailure ?? CalendarFailure(kind: .unavailable, message: error.localizedDescription)
    }
}
