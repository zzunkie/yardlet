import Foundation
import WinSDK

@MainActor
final class WindowsApplicationAttention: ApplicationAttention {
    var front: @MainActor () -> UInt64? = { nil }
    var windows: @MainActor () -> [UInt64] = { [] }
    var onBringForward: (() -> Void)?
    private let badge = WindowsTaskbarBadge()
    private var badgeLabel: String?

    var isActive: Bool { WindowsForeground.isYardlet && !WindowsSight.shared.isAway }

    func setDockBadge(_ label: String?) {
        badgeLabel = label
        showBadge()
    }

    func windowsChanged() { showBadge() }

    func taskbarButtonCreated() {
        badge.forgetTaskbar()
        if badgeLabel != nil { showBadge() }
    }

    func scaleChanged() {
        if badgeLabel != nil { showBadge() }
    }

    private func showBadge() {
        let windows = windows().compactMap(Self.ownWindow)
        guard !windows.isEmpty else { return }
        let shown = windows.map { badge.show(badgeLabel, on: $0) }.allSatisfy(\.self)
        QAEventLog.shared.write("taskbar badge: \(badgeLabel ?? "none")\(shown ? "" : " (not taken)")")
    }

    func requestAttention() {
        guard let window = front().flatMap(Self.ownWindow) else { return }
        var flash = FLASHWINFO()
        flash.cbSize = UINT(MemoryLayout<FLASHWINFO>.size)
        flash.hwnd = window
        flash.dwFlags = DWORD(FLASHW_TRAY | FLASHW_TIMERNOFG)
        _ = FlashWindowEx(&flash)
    }

    func bringForward() {
        if let handle = front(), let window = Self.ownWindow(handle) {
            if !IsWindowVisible(window) {
                _ = ShowWindow(window, QABackground.isOn ? SW_SHOWNA : SW_SHOW)
                showBadge()
            }
            WindowsForeground.bring(handle)
        }
        onBringForward?()
    }

    private static func ownWindow(_ handle: UInt64) -> HWND? {
        guard let window = HWND(bitPattern: UInt(handle)), IsWindow(window) else { return nil }
        var process: DWORD = 0
        _ = GetWindowThreadProcessId(window, &process)
        return process == GetCurrentProcessId() ? window : nil
    }
}
