import Foundation

struct MuseSubscriptionUsage: Equatable, Sendable {
    struct Window: Equatable, Sendable {
        let usedPercent: Double
        let durationMinutes: Double?
        let resetsAt: Date?
    }

    let window: Window?
    let weekly: Window?
    let tier: String?
    let observedAt: Date

    init?(_ value: JSONValue?) {
        guard let value,
              let observedAtMs = value["observedAtMs"]?.doubleValue, observedAtMs.isFinite
        else { return nil }
        let window = Self.window(value["window"], durationKey: "windowDurationMins")
        let weekly = Self.window(value["weekly"], durationKey: nil)
        guard window != nil || weekly != nil else { return nil }
        self.window = window
        self.weekly = weekly
        tier = value["tier"]?.stringValue
        observedAt = Date(timeIntervalSince1970: observedAtMs / 1_000)
    }

    private static func window(_ value: JSONValue?, durationKey: String?) -> Window? {
        guard let used = value?["usedPercent"]?.doubleValue, used.isFinite, used >= 0 else {
            return nil
        }
        let duration = durationKey
            .flatMap { value?[$0]?.doubleValue }
            .flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        let resetsAt = value?["resetsAtMs"]?.doubleValue
            .flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0 / 1_000) : nil }
        return Window(usedPercent: used, durationMinutes: duration, resetsAt: resetsAt)
    }
}

actor MuseSubscriptionUsageStore {
    static let shared = MuseSubscriptionUsageStore()

    private var latestByHarness: [HarnessKind: MuseSubscriptionUsage] = [:]

    func record(_ usage: MuseSubscriptionUsage, for harness: HarnessKind) {
        if let current = latestByHarness[harness], current.observedAt > usage.observedAt { return }
        latestByHarness[harness] = usage
    }

    func latest(for harness: HarnessKind) -> MuseSubscriptionUsage? {
        latestByHarness[harness]
    }
}
