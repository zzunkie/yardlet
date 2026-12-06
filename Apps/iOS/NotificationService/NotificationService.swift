import UserNotifications

final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        if let opened = PushNotice.open(content.userInfo) {
            PushNotice.fill(content, with: opened.event, hostID: PushNotice.hostID(forKeyID: opened.keyID))
        }
        guard content.userInfo[PushNotice.taskKey] != nil else { return contentHandler(content) }
        nonisolated(unsafe) let notice = content
        nonisolated(unsafe) let deliver = contentHandler
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            notice.badge = NSNumber(value: PushNotice.badge(delivered.map(\.request.content) + [notice]))
            deliver(notice)
        }
    }
}
