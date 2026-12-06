import AppKit

@MainActor
final class MacApplicationAttention: ApplicationAttention {
    var isActive: Bool { NSApp.isActive }

    func setDockBadge(_ label: String?) {
        NSApp.dockTile.badgeLabel = label
    }

    func requestAttention() {
        guard !QABackground.isOn else { return }
        NSApp.requestUserAttention(.informationalRequest)
    }

    func bringForward() {
        guard !QABackground.isOn else { return }
        NSApp.activate(ignoringOtherApps: true)
        if !TaskResourceUsageWindow.bringMainWindowForward() {
            TaskResourceUsageWindow.reopenMainWindow?()
        }
    }
}
