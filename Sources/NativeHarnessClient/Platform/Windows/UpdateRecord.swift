import Foundation

struct UpdateRecord {
    static let failingKey = "YardletUpdateFailing"
    static let handedOverKey = "YardletUpdateHandedOver"
    static let longSilence: TimeInterval = 7 * 24 * 60 * 60

    private let defaults: UserDefaults
    private let folder: String

    init(defaults: UserDefaults = .yardlet, folder: String = Bundle.main.bundleURL.path) {
        self.defaults = defaults
        self.folder = folder
    }

    func answer() { defaults.removeObject(forKey: Self.failingKey) }

    func fail(at now: Date = Date()) -> Date? {
        guard let since = defaults.object(forKey: Self.failingKey) as? Date, since <= now else {
            defaults.set(now, forKey: Self.failingKey)
            return nil
        }
        return now.timeIntervalSince(since) >= Self.longSilence ? since : nil
    }

    func handOver(_ version: String, from current: String) {
        defaults.set([current, version, folder], forKey: Self.handedOverKey)
        defaults.synchronize()
    }

    func takeNotInstalled(by current: String) -> String? {
        guard let kept = defaults.stringArray(forKey: Self.handedOverKey), kept.count == 3,
              kept[2].caseInsensitiveCompare(folder) == .orderedSame else { return nil }
        defaults.removeObject(forKey: Self.handedOverKey)
        return kept[0] == current && kept[1] != current ? kept[1] : nil
    }
}
