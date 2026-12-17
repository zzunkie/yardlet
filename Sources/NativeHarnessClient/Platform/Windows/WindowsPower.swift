import Foundation
import WinSDK

/// Whether Windows runs on mains power, and a hold that keeps it from sleeping, as the Mac's power source watch and
/// `ProcessInfo.beginActivity(options: .idleSystemSleepDisabled)`: a power request for the system, not the display
/// (`PowerCreateRequest`, listed with its reason in `powercfg /requests`), cleared when the hold ends.
enum WindowsPower {
    /// On mains power: AC online, or a computer without a battery, whose line status Windows may not know.
    static var isOnPower: Bool {
        var status = SYSTEM_POWER_STATUS()
        guard GetSystemPowerStatus(&status) else { return true }
        return isOnPower(lineStatus: status.ACLineStatus, batteryFlag: status.BatteryFlag)
    }

    static func isOnPower(lineStatus: UInt8, batteryFlag: UInt8) -> Bool {
        let online: UInt8 = 1, unknown: UInt8 = 255, noBattery: UInt8 = 128
        return lineStatus == online || (lineStatus == unknown && batteryFlag & noBattery != 0)
    }

    static func holdAwake(_ reason: String) -> (() -> Void)? {
        let request: HANDLE? = reason.withCString(encodedAs: UTF16.self) { words in
            var context = REASON_CONTEXT()
            context.Version = ULONG(POWER_REQUEST_CONTEXT_VERSION)
            context.Flags = DWORD(POWER_REQUEST_CONTEXT_SIMPLE_STRING)
            context.Reason.SimpleReasonString = UnsafeMutablePointer(mutating: words)
            return PowerCreateRequest(&context)
        }
        guard let request, request != INVALID_HANDLE_VALUE else { return nil }
        guard PowerSetRequest(request, PowerRequestSystemRequired) else {
            CloseHandle(request)
            return nil
        }
        Task { @MainActor in QAEventLog.shared.write("power: held awake") }
        return {
            _ = PowerClearRequest(request, PowerRequestSystemRequired)
            CloseHandle(request)
            Task { @MainActor in QAEventLog.shared.write("power: released") }
        }
    }
}
