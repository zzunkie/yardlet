import Foundation
import Observation

enum TokenUsagePreference {
    static let key = "YardletTokenUsage"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

protocol TokenUsageWatching: AnyObject {
    func stop()
}

typealias TokenUsageWatch = (_ roots: [URL], _ onChange: @escaping @Sendable (_ paths: [String], _ rescan: Bool) -> Void)
    -> (any TokenUsageWatching)?

@MainActor @Observable
final class TokenUsageCenter {
    private(set) var isEnabled = false
    private(set) var summary: TokenUsageSummary?
    @ObservationIgnored private(set) var publications = 0
    @ObservationIgnored let pace = TokenUsagePace()
    @ObservationIgnored private(set) var ledger: TokenUsageLedger?
    @ObservationIgnored private var watcher: (any TokenUsageWatching)?
    @ObservationIgnored var watch: TokenUsageWatch?
    @ObservationIgnored private var midnight: Task<Void, Never>?
    @ObservationIgnored private var removal: Task<Void, Never>?
    @ObservationIgnored private var lastLedgerRevision: UInt64 = 0
    @ObservationIgnored private var ledgerSummaryMatches = false
    @ObservationIgnored var releaseSummaryOffMain: @Sendable (@escaping @Sendable () -> Void) -> Void = TokenUsageCenter.defaultReleaseOffMain
    @ObservationIgnored private var roots = TokenUsageLedger.Roots()
    @ObservationIgnored private var timeZoneObserver: (any NSObjectProtocol)?
    @ObservationIgnored let directory: URL

    nonisolated static func defaultReleaseOffMain(_ work: @escaping @Sendable () -> Void) {
        Task.detached(priority: .utility) {
            work()
        }
    }

    var todayLine: String? {
        guard isEnabled, let today = summary?.days.last?.amount else { return nil }
        return TokenUsageFormat.today(today)
    }

    init(directory: URL, summary: TokenUsageSummary? = nil) {
        self.directory = directory
        self.summary = summary
        isEnabled = summary != nil
    }

    static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
            .appending(path: "usage", directoryHint: .isDirectory)
    }

    func setEnabled(_ isOn: Bool, roots: TokenUsageLedger.Roots,
                    resolve: @escaping TokenUsageLedger.Resolve = { _ in TokenUsageLedger.Attribution() }) {
        guard isOn != isEnabled else {
            if isOn { follow(roots) }
            return
        }
        isEnabled = isOn
        if isOn {
            start(roots: roots, resolve: resolve)
        } else {
            let stopped = ledger
            stop()
            let previous = replaceSummary(with: nil)
            releaseOffMain(consume previous)
            removeCounts(of: stopped)
        }
    }

    func removeCounts(of ledger: TokenUsageLedger? = nil) {
        guard !isEnabled else { return }
        try? FileManager.default.removeItem(at: directory)
        guard let ledger else { return }
        let earlier = removal
        removal = Task {
            await earlier?.value
            await ledger.delete()
        }
    }

    func receive(_ summary: consuming TokenUsageSummary) {
        guard isEnabled else {
            releaseOffMain(consume summary)
            return
        }
        if let current = self.summary, summary.hasSameCounts(as: current) {
            releaseOffMain(consume summary)
            return
        }
        publications += 1
        ledgerSummaryMatches = false
        let previous = replaceSummary(with: consume summary)
        releaseOffMain(consume previous)
    }

    private func receiveFromLedger(_ delivery: TokenUsageSummaryDelivery, from ledger: TokenUsageLedger, revision: UInt64) {
        guard isEnabled, self.ledger === ledger, revision > lastLedgerRevision else {
            delivery.releaseOffMain(using: releaseSummaryOffMain)
            return
        }
        guard let incoming = delivery.take() else { return }
        if !ledgerSummaryMatches, let current = summary, incoming.hasSameCounts(as: current) {
            lastLedgerRevision = revision
            ledgerSummaryMatches = true
            releaseOffMain(consume incoming)
            return
        }
        lastLedgerRevision = revision
        ledgerSummaryMatches = true
        publications += 1
        let previous = replaceSummary(with: consume incoming)
        releaseOffMain(consume previous)
    }

    private func replaceSummary(with next: consuming TokenUsageSummary?) -> TokenUsageSummary? {
        let previous = summary
        summary = consume next
        return previous
    }

    private func releaseOffMain(_ summary: consuming TokenUsageSummary?) {
        switch consume summary {
        case .none:
            return
        case .some(let value):
            TokenUsageSummaryDelivery(consume value).releaseOffMain(using: releaseSummaryOffMain)
        }
    }

    func scheduledTurnsChanged() {
        guard let ledger else { return }
        Task { await ledger.scheduledTurnsChanged() }
    }

    private func follow(_ roots: TokenUsageLedger.Roots) {
        guard let ledger, roots != self.roots else { return }
        startWatching(roots, for: ledger)
        Task(priority: .utility) { await ledger.follow(roots) }
    }

    private func startWatching(_ roots: TokenUsageLedger.Roots, for ledger: TokenUsageLedger) {
        self.roots = roots
        watcher?.stop()
        watcher = watch?(roots.all) { paths, rescan in
            Task {
                if rescan { await ledger.scanAll() } else { await ledger.changed(paths) }
            }
        }
    }

    private func start(roots: TokenUsageLedger.Roots, resolve: @escaping TokenUsageLedger.Resolve) {
        let ledger = TokenUsageLedger(directory: directory, roots: roots, resolve: resolve)
        self.ledger = ledger
        lastLedgerRevision = 0
        ledgerSummaryMatches = false
        Task(priority: .utility) { [weak self, removal] in
            await removal?.value
            await ledger.start(publishRevisioned: { summary, revision in
                let delivery = TokenUsageSummaryDelivery(summary)
                Task { @MainActor in
                    guard let self else {
                        delivery.releaseOffMain(using: TokenUsageCenter.defaultReleaseOffMain)
                        return
                    }
                    self.receiveFromLedger(delivery, from: ledger, revision: revision)
                }
            })
        }
        startWatching(roots, for: ledger)
        followDays()
        timeZoneObserver = NotificationCenter.default.addObserver(
            forName: .NSSystemTimeZoneDidChange, object: nil, queue: nil
        ) { [weak self] _ in
            Task { @MainActor in
                guard let self, let ledger = self.ledger else { return }
                self.followDays()
                await ledger.republish()
            }
        }
    }

    private func followDays() {
        midnight?.cancel()
        midnight = Task { [weak self] in
            while !Task.isCancelled {
                let calendar = Calendar.current
                let next = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                await UsageLimitAutoContinue.wait(until: next.addingTimeInterval(1))
                guard !Task.isCancelled, let ledger = self?.ledger else { return }
                await ledger.republish()
            }
        }
    }

    private func stop() {
        watcher?.stop()
        watcher = nil
        midnight?.cancel()
        midnight = nil
        if let timeZoneObserver { NotificationCenter.default.removeObserver(timeZoneObserver) }
        timeZoneObserver = nil
        ledger = nil
        lastLedgerRevision = 0
        ledgerSummaryMatches = false
    }
}

private final class TokenUsageSummaryDelivery: @unchecked Sendable {
    private var summary: TokenUsageSummary?

    init(_ summary: consuming TokenUsageSummary) {
        self.summary = consume summary
    }

    func take() -> TokenUsageSummary? {
        summary.take()
    }

    func releaseOffMain(using schedule: @Sendable (@escaping @Sendable () -> Void) -> Void) {
        schedule {
            self.summary = nil
        }
    }
}

final class TokenUsagePace {
    struct Reading: Equatable {
        let at: Date
        let used: Double
        let resetsAt: Date?
    }

    private var readings: [String: [Reading]] = [:]

    static let span: TimeInterval = 15 * 60
    static let window: TimeInterval = 60 * 60

    func record(_ key: String, used: Double, resetsAt: Date?, at: Date) {
        var list = readings[key] ?? []
        guard list.last?.at != at else { return }
        list.append(Reading(at: at, used: used, resetsAt: resetsAt))
        list.removeAll { at.timeIntervalSince($0.at) > Self.window * 2 }
        readings[key] = list
    }

    func runsOutAt(_ key: String, now: Date) -> Date? {
        guard let list = readings[key], let latest = list.last,
              now.timeIntervalSince(latest.at) <= Self.window / 2 else { return nil }
        let sameWindow = list.filter { reading in
            switch (reading.resetsAt, latest.resetsAt) {
            case let (a?, b?): abs(a.timeIntervalSince(b)) < 120
            case (nil, nil): true
            default: false
            }
        }
        guard let earliest = sameWindow.first(where: { latest.at.timeIntervalSince($0.at) <= Self.window }),
              latest.at.timeIntervalSince(earliest.at) >= Self.span, latest.used > earliest.used else { return nil }
        let perSecond = (latest.used - earliest.used) / latest.at.timeIntervalSince(earliest.at)
        let out = latest.at.addingTimeInterval((1 - latest.used) / perSecond)
        guard out > now else { return nil }
        if let reset = latest.resetsAt, out >= reset { return nil }
        return out
    }
}
