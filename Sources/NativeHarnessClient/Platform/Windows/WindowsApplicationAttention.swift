import Foundation
import WinSDK

@MainActor
final class WindowsApplicationAttention: ApplicationAttention {
    var mainWindow: HWND? {
        didSet { showBadge() }
    }
    var onBringForward: (() -> Void)?
    private let badge = WindowsTaskbarBadge()
    private var badgeLabel: String?

    var isActive: Bool { WindowsForeground.isYardlet }

    func setDockBadge(_ label: String?) {
        badgeLabel = label
        showBadge()
    }

    private func showBadge() {
        guard let window = ownWindow else { return }
        let shown = badge.show(badgeLabel, on: window)
        QAEventLog.shared.write("taskbar badge: \(badgeLabel ?? "none")\(shown ? "" : " (not taken)")")
    }

    func requestAttention() {
        guard let window = ownWindow else { return }
        var flash = FLASHWINFO()
        flash.cbSize = UINT(MemoryLayout<FLASHWINFO>.size)
        flash.hwnd = window
        flash.dwFlags = DWORD(FLASHW_TRAY | FLASHW_TIMERNOFG)
        _ = FlashWindowEx(&flash)
    }

    func bringForward() {
        if let window = ownWindow {
            if !IsWindowVisible(window) {
                _ = ShowWindow(window, SW_SHOW)
                showBadge()
            }
            if IsIconic(window) { _ = ShowWindow(window, SW_RESTORE) }
            _ = SetForegroundWindow(window)
        }
        onBringForward?()
    }

    private var ownWindow: HWND? {
        guard let mainWindow, IsWindow(mainWindow) else { return nil }
        var process: DWORD = 0
        _ = GetWindowThreadProcessId(mainWindow, &process)
        return process == GetCurrentProcessId() ? mainWindow : nil
    }
}
