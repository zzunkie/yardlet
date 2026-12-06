import Foundation

enum AccountHarnessScope {
    struct Usage: Equatable {
        var withTasks: Set<HarnessKind>
        var chosenForNewTask: HarnessKind?
        var withSubagents: Set<HarnessKind> = []
    }

    enum Filter: Hashable {
        case inUse
        case all
        case harness(HarnessKind)

        var harness: HarnessKind? {
            if case let .harness(value) = self { value } else { nil }
        }
    }

    static func available(
        catalog: [HarnessKind],
        installed: Set<HarnessKind>,
        savedAccounts: Set<HarnessKind>,
        signedInDefaults: Set<HarnessKind>
    ) -> [HarnessKind] {
        catalog.filter { installed.contains($0) || savedAccounts.contains($0) || signedInDefaults.contains($0) }
    }

    static func inUse(
        available: [HarnessKind],
        withTasks: Set<HarnessKind>,
        withSubagents: Set<HarnessKind> = [],
        savedAccounts: Set<HarnessKind>,
        chosenForNewTask: HarnessKind?
    ) -> [HarnessKind] {
        let used = withTasks.union(withSubagents).union(savedAccounts).union(chosenForNewTask.map { [$0] } ?? [])
        let inUse = available.filter(used.contains)
        return inUse.isEmpty ? available : inUse
    }

    static func harnesses(for filter: Filter, available: [HarnessKind], inUse: [HarnessKind]) -> [HarnessKind] {
        switch filter {
        case .inUse: inUse
        case .all: available
        case let .harness(harness): [harness]
        }
    }

    enum SubagentUse {
        static let key = "Yardlet.subagentHarnessUse"
        static let window: TimeInterval = 30 * 24 * 60 * 60

        static func note(_ harness: HarnessKind, at date: Date = Date(), in defaults: UserDefaults) {
            var recent = entries(in: defaults, now: date)
            recent[harness.rawValue] = date
            defaults.set(recent, forKey: key)
        }

        static func harnesses(in defaults: UserDefaults, now: Date = Date()) -> Set<HarnessKind> {
            Set(entries(in: defaults, now: now).keys.map(HarnessKind.init(rawValue:)))
        }

        static func prune(in defaults: UserDefaults, now: Date = Date()) {
            guard let saved = defaults.dictionary(forKey: key) else { return }
            let recent = entries(in: defaults, now: now)
            guard recent.count != saved.count else { return }
            if recent.isEmpty { defaults.removeObject(forKey: key) } else { defaults.set(recent, forKey: key) }
        }

        private static func entries(in defaults: UserDefaults, now: Date) -> [String: Date] {
            (defaults.dictionary(forKey: key) ?? [:]).compactMapValues { $0 as? Date }
                .filter { now.timeIntervalSince($0.value) < window }
        }
    }
}
