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
                .followsAppAppearance()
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
        center.setNotificationCategories(PushNotice.categories(appLock: UserDefaults.standard.bool(forKey: "appLock")))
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
        let info = notification.request.content.userInfo
        let isRemote = notification.request.trigger is UNPushNotificationTrigger
        let hostID = info[PushNotice.hostKey] as? String
        let taskID = info[PushNotice.taskKey] as? String
        let done = UncheckedSendable(completionHandler)
        Self.onMain {
            if let session = PhoneModel.shared.session, session.isForegroundUnlocked, hostID == nil || session.id == hostID {
                if let taskID, session.shownTaskID == taskID {
                    return done.value([])
                }
                if isRemote, session.isConnected, session.hostTakesPresenceStates {
                    return done.value([])
                }
            }
            done.value([.banner, .list, .sound, .badge])
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let opened = OpenedNotification(response)
        let done = UncheckedSendable(completionHandler)
        Self.onMain {
            let completion = NoticeCompletion(done.value)
            completion.work = Task {
                await opened.open()
                completion.finish()
            }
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
    let action: String
    let reply: String?
    let browser: Bool
    let noticeID: String
    let title: String
    let subtitle: String

    init(_ response: UNNotificationResponse) {
        let content = response.notification.request.content
        let info = content.userInfo
        taskID = info[PushNotice.taskKey] as? String
        hostID = info[PushNotice.hostKey] as? String
        requestID = info[PushNotice.requestKey] as? String
        action = response.actionIdentifier
        reply = (response as? UNTextInputNotificationResponse)?.userText
        browser = PushNotice.Kind(rawValue: content.categoryIdentifier)?.opensBrowser == true
        noticeID = response.notification.request.identifier
        title = content.title
        subtitle = content.subtitle
    }

    @MainActor func open() async {
        let model = PhoneModel.shared
        guard let taskID, let hostID else {
            return model.openNotification(taskID: taskID, hostID: hostID, browser: browser)
        }
        let answer = { (kind: NoticeAnswer.Kind) in
            NoticeAnswer(kind: kind, macID: hostID, taskID: taskID, noticeID: noticeID, title: title, subtitle: subtitle)
        }
        switch action {
        case PushNotice.allowOnceAction:
            guard let requestID else { break }
            return model.allowOnceFromNotification(taskID: taskID, hostID: hostID, requestID: requestID)
        case PushNotice.denyAction:
            guard let requestID else { break }
            return await model.answerNotification(answer(.deny(requestID: requestID)))
        case PushNotice.replyAction:
            return await model.answerNotification(answer(.reply(reply ?? "")))
        default:
            break
        }
        model.openNotification(taskID: taskID, hostID: hostID, browser: browser)
    }
}

private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}
