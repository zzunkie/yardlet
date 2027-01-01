import Foundation

@MainActor
enum HiddenWindowNotice {
    static let key = "Yardlet.hasToldOfNotificationArea"

    static func tellOnce(through center: any SystemNotificationCenter, defaults: UserDefaults = .yardlet,
                         after wait: Duration = .seconds(1), isHidden: @MainActor () -> Bool) async {
        guard !defaults.bool(forKey: key) else { return }
        try? await Task.sleep(for: wait)
        guard (await center.authorization()).isDeliverable, isHidden(), !defaults.bool(forKey: key) else { return }
        defaults.set(true, forKey: key)
        await center.post(
            title: L10n.string("Yardlet keeps running"),
            body: L10n.format("Tasks and schedules go on. Yardlet's icon is in the notification area beside the clock; “%@” in its menu ends it.",
                              L10n.format("Quit %@", YardletProduct.name)),
            identifier: "yardlet.hiddenWindow")
    }
}
