import Foundation
import WinSDK
import YardletAgentTools

@MainActor
final class WindowsAgentToolService {
    static let shared = WindowsAgentToolService()

    let broker: AgentToolBroker
    private let directory: URL
    private let endpoint: String
    private var listener: WindowsNamedPipeListener?

    nonisolated static var executableURL: URL? {
        guard let app = Bundle.main.executableURL else { return nil }
        let helper = app.deletingLastPathComponent().appending(path: "\(AgentToolEnvironment.executableName).exe")
        return FileManager.default.isExecutableFile(atPath: helper.path(percentEncoded: false)) ? helper : nil
    }

    private init() {
        let temporary = FileManager.default.temporaryDirectory
        Task.detached(priority: .utility) { Self.removeDirectoriesOfEndedRuns(in: temporary) }
        directory = temporary.appending(path: "\(Self.directoryPrefix)\(GetCurrentProcessId())", directoryHint: .isDirectory)
        endpoint = WindowsNamedPipe.endpoint(prefix: Self.directoryPrefix)
        let tabs = BrowserAgentTabs { nil }
        var environment = AgentToolBroker.Environment(executableURL: Self.executableURL, endpoint: endpoint,
                                                      privateDirectory: directory)
        environment.isEnabled = { false }
        broker = AgentToolBroker(environment: environment,
                                 tools: BrowserAgentTools(usesMacEditingCommands: false, tabs: tabs))
        broker.sharesTerminal = { false }
        broker.codeModeSetting = { .off }
        broker.startEndpoint = { [unowned self] in try startListener() }
    }

    func attach(to model: AppModel) {
        model.agentTools = broker
        broker.suggestions = model
        broker.sessions = model
        broker.schedules = model
        broker.approvals = model
        broker.isTaskInTurn = { [weak model] in model?.isInTurn($0) ?? false }
        broker.callerProcessCheck = { [weak model] session, process in
            guard let roots = model?.agentToolHarnessProcesses(for: session) else { return true }
            guard let process else { return false }
            return WindowsProcessAncestry.process(process, descendsFromAnyOf: roots)
        }
        model.sessionTools.runDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: YardletProduct.storageDirectoryName, directoryHint: .isDirectory)
            .appending(path: "agent-runs", directoryHint: .isDirectory)
    }

    func shutDown() {
        listener?.stop()
        listener = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func startListener() throws {
        if listener != nil { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let broker = broker
        listener = try WindowsNamedPipeListener(path: endpoint) { body, peer in
            await broker.respond(to: body, peer: peer)
        }
    }

    private nonisolated static let directoryPrefix = "Yardlet-tools-"

    private nonisolated static func removeDirectoriesOfEndedRuns(in temporary: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: temporary.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix(directoryPrefix) {
            guard let process = Int32(name.dropFirst(directoryPrefix.count)), DWORD(bitPattern: process) != GetCurrentProcessId(),
                  WindowsProcessStatus.hasExited(process) else { continue }
            try? FileManager.default.removeItem(at: temporary.appending(path: name, directoryHint: .isDirectory))
        }
    }
}

enum WindowsProcessAncestry {
    static func process(_ process: Int32, descendsFromAnyOf ancestors: Set<Int32>) -> Bool {
        let table = snapshot()
        var current = DWORD(bitPattern: process)
        var childCreated = creationTime(of: current)
        for _ in 0..<64 {
            if ancestors.contains(Int32(bitPattern: current)) { return true }
            guard let parent = table[current], parent != 0, parent != current else { return false }
            let parentCreated = creationTime(of: parent)
            if let parentCreated, let childCreated, parentCreated > childCreated { return false }
            current = parent
            childCreated = parentCreated
        }
        return false
    }

    private static func snapshot() -> [DWORD: DWORD] {
        guard let handle = CreateToolhelp32Snapshot(DWORD(TH32CS_SNAPPROCESS), 0), handle != INVALID_HANDLE_VALUE else {
            return [:]
        }
        defer { CloseHandle(handle) }
        var table: [DWORD: DWORD] = [:]
        var entry = PROCESSENTRY32W()
        entry.dwSize = DWORD(MemoryLayout<PROCESSENTRY32W>.size)
        guard Process32FirstW(handle, &entry) else { return [:] }
        repeat {
            table[entry.th32ProcessID] = entry.th32ParentProcessID
        } while Process32NextW(handle, &entry)
        return table
    }

    private static func creationTime(of process: DWORD) -> UInt64? {
        guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, process) else { return nil }
        defer { CloseHandle(handle) }
        var created = FILETIME(), exited = FILETIME(), kernel = FILETIME(), user = FILETIME()
        guard GetProcessTimes(handle, &created, &exited, &kernel, &user) else { return nil }
        return UInt64(created.dwHighDateTime) << 32 | UInt64(created.dwLowDateTime)
    }
}
