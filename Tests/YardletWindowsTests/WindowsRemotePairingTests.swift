import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

final class WindowsRemotePairingTests: XCTestCase {
    func testAPairedDeviceHasTheMarkOfItsKind() {
        let marks = ["macos", "windows", "android", nil].map(RemoteDeviceMark.glyph(for:))
        XCTAssertEqual(Set(marks).count, 3)
        XCTAssertEqual(marks[2], marks[3])
    }

    @MainActor
    func testConnectingFromOutsideIsFoundUnderRemoteConnections() {
        XCTAssertEqual(YardletSetting.connectFromOutside.destination,
                       SettingsDestination(.remote, anchor: YardletSetting.remoteConnections.id))
    }

    func testQRModulesAreWholePixelsAndAtLeastFour() {
        for scale in [1.0, 1.25, 1.5, 1.75, 2.0, 2.5] {
            for modules in [21, 41, 69, 77, 101] {
                let layout = RemoteSettingsPane.qrLayout(modules: modules, scale: scale)
                let pixels = layout.module * scale
                XCTAssertEqual(pixels, pixels.rounded(), accuracy: 1e-9, "\(modules) modules at \(scale)")
                XCTAssertGreaterThanOrEqual(pixels.rounded(), 4, "\(modules) modules at \(scale)")
                XCTAssertGreaterThanOrEqual(layout.module * Double(modules), 156 - 1e-9)
                XCTAssertEqual(layout.quietZone, layout.module * 4, accuracy: 1e-9)
            }
        }
    }

    func testAScaleThatIsNotANumberDrawsAtOneHundredPercent() {
        for scale in [Double.nan, .infinity, 0, -2] {
            let layout = RemoteSettingsPane.qrLayout(modules: 69, scale: scale)
            XCTAssertEqual(layout.module, 4, "\(scale)")
            XCTAssertEqual(layout.quietZone, 16, "\(scale)")
        }
    }

    func testADenseCodeAtOneHundredFiftyPercentGetsFourPixelModules() {
        let layout = RemoteSettingsPane.qrLayout(modules: 69, scale: 1.5)
        XCTAssertEqual(layout.module * 1.5, 4, accuracy: 1e-9)
        XCTAssertEqual(layout.module * 69, 184, accuracy: 1e-9)
    }

    @MainActor
    func testAPhonesRequestIsAnnouncedWithItsNumberAndOpensTheRemotePage() throws {
        let request = RemoteLinkRequest(id: "r", name: "Pixel", platform: "android", code: "482913", expiresAt: Date())
        let notice = LinkRequestNotices.notice(for: request)
        XCTAssertEqual(notice.title, L10n.format("%@ wants to connect to this computer", "Pixel"))
        XCTAssertTrue(notice.body.hasPrefix("482 913\n"))
        XCTAssertTrue(notice.showsWhileActive)
        let line = WindowNotices.words(for: request)
        XCTAssertTrue(line.hasPrefix(notice.title))
        XCTAssertTrue(line.contains("482 913"))
        let clicked = try XCTUnwrap(SystemNotificationResponse(
            argument: SystemNotificationResponse(target: notice.target, action: .open).argument))
        XCTAssertTrue(clicked.target.opensRemoteSettings)
        XCTAssertNil(clicked.target.sessionID)
        let task = SystemNotificationTarget(sessionID: UUID())
        XCTAssertEqual(SystemNotificationTarget(userInfo: task.userInfo)?.opensRemoteSettings, false)
    }

    func testTheLinkCodeIsShownInTwoGroupsOfThree() {
        let request = RemoteLinkRequest(id: "r", name: "Pixel", platform: "android", code: "482913",
                                        expiresAt: Date())
        XCTAssertEqual(request.spacedCode, "482 913")
        XCTAssertEqual(RemoteLinkRequest(id: "r", name: "Pixel", platform: nil, code: "12", expiresAt: Date()).spacedCode,
                       "12")
    }
}
