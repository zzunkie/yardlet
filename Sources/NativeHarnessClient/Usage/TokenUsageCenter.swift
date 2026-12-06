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
    @ObservationIgnored let directory: URL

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
        guard isOn != isEnabled else { return }
        isEnabled = isOn
        if isOn {
            start(roots: roots, resolve: resolve)
        } else {
            stop()
            summary = nil
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func receive(_ summary: TokenUsageSummary) {
        guard isEnabled, summary.days != self.summary?.days || summary.groups != self.summary?.groups
                || summary.schedules != self.summary?.schedules else { return }
        publications += 1
        self.summary = summary
    }

    func scheduledTurnsChanged() {
        guard let ledger else { return }
        Task { await ledger.scheduledTurnsChanged() }
    }

    private func start(roots: TokenUsageLedger.Roots, resolve: @escaping TokenUsageLedger.Resolve) {
        let ledger = TokenUsageLedger(directory: directory, roots: roots, resolve: resolve)
        self.ledger = ledger
        Task(priority: .utility) { [weak self] in
            await ledger.start { summary in
                Task { @MainActor in self?.receive(summary) }
            }
        }
        watcher = watch?(roots.all) { paths, rescan in
            Task {
                if rescan { await ledger.scanAll() } else { await ledger.changed(paths) }
            }
        }
        midnight = Task { [weak self] in
            while !Task.isCancelled {
                let calendar = Calendar.current
                let next = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: Date()) ?? Date())
                try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow + 1)))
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
        if let ledger { Task { await ledger.stop() } }
        ledger = nil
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
