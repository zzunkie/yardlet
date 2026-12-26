import Foundation

enum TaskResourceOwner: Hashable, Sendable {
    case task(UUID)
    case codexAppServer(CodexAppServerIdentity)
    case agentProcess(HarnessKind)

    var taskID: UUID? {
        if case let .task(id) = self { return id }
        return nil
    }

    var isSharedHost: Bool {
        switch self {
        case .task: false
        case .codexAppServer, .agentProcess: true
        }
    }
}

struct CodexAppServerIdentity: Hashable, Sendable {
    let connection: ProviderConnection?
    let environmentScope: SessionEnvironmentScope
}

enum TaskResourceLocation: Int, Hashable, Comparable, Sendable {
    case yardlet
    case claudeApp
    case otherApp

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

final class TaskProcessRegistry: @unchecked Sendable {
    static let shared = TaskProcessRegistry()

    private let lock = NSLock()
    private var owners: [Int32: TaskResourceOwner] = [:]

    func register(_ processID: Int32, owner: TaskResourceOwner) {
        guard processID > 0 else { return }
        lock.withLock { owners[processID] = owner }
    }

    func unregister(_ processID: Int32, owner: TaskResourceOwner) {
        lock.withLock {
            if owners[processID] == owner { owners[processID] = nil }
        }
    }

    var registered: [Int32: TaskResourceOwner] {
        lock.withLock { owners }
    }
}

struct ProcessTableEntry: Equatable, Sendable {
    let processID: Int32
    let parentID: Int32
    let startMicroseconds: Int64
}

struct ProcessUsageReading: Equatable, Sendable {
    var cpuNanoseconds: UInt64
    var endedChildrenCPUNanoseconds: UInt64 = 0
    var memoryBytes: UInt64 = 0
}

protocol ProcessTableReading: Sendable {
    var mayHoldLeftBehind: Bool { get }
    func entries() -> [ProcessTableEntry]
    func usage(of processID: Int32) -> ProcessUsageReading?
    func listeningPorts(of processID: Int32) -> [Int]
    func environment(_ names: Set<String>, of processID: Int32) -> [String: String]
    func name(of processID: Int32) -> String?
}

extension ProcessTableReading {
    var mayHoldLeftBehind: Bool { true }
    func listeningPorts(of processID: Int32) -> [Int] { [] }
    func environment(_ names: Set<String>, of processID: Int32) -> [String: String] { [:] }
    func name(of processID: Int32) -> String? { nil }
}

struct TaskResourceSampleTime: Equatable, Sendable {
    var uptimeNanoseconds: UInt64
    var wallMicroseconds: Int64

    static func now() -> TaskResourceSampleTime {
        TaskResourceSampleTime(
            uptimeNanoseconds: UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000),
            wallMicroseconds: Int64(Date().timeIntervalSince1970 * 1_000_000)
        )
    }
}

struct TaskResourceRoot: Equatable, Sendable {
    var owner: TaskResourceOwner
    var location: TaskResourceLocation
    var processID: Int32
    var reportedStartMicroseconds: Int64? = nil
    var skipsDescendantsOf: Int32? = nil
}

struct TaskResourceAttribution: Sendable {
    var toolSessions: [String: UUID] = [:]
    var codexThreads: [String: UUID] = [:]
    var antigravityConversations: [String: UUID] = [:]
    var claudeSessions: [String: UUID] = [:]
    var ownProcessID: Int32 = 0

    var isEmpty: Bool {
        toolSessions.isEmpty && codexThreads.isEmpty && antigravityConversations.isEmpty && claudeSessions.isEmpty
    }

    func task(ofCommand environment: [String: String], under host: TaskResourceOwner,
              hostEnvironment: [String: String]) -> UUID? {
        func value(_ name: String) -> String? {
            guard let value = environment[name], !value.isEmpty, value != hostEnvironment[name] else { return nil }
            return value.lowercased()
        }
        if let session = value(ProcessEnvironmentCache.toolSessionVariable), let task = toolSessions[session] {
            return task
        }
        switch host {
        case .codexAppServer:
            return value(ProcessEnvironmentCache.codexThreadVariable).flatMap { codexThreads[$0] }
        case .agentProcess(.antigravityCLI):
            return value(ProcessEnvironmentCache.antigravityConversationVariable)
                .flatMap { antigravityConversations[$0] }
        case .agentProcess, .task:
            return nil
        }
    }

    func task(ofLeftBehind environment: [String: String]) -> UUID? {
        if let session = environment[ProcessEnvironmentCache.claudeSessionVariable]?.lowercased(),
           environment[ProcessEnvironmentCache.claudeEntrypointVariable] == ProcessEnvironmentCache.yardletClaudeEntrypoint,
           let task = claudeSessions[session] { return task }
        if let thread = environment[ProcessEnvironmentCache.codexThreadVariable]?.lowercased() {
            return codexThreads[thread]
        }
        if let conversation = environment[ProcessEnvironmentCache.antigravityConversationVariable]?.lowercased() {
            return antigravityConversations[conversation]
        }
        return nil
    }
}

struct TaskResourceMeasurement: Equatable, Sendable {
    var owner: TaskResourceOwner
    var locations: Set<TaskResourceLocation>
    var processCount: Int
    var memoryBytes: UInt64
    var cpuNanoseconds: UInt64?
    var intervalNanoseconds: UInt64?
}

struct TaskResourceSampler {
    static let reportedStartTolerance: Int64 = 30_000_000

    private struct ProcessKey: Hashable {
        let processID: Int32
        let start: Int64
    }

    private struct RootKey: Hashable {
        let processID: Int32
        let owner: TaskResourceOwner
    }

    private var previousTotals: [ProcessKey: UInt64] = [:]
    private var previousMembers: [TaskResourceOwner: Set<ProcessKey>] = [:]
    private var previousParents: [ProcessKey: Int32] = [:]
    private var previousCollecting: [TaskResourceOwner: [Int32: ProcessKey]] = [:]
    private var previousTime: TaskResourceSampleTime?
    private(set) var yardletDescendants: [TaskResourceOwner: [ProcessTableEntry]] = [:]
    private(set) var lastEntries: [ProcessTableEntry] = []
    private(set) var claimedProcessIDs = Set<Int32>()
    private var rootStarts: [RootKey: Int64] = [:]

    mutating func sample(
        _ roots: [TaskResourceRoot], table: some ProcessTableReading, at time: TaskResourceSampleTime
    ) -> [TaskResourceMeasurement] {
        var environments = ProcessEnvironmentCache()
        return sample(roots, table: table, at: time, attribution: TaskResourceAttribution(), environments: &environments)
    }

    mutating func sample(
        _ roots: [TaskResourceRoot], table: some ProcessTableReading, at time: TaskResourceSampleTime,
        attribution: TaskResourceAttribution, environments: inout ProcessEnvironmentCache
    ) -> [TaskResourceMeasurement] {
        guard !roots.isEmpty else {
            self = TaskResourceSampler()
            return []
        }
        let entries = table.entries()
        var byID: [Int32: ProcessTableEntry] = [:]
        byID.reserveCapacity(entries.count)
        var children: [Int32: [Int32]] = [:]
        for entry in entries {
            byID[entry.processID] = entry
            if entry.parentID != entry.processID { children[entry.parentID, default: []].append(entry.processID) }
        }

        environments.forgetEnded(byID)
        var claimed = Set<Int32>()
        var owners: [TaskResourceOwner] = []
        var members: [TaskResourceOwner: [ProcessTableEntry]] = [:]
        var locations: [TaskResourceOwner: Set<TaskResourceLocation>] = [:]
        var nextRootStarts: [RootKey: Int64] = [:]
        var descendants: [TaskResourceOwner: [ProcessTableEntry]] = [:]
        func count(_ owner: TaskResourceOwner, at location: TaskResourceLocation) {
            if members[owner] == nil {
                owners.append(owner)
                members[owner] = []
            }
            locations[owner, default: []].insert(location)
        }
        func follow(_ top: Int32, for owner: TaskResourceOwner, at location: TaskResourceLocation,
                    root: Int32?, hostEnvironment: [String: String]?) {
            var queue = [(top, owner)]
            var index = 0
            while index < queue.count {
                let (processID, parentOwner) = queue[index]
                index += 1
                guard claimed.insert(processID).inserted, let process = byID[processID] else { continue }
                var owner = parentOwner
                if let hostEnvironment, owner.isSharedHost, processID != root,
                   let task = attribution.task(ofCommand: environments.environment(of: process, table: table),
                                               under: owner, hostEnvironment: hostEnvironment) {
                    owner = .task(task)
                    count(owner, at: location)
                }
                members[owner, default: []].append(process)
                if location == .yardlet, processID != root {
                    descendants[owner, default: []].append(process)
                }
                for child in children[processID] ?? [] { queue.append((child, owner)) }
            }
        }

        let attributes = !attribution.isEmpty
        for root in roots {
            let rootKey = RootKey(processID: root.processID, owner: root.owner)
            let known = rootStarts[rootKey]
            nextRootStarts[rootKey] = known
            guard let entry = byID[root.processID], !claimed.contains(root.processID) else { continue }
            if let known, known != entry.startMicroseconds { continue }
            nextRootStarts[rootKey] = entry.startMicroseconds
            if let reported = root.reportedStartMicroseconds,
               abs(reported - entry.startMicroseconds) > Self.reportedStartTolerance { continue }
            if let ancestor = root.skipsDescendantsOf, Self.descends(entry, from: ancestor, in: byID) { continue }

            count(root.owner, at: root.location)
            var hostEnvironment: [String: String]?
            if attributes, root.owner.isSharedHost {
                hostEnvironment = environments.environment(of: entry, table: table)
            }
            follow(root.processID, for: root.owner, at: root.location, root: root.processID,
                   hostEnvironment: hostEnvironment)
        }
        if !attribution.claudeSessions.isEmpty || !attribution.codexThreads.isEmpty
            || !attribution.antigravityConversations.isEmpty {
            for entry in entries where entry.parentID == 1 && entry.processID != attribution.ownProcessID
                && !claimed.contains(entry.processID) {
                guard let task = attribution.task(ofLeftBehind: environments.environment(of: entry, table: table))
                else { continue }
                count(.task(task), at: .yardlet)
                follow(entry.processID, for: .task(task), at: .yardlet, root: nil, hostEnvironment: nil)
            }
        }
        rootStarts = nextRootStarts
        yardletDescendants = descendants
        lastEntries = entries
        claimedProcessIDs = claimed

        var totals: [ProcessKey: UInt64] = [:]
        var memory: [TaskResourceOwner: UInt64] = [:]
        var keys: [TaskResourceOwner: Set<ProcessKey>] = [:]
        var parents: [ProcessKey: Int32] = [:]
        var collecting: [TaskResourceOwner: [Int32: ProcessKey]] = [:]
        for owner in owners {
            var ownerKeys = Set<ProcessKey>()
            var ownerCollecting: [Int32: ProcessKey] = [:]
            let isHost = owner.isSharedHost
            var ownerMemory: UInt64 = 0
            for process in members[owner] ?? [] {
                let key = ProcessKey(processID: process.processID, start: process.startMicroseconds)
                ownerKeys.insert(key)
                parents[key] = process.parentID
                if !isHost { ownerCollecting[process.processID] = key }
                if let usage = table.usage(of: process.processID) {
                    totals[key] = isHost ? usage.cpuNanoseconds : usage.cpuNanoseconds &+ usage.endedChildrenCPUNanoseconds
                    ownerMemory &+= usage.memoryBytes
                } else if let earlier = previousTotals[key] {
                    totals[key] = earlier
                }
            }
            keys[owner] = ownerKeys
            collecting[owner] = ownerCollecting
            memory[owner] = ownerMemory
        }

        let measurements = owners.map { owner -> TaskResourceMeasurement in
            let ownerKeys = keys[owner] ?? []
            var measurement = TaskResourceMeasurement(
                owner: owner, locations: locations[owner] ?? [], processCount: ownerKeys.count,
                memoryBytes: memory[owner] ?? 0
            )
            guard let previousTime, let before = previousMembers[owner],
                  time.uptimeNanoseconds > previousTime.uptimeNanoseconds else { return measurement }
            var used: Int64 = 0
            for key in ownerKeys {
                guard let total = totals[key] else { continue }
                if let earlier = previousTotals[key] {
                    used += Int64(clamping: total) - Int64(clamping: earlier)
                } else if key.start >= previousTime.wallMicroseconds {
                    used += Int64(clamping: total)
                }
            }
            let collectedBefore = previousCollecting[owner] ?? [:]
            let collectingNow = collecting[owner] ?? [:]
            for key in before where totals[key] == nil {
                var current = key
                var holder: ProcessKey?
                for _ in 0..<64 {
                    guard let parent = previousParents[current], let parentKey = collectedBefore[parent] else { break }
                    if totals[parentKey] == nil {
                        current = parentKey
                        continue
                    }
                    if collectingNow[parent] == parentKey { holder = parentKey }
                    break
                }
                guard holder != nil else { continue }
                used -= Int64(clamping: previousTotals[key] ?? 0)
            }
            measurement.cpuNanoseconds = UInt64(max(0, used))
            measurement.intervalNanoseconds = time.uptimeNanoseconds - previousTime.uptimeNanoseconds
            return measurement
        }

        previousTotals = totals
        previousMembers = keys
        previousParents = parents
        previousCollecting = collecting
        previousTime = time
        return measurements
    }

    private static func descends(_ entry: ProcessTableEntry, from ancestor: Int32,
                                 in byID: [Int32: ProcessTableEntry]) -> Bool {
        var parent = entry.parentID
        for _ in 0..<64 {
            if parent == ancestor { return true }
            guard parent > 1, let next = byID[parent], next.parentID != parent else { return false }
            parent = next.parentID
        }
        return false
    }
}

struct TaskResourceUsage: Equatable, Sendable {
    var owner: TaskResourceOwner
    var locations: Set<TaskResourceLocation>
    var processCount: Int
    var memoryBytes: UInt64
    var cpuPercent: Double?
    var isBusy: Bool
}

struct TaskResourceAverager {
    static let window: UInt64 = 10_000_000_000
    static let minimumCoverage: UInt64 = 8_500_000_000
    static let busyAbove: Double = 50
    static let idleBelow: Double = 25

    private struct Interval {
        let cpu: UInt64
        let length: UInt64
    }

    private var history: [TaskResourceOwner: [Interval]] = [:]
    private var busy = Set<TaskResourceOwner>()

    mutating func update(_ measurements: [TaskResourceMeasurement]) -> [TaskResourceUsage] {
        var nextHistory: [TaskResourceOwner: [Interval]] = [:]
        var nextBusy = Set<TaskResourceOwner>()
        let usages = measurements.map { measurement -> TaskResourceUsage in
            var intervals = history[measurement.owner] ?? []
            if let cpu = measurement.cpuNanoseconds, let length = measurement.intervalNanoseconds, length > 0 {
                let share = min(1, Double(Self.window) / Double(length))
                intervals.append(Interval(cpu: UInt64(Double(cpu) * share), length: min(length, Self.window)))
            }
            var covered: UInt64 = 0
            var kept = 0
            for interval in intervals.reversed() where covered < Self.window {
                covered += interval.length
                kept += 1
            }
            intervals = Array(intervals.suffix(kept))
            nextHistory[measurement.owner] = intervals

            let percent = covered > 0
                ? Double(intervals.reduce(0) { $0 + $1.cpu }) / Double(covered) * 100 : nil
            var isBusy = busy.contains(measurement.owner)
            if let percent {
                isBusy = isBusy ? percent >= Self.idleBelow
                    : percent >= Self.busyAbove && covered >= Self.minimumCoverage
            }
            if isBusy { nextBusy.insert(measurement.owner) }
            return TaskResourceUsage(
                owner: measurement.owner, locations: measurement.locations,
                processCount: measurement.processCount, memoryBytes: measurement.memoryBytes,
                cpuPercent: percent, isBusy: isBusy
            )
        }
        history = nextHistory
        busy = nextBusy
        return usages
    }
}

struct RegisteredClaudeSession: Equatable, Sendable {
    let processID: Int32
    let sessionID: String
    let startedAtMicroseconds: Int64?
    let entrypoint: String?

    var location: TaskResourceLocation {
        entrypoint == "claude-desktop" ? .claudeApp : .otherApp
    }
}

struct ClaudeSessionRegistryReader {
    private struct Cached {
        let modified: Date
        let size: Int
        let session: RegisteredClaudeSession?
    }

    private var cache: [String: [String: Cached]] = [:]

    mutating func sessions(in folder: URL) -> [RegisteredClaudeSession] {
        let path = folder.path(percentEncoded: false)
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else {
            cache[path] = nil
            return []
        }
        let previous = cache[path] ?? [:]
        var next: [String: Cached] = [:]
        var sessions: [RegisteredClaudeSession] = []
        for file in files where file.pathExtension == "json" {
            guard let values = try? file.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let size = values.fileSize, size < 65_536 else { continue }
            let modified = values.contentModificationDate ?? .distantPast
            let name = file.lastPathComponent
            let entry: Cached
            if let cached = previous[name], cached.modified == modified, cached.size == size {
                entry = cached
            } else {
                entry = Cached(modified: modified, size: size,
                               session: (try? Data(contentsOf: file)).flatMap(Self.session(from:)))
            }
            next[name] = entry
            if let session = entry.session { sessions.append(session) }
        }
        cache[path] = next
        return sessions.sorted { $0.processID < $1.processID }
    }

    static func session(from data: Data) -> RegisteredClaudeSession? {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: data),
              let pid = value["pid"]?.doubleValue, pid > 1, pid < Double(Int32.max),
              let sessionID = value["sessionId"]?.stringValue, !sessionID.isEmpty else { return nil }
        let startedAt = value["startedAt"]?.doubleValue.flatMap { $0 > 0 && $0 < 1e15 ? Int64($0 * 1_000) : nil }
        return RegisteredClaudeSession(processID: Int32(pid), sessionID: sessionID,
                                       startedAtMicroseconds: startedAt, entrypoint: value["entrypoint"]?.stringValue)
    }
}

struct ClaudeConversationReference: Hashable, Sendable {
    let taskID: UUID
    let providerSessionID: String
    let configDirectory: URL
}

struct TaskResourceRequest: Sendable {
    var shells: [UUID: Int32] = [:]
    var claudeConversations: [ClaudeConversationReference] = []
    var findsServers = false
    var codexThreads: [String: UUID] = [:]
    var antigravityConversations: [String: UUID] = [:]
    var taskIDs: Set<UUID> = []
    var subagentHosts: [UUID: UUID] = [:]
}

struct TaskResourceSample: Equatable, Sendable {
    var usages: [TaskResourceUsage] = []
    var servers: [UUID: [TaskServerPort]] = [:]
}

actor TaskResourceEngine {
    private var sampler = TaskResourceSampler()
    private var averager = TaskResourceAverager()
    private var serverFinder = TaskServerFinder()
    private var claudeSessions = ClaudeSessionRegistryReader()
    private let table: any ProcessTableReading
    private let registry: TaskProcessRegistry
    private let ownProcessID: Int32
    private let clock: @Sendable () -> TaskResourceSampleTime

    init(
        table: any ProcessTableReading,
        registry: TaskProcessRegistry = .shared,
        ownProcessID: Int32 = ProcessInfo.processInfo.processIdentifier,
        clock: @escaping @Sendable () -> TaskResourceSampleTime = { .now() }
    ) {
        self.table = table
        self.registry = registry
        self.ownProcessID = ownProcessID
        self.clock = clock
    }

    func sample(_ request: TaskResourceRequest) -> [TaskResourceUsage] {
        takeSample(request).usages
    }

    func takeSample(_ request: TaskResourceRequest) -> TaskResourceSample {
        let roots = roots(for: request)
        let attribution = attribution(for: request)
        let measurements = sampler.sample(roots, table: table, at: clock(), attribution: attribution,
                                          environments: &serverFinder.environments)
        var sample = TaskResourceSample(usages: averager.update(measurements))
        if request.findsServers {
            let entries = !roots.isEmpty ? sampler.lastEntries : table.mayHoldLeftBehind ? table.entries() : []
            sample.servers = serverFinder.servers(
                descendants: sampler.yardletDescendants, entries: entries,
                claimed: sampler.claimedProcessIDs, table: table,
                claudeSessions: attribution.claudeSessions, codexThreads: attribution.codexThreads,
                antigravityConversations: attribution.antigravityConversations)
        }
        return sample
    }

    func attribution(for request: TaskResourceRequest) -> TaskResourceAttribution {
        var attribution = TaskResourceAttribution(codexThreads: request.codexThreads,
                                                  antigravityConversations: request.antigravityConversations,
                                                  ownProcessID: ownProcessID)
        for id in request.taskIDs { attribution.toolSessions[id.uuidString.lowercased()] = id }
        for (run, host) in request.subagentHosts { attribution.toolSessions[run.uuidString.lowercased()] = host }
        for reference in request.claudeConversations
        where attribution.claudeSessions[reference.providerSessionID.lowercased()] == nil {
            attribution.claudeSessions[reference.providerSessionID.lowercased()] = reference.taskID
        }
        return attribution
    }

    func roots(for request: TaskResourceRequest) -> [TaskResourceRoot] {
        var roots = registry.registered.sorted { $0.key < $1.key }.map { processID, owner in
            let host = owner.taskID.flatMap { request.subagentHosts[$0] }.map(TaskResourceOwner.task) ?? owner
            return TaskResourceRoot(owner: host, location: .yardlet, processID: processID)
        }
        roots += request.shells.sorted { $0.value < $1.value }.map {
            TaskResourceRoot(owner: .task($0.key), location: .yardlet, processID: $0.value)
        }

        var folders: [URL: URL] = [:]
        var tasksByFolder: [String: [String: UUID]] = [:]
        for reference in request.claudeConversations {
            let folder = folders[reference.configDirectory] ?? reference.configDirectory
                .appending(path: "sessions", directoryHint: .isDirectory)
                .resolvingSymlinksInPath().standardizedFileURL
            folders[reference.configDirectory] = folder
            let id = reference.providerSessionID.lowercased()
            var path = folder.path(percentEncoded: false)
            if path.count > 1, path.hasSuffix("/") { path.removeLast() }
            if tasksByFolder[path]?[id] == nil { tasksByFolder[path, default: [:]][id] = reference.taskID }
        }
        for (path, tasks) in tasksByFolder.sorted(by: { $0.key < $1.key }) {
            for session in claudeSessions.sessions(in: URL(filePath: path, directoryHint: .isDirectory)) {
                guard let task = tasks[session.sessionID.lowercased()] else { continue }
                roots.append(TaskResourceRoot(
                    owner: .task(task), location: session.location, processID: session.processID,
                    reportedStartMicroseconds: session.startedAtMicroseconds,
                    skipsDescendantsOf: ownProcessID
                ))
            }
        }
        return roots
    }
}
