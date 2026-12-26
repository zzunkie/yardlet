import Foundation
#if canImport(Network)
import Network
#endif

public enum SteadyTime {
    private static let began = (date: Date(), instant: SuspendingClock.now)

    public static var now: Date {
        began.date.addingTimeInterval(began.instant.duration(to: .now) / .seconds(1))
    }
}

struct RemoteMoment: Sendable {
    private let awake = SuspendingClock.now
    private let real = ContinuousClock.now

    var secondsAwake: TimeInterval { awake.duration(to: .now) / .seconds(1) }
    var seconds: TimeInterval { real.duration(to: .now) / .seconds(1) }

    func isBefore(_ other: RemoteMoment) -> Bool { awake < other.awake }
}

public struct RemoteRateBucket: Sendable {
    public let capacity: Double
    public let perSecond: Double
    private var tokens: Double
    private var updatedAt: Date

    public init(capacity: Double, perSecond: Double, now: Date = Date()) {
        self.capacity = capacity
        self.perSecond = perSecond
        tokens = capacity
        updatedAt = now
    }

    public mutating func take(now: Date = Date()) -> Bool {
        refill(now)
        guard tokens >= 1 else { return false }
        tokens -= 1
        return true
    }

    public mutating func hasTokens(now: Date = Date()) -> Bool {
        refill(now)
        return tokens > 0
    }

    public mutating func spend(_ amount: Double, now: Date = Date()) {
        refill(now)
        tokens -= amount
    }

    private mutating func refill(_ now: Date) {
        tokens = min(capacity, tokens + max(0, now.timeIntervalSince(updatedAt)) * perSecond)
        updatedAt = now
    }
}

extension RemoteProtocol {
    public static let maxQueuedMessages = 64
    public static let maxQueuedBytes = 16 * 1024 * 1024
    public static let maxQueuedBytesTotal = 64 * 1024 * 1024
}

public struct RemoteRateLimiter: Sendable {
    private var requests: RemoteRateBucket
    private var commands: RemoteRateBucket
    private var tab: RemoteRateBucket
    private var terminal: RemoteRateBucket
    public private(set) var refusedInARow = 0
    public static let refusalsBeforeClosing = 20

    public init(now: Date = Date()) {
        requests = RemoteRateBucket(capacity: 30, perSecond: 10, now: now)
        commands = RemoteRateBucket(capacity: 10, perSecond: 1.0 / 3.0, now: now)
        tab = RemoteRateBucket(capacity: 60, perSecond: 30, now: now)
        terminal = RemoteRateBucket(capacity: 120, perSecond: 60, now: now)
    }

    public mutating func admit(isCommand: Bool, isTabTraffic: Bool = false, isTerminalTraffic: Bool = false, now: Date = Date()) -> Bool {
        var admitted: Bool
        if isTerminalTraffic {
            admitted = terminal.take(now: now)
        } else if isTabTraffic {
            admitted = tab.take(now: now)
        } else {
            admitted = requests.take(now: now)
            if admitted, isCommand { admitted = commands.take(now: now) }
        }
        refusedInARow = admitted ? 0 : refusedInARow + 1
        return admitted
    }
}

public enum RemoteHandshakeAdmission {
    public static let maxWaiting = 16
    public static let maxWaitingPerHost = 4
    public static let handshakeTimeout: TimeInterval = 10

    public static func displaced<ID: Hashable>(waiting: [(id: ID, host: String, since: Date)], host: String) -> [ID] {
        var remaining = waiting.sorted { $0.since < $1.since }
        var closing: [ID] = []
        if let oldest = remaining.first(where: { $0.host == host }),
           remaining.count(where: { $0.host == host }) >= maxWaitingPerHost {
            closing.append(oldest.id)
            remaining.removeAll { $0.id == oldest.id }
        }
        if remaining.count >= maxWaiting, let oldest = remaining.first { closing.append(oldest.id) }
        return closing
    }

    #if canImport(Network)
    public static func host(of endpoint: NWEndpoint) -> String {
        guard case let .hostPort(host, _) = endpoint else { return "\(endpoint)" }
        switch host {
        case let .ipv4(value): return "\(value)"
        case let .ipv6(value): return "\(value)"
        case let .name(name, _): return name
        @unknown default: return "\(host)"
        }
    }
    #endif
}

public final class RemoteAuditLog: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var at: Date
        public var device: String?
        public var type: String
        public var task: String?
        public var schedule: String?
        public var project: String? = nil
        public var setting: String? = nil
        public var file: String?
        public var input: String?
        public var byteCount: Int?
        public var result: String
        public var reason: String? = nil
        public var origin: String? = nil
        public var permissions: [String]? = nil
    }

    private let fileURL: URL
    private let queue = DispatchQueue(label: "yardlet.remote.audit")
    private let keptLines: Int
    private var nextTrimCheck: UInt64 = 0

    public init(fileURL: URL, keptLines: Int = 2_000) {
        self.fileURL = fileURL
        self.keptLines = keptLines
    }

    public func record(device: String?, type: String, task: String?, schedule: String? = nil, project: String? = nil,
                       setting: String? = nil, file: String? = nil, input: String? = nil, byteCount: Int? = nil,
                       result: String, reason: String? = nil, origin: String? = nil, permissions: [String]? = nil,
                       at: Date = Date()) {
        let entry = Entry(at: at, device: device, type: type, task: task, schedule: schedule, project: project,
                          setting: setting, file: file, input: input, byteCount: byteCount, result: result, reason: reason,
                          origin: origin, permissions: permissions)
        queue.async { [self, fileURL, keptLines] in
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.sortedKeys]
            guard var line = try? encoder.encode(entry) else { return }
            line.append(0x0A)
            if !KeptFile.exists(fileURL) {
                try? RemotePrivateFile.write(Data(), to: fileURL)
            }
            guard let handle = try? KeptFile.patiently({ try FileHandle(forWritingTo: fileURL) }) else { return }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: line)
            let size = try? handle.offset()
            try? handle.close()
            if let size, size > max(UInt64(keptLines * 200), nextTrimCheck),
               let data = try? Data(contentsOf: fileURL) {
                let lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
                if lines.count > keptLines + keptLines / 4 {
                    let kept = lines.suffix(keptLines).joined(separator: [0x0A]) + [0x0A]
                    try? RemotePrivateFile.write(Data(kept), to: fileURL)
                    nextTrimCheck = 0
                } else {
                    nextTrimCheck = size + size / 4
                }
            }
        }
    }

    public func flush() {
        queue.sync {}
    }

    public func entries() -> [Entry] {
        flush()
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(Entry.self, from: Data($0)) }
    }
}
