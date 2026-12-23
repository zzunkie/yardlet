import Foundation
import UWP
import WinAppSDK
import WinSDK
import WinUI

@MainActor
enum QABackground {
    nonisolated static let isOn = ProcessInfo.processInfo.environment["YARDLET_QA_BACKGROUND"] == "1"
    nonisolated static let readsMail = !isOn || ProcessInfo.processInfo.environment["YARDLET_CONNECTOR_QA_LIST"] != nil

    nonisolated static func holds(_ action: String) -> Bool {
        if isOn { Task { @MainActor in QAEventLog.shared.write("held in the background test mode: \(action)") } }
        return isOn
    }

    static func open(_ window: Window) {
        guard isOn else {
            try? window.activate()
            return
        }
        if let handle = HWND(bitPattern: UInt(window.appWindow.id.value)) {
            let style = GetWindowLongPtrW(handle, GWL_EXSTYLE)
            _ = SetWindowLongPtrW(handle, GWL_EXSTYLE, style | LONG_PTR(WS_EX_NOACTIVATE) | LONG_PTR(WS_EX_TOOLWINDOW))
        }
        moveOffScreen(window)
        try? window.appWindow.show(false)
        QAEventLog.shared.write("window: off screen, not activated")
    }

    private static func moveOffScreen(_ window: Window) {
        let left = GetSystemMetrics(SM_XVIRTUALSCREEN), top = GetSystemMetrics(SM_YVIRTUALSCREEN)
        try? window.appWindow.move(PointInt32(x: left - window.appWindow.size.width - 4000, y: top))
    }
}
