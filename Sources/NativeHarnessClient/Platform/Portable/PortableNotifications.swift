import Foundation

final class LocalSystemNotificationCenter: SystemNotificationCenter {
    func authorization() async -> SystemNotificationAuthorization { .denied }
    func requestAuthorization() async -> Bool { false }
    func post(title: String, body: String, identifier: String) async {}
}
