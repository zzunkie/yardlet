import Foundation

// Task Resource Usage: how much CPU and memory each task's processes use. One sampler reads the
// process table, follows each task's process tree from the processes known to be the task's, and
// averages the CPU those trees used over the last few seconds. This file holds the platform-neutral
// part; `LiveProcessTable` (Platform/macOS) reads the table.

/// Whom a process tree's CPU and memory count toward.
enum TaskResourceOwner: Hashable, Sendable {
    /// A Yardlet task: the processes Yardlet started for it, or the Claude process another app
    /// runs its conversation in.
    case task(UUID)
    /// A Codex App Server Yardlet runs for one account. Many tasks share it, so it is its own row; the
    /// commands it runs for a task count for that task (`TaskResourceAttribution`).
    case codexAppServer(CodexAppServerIdentity)
    /// An ACP agent's process Yardlet runs (`ACPProcessLane`), which the agent's open tasks share:
    /// Antigravity's, whose commands name their conversation. It is its own row, as a Codex App Server
    /// is, and the commands it runs for a task count for that task.
    case agentProcess(HarnessKind)

    var taskID: UUID? {
        if case let .task(id) = self { return id }
        return nil
    }

    /// A process several tasks share, whose commands are told apart by their environment.
    var isSharedHost: Bool {
        switch self {
        case .task: false
        case .codexAppServer, .agentProcess: true
        }
    }
}

/// One Codex App Server Yardlet runs: an account's login (nil is the default login) in one storage
/// scope, as `HarnessRegistry` keys its Codex adapters.
struct CodexAppServerIdentity: Hashable, Sendable {
    let connection: ProviderConnection?
    let environmentScope: SessionEnvironmentScope
}

/// Where a counted process tree runs.
enum TaskResourceLocation: Int, Hashable, Comparable, Sendable {
    /// Yardlet started it.
    case yardlet
    /// The Claude desktop app runs it (Claude Code's `entrypoint` is `claude-desktop`).
    case claudeApp
    /// Another program runs a Claude process for the conversation, such as a terminal.
    case otherApp

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The processes Yardlet itself starts for tasks and for the Codex App Servers they share, by
/// process ID. A transport or shell registers its process right after starting it and removes it
/// when it ends; the sampler counts each one with everything it starts.
final class TaskProcessRegistry: @unchecked Sendable {
    static let shared = TaskProcessRegistry()

    private let lock = NSLock()
    private var owners: [Int32: TaskResourceOwner] = [:]

    func register(_ processID: Int32, owner: TaskResourceOwner) {
        guard processID > 0 else { return }
        lock.withLock { owners[processID] = owner }
    }

    /// Removes the registration, unless the ID has since been registered for another owner.
    func unregister(_ processID: Int32, owner: TaskResourceOwner) {
        lock.withLock {
            if owners[processID] == owner { owners[processID] = nil }
        }
    }

    var registered: [Int32: TaskResourceOwner] {
        lock.withLock { owners }
    }
}

// MARK: - Process table

/// One process in the system's process table: its parent, and when it started (microseconds since
/// 1970), which tells it apart from a later process given the same ID.
struct ProcessTableEntry: Equatable, Sendable {
    let processID: Int32
    let parentID: Int32
    let startMicroseconds: Int64
}

/// What one process has used so far.
struct ProcessUsageReading: Equatable, Sendable {
    /// CPU time it used itself, user and system, in nanoseconds.
    var cpuNanoseconds: UInt64
    /// CPU time of its children that have ended and that it collected, in nanoseconds. A command
    /// that starts and ends between two samples shows up here.
    var endedChildrenCPUNanoseconds: UInt64 = 0
    /// Its memory footprint, the figure Activity Monitor's Memory column shows.
    var memoryBytes: UInt64 = 0
}

/// The system's process table. The app reads it through `LiveProcessTable`; tests give their own.
protocol ProcessTableReading: Sendable {
    /// Every process now running.
    func entries() -> [ProcessTableEntry]
    /// What the process has used, or nil when it cannot be read (it has ended, or belongs to
    /// another user).
    func usage(of processID: Int32) -> ProcessUsageReading?
    /// The TCP ports the process listens on that `localhost` reaches: bound to a loopback address or
    /// to every address. Empty when it listens on none or cannot be read.
    func listeningPorts(of processID: Int32) -> [Int]
    /// The values of the environment variables `names` the process started with, those it has; empty
    /// when it cannot be read (it has ended, or belongs to another user).
    func environment(_ names: Set<String>, of processID: Int32) -> [String: String]
    /// The process's name, as Activity Monitor shows it.
    func name(of processID: Int32) -> String?
}

extension ProcessTableReading {
    func listeningPorts(of processID: Int32) -> [Int] { [] }
    func environment(_ names: Set<String>, of processID: Int32) -> [String: String] { [:] }
    func name(of processID: Int32) -> String? { nil }
}

/// When a sample was taken: time since boot without sleep, for the interval a CPU figure covers,
/// and the wall clock, to compare with when processes started.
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

// MARK: - Sampling

/// A process whose tree counts toward an owner.
struct TaskResourceRoot: Equatable, Sendable {
    var owner: TaskResourceOwner
    var location: TaskResourceLocation
    var processID: Int32
    /// When another app says the process started (Claude Code's `startedAt`), in microseconds since
    /// 1970. A process that started further than `TaskResourceSampler.reportedStartTolerance` from
    /// it took the ID of a process that ended without removing its file, and is not counted.
    var reportedStartMicroseconds: Int64? = nil
    /// Another app's process is not counted when it runs under this process (Yardlet): Yardlet's
    /// own processes count through their own roots.
    var skipsDescendantsOf: Int32? = nil
}

/// Which task the processes of a shared host's tree (a Codex App Server, `agy acp`) and the processes
/// left to launchd were started for, by what their environment says. Each ID is lowercased.
struct TaskResourceAttribution: Sendable {
    /// Each Yardlet task and running `run_agent` subagent by its ID, as `YARDLET_TOOLS_SESSION` gives it
    /// to the Yardlet MCP server, with the sidebar task it counts for.
    var toolSessions: [String: UUID] = [:]
    /// Each Codex thread (`CODEX_THREAD_ID`) with its task.
    var codexThreads: [String: UUID] = [:]
    /// Each Antigravity conversation (`ANTIGRAVITY_CONVERSATION_ID`) with its task.
    var antigravityConversations: [String: UUID] = [:]
    /// Each Claude conversation Yardlet's own CLI runs (`CLAUDE_CODE_SESSION_ID`), for the processes its
    /// commands left to launchd.
    var claudeSessions: [String: UUID] = [:]
    /// Yardlet itself, which is never another task's process.
    var ownProcessID: Int32 = 0

    var isEmpty: Bool {
        toolSessions.isEmpty && codexThreads.isEmpty && antigravityConversations.isEmpty && claudeSessions.isEmpty
    }

    /// The task a process under a shared host runs for: the Yardlet MCP server's task, else the thread or
    /// conversation its host names. A value the host itself carries (inherited from whoever started
    /// Yardlet) names no task.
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

    /// The task of a process launchd took over: the Yardlet Claude conversation, the Codex thread or the
    /// Antigravity conversation its environment names.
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

/// One owner's process tree in one sample.
struct TaskResourceMeasurement: Equatable, Sendable {
    var owner: TaskResourceOwner
    var locations: Set<TaskResourceLocation>
    var processCount: Int
    var memoryBytes: UInt64
    /// The CPU time the tree used since the previous sample and how long that was, both in
    /// nanoseconds; nil on the owner's first sample.
    var cpuNanoseconds: UInt64?
    var intervalNanoseconds: UInt64?
}

/// Follows each root's process tree through one read of the process table and measures the CPU
/// each tree used since the previous sample.
///
/// A tree's CPU in an interval is the change of its processes' totals, where a process's total is
/// its own CPU time plus that of the children it collected. A child that ends moves its time into
/// its parent's total, so the tree's sum carries on unbroken, and a command that starts and ends
/// between samples is counted through its parent. Per process:
/// - seen in the previous sample: its total minus the previous one;
/// - started since the previous sample: its whole total;
/// - already running but not counted before (newly found): nothing this time, its total is the
///   baseline for the next sample;
/// - gone since the previous sample: its previous total is taken off, because its parent's total
///   now holds it. An ended child its parent has not collected yet keeps its last reading until it
///   is collected, so the time is neither lost nor counted twice.
/// A tree whose processes left it otherwise (the root ended, a child was handed to another parent)
/// would go below zero; it counts as zero.
///
/// A shared host (a Codex App Server, `agy acp`) runs commands for many tasks. A process under it whose
/// environment names a task (`TaskResourceAttribution`) counts, with everything under it, for that
/// task; so does a process left to launchd whose environment names one. Where a tree is split, a
/// command's time must not cross over when it ends: the kernel moves it into its parent's total, the
/// host's, which is another owner's. So a host's processes leave their ended children out of their
/// totals, and a gone process's previous total is taken off its owner only when the nearest ancestor
/// still running (its parent, or the parent's parent when both ended) is the same owner's and collects
/// ended children: otherwise its time went to no one the owner counts.
struct TaskResourceSampler {
    /// Claude Code writes `startedAt` as it starts, within moments of the process's own start.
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
    /// Each counted process's parent, and the processes of each owner whose totals hold their ended
    /// children's time: where a gone process's time went.
    private var previousParents: [ProcessKey: Int32] = [:]
    private var previousCollecting: [TaskResourceOwner: [Int32: ProcessKey]] = [:]
    private var previousTime: TaskResourceSampleTime?
    /// The last sample's processes that Yardlet's own roots started, by owner, nearest the root
    /// first: the processes a task's servers can be (`TaskServerFinder`). The roots themselves (the
    /// harness, the shell) are left out.
    private(set) var yardletDescendants: [TaskResourceOwner: [ProcessTableEntry]] = [:]
    /// The last sample's process table, and the processes some root's tree took, for the servers whose
    /// shell ended and left them to launchd.
    private(set) var lastEntries: [ProcessTableEntry] = []
    private(set) var claimedProcessIDs = Set<Int32>()
    /// When each root's process started, from the first sample that saw it, for as long as the root
    /// is given. A registration whose process ended unnoticed is not followed into another process
    /// that later took its ID.
    private var rootStarts: [RootKey: Int64] = [:]

    /// Measures every root's tree, with no shared host split by task.
    mutating func sample(
        _ roots: [TaskResourceRoot], table: some ProcessTableReading, at time: TaskResourceSampleTime
    ) -> [TaskResourceMeasurement] {
        var environments = ProcessEnvironmentCache()
        return sample(roots, table: table, at: time, attribution: TaskResourceAttribution(), environments: &environments)
    }

    /// Measures every root's tree. Roots come in priority order: a process two roots reach counts
    /// for the first. Reads the process table once, and each counted process's usage once; a process's
    /// environment, which `attribution` reads, once in its life (`environments`).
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
        /// Takes `top` and what runs under it for `owner`, `top` first, then the nearest. A process under
        /// a shared host that names a task starts that task's part of the tree.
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
        // What a task's commands left to launchd (a server started in the background) is still the task's.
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
            // A host's processes (the wrapper, `codex app-server`, `agy acp`, its language server) collect
            // children that ran for tasks, which count them already.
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
            // A gone process's time is in its parent's total now, or, when the parent ended too, in the
            // nearest ancestor's still running. It counts here only if that ancestor is this owner's and
            // collects ended children.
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

    /// Whether `ancestor` is among the process's ancestors.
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

// MARK: - Averaging

/// One owner's recent use, as the sidebar and the Task Resource Usage window show it.
struct TaskResourceUsage: Equatable, Sendable {
    var owner: TaskResourceOwner
    var locations: Set<TaskResourceLocation>
    var processCount: Int
    var memoryBytes: UInt64
    /// CPU over the last `TaskResourceAverager.window`, in percent of one core (two busy cores are
    /// 200); nil until two samples have seen the tree.
    var cpuPercent: Double?
    /// The tree keeps using a lot of CPU: its task's sidebar row says so.
    var isBusy: Bool
}

/// Averages each owner's CPU over the last ten seconds and decides, with hysteresis, whether it
/// keeps using a lot of CPU.
///
/// The indicator turns on when the average over a nearly full window reaches 50 % (half of one
/// core for ten seconds) and off when it drops below 25 %. An idle Claude or Codex process uses a
/// few percent and a streaming turn about 20 %; a build, a test run or a busy loop goes well past
/// 50 %. Requiring most of the window keeps a short burst (a few seconds of a quick command) from
/// lighting it, and the gap between the two thresholds keeps a load hovering around 40 % from
/// blinking on and off.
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
                intervals.append(Interval(cpu: cpu, length: length))
            }
            // The newest intervals that together cover the window.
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

// MARK: - Claude processes other apps run

/// A Claude Code process as it registers itself in its config folder's `sessions/<pid>.json`.
struct RegisteredClaudeSession: Equatable, Sendable {
    let processID: Int32
    let sessionID: String
    /// When the process started, by its own account (`startedAt`), in microseconds since 1970.
    let startedAtMicroseconds: Int64?
    /// Who started it: the Claude desktop app writes `claude-desktop`.
    let entrypoint: String?

    var location: TaskResourceLocation {
        entrypoint == "claude-desktop" ? .claudeApp : .otherApp
    }
}

/// Reads Claude Code's `sessions` folders, rereading only the files that changed since the last
/// read. The files belong to Claude Code: they are only read, and a file that is not what is
/// expected is skipped.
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

// MARK: - Engine

/// A Claude task with a conversation, and the config folder its account uses.
struct ClaudeConversationReference: Hashable, Sendable {
    let taskID: UUID
    let providerSessionID: String
    let configDirectory: URL
}

/// What the app knows on the main actor that a sample needs besides the registered processes.
struct TaskResourceRequest: Sendable {
    /// Each task's bash-mode shell.
    var shells: [UUID: Int32] = [:]
    /// Claude tasks with a conversation another app may be running. A task's conversation counts
    /// only through its own account's `sessions` folder, as `AppModel.isHeldElsewhere` reads it.
    var claudeConversations: [ClaudeConversationReference] = []
    /// Whether to find the ports the tasks' servers listen on (`TaskServersPreference`).
    var findsServers = false
    /// Each Codex task by its thread (lowercased), and each running Codex subagent's thread with its
    /// host task: what a shared App Server runs for it counts for the task.
    var codexThreads: [String: UUID] = [:]
    /// Each Antigravity task and subagent by its conversation (lowercased), as `codexThreads`.
    var antigravityConversations: [String: UUID] = [:]
    /// The tasks the app lists.
    var taskIDs: Set<UUID> = []
    /// Each running `run_agent` subagent with the task that shows it: what the subagent's processes
    /// use counts for that task.
    var subagentHosts: [UUID: UUID] = [:]
}

/// One sample: each owner's use, and the servers each task's processes run.
struct TaskResourceSample: Equatable, Sendable {
    var usages: [TaskResourceUsage] = []
    var servers: [UUID: [TaskServerPort]] = [:]
}

/// Samples off the main actor: gathers the roots (Yardlet's registered processes, the tasks'
/// shells, and the Claude processes other apps run for Yardlet's tasks), measures their trees and
/// averages the result.
actor TaskResourceEngine {
    private var sampler = TaskResourceSampler()
    private var averager = TaskResourceAverager()
    /// Also holds the environments the sampler reads, so a process's is read once in its life.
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

    /// Measures the trees and, when the request asks, finds the ports the tasks' processes listen on
    /// (`TaskServerFinder`).
    func takeSample(_ request: TaskResourceRequest) -> TaskResourceSample {
        let roots = roots(for: request)
        let attribution = attribution(for: request)
        let measurements = sampler.sample(roots, table: table, at: clock(), attribution: attribution,
                                          environments: &serverFinder.environments)
        var sample = TaskResourceSample(usages: averager.update(measurements))
        if request.findsServers {
            // With no root the sampler reads no table; servers left to launchd can still be running.
            sample.servers = serverFinder.servers(
                descendants: sampler.yardletDescendants, entries: roots.isEmpty ? table.entries() : sampler.lastEntries,
                claimed: sampler.claimedProcessIDs, table: table,
                claudeSessions: attribution.claudeSessions, codexThreads: attribution.codexThreads,
                antigravityConversations: attribution.antigravityConversations)
        }
        return sample
    }

    /// What tells a shared host's commands, and the processes left to launchd, apart by task.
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
        // A subagent's own process (its Claude Code CLI) counts for the task that shows it.
        var roots = registry.registered.sorted { $0.key < $1.key }.map { processID, owner in
            let host = owner.taskID.flatMap { request.subagentHosts[$0] }.map(TaskResourceOwner.task) ?? owner
            return TaskResourceRoot(owner: host, location: .yardlet, processID: processID)
        }
        roots += request.shells.sorted { $0.value < $1.value }.map {
            TaskResourceRoot(owner: .task($0.key), location: .yardlet, processID: $0.value)
        }

        // Each task's conversation by the `sessions` folder its account reads (Session Switch
        // account folders link theirs to one folder), first task first.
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
