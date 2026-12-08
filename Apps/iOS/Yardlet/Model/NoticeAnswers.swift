import Foundation
import UIKit
import UserNotifications
import YardletMobileCore
import YardletRemote

struct NoticeAnswer: Sendable {
    enum Kind: Sendable {
        case deny(requestID: String)
        case reply(String)
    }

    let kind: Kind
    let macID: String
    let taskID: String
    let noticeID: String
    let title: String
    let subtitle: String
}

@MainActor
final class NoticeCompletion {
    private var completion: (() -> Void)?
    private var task: UIBackgroundTaskIdentifier = .invalid

    init(_ completion: @escaping () -> Void) {
        self.completion = completion
        task = UIApplication.shared.beginBackgroundTask(withName: "Notification answer") { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
    }

    func finish() {
        if task != .invalid {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        completion?()
        completion = nil
    }
}

enum NoticeFollowUp {
    static func post(_ result: MobileNoticeActionResult, for answer: NoticeAnswer) async {
        let center = UNUserNotificationCenter.current()
        let body: String
        var info: [AnyHashable: Any] = [PushNotice.taskKey: answer.taskID, PushNotice.hostKey: answer.macID]
        var category = PushNotice.answeredCategory
        switch result {
        case .done, .ignored:
            center.removeDeliveredNotifications(withIdentifiers: [answer.noticeID])
            await PushNotice.withdraw { _, _ in false }
            return
        case .queued:
            body = String(localized: "Waiting to send · goes when your Mac is reached", table: "Push")
        case .refused:
            body = String(localized: "Couldn't send. Tap to see it in the task.", table: "Push")
        case let .unlock(text):
            body = String(localized: "Sends once you unlock the app. Tap to open it.", table: "Push")
            info[PushNotice.replyKey] = text
        case .openCard:
            body = String(localized: "Couldn't deny. Tap to open the request.", table: "Push")
            category = PushNotice.Kind.approval.rawValue
            if case let .deny(requestID) = answer.kind { info[PushNotice.requestKey] = requestID }
        }
        let content = UNMutableNotificationContent()
        content.title = answer.title
        content.subtitle = answer.subtitle
        content.body = body
        content.categoryIdentifier = category
        content.threadIdentifier = answer.taskID
        content.userInfo = info
        let others = await center.deliveredNotifications().filter { $0.request.identifier != answer.noticeID }
        content.badge = NSNumber(value: PushNotice.badge(others.map(\.request.content) + [content]))
        try? await center.add(UNNotificationRequest(identifier: answer.noticeID, content: content, trigger: nil))
    }
}

extension PhoneModel: MobileNoticeActionPort {
    var appLockOn: Bool { lock.isEnabled }

    var selectedMacID: String? { session?.id }

    func isPaired(_ macID: String) -> Bool {
        hosts.contains { $0.id == macID } && !(session?.id == macID && session?.connection == .removed)
    }

    func submitReply(macID: String, taskID: String, text: String, untilTried: Bool) async -> MobileOutboxSubmission {
        await submitMessage(macID: macID, taskID: taskID, text: text, untilTried: untilTried)
    }

    func awaitConnection(_ macID: String) async {
        while !Task.isCancelled, !(session?.id == macID && session?.isConnected == true) {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    func deny(macID: String, taskID: String, requestID: String) async -> MobileNoticeDenyOutcome {
        guard let session, session.id == macID else { return .notConnected }
        return await session.denyFromNotification(taskID: taskID, requestID: requestID)
    }
}
