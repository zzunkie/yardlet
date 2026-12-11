import Foundation

struct LiveProcessTable: ProcessTableReading {
    func entries() -> [ProcessTableEntry] { [] }
    func usage(of processID: Int32) -> ProcessUsageReading? { nil }
}

enum MacConditionReader {
    static func notices(home: URL = FileManager.default.homeDirectoryForCurrentUser) async -> [NewTaskHomeNotice] {
        var notices: [NewTaskHomeNotice] = []
        if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: home.path),
           let available = (attributes[.systemFreeSize] as? NSNumber)?.int64Value,
           available < NewTaskHomeNotice.lowDiskBytes {
            notices.append(.lowDisk(availableBytes: available))
        }
        return notices
    }

    static func memoryPressure() -> MacLoad.MemoryPressure { .normal }

    static func load() -> MacLoad {
        let info = ProcessInfo.processInfo
        return MacLoad(cores: info.activeProcessorCount, physicalMemory: info.physicalMemory, loadAverage: 0,
                       memoryPressure: .normal, thermalState: .nominal)
    }
}

extension ShellLaunchEnvironment {
    static func userLoginShell(environment: [String: String] = ProcessInfo.processInfo.environment) -> ShellLaunchEnvironment {
        ShellLaunchEnvironment(executable: loginShellPath(environment: environment), arguments: ["-l"])
    }

    static func loginShellPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let path = environment["SHELL"], FileManager.default.isExecutableFile(atPath: path) { return path }
        return "/bin/sh"
    }
}

extension ClaudeConversationCatalog {
    static func runningSessionIDs(configDirectory: URL, excludingProcessesOf owner: Int32 = 0) -> Set<String> { [] }
    @discardableResult
    static func endYardletLeftovers(holding sessionID: String, configDirectory: URL) -> [Int32] { [] }
}

@MainActor
final class LidSleepHelper {
    enum Status: Equatable {
        case unavailable
        case off
        case needsApproval
        case ready
    }

    let status: Status = .unavailable
    let hasLoadedStatus = true
}

@MainActor
final class LaunchAtLogin {
    var isOn: Bool? { nil }
    func set(_ isOn: Bool) -> String? { nil }
}

enum MemoryPressureWatch {
    static func start(_ handler: @escaping @MainActor () -> Void) -> AnyObject? { nil }
}

#if DEBUG
@MainActor
enum EventCostLog {
    enum Kind: String, CaseIterable {
        case codexState, transcriptPublication, agentRunState, agentRunEvent
    }

    struct Start {}

    static var isEnabled = false

    static func start() -> Start? { nil }

    static func record(_ kind: Kind, since start: Start?) {}
}
#endif

struct LiveMailSockets: MailSocketOpening {
    static let isSupported = false

    func open(host: String, port: Int, tls: Bool) async throws -> any MailSocket {
        throw MailSocketFailure.unreachable("Mail connections are not available on this platform yet.")
    }
}

extension SendShortcut {
#if os(Windows)
    var sendSymbol: String { self == .return ? "Enter" : "Ctrl+Enter" }
    var alternateSymbol: String { self == .return ? "Ctrl+Enter" : "Ctrl+Shift+Enter" }
    var sendKeyName: String { sendSymbol }
    var alternateKeyName: String { alternateSymbol }
#else
    var sendSymbol: String { self == .return ? "↩" : "⌘↩" }
    var alternateSymbol: String { self == .return ? "⌘↩" : "⇧⌘↩" }
    var sendKeyName: String { self == .return ? "Return" : "Command-Return" }
    var alternateKeyName: String { self == .return ? "Command-Return" : "Shift-Command-Return" }
#endif
}
