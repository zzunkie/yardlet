import SwiftUI
import UIKit
import UserNotifications

@main
struct YardletApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase
    private let model = PhoneModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .onOpenURL { model.open($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            model.scenePhaseChanged(phase)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(PushNotice.categories)
        Task {
            let settings = await center.notificationSettings()
            if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                application.registerForRemoteNotifications()
            }
        }
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PhoneModel.shared.registeredForPush(token: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {}

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any])
        async -> UIBackgroundFetchResult {
        if let target = userInfo["pushTarget"] as? String, let room = userInfo["room"] as? String {
            PushTargets.received(target: target, room: room)
            return .newData
        }
        guard let opened = PushNotice.open(userInfo), let taskID = opened.event.taskId,
              PushNotice.withdraws(opened.event) else { return .noData }
        await PushNotice.withdraw { $1 == taskID }
        return .newData
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound, .badge])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let opened = OpenedNotification(response)
        let done = UncheckedSendable(completionHandler)
        Self.onMain {
            opened.open()
            done.value()
        }
    }

    private nonisolated static func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated(work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
    }
}

private struct OpenedNotification: Sendable {
    let taskID: String?
    let hostID: String?
    let requestID: String?
    let allowOnce: Bool
    let browser: Bool

    init(_ response: UNNotificationResponse) {
        let content = response.notification.request.content
        let info = content.userInfo
        taskID = info[PushNotice.taskKey] as? String
        hostID = info[PushNotice.hostKey] as? String
        requestID = info[PushNotice.requestKey] as? String
        allowOnce = response.actionIdentifier == PushNotice.allowOnceAction
        browser = PushNotice.Kind(rawValue: content.categoryIdentifier)?.opensBrowser == true
    }

    @MainActor func open() {
        if allowOnce, let taskID, let hostID, let requestID {
            PhoneModel.shared.allowOnceFromNotification(taskID: taskID, hostID: hostID, requestID: requestID)
        } else {
            PhoneModel.shared.openNotification(taskID: taskID, hostID: hostID, browser: browser)
        }
    }
}

private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
