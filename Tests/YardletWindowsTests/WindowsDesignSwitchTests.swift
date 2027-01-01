import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsDesignSwitchTests: XCTestCase {
    private struct Seen: Equatable {
        var presets: [YardletAccentPreference]
        var standardName: String
        var themes: [ThemeColors]
        var railWidth: CGFloat
        var railAlone: CGFloat
        var conversation: Double
        var panel: CGFloat
        var offersMailbox: Bool
        var offersCalendar: Bool
        var readsMail: Bool
    }

    override func tearDown() async throws {
        NewDesign.isOn = false
        NewDesign.parts = NewDesign.builtParts
    }

    private func defaults() throws -> UserDefaults {
        let name = "yardlet-design-switch-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: MailboxPreference.key)
        return defaults
    }

    private func seen(in defaults: UserDefaults) -> Seen {
        let context = YardletSettingsContext(defaults: defaults)
        return Seen(
            presets: YardletAccentPreference.allCases, standardName: YardletAccentPreference.system.title,
            themes: [ThemeMode.light, .dark].map { ColorTheme()[$0] },
            railWidth: SessionRailPlacement.width, railAlone: SessionRailPlacement.minimumAloneWidth,
            conversation: TaskWorkspaceSizes.minimumConversationWidth,
            panel: SidePanelWidth.standard(areaWidth: 1400, windowHeight: 900, keepsRail: false),
            offersMailbox: YardletSetting.mailbox.offered?(context) ?? true,
            offersCalendar: YardletSetting.calendar.offered?(context) ?? true,
            readsMail: SidebarTabReading.isOn(.mail, legacyKey: MailboxPreference.key, in: defaults))
    }

    func testAPartWithoutAScreenHereStaysAsItWasWhenTheDesignIsTurnedOn() throws {
        let defaults = try defaults(), before = seen(in: defaults)
        XCTAssertTrue(before.offersMailbox && before.offersCalendar && before.readsMail)
        NewDesign.isOn = true
        NewDesign.parts = []
        XCTAssertEqual(seen(in: defaults), before)
        NewDesign.parts = Set(NewDesign.Part.allCases)
        let all = seen(in: defaults)
        XCTAssertNotEqual(all, before)
        XCTAssertFalse(all.offersMailbox || all.offersCalendar)
        XCTAssertEqual(all.themes.first?.background, DesignPalette.standard(in: .light).main)
    }

    func testAPartShowsOnlyWhileTheDesignIsOn() {
        NewDesign.parts = [.colors]
        XCTAssertFalse(NewDesign.shows(.colors))
        NewDesign.isOn = true
        XCTAssertTrue(NewDesign.shows(.colors))
        XCTAssertFalse(NewDesign.shows(.fileRewind))
    }

    func testTheDesignIsOffUntilItIsAskedFor() throws {
        let defaults = try defaults()
        defaults.set(true, forKey: NewDesign.key)
        XCTAssertEqual(NewDesign.isRequested(in: defaults),
                       ProcessInfo.processInfo.environment["YARDLET_NEW_DESIGN"] == "1")
    }
}
