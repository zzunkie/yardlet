#if os(Windows)
import Foundation
import WinSDK

enum WindowsMemory {
    static let warningBytes: UInt64 = 1000 << 20
    static let criticalBytes: UInt64 = 400 << 20

    static func pressure() -> MacLoad.MemoryPressure {
        availableBytes().map(pressure(available:)) ?? .normal
    }

    static func availableBytes() -> UInt64? {
        var status = MEMORYSTATUSEX()
        status.dwLength = DWORD(MemoryLayout<MEMORYSTATUSEX>.size)
        return GlobalMemoryStatusEx(&status) ? status.ullAvailPhys : nil
    }

    static func pressure(available: UInt64) -> MacLoad.MemoryPressure {
        available < criticalBytes ? .critical : available < warningBytes ? .warning : .normal
    }
}
#endif
