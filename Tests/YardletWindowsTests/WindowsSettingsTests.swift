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
            "send_shortcut", "follow_up_behavior", "claude_code_context_limit", "idle_compaction", "auto_fix_failing_ci",
            "show_task_servers", "continue_after_restart", "keep_screen_unlocked"
        ])
    }

    func testTheTerminalGroupHasTheSharingSwitch() throws {
        let context = YardletSettingsContext(defaults: defaults, hasConnectors: true, hasUsage: true)
        XCTAssertEqual(GeneralSettings.terminalSettings(in: context).map(\.id), ["share_terminal", "terminal_location"])
        XCTAssertEqual(try XCTUnwrap(YardletSettingCatalog.setting("share_terminal")).value(in: context), YardletSetting.on)
    }

    func testTheBrowserPageHasTheSettingsWindowsFollows() {
        let context = YardletSettingsContext(defaults: defaults)
        XCTAssertEqual(YardletSettingCatalog.rows(in: .browser, context: context).map(\.id), [
            "agent_browser_tools", "search_suggestions", "page_suggestions", "mute_agent_tabs", "memory_saver"
        ])
        XCTAssertEqual(YardletSettingCatalog.rowsWithChoices(in: .browser, context: context).map(\.id).suffix(2), [
            "memory_saver", "memory_saver_level"
        ])
        XCTAssertTrue(YardletSetting.memorySaverLevel.isShown(in: context))
        defaults.set(false, forKey: MemorySaverPreference.key)
        XCTAssertFalse(YardletSetting.memorySaverLevel.isShown(in: context))
    }

    func testAChoiceOfASwitchFollowsItsRowWhenItIsOffered() {
        let row = [YardletSetting.memorySaver]
        XCTAssertEqual(YardletSettingCatalog.withChoices(row) { _ in true }.map(\.id), ["memory_saver", "memory_saver_level"])
        XCTAssertEqual(YardletSettingCatalog.withChoices(row) { _ in false }.map(\.id), ["memory_saver"])
    }

    func testASettingWithoutEffectOnWindowsHasNoValueAnywhere() throws {
        let context = YardletSettingsContext(defaults: defaults, hasConnectors: true, hasUsage: true)
        let codeMode = try XCTUnwrap(YardletSettingCatalog.setting("agent_code_mode"))
        XCTAssertFalse(codeMode.isShown(in: context))
        XCTAssertNil(codeMode.value(in: context))
        for id in ["terminal_location", "auto_fix_failing_ci"] {
            XCTAssertEqual(YardletSettingCatalog.setting(id)?.isShown(in: context), true, id)
        }
        for id in YardletSettingCatalog.withoutEffectHere { XCTAssertNotNil(YardletSettingCatalog.setting(id), id) }
    }

    func testSettingsSearchFindsOnlyTheRowsWindowsHas() {
        let context = YardletSettingsContext(defaults: defaults, hasConnectors: true, hasUsage: true)
        let task = GeneralSettings.taskSettings(in: context).map(\.id)
        let places = Set(task + ["language", "show_in_menu_bar", "theme", SettingsSearch.Anchor.addConnector,
                                 WindowsSettingsSearch.appVersion, WindowsSettingsSearch.connectToMac])
        let items = WindowsSettingsSearch.items(sections: [.general, .appearance, .connectors, .remote], places: places,
                                                context: context)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        XCTAssertEqual(Set(items.compactMap(\.destination.anchor)), places)

        func first(_ query: String) -> String? { SettingsSearch.results(query, in: items).first?.id }
        for (query, expected) in [
            ("dark", "setting:theme"), ("다크 모드", "setting:theme"), ("언어", "setting:language"),
            ("tray", "setting:show_in_menu_bar"), ("알림 영역", "setting:show_in_menu_bar"),
            ("context limit", "setting:claude_code_context_limit"), ("lock screen", "setting:keep_screen_unlocked"),
            ("new version", "item:app_version:Check for Updates"), ("연결 링크", "item:connect_to_mac:Connect to a Mac"),
            ("원격", "section:remote")
        ] {
            XCTAssertEqual(first(query), expected, query)
        }
        for query in ["notification sound", "code mode", "menu bar icon size"] { XCTAssertNil(first(query), query) }
    }

    func testUpdatesAreCheckedUntilThePersonSaysNo() throws {
        XCTAssertTrue(UpdateCheckPreference.isOn(in: defaults))
        UpdateCheckPreference.setOn(false, in: defaults)
        XCTAssertFalse(UpdateCheckPreference.isOn(in: defaults))
        var context = YardletSettingsContext(defaults: defaults)
        XCTAssertFalse(YardletSetting.checkForUpdates.isShown(in: context))
        context.updateChecks = YardletSettingSwitch(get: { false }, set: { _ in })
        XCTAssertEqual(YardletSetting.checkForUpdates.value(in: context), YardletSetting.off)
    }

    func testTheCatalogNamesThisComputerRatherThanAMac() {
        for setting in [YardletSetting.showInMenuBar, .remoteConnections, .keepAwakeOnPower, .keepScreenUnlocked] {
            for words in [setting.title, setting.detail ?? "", setting.controlLabel ?? ""] {
                XCTAssertFalse(words.contains("Mac") || words.contains("menu bar"), words)
            }
        }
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
