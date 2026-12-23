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
            "turn_completion_notifications", "approval_notifications", "question_notifications", "notification_sound"
        ])
    }
}
