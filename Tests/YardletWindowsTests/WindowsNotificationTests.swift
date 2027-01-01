import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
private final class MadeUpCenter: SystemNotificationCenter {
    var given: SystemNotificationAuthorization
    private(set) var posted: [(title: String, body: String, identifier: String)] = []

    init(_ given: SystemNotificationAuthorization) { self.given = given }

    func authorization() async -> SystemNotificationAuthorization { given }
    func requestAuthorization() async -> Bool { given.isDeliverable }
    func post(title: String, body: String, identifier: String) async { posted.append((title, body, identifier)) }
}

@MainActor
final class WindowsNotificationTests: XCTestCase {
    private var defaults = UserDefaults()
    private let suite = "yardlet-windows-notifications-\(UUID().uuidString)"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testTheFirstHiddenWindowSaysOnceThatYardletGoesOn() async {
        let center = MadeUpCenter(.denied)
        await HiddenWindowNotice.tellOnce(through: center, defaults: defaults, after: .zero) { true }
        XCTAssertEqual(center.posted.count, 0)
        center.given = .authorized
        await HiddenWindowNotice.tellOnce(through: center, defaults: defaults, after: .zero) { false }
        XCTAssertEqual(center.posted.count, 0, "Yardlet is open again")
        await HiddenWindowNotice.tellOnce(through: center, defaults: defaults, after: .zero) { true }
        XCTAssertEqual(center.posted.map(\.title), [L10n.string("Yardlet keeps running")])
        XCTAssertTrue(center.posted.first?.body.contains(L10n.format("Quit %@", YardletProduct.name)) == true)
        await HiddenWindowNotice.tellOnce(through: center, defaults: defaults, after: .zero) { true }
        XCTAssertEqual(center.posted.count, 1)
    }

    private func payload(_ sound: String) -> String {
        LocalSystemNotificationCenter.payload(title: "a < b", body: "done", launch: nil, allowOnce: "x", sound: sound)
    }

    func testANotificationPlaysTheChosenSound() {
        XCTAssertFalse(payload(NotificationSound.standard).contains("<audio"))
        XCTAssertTrue(payload(NotificationSound.none).hasSuffix("</actions><audio silent=\"true\"/></toast>"))
        XCTAssertTrue(payload("Reminder").hasSuffix("<audio src=\"ms-winsoundevent:Notification.Reminder\"/></toast>"))
        XCTAssertTrue(payload("SMS").contains("<text>a &lt; b</text>"))
    }

    func testCharactersThatNoXMLHoldsAreLeftOut() {
        let payload = LocalSystemNotificationCenter.payload(
            title: "Invoice\u{0} \u{1}12\u{1F}", body: "one\ttwo\n\u{FFFE}\u{FFFF}세 번째 🙂", launch: "mail\u{8}=1",
            allowOnce: "task\u{B}", sound: NotificationSound.standard)
        XCTAssertTrue(payload.contains("<text>Invoice 12</text><text>one\ttwo\n세 번째 🙂</text>"))
        XCTAssertTrue(payload.hasPrefix("<toast launch=\"mail=1\">"))
        let refused: [Unicode.Scalar] = ["\u{0}", "\u{1}", "\u{8}", "\u{B}", "\u{1F}", "\u{FFFE}", "\u{FFFF}"]
        XCTAssertFalse(payload.unicodeScalars.contains { refused.contains($0) })
    }

    func testALongNotificationIsCutBetweenCharactersAndStillShown() {
        let launch = "yardletAction=open&yardletSessionID=\(UUID().uuidString)"
        for text in ["한글 오류입니다. ", "<&\"'>", "👨‍👩‍👧‍👦", "a"] {
            let body = String(repeating: text, count: 6000)
            let payload = LocalSystemNotificationCenter.payload(title: body, body: body, launch: launch, allowOnce: launch,
                                                                sound: "Reminder")
            XCTAssertLessThanOrEqual(payload.utf8.count, 5120)
            XCTAssertGreaterThan(payload.utf8.count, 4900)
            XCTAssertTrue(payload.contains("…</text></binding></visual><actions>"))
            XCTAssertFalse(payload.contains("\u{FFFD}"))
        }
        let short = LocalSystemNotificationCenter.payload(title: "작업", body: "끝", launch: nil, allowOnce: nil, sound: "default")
        XCTAssertTrue(short.contains("<text>작업</text><text>끝</text>"))
    }

    func testAFailureIsShownWithoutItsSecrets() {
        let key = "sk0" + String(repeating: "a1B2", count: 12)
        let shown = AppModel.shownFailure("401 for https://me:pass@example.com api_key=\(key) Authorization: Bearer \(key)\nnext")
        XCTAssertFalse(shown.contains(key))
        XCTAssertFalse(shown.contains("pass@"))
        XCTAssertTrue(shown.hasSuffix("next"))
        let long = AppModel.shownFailure(String(repeating: "word ", count: 799) + "ab \(key)")
        XCTAssertFalse(long.contains("sk0"))
        XCTAssertLessThanOrEqual(long.count, 1000)
    }

    func testAShownNotificationIsKnownByItsName() {
        let id = UUID(), name = "yardlet-session-\(id.uuidString)-waitingForApproval-요청/1&2"
        let response = SystemNotificationResponse(target: .init(sessionID: id, requestID: "a\"b&c"), action: .open)
        let launch = LocalSystemNotificationCenter.launch(response, identifier: name)
        XCTAssertEqual(SystemNotificationResponse(argument: launch), response)
        let payload = LocalSystemNotificationCenter.payload(title: "yardletNotification=x", body: "y", launch: launch,
                                                            allowOnce: nil, sound: "default")
        XCTAssertEqual(LocalSystemNotificationCenter.identifier(inPayload: payload), name)
        XCTAssertNil(LocalSystemNotificationCenter.identifier(inPayload: "<toast><visual>yardletNotification=x</visual></toast>"))
    }

    func testOnlyQuestionsOfTheLastRunAreTakenAway() {
        let task = "yardlet-session-\(UUID().uuidString)-"
        for asked in [task + "waitingForApproval", task + "waitingForApproval-7", "yardlet-handoff-1", "yardlet-browser-wait-1"] {
            XCTAssertTrue(AppModel.asksInThisRunOnly(asked), asked)
        }
        for told in [task + "completed", task + "failed", "yardlet-mail-batch", "yardlet.remote.a.b"] {
            XCTAssertFalse(AppModel.asksInThisRunOnly(told), told)
        }
    }

    func testEveryEndOfATurnTakesItsQuestionsAway() {
        for cause in TurnEndCause.allCases { XCTAssertTrue(cause.followUps.contains(.approvalNotifications), cause.rawValue) }
    }

    func testAStartByAClickIsToldFromTheOthers() {
        XCTAssertTrue(WindowsNotificationLaunch.isClick(["Yardlet.exe", "----AppNotificationActivated:", "-Embedding"]))
        XCTAssertFalse(WindowsNotificationLaunch.isClick(["Yardlet.exe"]))
        XCTAssertFalse(WindowsNotificationLaunch.isClick(["Yardlet.exe", "yardlet-remote://pair?x=----AppNotificationActivated:"]))
    }

    func testOnlyWindowsSoundsAreOffered() {
        XCTAssertEqual(NotificationSound.offered("Mail"), "Mail")
        XCTAssertEqual(NotificationSound.offered("none"), "none")
        XCTAssertEqual(NotificationSound.offered("Glass"), "default")
        XCTAssertEqual(NotificationSound.offered("IM\"/><b a=\""), "default")
        XCTAssertEqual(WindowsNotificationSound.event("default"), "Notification.Default")
        XCTAssertEqual(YardletSetting.notificationSound.choices.map(\.value), ["default", "none", "IM", "Mail", "Reminder", "SMS"])
    }

    func testThePageHasTheNotificationsWindowsSends() {
        let context = YardletSettingsContext(defaults: defaults)
        XCTAssertEqual(YardletSettingCatalog.rows(in: .notifications, context: context).map(\.id), [
            "turn_completion_notifications", "approval_notifications", "question_notifications", "notification_sound",
            "personal_agent_messages"
        ])
    }
}
