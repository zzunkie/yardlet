import Foundation
import Observation

@MainActor
@Observable
final class TaskResourceMonitor {
    struct Row: Identifiable, Equatable, Sendable {
        let id: TaskResourceOwner
        let harness: HarnessKind
        let title: String
        let location: String
        let cpuPercent: Double?
        let memoryBytes: UInt64
        let processCount: Int

        var taskID: UUID? { id.taskID }
        var cpuSortValue: Double { cpuPercent ?? -1 }
        var cpuText: String { cpuPercent.map { $0.formatted(.number.precision(.fractionLength(1))) } ?? "–" }
        var memoryText: String {
            ByteCountFormatter.string(fromByteCount: Int64(clamping: memoryBytes), countStyle: .memory)
        }

        static func heavierFirst(_ lhs: Row, _ rhs: Row) -> Bool {
            if lhs.cpuSortValue != rhs.cpuSortValue { return lhs.cpuSortValue > rhs.cpuSortValue }
            if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }
    }

    private(set) var rows: [Row] = []
    var busyTaskCPU: [UUID: Int] { busyCPU.dictionary }
    @ObservationIgnored private let busyCPU = TaskStateTable<Int>()
    @ObservationIgnored private let servers = TaskStateTable<[TaskServerPort]>()

    @ObservationIgnored var activeInterval: Duration = .seconds(3)
    @ObservationIgnored var backgroundInterval: Duration = .seconds(10)
    @ObservationIgnored var restingInterval: Duration = .seconds(60)
    @ObservationIgnored var mayRest: @MainActor () -> Bool = { false }
    @ObservationIgnored var isQuiet: @MainActor () -> Bool = { false }
    @ObservationIgnored var request: @MainActor () -> TaskResourceRequest = { TaskResourceRequest() }
    @ObservationIgnored var describe: @MainActor (TaskResourceOwner) -> (harness: HarnessKind, title: String)? = { _ in nil }

    @ObservationIgnored private let engine: TaskResourceEngine
    @ObservationIgnored private var loop: Task<Void, Never>?
    @ObservationIgnored private(set) var isApplicationActive = true

    init(engine: TaskResourceEngine) {
        self.engine = engine
    }

    convenience init(table: any ProcessTableReading, registry: TaskProcessRegistry = .shared) {
        self.init(engine: TaskResourceEngine(table: table, registry: registry))
    }

    var isRunning: Bool { loop != nil }

    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh()
                await self.pause()
            }
        }
    }

    private func pause() async {
        var waited = Duration.zero
        while waited < restingInterval {
            let interval = isApplicationActive ? activeInterval : backgroundInterval
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            waited += interval
            if !mayRest(), waited >= backgroundInterval || !isApplicationActive || !isQuiet() { return }
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
    }

    func lookNow() {
        guard loop != nil else { return }
        stop()
        start()
    }

    func setApplicationActive(_ active: Bool) {
        guard active != isApplicationActive else { return }
        isApplicationActive = active
        if active { lookNow() }
    }

    func refresh() async {
        let sample = await engine.takeSample(request())
        guard !Task.isCancelled else { return }
        apply(sample.usages)
        applyServers(sample.servers)
    }

    func servers(of task: UUID) -> [TaskServerPort] {
        servers[task] ?? []
    }

    func applyServers(_ found: [UUID: [TaskServerPort]]) {
        for id in Set(servers.dictionary.keys).union(found.keys) where servers[id] != found[id] {
            servers[id] = found[id]
        }
    }

    func apply(_ usages: [TaskResourceUsage]) {
        var next: [Row] = []
        var busy: [UUID: Int] = [:]
        for usage in usages where usage.processCount > 0 {
            guard let described = describe(usage.owner) else { continue }
            let mebibytes = (usage.memoryBytes + (1 << 19)) >> 20
            next.append(Row(
                id: usage.owner, harness: described.harness, title: described.title,
                location: Self.locationName(usage.locations, owner: usage.owner),
                cpuPercent: usage.cpuPercent.map { ($0 * 10).rounded() / 10 },
                memoryBytes: mebibytes << 20, processCount: usage.processCount
            ))
            if usage.isBusy, let task = usage.owner.taskID, let cpu = usage.cpuPercent {
                busy[task, default: 0] += Int(cpu.rounded())
            }
        }
        next.sort(by: Row.heavierFirst)
        if next != rows { rows = next }
        for id in Set(busyCPU.dictionary.keys).union(busy.keys) where busyCPU[id] != busy[id] {
            busyCPU[id] = busy[id]
        }
    }

    func busyCPU(of taskIDs: some Sequence<UUID>) -> [UUID: Int] {
        var values: [UUID: Int] = [:]
        for id in taskIDs { if let percent = busyCPU[id] { values[id] = percent } }
        return values
    }

    static func locationName(_ locations: Set<TaskResourceLocation>, owner: TaskResourceOwner) -> String {
        if owner.isSharedHost { return YardletProduct.name }
        return locations.sorted().map { location in
            switch location {
            case .yardlet: YardletProduct.name
            case .claudeApp: L10n.string("Claude app")
            case .otherApp: L10n.string("Another app")
            }
        }.joined(separator: ", ")
    }
}

extension AppModel {
    func taskResourceRequest() -> TaskResourceRequest {
        var request = TaskResourceRequest(shells: taskShells.processIDs())
        guard !usesVisualFixture else { return request }
        request.findsServers = TaskServersPreference.isOn()
        for session in store.sessions {
            request.taskIDs.insert(session.id)
            guard session.harness == .codex || session.harness == .antigravityCLI,
                  let conversation = session.providerSessionID?.lowercased(), !conversation.isEmpty else { continue }
            if session.harness == .codex {
                request.codexThreads[conversation] = session.id
            } else {
                request.antigravityConversations[conversation] = session.id
            }
        }
        for session in store.sessions where session.harness == .codex {
            for thread in codexSubagentThreads(of: session.id) where request.codexThreads[thread] == nil {
                request.codexThreads[thread] = session.id
            }
        }
        for run in sessionTools.runs.values where !run.state.isFinished || run.isIdle {
            request.subagentHosts[run.id] = run.hostTaskID
            guard let conversation = run.handle?.providerSessionID.lowercased(), !conversation.isEmpty else { continue }
            if run.harness == .codex, request.codexThreads[conversation] == nil {
                request.codexThreads[conversation] = run.hostTaskID
            } else if run.harness == .antigravityCLI, request.antigravityConversations[conversation] == nil {
                request.antigravityConversations[conversation] = run.hostTaskID
            }
        }
        let environment = ProcessInfo.processInfo.environment, home = FileManager.default.homeDirectoryForCurrentUser
        var configDirectories: [ProviderConnection?: (URL) -> URL] = [:]
        for session in store.sessions where session.harness == .claudeCode {
            guard let id = session.providerSessionID, !id.isEmpty else { continue }
            let directory = configDirectories[session.connection] ?? ClaudeSubagentTranscriptReader.configDirectories(
                connection: session.connection, environment: environment, homeURL: home
            )
            configDirectories[session.connection] = directory
            request.claudeConversations.append(ClaudeConversationReference(
                taskID: session.id, providerSessionID: id, configDirectory: directory(session.workspaceURL)
            ))
        }
        return request
    }

    func taskResourceDescription(_ owner: TaskResourceOwner) -> (harness: HarnessKind, title: String)? {
        switch owner {
        case let .task(id):
            guard let session = store.sessions.first(where: { $0.id == id }) else { return nil }
            return (session.harness, session.title)
        case let .codexAppServer(identity):
            let choice = connections.choices(for: [.codex]).first { $0.connection?.id == identity.connection?.id }
            let reported = choice?.snapshot?.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
            let account = (reported?.isEmpty == false ? reported : nil) ?? choice?.knownLabel
                ?? identity.connection?.name ?? L10n.string("Default account")
            return (.codex, L10n.format("Codex App Server · %@", account))
        case let .agentProcess(harness):
            return (harness, L10n.format("%@ ACP Server", HarnessCatalog.descriptor(for: harness)?.shortName ?? harness.displayName))
        }
    }
}
