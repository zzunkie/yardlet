import Foundation

enum MacConditionReader {
    static func notices(home: URL = FileManager.default.homeDirectoryForCurrentUser) async -> [NewTaskHomeNotice] {
        var notices: [NewTaskHomeNotice] = []
        if let attributes = try? FileManager.default.attributesOfFileSystem(forPath: home.path),
           let available = (attributes[.systemFreeSize] as? NSNumber)?.int64Value,
           available < NewTaskHomeNotice.lowDiskBytes {
            notices.append(.lowDisk(availableBytes: available))
        }
        if memoryPressure() >= .warning { notices.append(.memoryPressure) }
        return notices
    }

    static func memoryPressure() -> MacLoad.MemoryPressure {
#if os(Windows)
        WindowsMemory.pressure()
#else
        .normal
#endif
    }

    static func load() -> MacLoad {
        let info = ProcessInfo.processInfo
#if os(Windows)
        let loadAverage = WindowsProcessorLoad.shared.loadAverage(cores: info.activeProcessorCount)
#else
        let loadAverage = 0.0
#endif
        return MacLoad(cores: info.activeProcessorCount, physicalMemory: info.physicalMemory, loadAverage: loadAverage,
                       memoryPressure: memoryPressure(), thermalState: .nominal)
    }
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
