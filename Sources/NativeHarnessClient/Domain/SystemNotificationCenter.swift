import Foundation
import Observation

enum SystemNotificationAuthorization: String, CaseIterable, Sendable {
    case notDetermined
    case denied
    case authorized
    case provisional
    case ephemeral
    case unknown

    var isDeliverable: Bool {
        switch self {
        case .authorized, .provisional, .ephemeral:
            true
        case .notDetermined, .denied, .unknown:
            false
        }
    }

    var displayName: String {
        switch self {
        case .notDetermined: L10n.string("Not requested")
        case .denied: L10n.string("Notifications disabled")
        case .authorized: L10n.string("Notifications enabled")
        case .provisional: L10n.string("Notifications enabled quietly")
        case .ephemeral: L10n.string("Notifications enabled temporarily")
        case .unknown: L10n.string("Notification status unavailable")
        }
    }
}

struct SystemNotificationTarget: Equatable, Sendable {
    static let sessionKey = "yardletSessionID"
    static let requestKey = "yardletRequestID"
    static let browserTabKey = "yardletBrowserTab"
    static let simulatorKey = "yardletSimulator"
    static let personalAgentKey = "yardletPersonalAgent"
    static let mailThreadKey = "yardletMailThread"
    static let remoteHostKey = "yardletRemoteHost"
    static let remoteTaskKey = "yardletRemoteTask"
    static let remoteSettingsKey = "yardletRemoteSettings"

    let sessionID: UUID?
    var requestID: String?
    var browserTab: UUID?
    var simulator = false
    var personalAgent: PersonalAgentReveal?
    var mailThread: MailThreadKey?
    var remoteTask: RemoteTaskReveal?
    var opensRemoteSettings = false

    static var remoteSettings: SystemNotificationTarget {
        SystemNotificationTarget(opensRemoteSettings: true)
    }

    private init(opensRemoteSettings: Bool) {
        sessionID = nil
        self.opensRemoteSettings = opensRemoteSettings
    }

    init(sessionID: UUID, requestID: String? = nil, browserTab: UUID? = nil, simulator: Bool = false) {
        self.sessionID = sessionID
        self.requestID = requestID
        self.browserTab = browserTab
        self.simulator = simulator
    }

    init(personalAgent: PersonalAgentReveal) {
        sessionID = nil
        self.personalAgent = personalAgent
    }

    init(mailThread: MailThreadKey) {
        sessionID = nil
        self.mailThread = mailThread
    }

    init(remoteTask: RemoteTaskReveal, requestID: String? = nil) {
        sessionID = nil
        self.remoteTask = remoteTask
        self.requestID = requestID
    }

    init?(userInfo: [AnyHashable: Any]) {
        if let text = userInfo[Self.personalAgentKey] as? String,
           let reveal = try? JSONDecoder().decode(PersonalAgentReveal.self, from: Data(text.utf8)) {
            self.init(personalAgent: reveal)
            return
        }
        if let text = userInfo[Self.mailThreadKey] as? String,
           let thread = try? JSONDecoder().decode(MailThreadKey.self, from: Data(text.utf8)) {
            self.init(mailThread: thread)
            return
        }
        if let host = userInfo[Self.remoteHostKey] as? String, let task = userInfo[Self.remoteTaskKey] as? String {
            self.init(remoteTask: RemoteTaskReveal(hostID: host, taskID: task),
                      requestID: (userInfo[Self.requestKey] as? String).flatMap { $0.isEmpty ? nil : $0 })
            return
        }
        if userInfo[Self.remoteSettingsKey] as? String == "1" {
            self.init(opensRemoteSettings: true)
            return
        }
        guard let text = userInfo[Self.sessionKey] as? String, let id = UUID(uuidString: text) else { return nil }
        self.init(sessionID: id, requestID: (userInfo[Self.requestKey] as? String).flatMap { $0.isEmpty ? nil : $0 },
                  browserTab: (userInfo[Self.browserTabKey] as? String).flatMap(UUID.init(uuidString:)),
                  simulator: userInfo[Self.simulatorKey] as? String == "1")
    }

    var userInfo: [String: String] {
        var info: [String: String] = [:]
        if let sessionID { info[Self.sessionKey] = sessionID.uuidString }
        if let requestID { info[Self.requestKey] = requestID }
        if let browserTab { info[Self.browserTabKey] = browserTab.uuidString }
        if simulator { info[Self.simulatorKey] = "1" }
        if let personalAgent, let data = try? JSONEncoder().encode(personalAgent) {
            info[Self.personalAgentKey] = String(decoding: data, as: UTF8.self)
        }
        if let mailThread, let data = try? JSONEncoder().encode(mailThread) {
            info[Self.mailThreadKey] = String(decoding: data, as: UTF8.self)
        }
        if opensRemoteSettings { info[Self.remoteSettingsKey] = "1" }
        if let remoteTask {
            info[Self.remoteHostKey] = remoteTask.hostID
            info[Self.remoteTaskKey] = remoteTask.taskID
        }
        return info
    }
}

struct RemoteTaskReveal: Equatable, Sendable {
    let hostID: String
    let taskID: String
}

struct PersonalAgentReveal: Codable, Equatable, Sendable {
    let agent: PersonalAgentIdentity
    let accountChoiceID: String
}

struct SystemNotification: Equatable, Sendable {
    let title: String
    let body: String
    let identifier: String
    let target: SystemNotificationTarget
    var offersAllowOnce = false
    var showsWhileActive = false
}

enum SystemNotificationAction: Equatable, Sendable {
    case open
    case allowOnce
}

struct SystemNotificationResponse: Equatable, Sendable {
    let target: SystemNotificationTarget
    let action: SystemNotificationAction
}

extension SystemNotificationResponse {
    private static let actionKey = "yardletAction"
    private static let unescaped = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    var argument: String {
        var pairs = target.userInfo.sorted { $0.key < $1.key }
        pairs.append((Self.actionKey, action == .allowOnce ? "allowOnce" : "open"))
        return pairs.map { Self.escaped($0.key) + "=" + Self.escaped($0.value) }.joined(separator: "&")
    }

    init?(argument: String) {
        var info: [AnyHashable: Any] = [:]
        for pair in argument.split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let key = parts[0].removingPercentEncoding,
                  let value = parts[1].removingPercentEncoding else { return nil }
            info[key] = value
        }
        guard let target = SystemNotificationTarget(userInfo: info) else { return nil }
        switch info[Self.actionKey] as? String {
        case "open": self.init(target: target, action: .open)
        case "allowOnce": self.init(target: target, action: .allowOnce)
        default: return nil
        }
    }

    private static func escaped(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unescaped) ?? ""
    }
}

@MainActor
protocol SystemNotificationCenter: AnyObject {
    func authorization() async -> SystemNotificationAuthorization
    func requestAuthorization() async -> Bool
    func post(title: String, body: String, identifier: String) async
    func post(_ notification: SystemNotification) async
    func removeNotifications(identifiers: [String])
    func deliveredIdentifiers() async -> [String]
    func allowsBadges() async -> Bool
    func setResponseHandler(_ handler: @escaping @MainActor (SystemNotificationResponse) -> Void)
}

extension SystemNotificationCenter {
    func post(_ notification: SystemNotification) async {
        await post(title: notification.title, body: notification.body, identifier: notification.identifier)
    }

    func removeNotifications(identifiers: [String]) {}

    func deliveredIdentifiers() async -> [String] { [] }

    func allowsBadges() async -> Bool { false }

    func setResponseHandler(_ handler: @escaping @MainActor (SystemNotificationResponse) -> Void) {}
}

@MainActor
@Observable
final class SystemNotificationSettingsModel {
    private let center: any SystemNotificationCenter
    private(set) var authorization: SystemNotificationAuthorization = .notDetermined
    private(set) var isLoading = false

    init(center: any SystemNotificationCenter) {
        self.center = center
    }

    var statusLabel: String {
        authorization.displayName
    }

    func refresh() async {
        guard !isLoading else { return }
        isLoading = true
        authorization = await center.authorization()
        isLoading = false
    }

    func requestAuthorization() async {
        guard !isLoading else { return }
        isLoading = true
        _ = await center.requestAuthorization()
        authorization = await center.authorization()
        isLoading = false
    }
}

enum TaskNotificationKind: Equatable, Sendable {
    case turnEnded
    case approval
    case question

    static let turnEndedKey = "YardletTurnCompletionNotifications"
    static let approvalsKey = "YardletApprovalNotifications"
    static let questionsKey = "YardletQuestionNotifications"

    init?(_ status: SessionStatus, asksQuestion: Bool) {
        switch status {
        case .completed, .failed: self = .turnEnded
        case .waitingForApproval: self = asksQuestion ? .question : .approval
        case .ready, .running: return nil
        }
    }

    func notifies(whileShown isShown: Bool, in defaults: UserDefaults) -> Bool {
        switch self {
        case .turnEnded:
            switch TurnCompletionNotifications.current(in: defaults) {
            case .always: true
            case .whenNotShown: !isShown
            case .never: false
            }
        case .approval: !isShown && defaults.object(forKey: Self.approvalsKey) as? Bool ?? true
        case .question: !isShown && defaults.object(forKey: Self.questionsKey) as? Bool ?? true
        }
    }

    func showsWhileActive(drawn isDrawn: Bool, in defaults: UserDefaults) -> Bool {
        switch self {
        case .turnEnded: TurnCompletionNotifications.current(in: defaults) == .always
        case .approval, .question: !isDrawn
        }
    }
}

enum TurnCompletionNotifications: String, CaseIterable, Sendable {
    case always
    case whenNotShown
    case never

    static func current(in defaults: UserDefaults = .yardlet) -> Self {
        defaults.string(forKey: TaskNotificationKind.turnEndedKey).flatMap(Self.init(rawValue:)) ?? .whenNotShown
    }

    var title: String {
        switch self {
        case .always: L10n.string("Always")
        case .whenNotShown: L10n.string("When not on screen")
        case .never: L10n.string("Never")
        }
    }
}

enum NotificationSound {
    static let key = "YardletNotificationSound"
    static let standard = "default"
    static let none = "none"
#if os(Windows)
    static let systemSounds = ["IM", "Mail", "Reminder", "SMS"]

    static func title(of sound: String) -> String {
        switch sound {
        case "IM": L10n.string("Instant message")
        case "Mail": L10n.string("New mail")
        case "Reminder": L10n.string("Reminder")
        case "SMS": L10n.string("Text message")
        default: sound
        }
    }
#else
    static let systemSounds = ["Basso", "Blow", "Bottle", "Frog", "Funk", "Glass", "Hero", "Morse", "Ping", "Pop",
                               "Purr", "Sosumi", "Submarine", "Tink"]

    static func title(of sound: String) -> String { sound }
#endif

    static func current(in defaults: UserDefaults = .yardlet) -> String {
        offered(defaults.string(forKey: key))
    }

    static func offered(_ stored: String?) -> String {
        stored.flatMap { $0 == none || systemSounds.contains($0) ? $0 : nil } ?? standard
    }
}
