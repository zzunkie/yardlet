import Foundation

#if canImport(Darwin)
typealias SystemThermalState = ProcessInfo.ThermalState
#else
enum SystemThermalState: Int, Sendable {
    case nominal, fair, serious, critical
}
#endif

struct MacLoad: Equatable, Sendable {
    enum MemoryPressure: Int, Comparable, Sendable {
        case normal = 1, warning = 2, critical = 4

        static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    var cores: Int
    var physicalMemory: UInt64
    var loadAverage: Double
    var memoryPressure: MemoryPressure
    var thermalState: SystemThermalState
}

protocol MacLoadReading: Sendable {
    func read() -> MacLoad
}

struct LiveMacLoadReader: MacLoadReading {
    func read() -> MacLoad { MacConditionReader.load() }
}
