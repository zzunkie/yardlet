import Foundation
import IOKit.ps

public struct PowerConditions: Equatable, Sendable {
    public var onBattery = false
    public var batteryPercent: Int?
    public var thermalState: ProcessInfo.ThermalState = .nominal

    public static let batteryFloor = 20

    public init(onBattery: Bool = false, batteryPercent: Int? = nil, thermalState: ProcessInfo.ThermalState = .nominal) {
        self.onBattery = onBattery
        self.batteryPercent = batteryPercent
        self.thermalState = thermalState
    }

    public var allowsKeepingAwake: Bool {
        guard onBattery, let batteryPercent else { return true }
        return batteryPercent >= Self.batteryFloor
    }

    public var isCriticallyHot: Bool { thermalState == .critical }

    public var allowsKeepingLidClosedAwake: Bool { allowsKeepingAwake && !isCriticallyHot }

    public static func current() -> PowerConditions {
        var conditions = PowerConditions(thermalState: ProcessInfo.processInfo.thermalState)
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue() else { return conditions }
        let providing = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
        conditions.onBattery = providing == kIOPMBatteryPowerKey
        let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] ?? []
        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  let current = description[kIOPSCurrentCapacityKey] as? Int,
                  let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
            conditions.batteryPercent = current * 100 / maximum
        }
        return conditions
    }
}
