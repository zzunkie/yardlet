import Foundation
import XCTest
@testable import NativeHarnessClient
import YardletRemote

@MainActor final class AccountListTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    func testTheNewTaskListOffersTheHarnessesDefaultAndSavedAccountsAndSignInWhereNeeded() throws {
        let fixture = try makeFixture()
        let store = fixture.store
        let mode = AccountListMode.newTask(.claudeCode)
        let choices = AccountListProjection.choices(mode, store: store)
        XCTAssertEqual(choices.map(\.connection), [fixture.a, fixture.b, fixture.c, fixture.other, fixture.signedOut],
            "A signed-out default is not offered next to saved accounts; saved accounts keep their order")
        XCTAssertEqual(AccountListProjection.harnesses(mode), [.claudeCode])

        store.selection[.claudeCode] = fixture.b.id
        XCTAssertFalse(store.startsNewTasksAutomatically(for: .claudeCode),
            "Accounts apart from the default login's history are not in automatic assignment by default")
        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": fixture.root.appending(path: "shared").path]
        XCTAssertTrue(store.startsNewTasksAutomatically(for: .claudeCode),
            "Several accounts in automatic assignment: Automatic, and no account is marked")
        XCTAssertFalse(choices.contains { AccountListProjection.isSelected($0, mode: mode, store: store) })
        store.choose(try XCTUnwrap(choices.first { $0.connection == fixture.b }))
        XCTAssertEqual(choices.filter { AccountListProjection.isSelected($0, mode: mode, store: store) }.map(\.connection),
            [fixture.b], "The next task's account is marked")
        let signedOut = try XCTUnwrap(choices.last)
        XCTAssertTrue(AccountListProjection.canChoose(signedOut, mode: mode),
            "A new task may still start on a CLI-owned login the check did not see")
        XCTAssertTrue(AccountListProjection.offersConnect(signedOut, mode: mode))
        XCTAssertFalse(AccountListProjection.offersConnect(choices[0], mode: mode))

        let scope = AccountListProjection.checkScope(mode, choices: choices)
        XCTAssertEqual(scope.defaults, [.claudeCode])
        XCTAssertEqual(scope.saved, [.claudeCode])
        XCTAssertNil(scope.connectionIDs)
        XCTAssertNil(AccountListProjection.emptyText(mode, choices: choices))

        let codex = AccountListProjection.choices(.newTask(.codex), store: store)
        XCTAssertEqual(codex.count, 1)
        XCTAssertNil(codex[0].connection, "The default login is a choice without registering it")
        XCTAssertTrue(AccountListProjection.isSelected(codex[0], mode: .newTask(.codex), store: store))
    }

    func testATasksListOffersOnlyAccountsSharingItsHistoryWithTheMostLimitLeftFirst() throws {
        let fixture = try makeFixture()
        let store = fixture.store
        for mode in [AccountListMode.switchTask(fixture.task), .continueAfterLimit(fixture.task)] {
            let choices = AccountListProjection.choices(mode, store: store)
            XCTAssertEqual(choices.map(\.connection), [fixture.b, fixture.c, fixture.a, fixture.signedOut],
                "\(mode): sorted by the limit left, unchecked last; an account with its own history is not offered")
            XCTAssertTrue(choices.allSatisfy { TaskAccountSwitch.allows($0.connection!, for: fixture.task)
                || $0.connection == fixture.task.connection })
            XCTAssertEqual(choices.filter { AccountListProjection.isSelected($0, mode: mode, store: store) }
                .map(\.connection), [fixture.a], "The task's own account is marked")
            XCTAssertEqual(choices.filter { AccountListProjection.canChoose($0, mode: mode) }.map(\.connection),
                [fixture.b, fixture.c], "Not the task's own account, and not one the last check found signed out")
            XCTAssertTrue(choices.allSatisfy { !AccountListProjection.offersConnect($0, mode: mode) },
                "Moving a task never starts a sign-in")
            let scope = AccountListProjection.checkScope(mode, choices: choices)
            XCTAssertEqual(scope.defaults, [], "A task never moves to the default login")
            XCTAssertEqual(scope.saved, [.claudeCode])
            XCTAssertEqual(scope.connectionIDs, Set([fixture.a, fixture.b, fixture.c, fixture.signedOut].map(\.id)))
            XCTAssertNil(AccountListProjection.emptyText(mode, choices: choices))
            XCTAssertEqual(mode.session, fixture.task)
        }
        XCTAssertEqual(fixture.model.usageLimitAccounts(for: fixture.task), [fixture.b, fixture.c, fixture.signedOut])
        let options = fixture.model.usageLimitAccountOptions(for: fixture.task)
        XCTAssertEqual(options.others, [fixture.b, fixture.c, fixture.signedOut])
        XCTAssertTrue(options.store === store)
        XCTAssertEqual(options.session.id, fixture.task.id)

        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": fixture.root.appending(path: "shared").path]
        store.publishDefaults([signedIn("default@example.test", left: 0.9)])
        for mode in [AccountListMode.switchTask(fixture.task), .continueAfterLimit(fixture.task)] {
            let choices = AccountListProjection.choices(mode, store: store)
            XCTAssertEqual(choices.map(\.id),
                [AccountChoice.nativeID(for: .claudeCode), fixture.b.id, fixture.c.id, fixture.a.id, fixture.signedOut.id])
            let native = try XCTUnwrap(choices.first)
            XCTAssertNil(native.connection)
            XCTAssertEqual(native.switchTarget, TaskAccountSwitch.defaultClaudeCode)
            XCTAssertTrue(AccountListProjection.canChoose(native, mode: mode))
            XCTAssertFalse(AccountListProjection.isSelected(native, mode: mode, store: store))
            let scope = AccountListProjection.checkScope(mode, choices: choices)
            XCTAssertEqual(scope.defaults, [.claudeCode])
            XCTAssertEqual(scope.saved, [.claudeCode])
            XCTAssertEqual(scope.connectionIDs, Set([fixture.a, fixture.b, fixture.c, fixture.signedOut].map(\.id)))
        }
        XCTAssertEqual(fixture.model.usageLimitAccounts(for: fixture.task),
                       [TaskAccountSwitch.defaultClaudeCode, fixture.b, fixture.c, fixture.signedOut])
    }

    func testATaskWithNoOtherAccountSaysSo() throws {
        let fixture = try makeFixture()
        let alone = SessionRecord(harness: .claudeCode, workspaceURL: fixture.root,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Alone", connection: fixture.other)
        let choices = AccountListProjection.choices(.switchTask(alone), store: fixture.store)
        XCTAssertEqual(choices.map(\.connection), [fixture.other])
        XCTAssertEqual(AccountListProjection.emptyText(.switchTask(alone), choices: choices),
            L10n.string("No other account shares this task's conversation history."))
        XCTAssertTrue(fixture.model.usageLimitAccounts(for: alone).isEmpty)
        var native = alone
        native.connection = nil
        let mode = AccountListMode.switchTask(native)
        let current = AccountListProjection.choices(mode, store: fixture.store).filter {
            AccountListProjection.isSelected($0, mode: mode, store: fixture.store)
        }
        XCTAssertEqual(current.map(\.id), [AccountChoice.nativeID(for: .claudeCode)])
        XCTAssertFalse(AccountListProjection.canChoose(try XCTUnwrap(current.first), mode: mode))
    }

    func testSettingsListsEveryFilteredHarnessGroupedByAccountAndSearchable() throws {
        let fixture = try makeFixture()
        let store = fixture.store
        let shared = ProviderConnection(id: "opencode-codex", name: "Laptop", harness: .openCode,
            providerID: "openai-codex", homePath: "/tmp/opencode-shared", credentialSelector: nil)
        try store.save(shared)
        store.publish(signedIn("codex@example.test", harness: .openCode, provider: "openai-codex", left: 0.7),
            for: shared)
        let harnesses: [HarnessKind] = [.codex, .openCode, .claudeCode]
        let all = AccountListProjection.choices(.manage, store: store, manageHarnesses: harnesses)
        let groups = AccountListProjection.groups(all)
        XCTAssertEqual(groups.first?.identity.displayLabel, "codex@example.test")
        XCTAssertEqual(groups.first?.harnesses, [.codex, .openCode],
            "One ChatGPT account through two harnesses is one account with two connections")
        XCTAssertEqual(Set(all.compactMap(\.connection)), Set([shared, fixture.a, fixture.b, fixture.c, fixture.other,
            fixture.signedOut]))

        let found = AccountListProjection.choices(.manage, store: store, manageHarnesses: harnesses, search: "PERSONAL")
        XCTAssertEqual(found.map(\.connection), [fixture.b])
        let none = AccountListProjection.choices(.manage, store: store, manageHarnesses: harnesses, search: "nobody")
        XCTAssertEqual(AccountListProjection.emptyText(.manage, choices: none, search: "nobody"),
            L10n.string("No matching accounts."))
        XCTAssertNil(AccountListProjection.emptyText(.manage, choices: none, search: "nobody", findsAddable: true),
            "An account to add below matches")
        XCTAssertEqual(AccountListProjection.emptyText(.manage, choices: [], search: ""),
            L10n.string("Connect a harness to use an account."))

        store.selection[.claudeCode] = fixture.c.id
        XCTAssertEqual(all.filter { AccountListProjection.isSelected($0, mode: .manage, store: store) }
            .map(\.id), [AccountChoice.nativeID(for: .codex), AccountChoice.nativeID(for: .openCode), fixture.c.id]
            .filter { id in all.contains { $0.id == id } },
            "Each harness marks the account its next task starts on")
        let scope = AccountListProjection.checkScope(.manage, choices: all, manageHarnesses: harnesses)
        XCTAssertEqual(scope.defaults, harnesses)
        XCTAssertEqual(scope.saved, harnesses)

        let codex = store.choice(for: .codex, connection: nil)
        XCTAssertEqual(AccountListProjection.defaultLoginActions(codex, mode: .manage),
                       [.signInWithAnotherAccount, .signOut])
        XCTAssertEqual(AccountListProjection.defaultLoginActions(codex, mode: .newTask(.codex)), [])
        XCTAssertTrue(all.filter { $0.connection != nil }
            .allSatisfy { AccountListProjection.defaultLoginActions($0, mode: .manage).isEmpty })
        XCTAssertEqual(AccountListProjection.defaultLoginActions(store.choice(for: .claudeCode, connection: nil),
            mode: .manage), [], "A signed-out default login offers its sign-in instead")
        store.publishDefaults([
            HarnessAccountSnapshot(id: "antigravity-cli", harness: .antigravityCLI, providerID: nil, state: .signedIn,
                accountLabel: nil, detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: false,
                canLogout: true),
            signedIn("codex@example.test", harness: .openCode, provider: "openai-codex", left: 0.7)
        ])
        let antigravity = store.choice(for: .antigravityCLI, connection: nil)
        XCTAssertTrue(AccountListProjection.accountLine(antigravity).contains(L10n.string("Unknown account")))
        XCTAssertEqual(AccountListProjection.defaultLoginActions(antigravity, mode: .manage),
                       [.signInWithAnotherAccount, .signOut])
        store.publishDefaults([
            HarnessAccountSnapshot(id: "antigravity-cli", harness: .antigravityCLI, providerID: nil, state: .signedIn,
                accountLabel: "owner@example.test", detail: "", credentialOwner: "", checkedAt: Date(), usage: [],
                canLogin: false, canLogout: true)
        ])
        let identifiedAntigravity = store.choice(for: .antigravityCLI, connection: nil)
        XCTAssertEqual(identifiedAntigravity.title, "owner@example.test")
        XCTAssertEqual(AccountListProjection.accountLine(identifiedAntigravity), HarnessKind.antigravityCLI.displayName)
        XCTAssertEqual(AccountListProjection.defaultLoginActions(identifiedAntigravity, mode: .manage),
                       [.signInWithAnotherAccount, .signOut])
        XCTAssertEqual(AccountListProjection.defaultLoginActions(store.choice(for: .openCode, connection: nil),
            mode: .manage), [.signOut])
    }

    func testEveryModeDescribesAnAccountTheSameWay() throws {
        let fixture = try makeFixture()
        let store = fixture.store
        let modes: [AccountListMode] = [.newTask(.claudeCode), .switchTask(fixture.task),
                                        .continueAfterLimit(fixture.task), .manage]
        var lines: Set<String> = []
        var freshness: Set<String> = []
        for mode in modes {
            let choice = try XCTUnwrap(AccountListProjection.choices(mode, store: store,
                manageHarnesses: [.claudeCode]).first { $0.connection == fixture.b })
            XCTAssertEqual(choice.title, "personal@example.test")
            lines.insert(AccountListProjection.accountLine(choice))
            let reading = AccountFreshnessProjection.freshness(of: [choice], status: store.readingStatus(for:),
                isChecking: store.isChecking)
            freshness.insert(AccountFreshnessProjection.text(reading) ?? "")
            XCTAssertEqual(AccountGroupProjection.usageBlocks(for: [choice]).first?.metrics.count, 2)
        }
        XCTAssertEqual(lines, ["Claude Code · Claude Max plan"], "The row's second line is the same in every mode")
        XCTAssertEqual(freshness, [L10n.string("Updated just now")])
    }

    func testAnAccountYardletNamedReadsAsItsAddressAndOrganization() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "account-names-\(UUID().uuidString)")
        roots.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cacheURL = root.appending(path: "account-snapshots.json")
        let store = ProviderConnectionStore(fileURL: root.appending(path: "connections.json"), snapshotCacheURL: cacheURL)
        let harness = HarnessKind.claudeCode
        func save(_ id: String, _ name: String) throws -> ProviderConnection {
            let connection = ProviderConnection(id: id, name: name, harness: harness, providerID: nil,
                homePath: root.appending(path: id).path, credentialSelector: nil)
            try store.save(connection)
            return connection
        }
        let numbered = try save("numbered", "Claude Code account 6")
        let korean = try save("korean", "Claude Code 계정 5")
        let fresh = try save("fresh", harness.displayName)
        let work = try save("work", "Work")
        XCTAssertTrue([numbered, korean, fresh].allSatisfy(\.hasAutomaticName))
        XCTAssertFalse(work.hasAutomaticName)
        XCTAssertFalse(ProviderConnection(id: "x", name: "Claude Code account 6b", harness: harness, providerID: nil,
            homePath: nil, credentialSelector: nil).hasAutomaticName)

        let unread = store.choice(for: harness, connection: numbered)
        XCTAssertEqual(unread.title, harness.displayName)
        XCTAssertEqual(AccountListProjection.accountLine(unread), "Claude Code · " + L10n.format("Folder %@", "numbered"))

        func reading(_ email: String, organization: String?) -> HarnessAccountSnapshot {
            HarnessAccountSnapshot(id: "claude-code", harness: harness, providerID: nil, state: .signedIn,
                accountLabel: email, accountOrganization: organization, accountPlan: "Claude Max plan", detail: "",
                credentialOwner: "", checkedAt: Date(), usage: [], canLogin: false, canLogout: true)
        }
        store.publish(reading("owner@example.test", organization: "owner@example.test's Organization"), for: numbered)
        store.publish(reading("owner@example.test", organization: "Example Team"), for: korean)
        store.publish(reading("owner@example.test", organization: "owner@example.test's Organization"), for: work)
        let personal = store.choice(for: harness, connection: numbered)
        XCTAssertEqual(personal.title, "owner@example.test")
        XCTAssertEqual(personal.fullTitle, "owner@example.test (\(L10n.string("Personal")))")
        XCTAssertEqual(AccountListProjection.accountLine(personal), "Claude Code · Claude Max plan")
        XCTAssertEqual(store.choice(for: harness, connection: korean).fullTitle, "owner@example.test (Example Team)")
        XCTAssertEqual(store.choice(for: harness, connection: work).connectionTitle, "Work", "The person's name stays")
        XCTAssertEqual(store.displayName(of: korean), "owner@example.test (Example Team)")
        XCTAssertEqual(store.displayName(of: numbered), "owner@example.test (\(L10n.string("Personal")))",
            "Its own account's other folder is named by the person")
        store.publish(reading("owner@example.test", organization: "owner@example.test's Organization"), for: fresh)
        XCTAssertEqual(store.displayName(of: numbered), "owner@example.test (\(L10n.string("Personal"))) · Claude Code account 6",
            "Two folders of one account that read the same add their saved name")
        XCTAssertEqual(store.displayName(of: fresh),
            "owner@example.test (\(L10n.string("Personal"))) · " + L10n.format("Folder %@", "fresh"),
            "and their folder when the saved name is only the harness")

        store.publish(HarnessAccountSnapshot(id: "claude-code", harness: harness, providerID: nil, state: .signedOut,
            accountLabel: nil, detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: true,
            canLogout: false), for: numbered)
        XCTAssertEqual(store.choice(for: harness, connection: numbered).title, "owner@example.test")
        XCTAssertEqual(ProviderConnectionStore(fileURL: root.appending(path: "connections.json"), snapshotCacheURL: cacheURL)
            .choice(for: harness, connection: numbered).title, "owner@example.test", "And after the next launch")
        XCTAssertEqual(store.connections(for: harness).first { $0.id == "numbered" }?.name, "Claude Code account 6")
        store.publish(HarnessAccountSnapshot(id: "claude-code", harness: harness, providerID: nil, state: .signedOut,
            accountLabel: nil, detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: true,
            canLogout: false), for: korean)
        XCTAssertEqual(store.choice(for: harness, connection: numbered).fullTitle,
            "owner@example.test (\(L10n.string("Personal")))")
        XCTAssertEqual(store.choice(for: harness, connection: korean).fullTitle, "owner@example.test (Example Team)")
        XCTAssertEqual(store.choice(for: harness, connection: korean).signInEmail, "owner@example.test")

        store.publishDefaults([reading("default@example.test", organization: "Example Team")])
        store.publishDefaults([HarnessAccountSnapshot(id: "claude-code", harness: harness, providerID: nil,
            state: .signedOut, accountLabel: nil, detail: "", credentialOwner: "", checkedAt: Date(), usage: [],
            canLogin: true, canLogout: false)])
        let native = ProviderConnectionStore(fileURL: root.appending(path: "connections.json"), snapshotCacheURL: cacheURL)
            .choice(for: harness, connection: nil)
        XCTAssertEqual(native.fullTitle, "default@example.test (Example Team)")
        XCTAssertEqual(native.signInEmail, "default@example.test")
        XCTAssertEqual(native.status, L10n.string("Not signed in"))

        let found = try save("found", "owner@example.test")
        store.publish(reading("owner@example.test", organization: "Example Team"), for: found)
        XCTAssertTrue(store.displayName(of: found).hasPrefix("owner@example.test (Example Team)"))
        XCTAssertEqual(store.displayName(of: ProviderConnection(id: "gone", name: "Claude Code 계정 3", harness: harness,
            providerID: nil, homePath: nil, credentialSelector: nil)), harness.displayName)

        store.accountsRoot = root.appending(path: "made")
        let made = try (0..<2).map { _ in
            try store.add(name: HarnessKind.codex.displayName, harness: .codex, home: try store.makeAccountHome(for: .codex))
        }
        let folders = made.map { store.choice(for: .codex, connection: $0).folderName }
        XCTAssertEqual(folders.map { $0?.count }, [8, 8])
        XCTAssertNotEqual(folders[0], folders[1])
        XCTAssertEqual(folders[0], made[0].homePath.map { String(URL(filePath: $0).deletingLastPathComponent().lastPathComponent.prefix(8)) })
    }

    func testARemoteMacNamesTheAccountALoginLastSignedInTo() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "remote-names-\(UUID().uuidString)")
        roots.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let host = ProviderConnectionStore(fileURL: root.appending(path: "connections.json"),
                                           snapshotCacheURL: root.appending(path: "account-snapshots.json"))
        let harness = HarnessKind.claudeCode
        func reading(_ state: AccountAuthState, _ email: String? = nil, organization: String? = nil) -> HarnessAccountSnapshot {
            HarnessAccountSnapshot(id: "claude-code", harness: harness, providerID: nil, state: state,
                accountLabel: email, accountOrganization: organization, detail: "", credentialOwner: "",
                checkedAt: Date(), usage: [], canLogin: state != .signedIn, canLogout: state == .signedIn)
        }
        var saved: [ProviderConnection] = []
        for (id, organization, after) in [("out", "Example Team", AccountAuthState.signedOut),
                                          ("gone", "owner@example.test's Organization", .actionRequired),
                                          ("in", "Other Team", .signedIn)] {
            let connection = ProviderConnection(id: id, name: harness.displayName, harness: harness, providerID: nil,
                homePath: root.appending(path: id).path, credentialSelector: nil)
            try host.save(connection)
            host.publish(reading(.signedIn, "owner@example.test", organization: organization), for: connection)
            host.publish(after == .signedIn ? reading(.signedIn, "owner@example.test", organization: organization)
                : reading(after), for: connection)
            saved.append(connection)
        }
        host.publishDefaults([reading(.signedIn, "default@example.test", organization: "Example Team")])
        host.publishDefaults([reading(.signedOut)])

        let sent = AppModelRemoteBridge.allHostAccountChoices(for: harness, in: host)
            .map { AppModelRemoteBridge.remoteHostAccount($0, store: host) }
        XCTAssertNil(sent.first { $0.id == "in" }?.lastAccount, "A login that names its account sends no other")
        let client = ProviderConnectionStore()
        client.applyRemoteAccounts(try JSONDecoder().decode([RemoteAccount].self, from: JSONEncoder().encode(sent)),
                                   picksNewTaskAccount: false)
        let titles = Dictionary(uniqueKeysWithValues: AppModelRemoteBridge.allHostAccountChoices(for: harness, in: client)
            .map { ($0.id, $0.fullTitle) })
        XCTAssertEqual(titles["out"], "owner@example.test (Example Team)")
        XCTAssertEqual(titles["gone"], "owner@example.test (\(L10n.string("Personal")))")
        XCTAssertEqual(titles["in"], "owner@example.test (Other Team)")
        XCTAssertEqual(titles[AccountChoice.nativeID(for: harness)], "default@example.test (Example Team)")
        XCTAssertEqual(MenuBarMenuProjection.accountNames(choices: host.choices(for: [harness], includingMoving: true))["out"],
                       "owner@example.test (Example Team)", "Its earlier requests stay with its account")
    }

    func testSettingsSignsASignedInAccountInAgainAndShowsItWhileItsLoginExpires() throws {
        let fixture = try makeFixture()
        let store = fixture.store
        let b = store.choice(for: .claudeCode, connection: fixture.b)
        XCTAssertTrue(AccountListProjection.offersRenewal(b, mode: .manage))
        XCTAssertFalse(AccountListProjection.offersRenewalOnRow(b, mode: .manage), "In its menu while the login is good")
        XCTAssertFalse(AccountListProjection.offersConnect(b, mode: .manage))
        for mode in [AccountListMode.newTask(.claudeCode), .switchTask(fixture.task)] {
            XCTAssertFalse(AccountListProjection.offersRenewal(b, mode: mode), "Only Settings signs in again")
        }
        XCTAssertFalse(AccountListProjection.offersRenewal(store.choice(for: .claudeCode, connection: fixture.signedOut),
            mode: .manage), "A signed-out account signs in, not again")
        XCTAssertTrue(AccountListProjection.offersRenewal(store.choice(for: .codex, connection: nil), mode: .manage),
            "A default login signs in again as well as with another account")

        store.publish(signedIn("personal@example.test", left: 0.8, expiresAt: Date().addingTimeInterval(3 * 86_400)),
                      for: fixture.b)
        XCTAssertTrue(AccountListProjection.offersRenewalOnRow(store.choice(for: .claudeCode, connection: fixture.b),
            mode: .manage))

        let provider = AccountChoice(harness: .openCode, connection: nil, snapshot: signedIn("x@example.test",
            harness: .openCode, provider: "anthropic", left: 0.5))
        XCTAssertFalse(AccountListProjection.offersRenewal(provider, mode: .manage),
            "A harness that connects providers connects another instead")
    }

    func testSettingsSaysWhenTheSummarizedWindowsReset() {
        let now = Date()
        let soon = now.addingTimeInterval(2 * 3600), later = now.addingTimeInterval(4 * 86_400)
        func metric(_ id: String, _ label: String, _ resetsAt: Date?) -> AccountUsageMetric {
            AccountUsageMetric(id: id, label: label, usedFraction: 0.3, detail: "70% remaining", resetsAt: resetsAt,
                               evidence: .exactQuota)
        }
        let metrics = [metric("session", "5 hour limit", soon), metric("weekly", "7 day limit", later),
                       metric("fable", "Fable · 7 day limit", later)]
        let names = MenuBarMenuProjection.windowSummary(metrics).map { $0.text.components(separatedBy: " ")[0] }
        XCTAssertEqual(MenuBarMenuProjection.windowResetSummary(metrics, now: now), L10n.format("Resets %@",
            "\(names[0]) \(ProviderNoticeText.resetTime(soon, now: now)) · \(names[1]) \(ProviderNoticeText.resetTime(later, now: now))"),
            "In the summary's order and words, a day away with its date")
        XCTAssertEqual(MenuBarMenuProjection.windowResetSummary([metrics[1], metric("session", "5 hour limit",
            now.addingTimeInterval(-60))], now: now), L10n.format("Resets %@", ProviderNoticeText.resetTime(later, now: now)),
            "A window already reset is left out, and a lone one needs no name")
        XCTAssertNil(MenuBarMenuProjection.windowResetSummary([metric("session", "5 hour limit", nil)], now: now))

        func grouped(_ id: String, _ group: String, _ window: String, used: Double) -> AccountUsageMetric {
            AccountUsageMetric(id: id, label: "\(group) · \(window)", usedFraction: used, detail: "", resetsAt: later,
                               evidence: .exactQuota, modelGroup: group)
        }
        let week = L10n.format("%.0f day limit", 7.0), fiveHours = L10n.format("%.0f hour limit", 5.0)
        let antigravity = [grouped("gemini-weekly", "Gemini", week, used: 0.36), grouped("gemini-5h", "Gemini", fiveHours, used: 0.06),
                           grouped("3p-weekly", "Claude and GPT", week, used: 1)]
        let weekly = MenuBarMenuProjection.LimitWindowKind.weekly.title
        XCTAssertEqual(MenuBarMenuProjection.windowSummary(antigravity).map(\.text),
                       ["Gemini \(weekly) " + L10n.format("%.0f%% remaining", 64.0),
                        "Claude and GPT \(weekly) " + L10n.format("%.0f%% remaining", 0.0)])

        func window(_ used: Double, _ minutes: Double) -> JSONValue {
            .object(["usedPercent": .number(used), "windowDurationMins": .number(minutes)])
        }
        func codexUsage(general: Double) -> [AccountUsageMetric] {
            HarnessAccountBroker.codexRateLimitUsage(from: .object(["rateLimitsByLimitId": .object([
                "codex": .object(["limitId": .string("codex"), "limitName": .null,
                                  "primary": window(general, 300), "secondary": window(8, 10_080)]),
                "codex_bengalfox": .object(["limitId": .string("codex_bengalfox"), "limitName": .string("GPT-5.3-Codex-Spark"),
                                            "primary": window(95, 300), "secondary": window(0, 10_080)])
            ])]))
        }
        let codex = codexUsage(general: 36)
        XCTAssertEqual(Set(codex.compactMap(\.modelGroup)), ["codex", "GPT-5.3-Codex-Spark"], "Routing still tells the pools apart")
        XCTAssertEqual(MenuBarMenuProjection.windowSummary(codex).map(\.text),
                       ["\(MenuBarMenuProjection.LimitWindowKind.fiveHour.title) " + L10n.format("%.0f%% remaining", 64.0),
                        "\(weekly) " + L10n.format("%.0f%% remaining", 92.0)])
        func choice(_ harness: HarnessKind, _ usage: [AccountUsageMetric]) -> AccountChoice {
            AccountChoice(harness: harness, connection: nil, snapshot: HarnessAccountSnapshot(id: harness.rawValue,
                harness: harness, providerID: nil, state: .signedIn, accountLabel: "a@example.test", detail: "",
                credentialOwner: "", checkedAt: now, usage: usage, canLogin: false, canLogout: true))
        }
        XCTAssertEqual(MenuBarMenuProjection.nearlySpentWindows(choices: [choice(.antigravityCLI, antigravity)]).map(\.window),
                       ["Claude and GPT \(weekly)"])
        let fiveHour = MenuBarMenuProjection.LimitWindowKind.fiveHour.title
        XCTAssertEqual(MenuBarMenuProjection.nearlySpentWindows(choices: [choice(.codex, codexUsage(general: 95))]).map(\.window),
                       [fiveHour, "GPT-5.3-Codex-Spark \(fiveHour)"])
    }

    func testRemovingAnAccountSaysWhatHappensToItsTasks() throws {
        let fixture = try makeFixture()
        func words(_ kind: AccountRemoval, tasks: Int) -> AccountConfirmation {
            .removal(kind, of: fixture.b, tasks: tasks, store: fixture.store)
        }
        XCTAssertEqual(words(.fromList, tasks: 0).message, L10n.string("The login and its folder stay."))
        XCTAssertTrue(words(.fromList, tasks: 3).message.contains("3"))
        XCTAssertEqual(words(.fromList, tasks: 3).action, L10n.string("Remove from List"))
        XCTAssertEqual(words(.signOutAndDelete, tasks: 0).action, L10n.string("Sign Out and Delete"))
        XCTAssertEqual(words(.signOutAndDelete, tasks: 2).action, L10n.string("Remove from List"),
            "An account whose folder tasks still use only leaves the list")
        XCTAssertEqual(AccountConfirmation.performed(.signOutAndDelete, tasks: 2), .fromList)
        XCTAssertEqual(AccountConfirmation.performed(.signOutAndDelete, tasks: 0), .signOutAndDelete)
        XCTAssertEqual(AccountConfirmation.performed(.fromList, tasks: 0), .fromList)
    }

    func testSigningOutSaysWhetherASignInFollows() {
        let account = AccountConfirmation.signOut(of: .claudeCode, signsInAfter: false)
        XCTAssertEqual(account.title, L10n.string("Sign out?"))
        XCTAssertEqual(AccountConfirmation.signOut(of: .claudeCode, signsInAfter: true).title,
            L10n.string("Sign in with another account?"))
        XCTAssertEqual(AccountConfirmation.signOut(of: .openCode, signsInAfter: false).title,
            L10n.string("Disconnect provider?"))
    }

    func testSortingByTheLimitLeftKeepsTiesAndPutsUncheckedLast() {
        func choice(_ id: String, left: Double?) -> AccountChoice {
            let connection = ProviderConnection(id: id, name: id, harness: .claudeCode, providerID: nil,
                homePath: "/tmp/\(id)", credentialSelector: nil)
            return AccountChoice(harness: .claudeCode, connection: connection,
                snapshot: left.map { signedIn("\(id)@example.test", left: $0) })
        }
        let sorted = AccountListProjection.sortedByRemainingLimit([
            choice("unchecked", left: nil), choice("low", left: 0.1), choice("first-tie", left: 0.5),
            choice("high", left: 0.9), choice("second-tie", left: 0.5)
        ])
        XCTAssertEqual(sorted.map(\.id), ["high", "first-tie", "second-tie", "low", "unchecked"])
    }

    private struct Fixture {
        let root: URL
        let store: ProviderConnectionStore
        let model: AppModel
        let a, b, c, other, signedOut: ProviderConnection
        let task: SessionRecord
    }

    private func makeFixture() throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appending(path: "account-list-\(UUID().uuidString)")
        let projects = root.appending(path: "shared/projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        roots.append(root)
        let store = ProviderConnectionStore()
        func account(_ name: String, sharesHistory: Bool = true) throws -> ProviderConnection {
            let home = root.appending(path: name)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            if sharesHistory {
                try FileManager.default.createSymbolicLink(at: home.appending(path: "projects"),
                    withDestinationURL: projects)
            } else {
                try FileManager.default.createDirectory(at: home.appending(path: "projects"),
                    withIntermediateDirectories: true)
            }
            let connection = ProviderConnection(id: name, name: "\(name)@example.test", harness: .claudeCode,
                providerID: nil, homePath: home.path, credentialSelector: nil)
            try store.save(connection)
            return connection
        }
        let a = try account("developer"), b = try account("personal"), c = try account("jordan")
        let other = try account("elsewhere", sharesHistory: false)
        let signedOut = try account("old")
        store.publish(signedIn("developer@example.test", left: 0.1), for: a)
        store.publish(signedIn("personal@example.test", left: 0.8), for: b)
        store.publish(signedIn("jordan@example.test", left: 0.3), for: c)
        store.publish(signedIn("elsewhere@example.test", left: 0.95), for: other)
        store.publish(HarnessAccountSnapshot(id: "old", harness: .claudeCode, providerID: nil, state: .signedOut,
            accountLabel: nil, detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: true,
            canLogout: false), for: signedOut)
        store.publishDefaults([
            HarnessAccountSnapshot(id: "claude-code", harness: .claudeCode, providerID: nil, state: .signedOut,
                accountLabel: nil, detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: true,
                canLogout: false),
            signedIn("codex@example.test", harness: .codex, provider: "openai-codex", left: 0.7)
        ])
        let task = SessionRecord(harness: .claudeCode, workspaceURL: root,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Limit", connection: a)
        let model = AppModel(store: SessionStore(sessions: [task]),
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false), connections: store,
            restoresIndexOnLaunch: false)
        return Fixture(root: root, store: store, model: model, a: a, b: b, c: c, other: other,
            signedOut: signedOut, task: task)
    }
}

private func signedIn(_ email: String, harness: HarnessKind = .claudeCode, provider: String? = nil,
                      left: Double, expiresAt: Date? = nil) -> HarnessAccountSnapshot {
    HarnessAccountSnapshot(id: harness.rawValue, harness: harness, providerID: provider, state: .signedIn,
        accountLabel: email, accountPlan: harness == .claudeCode ? "Claude Max plan" : "ChatGPT Pro",
        loginExpiresAt: expiresAt, detail: "",
        credentialOwner: harness.displayName, checkedAt: Date(), usage: [
            AccountUsageMetric(id: "session", label: "5 hour limit", usedFraction: 1 - left,
                detail: "\(Int(left * 100))% remaining", resetsAt: nil, evidence: .exactQuota),
            AccountUsageMetric(id: "weekly", label: "7 day limit", usedFraction: max(0, 0.9 - left),
                detail: "\(Int((1 - max(0, 0.9 - left)) * 100))% remaining", resetsAt: nil, evidence: .exactQuota)
        ], canLogin: false, canLogout: true)
}
