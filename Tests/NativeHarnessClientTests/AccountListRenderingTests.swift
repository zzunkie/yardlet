import AppKit
import SwiftUI
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor final class AccountListRenderingTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    func testCodexAccountContinuation() async throws {
        let fixture = try CodexDetachedThreadReadTests.DetachedCodexFixture(in: self)
        _ = try fixture.secondAccount()
        let directory = try WindowlessRender.directory("account-list-qa")
        let size = NSSize(width: 660, height: 320)
        for capture in try WindowlessRender.hostedInBothAppearances("codex-switch", in: directory, size: size, content: { appearance in
            TaskAccountSelectionView(session: fixture.session, store: fixture.model.connections,
                runtimeSelections: fixture.model.runtimeSelections, onSelect: { _ in })
                .frame(width: size.width, height: size.height).background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }
    }

    func testDuplicateSignInInSettings() async throws {
        let store = ProviderConnectionStore()
        let saved = ProviderConnection(id: "duplicate", name: "Work folder", harness: .codex, providerID: nil,
                                       homePath: "/fixture/work", credentialSelector: nil)
        try store.save(saved)
        store.registrationLoader = { _, _, _ in .principal(user: "person", workspace: "work") }
        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        await store.inspectRegistrations(for: .codex, runtimeSelections: runtime)
        store.publishDefaults([HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: "openai-codex",
            state: .signedIn, accountLabel: "person@example.test", accountOrganization: "Work",
            detail: "", credentialOwner: "Codex", checkedAt: Date(), usage: [], canLogin: false, canLogout: true)])
        store.usesFixtureSnapshots = true
        let directory = try WindowlessRender.directory("account-list-qa")
        let size = NSSize(width: 520, height: 430)
        for capture in try WindowlessRender.hostedInBothAppearances("duplicate", in: directory, size: size, content: { appearance in
            AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in },
                        onRemove: { _, _ in }, harnessFilter: .constant(.codex)).frame(width: size.width, height: size.height)
                .background(ParityTheme.canvas).environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }
    }

    func testAccountGroupsNameTheirHarnessSlotsAndAddress() async throws {
        let store = ProviderConnectionStore()
        let now = Date()
        let plan = L10n.format("Claude %@ plan", "Max")
        let reading = try claude("owner@example.test", short: 28, weekly: 55, at: now)
        func signedIn(_ id: String, _ harness: HarnessKind, _ email: String) -> HarnessAccountSnapshot {
            HarnessAccountSnapshot(id: id, harness: harness, providerID: "anthropic", state: .signedIn,
                accountLabel: email, accountOrganization: "\(email)'s Organization", accountPlan: plan, detail: "",
                credentialOwner: "", checkedAt: now, usage: harness == .claudeCode ? reading.usage : [],
                canLogin: false, canLogout: true)
        }
        let slots = [(4, "owner@example.test"), (6, "owner@example.test"), (7, "shared@example.test")].map { number, email in
            (ProviderConnection(id: "e9aa5f60-0000-4000-8000-00000000000\(number)",
                name: L10n.format("%@ account %lld", HarnessKind.claudeCode.displayName, Int64(number)),
                harness: .claudeCode, providerID: nil,
                homePath: "/fixture/accounts/e9aa5f60-0000-4000-8000-00000000000\(number)/claude-code",
                credentialSelector: nil), email)
        }
        for (slot, email) in slots {
            try store.save(slot)
            store.publish(signedIn(slot.id, .claudeCode, email), for: slot)
        }
        store.registrationLoader = { _, account, _ in
            account?.id == slots[2].0.id ? .principal(user: "shared", workspace: "personal") : .principal(user: "owner", workspace: "personal")
        }
        store.publishDefaults([signedIn("claude-code", .claudeCode, "owner@example.test"),
                               signedIn("opencode", .openCode, "shared@example.test")])
        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        await store.inspectRegistrations(for: .claudeCode, runtimeSelections: runtime)
        store.usesFixtureSnapshots = true

        let groups = AccountGroupProjection.groups(from: store.choices(for: [.claudeCode, .openCode], includingMoving: true))
        XCTAssertEqual(groups.map(AccountListProjection.groupLine), [
            HarnessKind.claudeCode.displayName + " · " + plan, "Anthropic · " + plan
        ])
        XCTAssertEqual(groups[0].choices.map(groups[0].memberTitle),
            [HarnessKind.claudeCode.displayName + " · " + L10n.string("Default login"), slots[0].0.name, slots[1].0.name])
        XCTAssertEqual(groups[1].choices.map(groups[1].memberTitle),
            [HarnessKind.claudeCode.displayName, HarnessKind.openCode.displayName])

        let directory = try WindowlessRender.directory("account-list-qa")
        let language = L10n.string("All") == "전체" ? "ko" : "en"
        let size = NSSize(width: 629, height: 860)
        for capture in try WindowlessRender.hostedInBothAppearances("\(language)-account-groups", in: directory, size: size,
                                                                    content: { appearance in
            AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in },
                        onRemove: { _, _ in }, harnessFilter: .constant(nil),
                        harnessUsage: AccountHarnessScope.Usage(withTasks: [.claudeCode, .openCode]))
                .padding(.horizontal, 16).padding(.top, 16)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.canvas).environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }
    }

    func testEachModeDrawsTheSameRows() throws {
        let directory = try WindowlessRender.directory("account-list-qa")
        let (store, task) = try fixture()
        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        let modes: [(String, AccountListMode, NSSize)] = [
            ("new-task", .newTask(.claudeCode), NSSize(width: 642, height: 520)),
            ("switch-task", .switchTask(task), NSSize(width: 700, height: 470)),
            ("continue-after-limit", .continueAfterLimit(task), NSSize(width: 642, height: 430)),
            ("manage", .manage, NSSize(width: 629, height: 760))
        ]
        for (name, mode, size) in modes {
            let captures = try WindowlessRender.hostedInBothAppearances(name, in: directory, size: size) { appearance in
                list(mode, store: store, runtime: runtime)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)
            }
            for capture in captures {
                XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)), name)
            }
        }
        XCTAssertTrue(store.checkingKeys.isEmpty, "Drawing the lists checked nothing")
    }

    func testHarnessChoicesRenderAtSettingsWidths() throws {
        let directory = try WindowlessRender.directory("account-harness-qa")
        let (store, _) = try fixture()
        let runtime = installedRuntimes(HarnessCatalog.builtIns.map(\.id))
        let usage = AccountHarnessScope.Usage(withTasks: [.codex, .claudeCode], chosenForNewTask: .codex)
        let language = L10n.string("All") == "전체" ? "ko" : "en"
        for width in [520, 629, 720] {
            let size = NSSize(width: width, height: 720)
            for capture in try WindowlessRender.hostedInBothAppearances("\(language)-filter-\(width)",
                in: directory, size: size, content: { appearance in
                    AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in },
                                onAdd: { _ in }, harnessUsage: usage)
                        .padding(.horizontal, ParitySpace.s16).padding(.top, ParitySpace.s16)
                        .frame(width: size.width, height: size.height)
                        .background(ParityTheme.canvas)
                        .environment(\.colorScheme, appearance.colorScheme)
                }) {
                XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
            }
            let sheetSize = NSSize(width: width, height: 380)
            for capture in try WindowlessRender.hostedInBothAppearances("\(language)-add-\(width)",
                in: directory, size: sheetSize, content: { appearance in
                    AddProviderConnectionView(store: store, runtimeSelections: runtime, initialHarness: nil,
                        showsAdvanced: .constant(false), closesOnCancel: false, onCancel: {}, onLogin: { _, _ in })
                        .frame(width: sheetSize.width, height: sheetSize.height)
                        .background(ParityTheme.canvas)
                        .environment(\.colorScheme, appearance.colorScheme)
                }) {
                XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
            }
        }
    }

    func testSettingsNamesOrganizationsAndOffersFoldersFound() async throws {
        let directory = try WindowlessRender.directory("account-list-qa")
        let root = FileManager.default.temporaryDirectory.appending(path: "account-found-render-\(UUID().uuidString)")
        roots.append(root)
        let home = root.appending(path: "home")
        let primary = home.appending(path: ".claude")
        for folder in [".claude/projects/-work", ".claude/skills", ".claude/plugins", ".claude-work/projects/-old",
                       "\(AccountHomeDiscovery.sessionSwitchAccounts)/a1b2c3d4-0000-4000-8000-000000000001/plugins/synced",
                       "codex-alt/sessions"] {
            try FileManager.default.createDirectory(at: home.appending(path: folder), withIntermediateDirectories: true)
        }
        for file in [".claude/settings.json", ".claude/history.jsonl", ".claude-work/projects/-old/one.jsonl"] {
            try Data("{}".utf8).write(to: home.appending(path: file))
        }
        let team = home.appending(path: "\(AccountHomeDiscovery.sessionSwitchAccounts)/a1b2c3d4-0000-4000-8000-000000000001")
        try FileManager.default.createSymbolicLink(at: team.appending(path: "projects"),
            withDestinationURL: primary.appending(path: "projects"))
        try Data(#"{"oauthAccount":{"emailAddress":"owner@example.test","organizationName":"Example Team"}}"#.utf8)
            .write(to: team.appending(path: ".claude.json"))
        try Data(#"{"oauthAccount":{"emailAddress":"work@example.test","organizationName":"work@example.test's Organization"}}"#.utf8)
            .write(to: home.appending(path: ".claude-work/.claude.json"))
        try "alias cw='CLAUDE_CONFIG_DIR=~/.claude-work claude'\nexport CODEX_HOME=$HOME/codex-alt\n"
            .write(to: home.appending(path: ".zshrc"), atomically: true, encoding: .utf8)

        let store = ProviderConnectionStore()
        store.homeURL = home
        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": primary.path]
        let now = Date()
        for (id, organization, short) in [("personal", "owner@example.test's Organization", 22.0), ("team", "Example Team", 61)] {
            let folder = root.appending(path: id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: folder.appending(path: "projects"),
                withDestinationURL: primary.appending(path: "projects"))
            let connection = ProviderConnection(id: id, name: "owner@example.test", harness: .claudeCode,
                providerID: nil, homePath: folder.path, credentialSelector: nil)
            try store.save(connection)
            let reading = try claude("owner@example.test", short: short, weekly: 40, at: now)
            store.publish(HarnessAccountSnapshot(id: id, harness: .claudeCode, providerID: nil, state: .signedIn,
                accountLabel: "owner@example.test", accountOrganization: organization,
                accountPlan: L10n.format("Claude %@ plan", id == "team" ? "Team" : "Max"),
                loginExpiresAt: id == "team" ? now.addingTimeInterval(2 * 86_400) : nil, detail: "", credentialOwner: "",
                checkedAt: now, usage: reading.usage, canLogin: false, canLogout: true), for: connection)
        }
        await store.findUnsavedAccountHomes()
        store.usesFixtureSnapshots = true
        store.publishDefaults([HarnessAccountSnapshot(id: "claude-code", harness: .claudeCode, providerID: nil,
            state: .signedOut, accountLabel: nil, detail: "", credentialOwner: "", checkedAt: now, usage: [],
            canLogin: true, canLogout: false),
            HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: "openai-codex", state: .signedIn,
            accountLabel: "codex@example.test", accountPlan: "ChatGPT Pro", detail: "", credentialOwner: "",
            checkedAt: now, usage: [], canLogin: false, canLogout: true)])
        XCTAssertEqual(store.discoveredHomes.map(\.title), ["work@example.test (" + L10n.string("Personal") + ")",
            ProjectSidebarPresentation.abbreviatedPath(for: home.appending(path: "codex-alt")),
            "owner@example.test (Example Team)"])
        XCTAssertEqual(store.choices(for: [.claudeCode]).compactMap(\.organizationTitle),
                       [L10n.string("Personal"), "Example Team"])

        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        let size = NSSize(width: 629, height: 640)
        for capture in try WindowlessRender.hostedInBothAppearances("manage-found", in: directory, size: size, content: { appearance in
            AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in },
                onConnect: { _ in }, onAdd: { _ in }, onShare: { _ in }, onRemove: { _, _ in }, onAddFound: { _ in },
                harnessUsage: AccountHarnessScope.Usage(withTasks: [.codex, .claudeCode], chosenForNewTask: .claudeCode))
                .padding(.horizontal, 16).padding(.top, 16)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }

        let work = try XCTUnwrap(store.discoveredHomes.first)
        let plan = try XCTUnwrap(store.sharingPlan(for: work.connection))
        XCTAssertTrue(plan.keepsOwnConversations)
        let sheetSize = NSSize(width: 520, height: 470)
        for capture in try WindowlessRender.hostedInBothAppearances("share-sheet", in: directory, size: sheetSize, content: { appearance in
            AccountHomeShareSheet(request: .init(connection: work.connection, found: work, plan: plan),
                defaultFolder: primary, onShare: {}, onKeep: {}, onCancel: {})
                .frame(width: sheetSize.width, height: sheetSize.height, alignment: .top)
                .background(ParityTheme.elevated)
                .environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }
    }

    func testRemovingAnAccountOffersToMoveItsTasks() throws {
        let directory = try WindowlessRender.directory("account-list-qa")
        let root = FileManager.default.temporaryDirectory.appending(path: "account-move-render-\(UUID().uuidString)")
        roots.append(root)
        let projects = root.appending(path: "shared/projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let store = ProviderConnectionStore()
        store.usesFixtureSnapshots = true
        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": root.appending(path: "shared").path]
        let now = Date()
        let personal = "owner@example.test's Organization"
        func account(_ folder: String, name: String, organization: String, short: Double) throws -> ProviderConnection {
            let home = root.appending(path: folder)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(at: home.appending(path: "projects"), withDestinationURL: projects)
            let connection = ProviderConnection(id: folder, name: name, harness: .claudeCode, providerID: nil,
                homePath: home.path, credentialSelector: nil)
            try store.save(connection)
            let reading = try claude("owner@example.test", short: short, weekly: 40, at: now)
            store.publish(HarnessAccountSnapshot(id: folder, harness: .claudeCode, providerID: nil, state: .signedIn,
                accountLabel: "owner@example.test", accountOrganization: organization, accountPlan: reading.accountPlan,
                detail: "", credentialOwner: "", checkedAt: now, usage: reading.usage, canLogin: false, canLogout: true),
                for: connection)
            return connection
        }
        let old = try account("a1b2c3d4-0000-4000-8000-000000000002", name: "owner@example.test",
                              organization: personal, short: 22)
        let new = try account("new", name: "Claude Code account 6", organization: personal, short: 22)
        let team = try account("team", name: "owner@example.test", organization: "Example Team", short: 61)
        store.recordSubscriptionPayment(required: true, for: old)
        XCTAssertEqual(store.taskMoveTargets(for: old), [new, team])

        let targets = store.taskMoveTargets(for: old)
        let request = AccountRemovalSheet.Request(connection: old,
            targets: targets.map { .init(connection: $0, title: store.displayName(of: $0)) },
            tasks: AccountTaskCount(listed: 10, archived: 122, working: 2))
        let sheetSize = NSSize(width: 520, height: 400)
        for capture in try WindowlessRender.hostedInBothAppearances("move-sheet", in: directory, size: sheetSize, content: { appearance in
            AccountRemovalSheet(request: request, onMove: { _ in }, onRemove: {}, onCancel: {})
                .frame(width: sheetSize.width, height: sheetSize.height, alignment: .top)
                .background(ParityTheme.elevated)
                .environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }

        let session = SessionRecord(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: root.appending(path: "claude"),
            title: "Task", connection: old)
        let options = UsageLimitAccounts(session: session, store: store,
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false), others: targets)
        let notices = TaskProviderNotices(canContinue: true, accounts: { options }, continueAfterPaymentRefusal: { _ in })
        let message = "Claude Code can't use your Claude subscription · Pay or renew at https://claude.ai/settings/billing"
        let cardSize = NSSize(width: 485, height: 225)
        for capture in try WindowlessRender.hostedInBothAppearances("payment-error", in: directory, size: cardSize, content: { appearance in
            TranscriptErrorCard(harness: .claudeCode, message: message, recoverable: true,
                onRetry: {}, onShowHarnessSettings: {}, providerNotices: notices)
                .padding(12).frame(width: cardSize.width, height: cardSize.height, alignment: .top)
                .background(ParityTheme.canvas).environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }

        store.noteTaskMove(AccountTaskMove(target: new, waiting: 2, isConfirmed: true), for: old.id)
        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        let size = NSSize(width: 629, height: 740)
        for capture in try WindowlessRender.hostedInBothAppearances("move-waiting", in: directory, size: size, content: { appearance in
            AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in },
                onConnect: { _ in }, onAdd: { _ in }, onShare: { _ in }, onRemove: { _, _ in },
                harnessUsage: AccountHarnessScope.Usage(withTasks: [.claudeCode], chosenForNewTask: .claudeCode))
                .padding(.horizontal, 16).padding(.top, 16)
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
        }) {
            XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)))
        }
    }

    func testDefaultClaudeSignInRechecksBillingOnExitOrAfterAConsoleProbe() async throws {
        let reading = try claude("billing@example.test", short: 0, weekly: 0, at: Date())
        for verifiedByProbe in [false, true] {
            let store = ProviderConnectionStore(defaultLoader: { _, _ in reading })
            store.publishDefaults([reading])
            store.recordSubscriptionPayment(required: true, for: nil)
            let model = AccountCenterModel(connections: store)
            let runtime = RuntimeSelectionStore(defaults: SuggestionVolatileDefaults(), discoversRuntimes: false,
                                                loadsPersistedSelections: false)
            model.seedConnectionFlow(harness: .claudeCode, command: AccountInteractiveCommand(
                executableURL: URL(filePath: "/bin/sh"), arguments: ["-c", "read -r reply"], initialInput: nil))
            let page = ConnectionCenterContent(tab: .accounts, model: model, runtimeSelections: runtime,
                connections: store, initialHarness: nil, addingAccount: .constant(false),
                setupExpanded: .constant(false), onFinish: {})
            let host = WindowlessRender.Host(page, size: NSSize(width: 629, height: 400), appearance: .light)
            defer { model.closeConsole(); host.close() }
            await host.settle(until: { model.loginController.processIdentifier != nil })
            if verifiedByProbe {
                let token = store.beginRead(ofDefault: .claudeCode)
                XCTAssertTrue(store.finishRead(token, with: reading))
                XCTAssertFalse(store.choice(for: .claudeCode, connection: nil).canSelect)
                model.loginController.completeVerifiedConnection()
            } else {
                model.loginController.pressEnter()
            }
            await host.settle(until: { store.defaultSnapshots[.claudeCode]?.state == .signedIn })
            XCTAssertTrue(store.choice(for: .claudeCode, connection: nil).canSelect)
        }
    }

    func testAntigravityBrowserSignInReturnsBeforeQuota() async throws {
        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .antigravityCLI))
        for fromHome in [true, false] {
            let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            roots.append(root)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let cli = root.appending(path: "custom-agy")
            try Data("""
            #!/bin/sh
            cd "$(dirname "$0")" || exit 1
            [ "$AGY_CLI_DISABLE_AUTO_UPDATE" = true ] || exit 2
            if [ "$*" = "help acp" ]; then
                \(fromHome ? "echo '  --login   Sign in'" : "exit 1")
            elif [ "$AGY_CLI_CDE_AUTH_ACTION" = check ]; then
                echo check >> reads
                while [ ! -f confirm ]; do sleep 0.05; done
                echo 'Already authenticated.'
            elif [ "$*" = "--print /usage --output-format json" ]; then
                echo usage >> reads
                while [ ! -f release ]; do sleep 0.05; done
            elif [ "$*" = "acp --login" ]; then
                echo 'https://antigravity.google/terms'
                while [ ! -f authorized ]; do sleep 0.05; done
            else
                echo 'Select login method:'
                read -r choice
                sleep 120
            fi
            """.utf8).write(to: cli)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
            let runtime = RuntimeSelectionStore(defaults: SuggestionVolatileDefaults(), discoversRuntimes: false,
                                               loadsPersistedSelections: false)
            runtime.select(cli, for: .antigravityCLI)
            let store = ProviderConnectionStore()
            let model = AccountCenterModel(connections: store)
            let signedOut = HarnessAccountBroker.antigravityAuthSnapshot(descriptor: descriptor, state: .signedOut,
                                                                         accountLabel: nil)
            store.publishDefaults([signedOut])
            var finishes = 0
            let choice = store.choice(for: .antigravityCLI, connection: nil)
            let page = ConnectionCenterContent(tab: .accounts, model: model, runtimeSelections: runtime,
                connections: store, initialHarness: nil, initialChoice: fromHome ? choice : nil,
                returnsSetupToTask: fromHome, addingAccount: .constant(false), setupExpanded: .constant(false),
                onFinish: {
                    XCTAssertEqual(store.defaultSnapshots[.antigravityCLI]?.state, .signedIn)
                    finishes += 1
                })
            let host = WindowlessRender.Host(page, size: NSSize(width: 629, height: 400), appearance: .light)
            defer { model.closeConsole(); host.close() }
            if !fromHome { await model.login(descriptor: descriptor, runtimeSelections: runtime) }
            await host.settle(until: { model.loginController.phase == .browserHandoff })
            XCTAssertNil(model.loginController.detectedURL)
            try Data().write(to: root.appending(path: "authorized"))
            let reads = root.appending(path: "reads")
            await host.settle(until: { FileManager.default.fileExists(atPath: reads.path) })
            XCTAssertEqual(finishes, 0)
            XCTAssertEqual(model.activeHarness, .antigravityCLI)
            XCTAssertTrue(model.loginController.isRunning)
            XCTAssertNotEqual(model.loginController.phase, .completed)
            try Data().write(to: root.appending(path: "confirm"))
            await host.settle(until: { model.activeHarness == nil })
            XCTAssertEqual(finishes, fromHome ? 1 : 0)
            try await waitUntil { (try? String(contentsOf: reads, encoding: .utf8))?.contains("usage") == true }
            XCTAssertNil(model.activeHarness)
            XCTAssertEqual(store.defaultSnapshots[.antigravityCLI]?.state, .signedIn)
            try Data().write(to: root.appending(path: "release"))
            try await waitUntil { store.checkingKeys.isEmpty }
            XCTAssertEqual(try String(contentsOf: reads, encoding: .utf8), "check\nusage\n")
        }
    }

    func testSuccessfulAntigravityExitWithoutALoginKeepsTheConsoleOpen() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        roots.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let cli = root.appending(path: "agy")
        try Data("""
        #!/bin/sh
        case "$*" in
          "help acp") echo '  --login   Sign in' ;;
          "acp --login") echo 'Browser flow ended.' ;;
          *) exit 2 ;;
        esac
        """.utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
        let store = ProviderConnectionStore(defaultLoader: { descriptor, _ in
            HarnessAccountBroker.antigravityAuthSnapshot(descriptor: descriptor, state: .signedOut, accountLabel: nil)
        })
        let runtime = RuntimeSelectionStore(defaults: SuggestionVolatileDefaults(), discoversRuntimes: false,
                                           loadsPersistedSelections: false)
        runtime.select(cli, for: .antigravityCLI)
        let model = AccountCenterModel(connections: store)
        let page = ConnectionCenterContent(tab: .accounts, model: model, runtimeSelections: runtime,
            connections: store, initialHarness: nil, initialChoice: store.choice(for: .antigravityCLI, connection: nil),
            returnsSetupToTask: true, addingAccount: .constant(false), setupExpanded: .constant(false),
            onFinish: { XCTFail("A signed-out account cannot finish setup") })
            .frame(width: 629, height: 400)
            .background(ParityTheme.canvas)
            .environment(\.colorScheme, .light)
        let host = WindowlessRender.Host(page, size: NSSize(width: 629, height: 400), appearance: .light)
        defer { model.closeConsole(); host.close() }
        await host.settle(until: { model.loginController.phase == .failed })
        XCTAssertEqual(model.loginController.exitCode, 0)
        XCTAssertEqual(store.defaultSnapshots[.antigravityCLI]?.state, .signedOut)
        XCTAssertEqual(model.activeHarness, .antigravityCLI)
        let failure = L10n.string("Connection could not be completed")
        await host.settle(until: {
            host.accessibilityElements().contains { $0.value.contains(failure) || $0.label.contains(failure) }
        })
        XCTAssertTrue(host.accessibilityElements().contains { $0.label == L10n.string("Show CLI details") })
        let directory = try WindowlessRender.directory("account-list-qa")
        try WindowlessRender.writePNG(host.capture().bitmap, to: directory.appending(path: "login-verification-failed.png"))
    }

    func testTheDefaultLoginSignsOutOrInWithAnotherAccountFromItsRow() async throws {
        let directory = try WindowlessRender.directory("account-list-qa")
        let root = FileManager.default.temporaryDirectory.appending(path: "account-sign-out-\(UUID().uuidString)")
        roots.append(root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let agy = root.appending(path: "agy")
        let signedOut = root.appending(path: "signed-out"), signInStarted = root.appending(path: "sign-in-started")
        try Data("""
        #!/bin/sh
        root=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
        [ "$*" = "help acp" ] && exit 2
        if [ -f "$root/signed-out" ]; then
            printf 'Select login method:\\n'
            IFS= read -r input
            touch "$root/sign-in-started"
        else
            printf '? for shortcuts\\n'
            IFS= read -r input
            [ "$input" = '/logout' ] || exit 3
            touch "$root/signed-out"
        fi
        /bin/sleep 120 & wait
        """.utf8).write(to: agy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
        let store = ProviderConnectionStore(defaultLoader: { descriptor, _ in
            let out = FileManager.default.fileExists(atPath: signedOut.path)
            return HarnessAccountSnapshot(id: descriptor.id.rawValue, harness: descriptor.id, providerID: nil,
                state: out ? .signedOut : .signedIn, accountLabel: nil, detail: "", credentialOwner: "",
                checkedAt: Date(), usage: [], canLogin: out, canLogout: !out)
        })
        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .antigravityCLI))
        store.publishDefaults([await store.readDefault(descriptor, executableURL: agy)])
        let runtime = RuntimeSelectionStore(
            defaults: try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("AccountListRenderingTests"))),
            discoversRuntimes: false, loadsPersistedSelections: false)
        runtime.select(agy, for: .antigravityCLI)
        let model = AccountCenterModel(connections: store)
        defer { model.closeConsole() }
        let size = NSSize(width: 629, height: 400)
        func page(_ appearance: WindowlessRender.Appearance) -> some View {
            ConnectionCenterContent(tab: .accounts, model: model, runtimeSelections: runtime, connections: store,
                harnessUsage: AccountHarnessScope.Usage(withTasks: [.antigravityCLI], chosenForNewTask: nil),
                initialHarness: nil, addingAccount: .constant(false), setupExpanded: .constant(false), onFinish: {})
                .frame(width: size.width, height: size.height, alignment: .top)
                .background(ParityTheme.canvas)
                .environment(\.colorScheme, appearance.colorScheme)
        }
        let host = WindowlessRender.Host(page(.light), size: size, appearance: .light)
        defer { host.close() }
        host.settle()

        let title = store.choice(for: .antigravityCLI, connection: nil).title
        let row = try rowFrame(title, in: host)
        let more = try rowFrame(L10n.format("More for %@", title), in: host)
        XCTAssertGreaterThan(more.minX, row.midX)
        let click = try XCTUnwrap(NSEvent.mouseEvent(
            with: .rightMouseDown, location: NSPoint(x: row.midX, y: size.height - row.midY),
            modifierFlags: [], timestamp: 0, windowNumber: host.window.windowNumber, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1))
        var target = host.hosting.hitTest(click.locationInWindow)
        var menu: NSMenu?
        while let view = target, menu == nil { menu = view.menu(for: click); target = view.superview }
        let items = try XCTUnwrap(menu).items
        let titles = items.map { $0.isSeparatorItem ? "-" : $0.title }
        XCTAssertEqual(Array(titles.suffix(3)), [L10n.string("Sign In With Another Account…"), "-",
                                                 L10n.string("Sign Out…")])
        let lines = MenuLine.lines(items)
        try WindowlessRender.hostedInBothAppearances("default-login-menu", in: directory,
                                                     size: NSSize(width: size.width, height: 300)) { appearance in
            ZStack(alignment: .topLeading) {
                page(appearance)
                MenuPanel(lines: lines, width: 250,
                          highlighted: lines.firstIndex { $0.title == L10n.string("Sign In With Another Account…") })
                    .padding(.leading, more.maxX - 250).padding(.top, more.maxY + 4)
            }
            .frame(width: size.width, height: 300, alignment: .topLeading)
            .clipped()
            .environment(\.colorScheme, appearance.colorScheme)
        }

        await model.logout(descriptor: descriptor, runtimeSelections: runtime)
        XCTAssertTrue(model.showsLoginDetails)
        await host.settle(until: { model.loginController.phase == .completed })
        await host.settle(until: {
            host.accessibilityElements().contains { $0.label == L10n.string("Signed out") || $0.value == L10n.string("Signed out") }
        })
        XCTAssertEqual(model.loginController.operation, .disconnect)
        XCTAssertFalse(model.loginController.isRunning)
        XCTAssertEqual(store.defaultSnapshots[.antigravityCLI]?.state, .signedOut)
        let labels = host.accessibilityElements().map(\.label)
        XCTAssertTrue(labels.contains(L10n.string("Back")))
        XCTAssertFalse(labels.contains(L10n.string("Use this account")))
        try WindowlessRender.hostedInBothAppearances("default-login-signed-out", in: directory, size: size, content: page)
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertFalse(FileManager.default.fileExists(atPath: signInStarted.path), "Signing out alone signs nothing in")

        model.closeConsole()
        try FileManager.default.removeItem(at: signedOut)
        store.publishDefaults([await store.readDefault(descriptor, executableURL: agy)])
        await model.logout(descriptor: descriptor, signsInAfter: true, runtimeSelections: runtime)
        await host.settle(until: { FileManager.default.fileExists(atPath: signInStarted.path) })
        XCTAssertEqual(model.activeHarness, .antigravityCLI)
        XCTAssertEqual(model.loginController.operation, .connect)
        XCTAssertTrue(model.loginController.isRunning)
        XCTAssertEqual(model.loginController.phase, .browserHandoff)
        try WindowlessRender.hostedInBothAppearances("default-login-sign-in", in: directory, size: size, content: page)

        model.closeConsole()
        let claude = root.appending(path: "claude-cli/claude")
        try FileManager.default.createDirectory(at: claude.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
        #!/bin/sh
        [ "$*" = 'auth logout' ] && exit 0
        [ "$*" = 'auth login' ] || exit 3
        touch "$(dirname -- "$0")/sign-in-started"
        /bin/sleep 120 & wait
        """.utf8).write(to: claude)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: claude.path)
        runtime.select(claude, for: .claudeCode)
        await model.logout(descriptor: try XCTUnwrap(HarnessCatalog.descriptor(for: .claudeCode)), signsInAfter: true,
                           runtimeSelections: runtime)
        await host.settle(until: {
            FileManager.default.fileExists(atPath: claude.deletingLastPathComponent().appending(path: "sign-in-started").path)
        })
        XCTAssertEqual(model.loginController.operation, .connect)
    }

    private func rowFrame(_ title: String, in host: WindowlessRender.Host<some View>) throws -> CGRect {
        host.hosting.layoutSubtreeIfNeeded()
        let window = host.window, height = host.hosting.bounds.height
        return try WindowlessRender.withAccessibilityTree {
            func find(_ node: AnyObject) -> CGRect? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    let name = (child.accessibilityRole?() ?? nil) == .menuButton
                        ? child.accessibilityTitle?() ?? nil : child.accessibilityLabel?() ?? nil
                    if (name ?? "").hasPrefix(title),
                       let screen = child.accessibilityFrame?(), screen.height > 0 {
                        let frame = window.convertFromScreen(screen)
                        return CGRect(x: frame.minX, y: height - frame.maxY, width: frame.width, height: frame.height)
                    }
                    if let frame = find(child) { return frame }
                }
                return nil
            }
            return try XCTUnwrap(find(host.hosting), "No row \(title)")
        }
    }

    private func list(_ mode: AccountListMode, store: ProviderConnectionStore, runtime: RuntimeSelectionStore)
        -> some View {
        let isSheet: Bool = if case .switchTask = mode { true } else { false }
        let list = AccountList(mode: mode, store: store, runtimeSelections: runtime, onChoose: { _ in },
            onConnect: mode.session == nil ? { _ in } : nil,
            onAdd: mode.session == nil ? { _ in } : nil,
            onManage: mode == .newTask(.claudeCode) ? {} : nil,
            onDone: isSheet ? {} : nil,
            harnessUsage: AccountHarnessScope.Usage(withTasks: [.codex, .claudeCode], chosenForNewTask: .claudeCode),
            maxListHeight: mode == .manage ? nil : 360)
        return Group {
            switch mode {
            case .switchTask: list.padding(20)
            case .manage: list.padding(.horizontal, 16).padding(.top, 16)
            default: list.padding(16)
            }
        }
    }

    private func fixture() throws -> (ProviderConnectionStore, SessionRecord) {
        let root = FileManager.default.temporaryDirectory.appending(path: "account-list-render-\(UUID().uuidString)")
        let projects = root.appending(path: "shared/projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        roots.append(root)
        let store = ProviderConnectionStore()
        store.usesFixtureSnapshots = true
        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": root.appending(path: "shared").path]
        let now = Date()
        func account(_ name: String, sharesHistory: Bool = true) throws -> ProviderConnection {
            let home = root.appending(path: name)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            if sharesHistory {
                try FileManager.default.createSymbolicLink(at: home.appending(path: "projects"),
                    withDestinationURL: projects)
            }
            let connection = ProviderConnection(id: name, name: "\(name)@example.test", harness: .claudeCode,
                providerID: nil, homePath: home.path, credentialSelector: nil)
            try store.save(connection)
            return connection
        }
        let developer = try account("developer")
        let personal = try account("personal")
        let jordan = try account("jordan")
        let elsewhere = try account("elsewhere", sharesHistory: false)
        let old = try account("old")
        store.publish(try claude("developer@example.test", short: 84, weekly: 94, at: now.addingTimeInterval(-720)),
            for: developer)
        store.publish(try claude("personal@example.test", short: 4, weekly: 35, at: now), for: personal)
        store.publish(try claude("jordan@example.test", short: 40, weekly: 100, at: now.addingTimeInterval(-1_800)),
            for: jordan)
        store.publish(HarnessAccountSnapshot(id: "jordan", harness: .claudeCode, providerID: nil, state: .unknown,
            accountLabel: nil, detail: "timed out", credentialOwner: "", checkedAt: now, usage: [], canLogin: true,
            canLogout: false), for: jordan)
        store.publish(try claude("elsewhere@example.test", short: 10, weekly: 20, at: now), for: elsewhere)
        store.publish(HarnessAccountSnapshot(id: "old", harness: .claudeCode, providerID: nil, state: .signedOut,
            accountLabel: nil, detail: "", credentialOwner: "", checkedAt: now, usage: [], canLogin: true,
            canLogout: false), for: old)
        let laptop = ProviderConnection(id: "opencode-laptop", name: "Laptop", harness: .openCode,
            providerID: "openai-codex", homePath: root.appending(path: "opencode").path, credentialSelector: nil)
        try store.save(laptop)
        let codex = codexReading(resets: 2, at: now)
        let codexUsage = codex.usage
        store.publish(HarnessAccountSnapshot(id: laptop.id, harness: .openCode, providerID: "openai-codex",
            state: .signedIn, accountLabel: "codex@example.test", accountPlan: "ChatGPT Pro", detail: "",
            credentialOwner: "", checkedAt: now.addingTimeInterval(-180), usage: codexUsage, canLogin: false,
            canLogout: true), for: laptop)
        store.publishDefaults([codex, HarnessAccountSnapshot(id: "claude-code", harness: .claudeCode, providerID: nil,
            state: .signedOut, accountLabel: nil, detail: "", credentialOwner: "", checkedAt: now, usage: [],
            canLogin: true, canLogout: false)])
        store.selection[.claudeCode] = personal.id
        let task = SessionRecord(harness: .claudeCode, workspaceURL: root,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Switch Yardlet account", connection: developer)
        return (store, task)
    }

    private func codexReading(resets: Int, at now: Date) -> HarnessAccountSnapshot {
        let usage = (try? claude("codex@example.test", short: 1, weekly: 12, at: now).usage) ?? []
        let available = [AccountUsageResets.Reset(id: "sooner", title: "Full reset", expiresAt: now.addingTimeInterval(7_200)),
                         AccountUsageResets.Reset(id: "later", title: "Full reset", expiresAt: now.addingTimeInterval(9 * 86_400))]
        return HarnessAccountSnapshot(id: "codex", harness: .codex, providerID: "openai-codex", state: .signedIn,
            accountLabel: "codex@example.test", accountPlan: "ChatGPT Pro", detail: "", credentialOwner: "",
            checkedAt: now.addingTimeInterval(-180), usage: usage,
            usageResets: AccountUsageResets(availableCount: resets, resets: Array(available.suffix(resets)),
                                            purchaseURL: HarnessAccountBroker.codexResetPurchaseURL,
                                            restores: usage.prefix(2).map(\.id)),
            canLogin: false, canLogout: true)
    }

    func testAntigravityPlanLimitsRenderInSettingsAccounts() async throws {
        let directory = try WindowlessRender.directory("account-list-qa")
        let (store, _) = try fixture()
        let root = try XCTUnwrap(roots.last)
        let platformHome = root.appending(path: "platform")
        try FileManager.default.createDirectory(at: platformHome, withIntermediateDirectories: true)
        let platform = ProviderConnection(id: "platform", name: "Platform", harness: .claudeCode, providerID: nil,
            homePath: platformHome.path, credentialSelector: nil)
        try store.save(platform)
        store.publish(try claude("jordan.lee.platform-infrastructure@example.test", short: 30, weekly: 55, at: Date()),
            for: platform)
        let refill = ISO8601DateFormatter().string(from: Date().addingTimeInterval(19 * 3_600))
        let usageJSON = #"{"status":"SUCCESS","num_turns":0,"command":{"data":{"groups":[{"name":"Gemini Models","buckets":[{"id":"gemini-weekly","window":"weekly","remaining_fraction":0.75,"reset_time":"\#(refill)"}]},{"name":"Claude and GPT models","buckets":[{"id":"3p-weekly","window":"weekly","remaining_fraction":1,"reset_time":"\#(refill)"}]}]}}}"#
        let agy = root.appending(path: "bin/agy")
        try FileManager.default.createDirectory(at: agy.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
        #!/bin/sh
        if [ "${AGY_CLI_CDE_AUTH_ACTION:-}" = "check" ] && [ "$#" -eq 0 ]; then
          echo "Already authenticated as owner@example.com."
          exit 0
        fi
        if [ "$*" = "--print /usage --output-format json" ]; then
          cat <<'EOF'
        \(usageJSON)
        EOF
          exit 0
        fi
        exit 1
        """.utf8).write(to: agy)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path(percentEncoded: false))
        let runtime = RuntimeSelectionStore(defaults: SuggestionVolatileDefaults(), discoversRuntimes: false,
                                            loadsPersistedSelections: false)
        runtime.select(agy, for: .antigravityCLI)
        store.usesFixtureSnapshots = false
        await store.check(defaultsOf: [.antigravityCLI], savedOf: [], runtimeSelections: runtime)
        store.usesFixtureSnapshots = true
        let choice = store.choice(for: .antigravityCLI, connection: nil)
        XCTAssertEqual(choice.title, "owner@example.com")
        XCTAssertEqual(AccountListProjection.accountLine(choice), HarnessKind.antigravityCLI.displayName)
        let snapshot = try XCTUnwrap(choice.snapshot)
        XCTAssertEqual(snapshot.usage.count, 2)
        let size = NSSize(width: 629, height: 1_500)
        func render(_ name: String) throws {
            for capture in try WindowlessRender.hostedInBothAppearances(name, in: directory, size: size, content: { appearance in
                AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in }, onConnect: { _ in },
                            onAdd: { _ in }, harnessUsage: AccountHarnessScope.Usage(
                                withTasks: [.antigravityCLI, .codex, .claudeCode, .openCode], chosenForNewTask: .antigravityCLI))
                    .padding(.horizontal, 16).padding(.top, 16)
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)
            }) {
                XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)), name)
            }
        }
        try render("antigravity-limits")
        store.publishDefaults([HarnessAccountSnapshot(id: snapshot.id, harness: .antigravityCLI, providerID: nil,
            state: .signedIn, accountLabel: "alexandra.montgomery-whitfield@example.com", detail: "", credentialOwner: "",
            checkedAt: snapshot.checkedAt, usage: snapshot.usage, canLogin: false, canLogout: true)])
        try render("antigravity-long-address")
    }

    func testSettingsRowsSayTheirResetsAndRenewAnExpiringSignIn() throws {
        let directory = try WindowlessRender.directory("account-list-qa")
        let (store, _) = try fixture()
        let root = try XCTUnwrap(roots.last)
        let now = Date()
        func save(_ id: String, _ name: String) throws -> ProviderConnection {
            let home = root.appending(path: id)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            let connection = ProviderConnection(id: id, name: name, harness: .claudeCode, providerID: nil,
                homePath: home.path, credentialSelector: nil)
            try store.save(connection)
            return connection
        }
        let resets = (now.addingTimeInterval(2 * 3_600), now.addingTimeInterval(4 * 86_400 + 3_600))
        let numbered = try save("numbered", L10n.format("%@ account %lld", HarnessKind.claudeCode.displayName, Int64(6)))
        store.publish(try claude("jordan.lee.platform-infrastructure@example.com", short: 28, weekly: 100, at: now,
            resets: resets, organization: "Example Platform Team", loginExpiresAt: now.addingTimeInterval(3 * 86_400)),
            for: numbered)
        let personal = try save("personal-long", HarnessKind.claudeCode.displayName)
        store.publish(try claude("alexandra.montgomery-whitfield@example.com", short: 100, weekly: 100, at: now,
            resets: resets, organization: "alexandra.montgomery-whitfield@example.com's Organization",
            loginExpiresAt: now.addingTimeInterval(-3_600)), for: personal)
        let short = try save("short", HarnessKind.claudeCode.displayName)
        store.publish(try claude("hi@x.io", short: 50, weekly: 40, at: now, resets: resets,
            organization: "hi@x.io's Organization"), for: short)
        let choice = store.choice(for: .claudeCode, connection: numbered)
        XCTAssertEqual(choice.fullTitle, "jordan.lee.platform-infrastructure@example.com (Example Platform Team)")
        XCTAssertEqual(AccountListProjection.accountLine(choice), "Claude Code · Claude Max plan")
        XCTAssertTrue(AccountListProjection.offersRenewalOnRow(choice, mode: .manage))
        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        func render<Content: View>(_ name: String, _ size: NSSize, _ content: @escaping () -> Content) throws {
            for capture in try WindowlessRender.hostedInBothAppearances(name, in: directory, size: size, content: { appearance in
                content()
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(ParityTheme.canvas)
                    .environment(\.colorScheme, appearance.colorScheme)
            }) {
                XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)), name)
            }
        }
        for width in [720.0, 629.0, 520.0] {
            try render("manage-resets-\(Int(width))", NSSize(width: width, height: 1_280)) {
                AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in },
                            onConnect: { _ in }, onRenew: { _ in }, onAdd: { _ in },
                            harnessUsage: AccountHarnessScope.Usage(withTasks: [.claudeCode], chosenForNewTask: .claudeCode))
                    .padding(.horizontal, 16).padding(.top, 16)
            }
        }
        try render("new-task-long-addresses", NSSize(width: 642, height: 860)) {
            AccountList(mode: .newTask(.claudeCode), store: store, runtimeSelections: runtime, onChoose: { _ in },
                        onConnect: { _ in }, onAdd: { _ in }, onManage: {})
                .padding(16)
        }
        store.choose(store.choice(for: .claudeCode, connection: numbered))
        XCTAssertFalse(store.startsNewTasksAutomatically(for: .claudeCode))
        try render("composer-account-chip", NSSize(width: 260, height: 60)) {
            HStack {
                ProviderConnectionPicker(store: store, harness: .claudeCode, runtimeSelections: runtime,
                                         onManage: {}, onAdd: {}, onConnect: { _ in })
                Spacer(minLength: 0)
            }.padding(16)
        }
    }

    func testUsageResetConfirmationAndItsAnswersRender() async throws {
        let directory = try WindowlessRender.directory("account-list-qa")
        let (store, _) = try fixture()
        let context = UsageResetContext(store: store, runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false))
        let choice = store.choice(for: .codex, connection: nil)
        XCTAssertEqual(choice.snapshot?.usageResets?.next?.id, "sooner")
        let size = NSSize(width: 380, height: 330)
        func render(_ name: String) throws {
            for capture in try WindowlessRender.hostedInBothAppearances(name, in: directory, size: size, content: { appearance in
                UsageResetConfirmation(choice: choice, context: context, close: {})
                    .frame(width: size.width, height: size.height, alignment: .top)
                    .background(ParityTheme.elevated)
                    .environment(\.colorScheme, appearance.colorScheme)
            }) {
                XCTAssertTrue(WindowlessRender.drawsContent(capture.bitmap, step: 4, from: 4, background: (1, 1)), name)
            }
        }
        try render("usage-reset-confirm")

        let now = Date()
        store.usageResetRunner = { _, _, resetID in
            XCTAssertEqual(resetID, "sooner")
            store.publishDefaults([self.codexReading(resets: 1, at: now)])
            return .reset
        }
        await store.useUsageReset(choice, runtimeSelections: context.runtimeSelections)
        XCTAssertEqual(store.usageResetStates[choice.id], .answered(.reset, left: 1))
        try render("usage-reset-answered")

        store.usageResetRunner = { _, _, _ in throw AccountUsageResetError.unrecognizedAnswer }
        await store.useUsageReset(choice, runtimeSelections: context.runtimeSelections)
        try render("usage-reset-failed")
    }

    private func claude(_ email: String, short: Double, weekly: Double, at checkedAt: Date,
                        resets: (session: Date, weekly: Date)? = nil, organization: String? = nil,
                        loginExpiresAt: Date? = nil) throws
        -> HarnessAccountSnapshot {
        let format = ISO8601DateFormatter()
        let session = resets.map { format.string(from: $0.session) } ?? "2030-01-01T05:00:00+00:00"
        let week = resets.map { format.string(from: $0.weekly) } ?? "2030-01-06T00:00:00+00:00"
        let response = try JSONDecoder().decode(JSONValue.self, from: Data(#"""
        {"rate_limits":{"limits":[{"kind":"session","group":"session","percent":\#(short),"resets_at":"\#(session)"},
          {"kind":"weekly_all","group":"weekly","percent":\#(weekly),"resets_at":"\#(week)"},
          {"kind":"weekly_scoped","group":"weekly","percent":3,"scope":{"model":{"display_name":"Fable"}}}]}}
        """#.utf8))
        return HarnessAccountSnapshot(id: "claude-code", harness: .claudeCode, providerID: nil, state: .signedIn,
            accountLabel: email, accountOrganization: organization, accountPlan: "Claude Max plan",
            loginExpiresAt: loginExpiresAt, detail: "", credentialOwner: "",
            checkedAt: checkedAt, usage: try XCTUnwrap(ClaudeUsageProbe.usage(from: response)), canLogin: false,
            canLogout: true)
    }
}

@MainActor final class AccountHarnessButtonTests: XCTestCase {
    func testSettingsHarnessButtonsChangeScopeAndAddAccountContext() {
        let store = ProviderConnectionStore()
        let runtime = installedRuntimes([.codex, .claudeCode, .pi])
        let selection = HarnessFilterSelection()
        let filter = Binding(get: { selection.harness }, set: { selection.harness = $0 })
        var addRequests: [HarnessKind?] = []
        let piTitle = "pi-scope@example.test"
        store.publishDefaults([HarnessAccountSnapshot(id: "pi", harness: .pi, providerID: "anthropic",
            state: .signedIn, accountLabel: piTitle, detail: "", credentialOwner: "", checkedAt: Date(), usage: [],
            canLogin: false, canLogout: true)])
        let pi = HarnessKind.pi.displayName
        let inUse = L10n.string("In use")
        let all = L10n.string("All")
        let add = L10n.string("Add account")
        let selected = L10n.string("Selected")
        let host = WindowlessRender.Host(
            AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in },
                        onAdd: { addRequests.append($0) }, harnessFilter: filter,
                        harnessUsage: .init(withTasks: [.codex, .claudeCode], chosenForNewTask: .codex)),
            size: NSSize(width: 520, height: 1100)
        )
        defer { host.close() }

        func isSelected(_ label: String) -> Bool {
            host.accessibilityElements().contains { $0.role == "AXButton" && $0.label == label && $0.value == selected }
        }
        func showsPiAccount() -> Bool {
            host.accessibilityElements().contains { $0.label.contains(piTitle) || $0.value.contains(piTitle) }
        }
        host.settle(until: { isSelected(inUse) })
        XCTAssertTrue(isAccessibilitySelected(inUse, in: host))
        XCTAssertFalse(showsPiAccount())
        XCTAssertTrue(host.hosting.pressButton(labeled: all))
        host.settle(until: { isSelected(all) && showsPiAccount() })
        XCTAssertTrue(isAccessibilitySelected(all, in: host))
        XCTAssertFalse(isAccessibilitySelected(inUse, in: host))
        XCTAssertNil(selection.harness)
        XCTAssertTrue(host.hosting.pressButton(labeled: add))
        host.settle(until: { addRequests.count == 1 })

        XCTAssertTrue(host.hosting.pressButton(labeled: pi), "The logo exposes the harness name and a button action")
        host.settle(until: { isSelected(pi) && showsPiAccount() })
        XCTAssertTrue(isAccessibilitySelected(pi, in: host))
        XCTAssertFalse(isAccessibilitySelected(all, in: host))
        XCTAssertEqual(selection.harness, .pi)
        XCTAssertTrue(host.hosting.pressButton(labeled: add))
        host.settle(until: { addRequests.count == 2 })
        XCTAssertEqual(addRequests, [nil, .pi])

        XCTAssertTrue(host.hosting.pressButton(labeled: inUse))
        host.settle(until: { isSelected(inUse) && !showsPiAccount() })
        XCTAssertTrue(isAccessibilitySelected(inUse, in: host))
        XCTAssertFalse(isAccessibilitySelected(pi, in: host))
        XCTAssertNil(selection.harness)

        let unscoped = WindowlessRender.Host(
            AccountList(mode: .manage, store: store, runtimeSelections: runtime, onChoose: { _ in }),
            size: NSSize(width: 520, height: 1100)
        )
        defer { unscoped.close() }
        unscoped.settle(until: {
            unscoped.accessibilityElements().contains { $0.role == "AXButton" && $0.label == all && $0.value == selected }
        })
        XCTAssertTrue(isAccessibilitySelected(all, in: unscoped))
        XCTAssertFalse(unscoped.accessibilityElements().contains { $0.role == "AXButton" && $0.label == inUse })
    }

    func testAddAccountHarnessButtonsSelectPiAndKeepInstallAndHomeRequirements() {
        let runtime = installedRuntimes([.codex, .pi, .cursorAgent])
        let host = WindowlessRender.Host(
            AddProviderConnectionView(store: ProviderConnectionStore(), runtimeSelections: runtime, initialHarness: nil,
                showsAdvanced: .constant(false), closesOnCancel: false, onCancel: {}, onLogin: { _, _ in
                    XCTFail("Selecting a harness must not start sign-in")
                }),
            size: NSSize(width: 520, height: 380)
        )
        defer { host.close() }
        let pi = HarnessKind.pi.displayName
        let codex = HarnessKind.codex.displayName
        let chooseProvider = L10n.string("Choose provider")
        func buttons() -> [WindowlessRender.AccessibilityElement] {
            host.accessibilityElements().filter { $0.role == "AXButton" }
        }
        func isSelected(_ label: String) -> Bool {
            buttons().contains { $0.label == label && $0.value == L10n.string("Selected") }
        }
        func showsProvider() -> Bool {
            host.accessibilityElements().contains { $0.role == "AXPopUpButton" && $0.value == chooseProvider }
        }

        host.settle(until: { isSelected(codex) })
        XCTAssertTrue(isAccessibilitySelected(codex, in: host))
        XCTAssertFalse(isAccessibilitySelected(pi, in: host))
        XCTAssertFalse(buttons().contains { $0.label == HarnessKind.claudeCode.displayName }, "No installed runtime")
        XCTAssertFalse(buttons().contains { $0.label == HarnessKind.cursorAgent.displayName }, "No separate home")
        XCTAssertFalse(showsProvider())
        XCTAssertTrue(host.hosting.pressButton(labeled: pi))
        host.settle(until: { isSelected(pi) && showsProvider() })
        XCTAssertTrue(isAccessibilitySelected(pi, in: host))
        XCTAssertFalse(isAccessibilitySelected(codex, in: host))
        XCTAssertTrue(host.hosting.pressButton(labeled: codex))
        host.settle(until: { isSelected(codex) && !showsProvider() })
    }

    private func isAccessibilitySelected(_ label: String, in host: WindowlessRender.Host<some View>) -> Bool {
        WindowlessRender.withAccessibilityTree {
            func findButton(_ node: AnyObject) -> AnyObject? {
                for case let child as AnyObject in (node.accessibilityChildren?() ?? nil) ?? [] {
                    if (child.accessibilityRole?() ?? nil) == .button,
                       (child.accessibilityLabel?() ?? nil) == label { return child }
                    if let found = findButton(child) { return found }
                }
                return nil
            }
            return findButton(host.hosting)?.isAccessibilitySelected?() ?? false
        }
    }

    @Observable fileprivate final class HarnessFilterSelection {
        var harness: HarnessKind?
    }
}

@MainActor private func installedRuntimes(_ harnesses: [HarnessKind]) -> RuntimeSelectionStore {
    let runtime = RuntimeSelectionStore(defaults: SuggestionVolatileDefaults(), discoversRuntimes: false,
                                        loadsPersistedSelections: false)
    runtime.remoteRuntimes = Dictionary(uniqueKeysWithValues: harnesses.map {
        ($0, RemoteHarnessRuntime(harness: $0.rawValue, installed: true))
    })
    return runtime
}
