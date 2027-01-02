import AppKit
import CoreGraphics

@MainActor
enum MacDeskPresence {
    private static var watchers: [(NotificationCenter, NSObjectProtocol)] = []

    static func install() {
        guard watchers.isEmpty else { return }
        DeskPresence.shared.install(idle: { UserIdleTime.seconds }, away: { isAway })
        let distributed = DistributedNotificationCenter.default()
        let workspace = NSWorkspace.shared.notificationCenter
        let told: @Sendable (Notification) -> Void = { _ in DeskPresence.shared.changed() }
        for name in ["com.apple.screenIsLocked", "com.apple.screenIsUnlocked"] {
            watchers.append((distributed, distributed.addObserver(forName: .init(name), object: nil, queue: .main, using: told)))
        }
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            watchers.append((workspace, workspace.addObserver(forName: name, object: nil, queue: .main, using: told)))
        }
    }

    nonisolated static var isAway: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let locked = session?["CGSSessionScreenIsLocked"] as? Bool ?? false
        let onConsole = session?[kCGSessionOnConsoleKey] as? Bool ?? true
        return locked || !onConsole || CGDisplayIsAsleep(CGMainDisplayID()) != 0
    }
}
