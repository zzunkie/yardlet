import Foundation
import WinSDK

enum WindowsPower {
    enum Need: String {
        case system
        case display

        fileprivate var request: POWER_REQUEST_TYPE {
            self == .system ? PowerRequestSystemRequired : PowerRequestDisplayRequired
        }
    }

    struct Battery: Equatable {
        static let floor: UInt8 = 20
        private static let unknown: UInt8 = 255
        var isOnPower = true
        var percent = Battery.unknown

        var allowsScreenOn: Bool { isOnPower || percent == Self.unknown || percent >= Self.floor }
    }

    static func battery() -> Battery {
        var status = SYSTEM_POWER_STATUS()
        guard GetSystemPowerStatus(&status) else { return Battery() }
        return Battery(isOnPower: isOnPower(lineStatus: status.ACLineStatus, batteryFlag: status.BatteryFlag),
                       percent: status.BatteryLifePercent)
    }

    static var isOnPower: Bool {
        var status = SYSTEM_POWER_STATUS()
        guard GetSystemPowerStatus(&status) else { return true }
        return isOnPower(lineStatus: status.ACLineStatus, batteryFlag: status.BatteryFlag)
    }

    static var savesBattery: Bool {
        var status = SYSTEM_POWER_STATUS()
        return GetSystemPowerStatus(&status) && status.SystemStatusFlag == 1
    }

    static func isOnPower(lineStatus: UInt8, batteryFlag: UInt8) -> Bool {
        let online: UInt8 = 1, unknown: UInt8 = 255, noBattery: UInt8 = 128
        return lineStatus == online || (lineStatus == unknown && batteryFlag & noBattery != 0)
    }

    static func holdAwake(_ reason: String) -> (() -> Void)? { hold(.system, reason: reason) }

    static func hold(_ need: Need, reason: String) -> (() -> Void)? {
        let request: HANDLE? = reason.withCString(encodedAs: UTF16.self) { words in
            var context = REASON_CONTEXT()
            context.Version = ULONG(POWER_REQUEST_CONTEXT_VERSION)
            context.Flags = DWORD(POWER_REQUEST_CONTEXT_SIMPLE_STRING)
            context.Reason.SimpleReasonString = UnsafeMutablePointer(mutating: words)
            return PowerCreateRequest(&context)
        }
        guard let request, request != INVALID_HANDLE_VALUE else { return nil }
        guard PowerSetRequest(request, need.request) else {
            CloseHandle(request)
            return nil
        }
        Task { @MainActor in QAEventLog.shared.write("power: held \(need == .system ? "awake" : "screen on")") }
        return {
            _ = PowerClearRequest(request, need.request)
            CloseHandle(request)
            Task { @MainActor in QAEventLog.shared.write("power: released\(need == .system ? "" : " screen")") }
        }
    }
}
