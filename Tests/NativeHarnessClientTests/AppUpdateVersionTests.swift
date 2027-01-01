import XCTest
@testable import NativeHarnessClient

final class AppUpdateVersionTests: XCTestCase {
    func testTheFirstNumberIsReadFromAVersionAlone() {
        for (version, major) in [("0.12.0", 0), ("1.0.0", 1), ("1.0.0-beta.1", 1), ("v1.0.0", 1), ("0.0.1-ci.2", 0), ("12.3.4+build.5", 12)] {
            XCTAssertEqual(AppUpdateVersion.major(of: version), major, version)
        }
        for version in ["", "?", "abc1234", "68650b4", "1.x", "-1.0.0", "1..0", "99999999999999999999.0.0"] {
            XCTAssertNil(AppUpdateVersion.major(of: version), version)
        }
    }

    func testOnlyAnotherFirstNumberOrAnUnreadableVersionNeedsThePerson() {
        for (current, next, needs) in [
            ("0.12.0", "0.12.1", false), ("1.0.0", "1.1.0", false), ("0.0.1-ci.1", "0.0.1-ci.2", false),
            ("1.0.0-beta.1", "1.0.0", false), ("0.12.0", "1.0.0", true), ("0.12.0", "1.0.0-beta.1", true),
            ("1.9.0", "2.0.0", true), ("0.12.0", "?", true), ("?", "0.12.1", true), ("", "", true),
        ] {
            XCTAssertEqual(AppUpdateVersion.requiresConfirmation(from: current, to: next), needs, "\(current) to \(next)")
            let offer = AppUpdateOffer(version: next, over: current)
            XCTAssertEqual(offer.requiresConfirmation, needs, "\(current) to \(next)")
            XCTAssertEqual(offer.confirmedVersion, needs ? next : nil, "\(current) to \(next)")
            XCTAssertEqual(AppUpdateVersion.mayInstall(next, over: current, confirmed: nil), !needs, "\(current) to \(next)")
            XCTAssertTrue(AppUpdateVersion.mayInstall(next, over: current, confirmed: next), "\(current) to \(next)")
            XCTAssertEqual(AppUpdateVersion.mayInstall(next, over: current, confirmed: "3.0.0"), !needs, "\(current) to \(next)")
        }
    }

    func testAButtonLeavesOutTheLastZero() {
        for (version, shown) in [("1.0.0", "1.0"), ("v2.0.0", "2.0"), ("1.2.0", "1.2"), ("1.10.0", "1.10"), ("1.2.3", "1.2.3"),
                                 ("1.0.0-beta.1", "1.0.0-beta.1"), ("1.0", "1.0"), ("?", "?")] {
            XCTAssertEqual(AppUpdateVersion.displayVersion(of: version), shown)
        }
    }

    func testTheUpdateLineNamesAVersionThePersonHasToChoose() {
        let restart = L10n.string("Restart to update"), update = L10n.format("Update to %@", "1.0")
        XCTAssertEqual(MenuBarMenu.UpdateLine.ready(build: "0.12.1").title, restart)
        let major = MenuBarMenu.UpdateLine.ready(build: "1.0.0", requiresConfirmation: true)
        XCTAssertEqual(major.title, update)
        XCTAssertEqual(major.help, update + " · 1.0.0")
        XCTAssertEqual(MenuBarMenu.UpdateLine.ready(build: "?", requiresConfirmation: true).title, restart)
        XCTAssertEqual(MenuBarMenu.UpdateLine.ready(build: nil, requiresConfirmation: true).title, restart)
    }

    func testTheAccountMenuNamesTheVersionToo() {
        func title(_ updateTitle: String?) -> String? {
            SidebarAccountMenu.make(settingsSections: [], updateTitle: updateTitle).items
                .first { $0.destination == .installUpdate }?.title
        }
        XCTAssertEqual(title(nil), YardletUpdateMenu.install.title)
        XCTAssertEqual(title("Update to 1.0"), "Update to 1.0")
    }

    func testAnUpdateWithNothingRunningHasNothingToExplain() {
        XCTAssertEqual(YardletUpdateOffer.explanation(active: [], continuing: []), "")
        let server = QuitBackgroundWork(taskID: UUID(), title: "Site", names: ["npm run dev"])
        XCTAssertEqual(YardletUpdateOffer.explanation(active: [], continuing: [], background: [server]),
                       QuitConfirmation(active: [], continuing: [], background: [server]).message)
    }
}
