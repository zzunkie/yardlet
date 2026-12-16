import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum ActiveCountPreference {
    static let key = "anonymousActiveCounts"
    static let dayKey = "anonymousActiveCounts.day"
    static let weekKey = "anonymousActiveCounts.week"
    static let monthKey = "anonymousActiveCounts.month"
    static let periodKeys = [dayKey, weekKey, monthKey]
    static let didChangeNotification = Notification.Name("YardletActiveCountPreferenceDidChange")

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    @MainActor
    static func setOn(_ isOn: Bool, in defaults: UserDefaults = .yardlet) {
        defaults.set(isOn, forKey: key)
        if !isOn { periodKeys.forEach(defaults.removeObject(forKey:)) }
        NotificationCenter.default.post(name: didChangeNotification, object: defaults)
    }
}

struct ActivePeriods: Equatable, Sendable {
    let day: String
    let week: String
    let month: String

    init(_ date: Date) {
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let parts = calendar.dateComponents([.year, .month, .day, .yearForWeekOfYear, .weekOfYear], from: date)
        let year = Self.pad(parts.year ?? 0, 4), month = Self.pad(parts.month ?? 0, 2)
        day = "\(year)-\(month)-\(Self.pad(parts.day ?? 0, 2))"
        week = "\(Self.pad(parts.yearForWeekOfYear ?? 0, 4))-W\(Self.pad(parts.weekOfYear ?? 0, 2))"
        self.month = "\(year)-\(month)"
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}

@MainActor
final class ActiveCounter {
    struct Ping: Encodable, Equatable, Sendable {
        var platform: String
        var arch: String
        var version: String
        var d: Bool
        var w: Bool
        var m: Bool
    }

    typealias Send = @Sendable (Ping) async -> Bool

    nonisolated static let endpoint = URL(string: "https://yardlet.app/_p")!
    static let excludingEnvironment = ["CI", "YARDLET_QA_BACKGROUND", "YARDLET_QA_EVENT_LOG", "YARDLET_QA_HARNESS_CHECK"]

    nonisolated static var platform: String? {
#if os(macOS)
        "macos"
#elseif os(Windows)
        "windows"
#else
        nil
#endif
    }

    nonisolated static var arch: String {
#if arch(arm64)
        "arm64"
#else
        "x86_64"
#endif
    }

    private let defaults: UserDefaults
    private let platform: String
    private let version: String
    private let send: Send
    private let now: () -> Date
    private let firstCheck: Duration
    private let interval: Duration
    private var loop: Task<Void, Never>?
    private var observer: (any NSObjectProtocol)?

    init(platform: String, version: String, defaults: UserDefaults = .yardlet, firstCheck: Duration = .seconds(300),
         interval: Duration = .seconds(3600), now: @escaping () -> Date = Date.init,
         send: @escaping Send = ActiveCounter.post) {
        self.platform = platform
        self.version = version
        self.defaults = defaults
        self.firstCheck = firstCheck
        self.interval = interval
        self.now = now
        self.send = send
    }

    static func release(version: String?, isRelease: Bool,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> ActiveCounter? {
        guard isRelease, NSClassFromString("XCTestCase") == nil,
              !excludingEnvironment.contains(where: { environment[$0] != nil }),
              let platform, let version, isVersion(version) else { return nil }
        return ActiveCounter(platform: platform, version: version)
    }

    nonisolated static func isVersion(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return (2...4).contains(parts.count)
            && parts.allSatisfy { (1...4).contains($0.count) && $0.allSatisfy { $0.isASCII && $0.isNumber } }
    }

    var isRunning: Bool { loop != nil }

    func start() {
        if observer == nil {
            observer = NotificationCenter.default.addObserver(
                forName: ActiveCountPreference.didChangeNotification, object: defaults, queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.followPreference() }
            }
        }
        followPreference()
    }

    func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        loop?.cancel()
        loop = nil
    }

    private func followPreference() {
        guard ActiveCountPreference.isOn(in: defaults) else {
            loop?.cancel()
            loop = nil
            return
        }
        guard loop == nil else { return }
        let (firstCheck, interval) = (firstCheck, interval)
        loop = Task { [weak self] in
            try? await Task.sleep(for: firstCheck)
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: interval)
            }
        }
    }

    func check() async {
        guard ActiveCountPreference.isOn(in: defaults) else { return }
        let periods = ActivePeriods(now())
        let ping = Ping(platform: platform, arch: Self.arch, version: version,
                        d: defaults.string(forKey: ActiveCountPreference.dayKey) != periods.day,
                        w: defaults.string(forKey: ActiveCountPreference.weekKey) != periods.week,
                        m: defaults.string(forKey: ActiveCountPreference.monthKey) != periods.month)
        guard ping.d || ping.w || ping.m else { return }
        guard await send(ping), !Task.isCancelled, ActiveCountPreference.isOn(in: defaults) else { return }
        if ping.d { defaults.set(periods.day, forKey: ActiveCountPreference.dayKey) }
        if ping.w { defaults.set(periods.week, forKey: ActiveCountPreference.weekKey) }
        if ping.m { defaults.set(periods.month, forKey: ActiveCountPreference.monthKey) }
    }

    nonisolated static func request(for ping: Ping) -> URLRequest {
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Yardlet/\(ping.version)", forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONEncoder().encode(ping)
        return request
    }

    @Sendable nonisolated static func post(_ ping: Ping) async -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 15
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (_, response) = try? await session.data(for: request(for: ping)),
              let status = (response as? HTTPURLResponse)?.statusCode else { return false }
        return (200...299).contains(status)
    }
}
