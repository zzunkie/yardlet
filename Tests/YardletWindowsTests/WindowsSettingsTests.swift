import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsSettingsTests: XCTestCase {
    private var defaults = UserDefaults()
    private let suite = "yardlet-windows-settings-\(UUID().uuidString)"

    override func setUp() async throws {
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }

    func testGeneralShowsTheTaskSettingsWindowsFollows() {
        let context = YardletSettingsContext(defaults: defaults)
        XCTAssertEqual(GeneralSettings.taskSettings(in: context).map(\.id), [
            "follow_up_behavior", "claude_code_context_limit", "idle_compaction", "continue_after_restart",
            "keep_screen_unlocked"
        ])
    }

    func testASettingWithoutEffectOnWindowsHasNoValueAnywhere() throws {
        let context = YardletSettingsContext(defaults: defaults, hasConnectors: true, hasUsage: true)
        for id in ["mailbox", "send_shortcut", "agent_code_mode", "share_terminal", "agent_browser_tools", "token_usage"] {
            let setting = try XCTUnwrap(YardletSettingCatalog.setting(id), id)
            XCTAssertFalse(setting.isShown(in: context), id)
            XCTAssertNil(setting.value(in: context), id)
        }
        for id in YardletSettingCatalog.withoutEffectHere { XCTAssertNotNil(YardletSettingCatalog.setting(id), id) }
    }

    func testATaskSettingIsReadBackAsItWasSet() async throws {
        let context = YardletSettingsContext(defaults: defaults)
        for setting in GeneralSettings.taskSettings(in: context) {
            for choice in setting.choices {
                let refusal = await setting.set(choice.value, in: context)
                XCTAssertNil(refusal, setting.id)
                XCTAssertEqual(setting.value(in: context), choice.value, setting.id)
            }
        }
    }
}
