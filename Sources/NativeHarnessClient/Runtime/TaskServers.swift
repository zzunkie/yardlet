import Foundation

struct TaskServerPort: Hashable, Sendable {
    let port: Int
    let processID: Int32
    let processName: String

    var address: String { "localhost:\(port)" }
    var url: URL { URL(string: "http://localhost:\(port)")! }
}

struct TaskServerFinder {
    static let claudeSessionVariable = ProcessEnvironmentCache.claudeSessionVariable
    static let claudeEntrypointVariable = ProcessEnvironmentCache.claudeEntrypointVariable
    static let yardletClaudeEntrypoint = ProcessEnvironmentCache.yardletClaudeEntrypoint
    static let codexThreadVariable = ProcessEnvironmentCache.codexThreadVariable
    static let antigravityConversationVariable = ProcessEnvironmentCache.antigravityConversationVariable

    private struct SharedTree {
        let processes: [Int32: ProcessTableEntry]
        let variable: String
        let tasks: [String: UUID]
    }

    var environments = ProcessEnvironmentCache()

    mutating func servers(
        descendants: [TaskResourceOwner: [ProcessTableEntry]], entries: [ProcessTableEntry], claimed: Set<Int32>,
        table: some ProcessTableReading, claudeSessions: [String: UUID], codexThreads: [String: UUID],
        antigravityConversations: [String: UUID] = [:]
    ) -> [UUID: [TaskServerPort]] {
        var candidates: [(task: UUID?, process: ProcessTableEntry, shared: SharedTree?)] = []
        for (owner, processes) in descendants {
            let variable: String
            let tasks: [String: UUID]
            switch owner {
            case let .task(id):
                candidates += processes.map { (id, $0, nil) }
                continue
            case .codexAppServer:
                (variable, tasks) = (Self.codexThreadVariable, codexThreads)
            case .agentProcess(.antigravityCLI):
                (variable, tasks) = (Self.antigravityConversationVariable, antigravityConversations)
            case .agentProcess:
                continue
            }
            var byID: [Int32: ProcessTableEntry] = [:]
            for process in processes { byID[process.processID] = process }
            let tree = SharedTree(processes: byID, variable: variable, tasks: tasks)
            candidates += processes.map { (nil, $0, tree) }
        }

        environments.forgetEnded(entries)
        if !claudeSessions.isEmpty || !codexThreads.isEmpty || !antigravityConversations.isEmpty {
            var children: [Int32: [ProcessTableEntry]]?
            for entry in entries where entry.parentID == 1 && !claimed.contains(entry.processID) {
                guard let task = task(ofLeftBehind: entry, table: table, claudeSessions: claudeSessions,
                                      codexThreads: codexThreads,
                                      antigravityConversations: antigravityConversations) else { continue }
                if children == nil {
                    var map: [Int32: [ProcessTableEntry]] = [:]
                    for entry in entries where entry.parentID != entry.processID { map[entry.parentID, default: []].append(entry) }
                    children = map
                }
                var queue = [entry]
                var index = 0
                var seen: Set<Int32> = [entry.processID]
                while index < queue.count {
                    let process = queue[index]
                    index += 1
                    candidates.append((task, process, nil))
                    for child in children?[process.processID] ?? [] where seen.insert(child.processID).inserted {
                        queue.append(child)
                    }
                }
            }
        }

        var found: [UUID: [Int: TaskServerPort]] = [:]
        for candidate in candidates {
            let ports = table.listeningPorts(of: candidate.process.processID)
            guard !ports.isEmpty else { continue }
            let task: UUID?
            if let tree = candidate.shared {
                task = conversation(of: candidate.process, in: tree, table: table)
                    .flatMap { tree.tasks[$0] }
            } else {
                task = candidate.task
            }
            guard let task else { continue }
            let name = table.name(of: candidate.process.processID) ?? ""
            for port in ports where found[task]?[port] == nil {
                found[task, default: [:]][port] = TaskServerPort(port: port, processID: candidate.process.processID,
                                                                 processName: name)
            }
        }
        return found.mapValues { $0.values.sorted { $0.port < $1.port } }
    }

    private mutating func task(ofLeftBehind entry: ProcessTableEntry, table: some ProcessTableReading,
                               claudeSessions: [String: UUID], codexThreads: [String: UUID],
                               antigravityConversations: [String: UUID]) -> UUID? {
        let environment = environments.environment(of: entry, table: table)
        if let session = environment[Self.claudeSessionVariable]?.lowercased(),
           environment[Self.claudeEntrypointVariable] == Self.yardletClaudeEntrypoint,
           let task = claudeSessions[session] { return task }
        if let thread = environment[Self.codexThreadVariable]?.lowercased() { return codexThreads[thread] }
        if let conversation = environment[Self.antigravityConversationVariable]?.lowercased() {
            return antigravityConversations[conversation]
        }
        return nil
    }

    private mutating func conversation(of process: ProcessTableEntry, in tree: SharedTree,
                                       table: some ProcessTableReading) -> String? {
        var current: ProcessTableEntry? = process
        for _ in 0..<32 {
            guard let entry = current else { return nil }
            if let value = environments.environment(of: entry, table: table)[tree.variable], !value.isEmpty {
                return value.lowercased()
            }
            current = tree.processes[entry.parentID]
        }
        return nil
    }
}

struct ProcessEnvironmentCache {
    static let claudeSessionVariable = "CLAUDE_CODE_SESSION_ID"
    static let claudeEntrypointVariable = "CLAUDE_CODE_ENTRYPOINT"
    static let yardletClaudeEntrypoint = "native-harness-client"
    static let codexThreadVariable = "CODEX_THREAD_ID"
    static let antigravityConversationVariable = "ANTIGRAVITY_CONVERSATION_ID"
    static let toolSessionVariable = "YARDLET_TOOLS_SESSION"
    static let variables: Set<String> = [
        claudeSessionVariable, claudeEntrypointVariable, codexThreadVariable, antigravityConversationVariable,
        toolSessionVariable
    ]

    private struct Key: Hashable {
        let processID: Int32
        let start: Int64
    }

    private var known: [Key: [String: String]] = [:]

    var count: Int { known.count }

    mutating func environment(of entry: ProcessTableEntry, table: some ProcessTableReading) -> [String: String] {
        let key = Key(processID: entry.processID, start: entry.startMicroseconds)
        if let environment = known[key] { return environment }
        let read = table.environment(Self.variables, of: entry.processID)
        if !read.isEmpty || !Self.isStarting(entry) { known[key] = read }
        return read
    }

    static func isStarting(_ entry: ProcessTableEntry, now: Date = .now) -> Bool {
        abs(now.timeIntervalSince1970 - Double(entry.startMicroseconds) / 1_000_000) < 5
    }

    mutating func forgetEnded(_ entries: [ProcessTableEntry]) {
        guard !known.isEmpty else { return }
        var running: [Int32: ProcessTableEntry] = [:]
        running.reserveCapacity(entries.count)
        for entry in entries { running[entry.processID] = entry }
        forgetEnded(running)
    }

    mutating func forgetEnded(_ running: [Int32: ProcessTableEntry]) {
        guard !known.isEmpty else { return }
        known = known.filter { running[$0.key.processID]?.startMicroseconds == $0.key.start }
    }
}

enum TaskServersPreference {
    static let key = "YardletShowsTaskServers"

    static func isOn(in defaults: UserDefaults = .yardlet) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}
