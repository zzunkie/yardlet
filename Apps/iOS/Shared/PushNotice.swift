import Foundation
import UserNotifications
import YardletMobileCore
import YardletRemote

enum PushNotice {
    static let keyService = "com.zzunkie.yardlet.remote.push-key"

    static let taskKey = "yardletTask"
    static let hostKey = "yardletHost"
    static let requestKey = "yardletRequest"

    static let allowOnceAction = "allowOnce"
    static let denyAction = "deny"
    static let replyAction = "reply"
    static let answeredCategory = "answered"

    static func open(_ userInfo: [AnyHashable: Any]) -> (event: RemoteEvent, keyID: String)? {
        guard userInfo["v"] as? String == "1", let keyID = userInfo["k"] as? String, let sealed = userInfo["y"] as? String,
              let key = Keychain.read(service: keyService, account: keyID),
              let plaintext = try? RemotePushSeal.open(sealed, key: key),
              let event = try? JSONDecoder().decode(RemoteEvent.self, from: plaintext) else { return nil }
        return (event, keyID)
    }

    static func hostID(forKeyID keyID: String) -> String? {
        Keychain.read(service: keyService + ".host", account: keyID).map { String(decoding: $0, as: UTF8.self) }
    }

    enum Kind: String, CaseIterable {
        case approval, question, browser, code, finished, failed, link

        var placeholder: String {
            switch self {
            case .approval: String(localized: "Approval requested", table: "Push")
            case .question: String(localized: "Question", table: "Push")
            case .browser: String(localized: "Waiting on a browser tab", table: "Push")
            case .code: String(localized: "Verification code needed", table: "Push")
            case .finished: String(localized: "A task finished", table: "Push")
            case .failed: String(localized: "A task failed", table: "Push")
            case .link: String(localized: "Connection request", table: "Push")
            }
        }

        var line: String {
            switch self {
            case .approval: String(localized: "Approval requested", table: "Push")
            case .question: String(localized: "Question", table: "Push")
            case .browser: String(localized: "Browser tab", table: "Push")
            case .code: String(localized: "Verification code needed", table: "Push")
            case .finished: String(localized: "Finished", table: "Push")
            case .failed: String(localized: "Failed", table: "Push")
            case .link: String(localized: "Connection request", table: "Push")
            }
        }

        var isRequest: Bool { self != .finished && self != .failed }

        var opensBrowser: Bool { self == .browser || self == .code }

        var endsTurn: Bool { self == .finished || self == .failed }
    }

    static func category(_ kind: Kind, actions: [MobileNoticeActionKind]) -> String {
        actions.isEmpty ? kind.rawValue : kind.rawValue + "." + actions.map(\.rawValue).joined(separator: "+")
    }

    static func kind(of event: RemoteEvent) -> Kind? {
        if event.event == .linkRequest { return .link }
        guard event.event == .attention else { return nil }
        switch event.state {
        case .waiting? where event.announces != false:
            if event.pendingKind == "browserHandoff" { return codeSite(event) == nil ? .browser : .code }
            return event.pendingRequest == .input ? .question : .approval
        case .unread? where (event.previousState == .active || event.previousState == .waiting) && event.announces != false:
            return event.indicator == .failed ? .failed : .finished
        default:
            return nil
        }
    }

    static func codeSite(_ event: RemoteEvent) -> String? {
        guard let site = event.codeField?.site.trimmingCharacters(in: .whitespacesAndNewlines), !site.isEmpty else { return nil }
        return site
    }

    static func withdraws(_ event: RemoteEvent) -> Bool {
        guard event.event == .attention, kind(of: event) == nil else { return false }
        return (event.previousState == .waiting && event.state != .waiting)
            || (event.previousState == .unread && (event.state == .active || event.state == .idle))
            || (event.state == .unread && event.announces == false) || waitsForAnEarlierRequest(event)
    }

    static func outdates(_ event: RemoteEvent) -> Bool {
        guard event.event == .attention, let state = event.state else { return false }
        return (event.previousState == .waiting && state != .waiting) || state == .active || state == .idle
            || waitsForAnEarlierRequest(event)
    }

    private static func waitsForAnEarlierRequest(_ event: RemoteEvent) -> Bool {
        event.previousState == .waiting && event.state == .waiting && event.announces == false
    }

    static func allowOnceRequest(_ event: RemoteEvent) -> String? {
        guard kind(of: event) == .approval, event.pendingRequest == .approval,
              event.pendingKind == nil || event.pendingKind == "approval",
              let requestID = event.requestId, !requestID.isEmpty else { return nil }
        return requestID
    }

    static func fill(_ content: UNMutableNotificationContent, with event: RemoteEvent, hostID: String?,
                     answers: Bool = true) {
        guard let kind = kind(of: event) else { return }
        content.categoryIdentifier = kind.rawValue
        if kind == .link {
            let device = event.name.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "A new device", table: "Push")
            content.title = String(localized: "Connection request · \(device)", table: "Push")
            content.body = event.code.map { String(localized: "Number \(spaced($0))", table: "Push") }
                ?? String(localized: "Tap to review", table: "Push")
        } else {
            content.title = event.title.flatMap { $0.isEmpty ? nil : $0 } ?? String(localized: "Untitled task", table: "Push")
            if kind == .code, let site = codeSite(event) {
                content.body = String(localized: "Verification code needed for \(site)", table: "Push")
            } else if kind.isRequest, let summary = event.summary, !summary.isEmpty {
                content.body = "\(kind.line) · \(summary)"
            } else {
                content.body = kind.line
            }
        }
        content.subtitle = [event.projectName, event.macName].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        content.threadIdentifier = event.taskId ?? "link"
        content.sound = kind.isRequest ? .default : nil
        var info = content.userInfo
        info[taskKey] = event.taskId
        info[hostKey] = hostID
        if hostID != nil {
            let requestID = allowOnceRequest(event)
            let actions = MobileNoticeActions.actions(approvalRequest: requestID != nil, turnEnded: kind.endsTurn,
                                                      answers: answers, appLock: false)
            content.categoryIdentifier = category(kind, actions: actions.map(\.kind))
            info[requestKey] = requestID
        }
        content.userInfo = info
    }

    static func categories(appLock: Bool) -> Set<UNNotificationCategory> {
        var categories: [String: UNNotificationCategory] = [
            answeredCategory: UNNotificationCategory(identifier: answeredCategory, actions: [], intentIdentifiers: [],
                                                     hiddenPreviewsBodyPlaceholder: String(localized: "Reply", table: "Push"),
                                                     options: [])
        ]
        for kind in Kind.allCases {
            for approval in kind == .approval ? [false, true] : [false] {
                for answers in [false, true] {
                    let actions = MobileNoticeActions.actions(approvalRequest: approval, turnEnded: kind.endsTurn,
                                                              answers: answers, appLock: appLock)
                    let identifier = category(kind, actions: actions.map(\.kind))
                    categories[identifier] = UNNotificationCategory(identifier: identifier, actions: actions.map(action),
                                                                    intentIdentifiers: [],
                                                                    hiddenPreviewsBodyPlaceholder: kind.placeholder,
                                                                    options: [])
                }
            }
        }
        return Set(categories.values)
    }

    private static func action(_ action: MobileNoticeAction) -> UNNotificationAction {
        var options: UNNotificationActionOptions = action.requiresUnlock ? [.authenticationRequired] : []
        if action.opensApp { options.insert(.foreground) }
        switch action.kind {
        case .allowOnce:
            return UNNotificationAction(identifier: allowOnceAction, title: String(localized: "Allow Once", table: "Push"),
                                        options: options)
        case .deny:
            return UNNotificationAction(identifier: denyAction, title: String(localized: "Deny", table: "Push"),
                                        options: options.union(.destructive))
        case .reply:
            return UNTextInputNotificationAction(identifier: replyAction, title: String(localized: "Reply", table: "Push"),
                                                 options: options,
                                                 textInputButtonTitle: String(localized: "Send", table: "Push"),
                                                 textInputPlaceholder: String(localized: "Message to the task", table: "Push"))
        }
    }

    static func badge(_ notices: [UNNotificationContent]) -> Int {
        Set(notices.compactMap { notice -> String? in
            guard let taskID = notice.userInfo[taskKey] as? String else { return nil }
            return "\(notice.userInfo[hostKey] as? String ?? "")/\(taskID)"
        }).count
    }

    static func withdraw(matching: @Sendable (_ hostID: String?, _ taskID: String) -> Bool) async {
        let center = UNUserNotificationCenter.current()
        var kept: [UNNotificationContent] = []
        var gone: [String] = []
        for notice in await center.deliveredNotifications() {
            let info = notice.request.content.userInfo
            if let taskID = info[taskKey] as? String, matching(info[hostKey] as? String, taskID) {
                gone.append(notice.request.identifier)
            } else {
                kept.append(notice.request.content)
            }
        }
        if !gone.isEmpty { center.removeDeliveredNotifications(withIdentifiers: gone) }
        try? await center.setBadgeCount(badge(kept))
    }

    static func spaced(_ code: String) -> String {
        guard code.count == 6 else { return code }
        return "\(code.prefix(3)) \(code.suffix(3))"
    }
}
