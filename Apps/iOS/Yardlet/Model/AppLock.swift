import Foundation
import LocalAuthentication
import Observation
import UserNotifications

@MainActor
@Observable
final class AppLock {
    private(set) var isEnabled: Bool
    private(set) var isLocked: Bool
    private(set) var isAsking = false
    private var asksWhenInFront: Bool
    @ObservationIgnored var onUnlock: (() -> Void)?

    init() {
        let enabled = UserDefaults.standard.bool(forKey: "appLock")
        isEnabled = enabled
        isLocked = enabled
        asksWhenInFront = enabled
    }

    func appWentAway() {
        guard isEnabled else { return }
        isLocked = true
        asksWhenInFront = true
    }

    func appCameToFront() {
        guard isLocked, asksWhenInFront else { return }
        asksWhenInFront = false
        Task { await unlock() }
    }

    func unlock() async {
        guard isLocked, !isAsking else { return }
        if await confirm(String(localized: "Unlock Yardlet")) {
            isLocked = false
            onUnlock?()
        }
    }

    func setEnabled(_ enabled: Bool) async {
        guard enabled != isEnabled else { return }
        guard await confirm(enabled ? String(localized: "Turn on App Lock") : String(localized: "Turn off App Lock")) else { return }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "appLock")
        UNUserNotificationCenter.current().setNotificationCategories(PushNotice.categories(appLock: enabled))
        onUnlock?()
    }

    var isAvailable: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    private func confirm(_ reason: String) async -> Bool {
        isAsking = true
        defer { isAsking = false }
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil) else { return true }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
