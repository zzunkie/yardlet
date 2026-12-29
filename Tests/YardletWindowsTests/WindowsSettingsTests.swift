import Foundation
import XCTest
import YardletRemote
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
            "send_shortcut", "follow_up_behavior", "next_message_suggestions", "claude_code_context_limit", "idle_compaction",
            "auto_fix_failing_ci", "show_task_servers", "continue_after_restart", "keep_screen_unlocked"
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
        let items = WindowsSettingsSearch.items(sections: [.yardletAccount, .general, .appearance, .connectors, .remote], places: places,
                                                context: context)
        XCTAssertEqual(Set(items.map(\.id)).count, items.count)
        XCTAssertEqual(Set(items.compactMap(\.destination.anchor)), places)

        func first(_ query: String) -> String? { SettingsSearch.results(query, in: items).first?.id }
        for (query, expected) in [
            ("dark", "setting:theme"), ("다크 모드", "setting:theme"), ("언어", "setting:language"),
            ("tray", "setting:show_in_menu_bar"), ("알림 영역", "setting:show_in_menu_bar"),
            ("context limit", "setting:claude_code_context_limit"), ("lock screen", "setting:keep_screen_unlocked"),
            ("new version", "item:app_version:Check for Updates"), ("연결 링크", "item:connect_to_mac:Connect to another computer"),
            ("원격", "section:remote"), ("Yardlet Account", "section:yardletAccount")
        ] {
            XCTAssertEqual(first(query), expected, query)
        }
        for query in ["notification sound", "MCP code mode", "menu bar icon size"] { XCTAssertNil(first(query), query) }
    }

    func testSettingsSearchListsSettingsFirstAndAFewCommandsAfterThem() {
        let commands = (1...9).map { index in
            SettingsSearchItem(id: "command:\(index)", kind: .command,
                               destination: SettingsDestination(.keyboardShortcuts, shortcutQuery: "\(index)"),
                               title: "Theme \(index)")
        }
        let items = SettingsSearch.items(sections: [.appearance, .keyboardShortcuts],
                                         settings: [(YardletSetting.theme, YardletSetting.theme)], commands: commands)
        let listed = SettingsSearch.listed(YardletSetting.theme.title, in: items)
        XCTAssertEqual(listed.first?.id, "setting:theme")
        XCTAssertEqual(SettingsSearch.listed("theme", in: items).filter { $0.kind == .command }.map(\.id),
                       (1...6).map { "command:\($0)" })
        XCTAssertTrue(SettingsSearch.listed("  ", in: items).isEmpty)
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

    func testWordsOfAnotherComputerDoNotCallItAMac() {
        let failures: [RemoteHostDirectory.PairingFailure] = [.notALink, .linkSpent, .keyUnavailable]
        let words = failures.map(\.message) + WindowsSettingsSearch.pageItems.filter { $0.section == .remote }.map(\.title)
            + [HostWords.antigravitySignInStored, HostWords.antigravitySignInUnconfirmed, HostWords.antigravitySignInOwner]
        for word in words { XCTAssertFalse(word.contains("Mac") || word.lowercased().contains("keychain"), word) }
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

    func testFindingASwitchOfClaudeCodeLeavesAnotherHarnesssAccounts() {
        func filter(_ setting: YardletSetting?, from filter: AccountHarnessScope.Filter) -> AccountHarnessScope.Filter {
            HarnessAccountSettings.filter(showing: setting?.id, from: filter)
        }
        for setting in [YardletSetting.continueAtUsageLimit, .moveTasksToAccountsWithRoom] {
            XCTAssertEqual(filter(setting, from: .harness(.codex)), .inUse)
            XCTAssertEqual(filter(setting, from: .harness(.claudeCode)), .harness(.claudeCode))
            XCTAssertEqual(filter(setting, from: .all), .all)
        }
        XCTAssertEqual(filter(.newTaskAccountAutomatically, from: .harness(.codex)), .harness(.codex))
        XCTAssertEqual(filter(nil, from: .harness(.codex)), .harness(.codex))
    }

    func testAHostsAccountsAreChosenButNotManaged() throws {
        var own = RemoteAccount(id: AccountChoice.nativeID(for: .claudeCode), name: "own@example.test")
        own.harness = HarnessKind.claudeCode.rawValue
        own.state = .signedIn
        own.defaultSelected = true
        var second = RemoteAccount(id: "second", name: "second@example.test")
        second.harness = HarnessKind.claudeCode.rawValue
        second.state = .signedIn
        second.connectionName = "Work"
        second.automaticAssignment = true
        let store = ProviderConnectionStore()
        store.applyRemoteAccounts([own, second], picksNewTaskAccount: false)
        func rows(_ access: AccountListAccess) -> [AccountRowState] {
            let choices = AccountListProjection.choices(.manage, store: store, manageHarnesses: [.claudeCode])
            return AccountListProjection.groups(choices).flatMap { group in
                AccountListEntry.entries(group, mode: .manage, store: store, access: access).compactMap { entry in
                    if case let .row(state) = entry { state } else { nil }
                }
            }
        }
        let manages = try XCTUnwrap(rows(.manages).first { $0.choice.id == "second" })
        XCTAssertTrue(manages.removes)
        let chooses = try XCTUnwrap(rows(.chooses).first { $0.choice.id == "second" })
        XCTAssertEqual(chooses.assignment, true)
        XCTAssertTrue(chooses.canChoose && chooses.canAssign)
        XCTAssertFalse(chooses.removes || chooses.deletes || chooses.shares || chooses.renews || chooses.connects)
        let looks = rows(.looks)
        XCTAssertEqual(looks.count, 2)
        XCTAssertTrue(looks.allSatisfy { !$0.canChoose && !$0.canAssign && !$0.removes })
        XCTAssertEqual(looks.first { $0.choice.id == "second" }?.assignment, true)
    }

    func testAFinishedSignInOffersItsAccountUntilNewTasksUseIt() {
        var own = RemoteAccount(id: AccountChoice.nativeID(for: .claudeCode), name: "own@example.test")
        own.harness = HarnessKind.claudeCode.rawValue
        own.state = .signedIn
        own.defaultSelected = true
        var second = RemoteAccount(id: "second", name: "second@example.test")
        second.harness = HarnessKind.claudeCode.rawValue
        second.state = .signedIn
        second.connectionName = "Work"
        second.automaticAssignment = true
        func offers(_ offered: Set<String>, second: RemoteAccount, mode: AccountListMode = .manage) -> [String] {
            let store = ProviderConnectionStore()
            store.applyRemoteAccounts([own, second], picksNewTaskAccount: false)
            let choices = AccountListProjection.choices(mode, store: store, manageHarnesses: [.claudeCode])
            return AccountListProjection.groups(choices).flatMap { group in
                AccountListEntry.entries(group, mode: mode, store: store, offered: offered).compactMap { entry in
                    if case let .row(row) = entry, row.offersUse { row.choice.id } else { nil }
                }
            }
        }
        XCTAssertEqual(offers([], second: second), [])
        XCTAssertEqual(offers(["second", own.id], second: second), ["second"])
        XCTAssertEqual(offers(["second"], second: second, mode: .newTask(.claudeCode)), [])
        second.state = .signedOut
        XCTAssertEqual(offers(["second"], second: second), [])
    }

    func testChangesOnAHostsAccountPageGoToTheHostOnly() throws {
        let model = RemoteHostModel(host: RemoteSavedHost(name: "Host", hostKey: Data(repeating: 7, count: 32), direct: []),
                                    clientKey: .generate(), hello: RemoteHandshakeHello(name: "Client"), store: nil)
        var own = RemoteAccount(id: AccountChoice.nativeID(for: .claudeCode), name: "own@example.test")
        own.harness = HarnessKind.claudeCode.rawValue
        own.state = .signedIn
        own.defaultSelected = true
        var second = RemoteAccount(id: "second", name: "second@example.test")
        second.harness = HarnessKind.claudeCode.rawValue
        second.state = .signedIn
        second.connectionName = "Work"
        second.automaticAssignment = true
        let store = model.makeRemoteConnectionsStore()
        XCTAssertNotNil(store.onRemoteChoose)
        XCTAssertNotNil(store.onRemoteChooseAutomatic)
        XCTAssertNotNil(store.onRemoteSetPicksNewTaskAccount)
        XCTAssertNotNil(store.onRemoteSetAutomaticAssignment)
        var sent: [String] = []
        store.onRemoteChoose = { sent.append("choose \($0.id)") }
        store.onRemoteChooseAutomatic = { sent.append("automatic \($0.rawValue)") }
        store.onRemoteSetPicksNewTaskAccount = { sent.append("picks \($0)") }
        store.onRemoteSetAutomaticAssignment = { sent.append("assign \($0.id) \($1)") }
        store.applyRemoteAccounts([own, second], picksNewTaskAccount: true)
        let choice = try XCTUnwrap(store.choices(for: [.claudeCode]).first { $0.id == "second" })

        store.choose(choice)
        store.chooseAutomaticNewTaskAccount(for: .claudeCode)
        store.setPicksNewTaskAccount(false)
        store.setInAutomaticAssignment(false, for: choice)

        XCTAssertEqual(sent, ["choose second", "automatic \(HarnessKind.claudeCode.rawValue)", "picks false",
                              "assign second false"])
        XCTAssertNil(store.selection[.claudeCode], "the row moves once the host has taken it")
        XCTAssertTrue(store.picksNewTaskAccount)
        XCTAssertTrue(store.isInAutomaticAssignment(choice))
    }

    func testHiddenKeysAreExplainedInTheWordsOfTheOtherComputer() {
        let mac = "Always on in a build that is not team-signed."
        func note(_ values: [String: String], _ isAllowed: Bool?) -> String {
            RemoteHostSettings.keyHidingNote(.init(values: values, credentialHidingAllowedBuild: isAllowed))
        }
        XCTAssertEqual(note([:], false), HostWords.keyHidingFixed)
        XCTAssertEqual(note([YardletSetting.keepWorkingWithLidClosed.id: YardletSetting.off], false), L10n.string(mac))
        XCTAssertEqual(note([YardletSetting.simulator.id: YardletSetting.on], false), L10n.string(mac), "a Mac without a lid")
        XCTAssertEqual(note([:], nil), L10n.string(mac))
        XCTAssertEqual(RemoteHostSettings.keyHidingNote(nil), L10n.string(mac))
    }

    func testTheListOfPagesStandsAboveThePageOnlyWhereItIsNarrow() {
        XCTAssertNil(SettingsPageFrame.listHeight(width: 479, height: 640))
        XCTAssertNil(SettingsPageFrame.listHeight(width: 0, height: 0), "the page has no size yet")
        XCTAssertEqual(SettingsPageFrame.listHeight(width: 367, height: 400), 160)
        XCTAssertEqual(SettingsPageFrame.listHeight(width: 267, height: 250), 120)
        XCTAssertEqual(SettingsPageFrame.listHeight(width: 267, height: 1_000), 240)
        XCTAssertNil(SettingsPageFrame.listHeight(width: 460, height: 640))
        XCTAssertEqual(SettingsPageFrame.listHeight(width: 540, height: 400, listWidth: 320), 160,
                       "a wider list goes above sooner")
        XCTAssertNil(SettingsPageFrame.listHeight(width: 560, height: 400, listWidth: 320))
    }
}
