import Foundation
import XCTest
@testable import NativeHarnessClient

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
            "personal_agent_messages", "turn_completion_notifications", "approval_notifications", "question_notifications",
            "notification_sound"
        ])
    }
}
