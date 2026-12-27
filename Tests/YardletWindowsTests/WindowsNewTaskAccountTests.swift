import Foundation
import XCTest
import YardletRemote
@testable import NativeHarnessClient

@MainActor
final class WindowsNewTaskAccountTests: XCTestCase {
    private func account(_ id: String, current: Bool? = nil, available: Bool? = true,
                         state: RemoteAccount.State? = .signedIn) -> RemoteAccount {
        var account = RemoteAccount(id: id, name: "\(id)@example.test",
                                    usage: [.init(label: "5h", usedPercent: 40)], current: current, available: available)
        account.state = state
        account.checkedAt = 1_800_000_000_000
        return account
    }

    private func rows(_ state: NewTaskAccountPicker.State) -> [AccountRowState] {
        state.sections.flatMap { $0 }.compactMap { entry in
            if case let .row(row) = entry { row } else { nil }
        }
    }

    func testASignedOutAccountKeepsItsSavedName() {
        func choice(_ name: String, known: String?) -> AccountChoice {
            let saved = ProviderConnection(id: "saved", name: name, harness: .claudeCode, providerID: nil,
                                           homePath: nil, credentialSelector: nil)
            return AccountChoice(harness: .claudeCode, connection: saved, snapshot: nil, knownLabel: known)
        }
        let laptop = choice("Work laptop", known: "owner@example.test")
        XCTAssertEqual(laptop.title, "owner@example.test")
        XCTAssertEqual(laptop.connectionTitle, "Work laptop")
        XCTAssertEqual(choice("Work laptop", known: nil).connectionTitle, HarnessKind.claudeCode.displayName)
        XCTAssertEqual(choice("Owner@example.test", known: "owner@example.test").connectionTitle,
                       HarnessKind.claudeCode.displayName)
    }

    func testAModelTheAccountDoesNotOfferGivesWayToTheDefault() {
        func saved(_ id: String) -> ProviderConnection {
            ProviderConnection(id: id, name: id, harness: .claudeCode, providerID: nil, homePath: nil, credentialSelector: nil)
        }
        func offering(_ names: String...) -> [HarnessModelOption] {
            names.map { HarnessModelOption(value: $0, name: $0) }
        }
        let wide = saved("wide"), narrow = saved("narrow"), unread = saved("unread")
        let catalogs = HarnessModelCatalogStore(environment: [:]), draft = NewTaskDraft()
        catalogs.recordClaude(offering("default", "opus", "claude-mythos-5-1"), for: wide)
        catalogs.recordClaude(offering("default", "opus"), for: narrow)
        let choice = NewTaskModelChoice(model: "claude-mythos-5-1", effort: "high", permissionMode: "plan")
        draft.modelChoices[.claudeCode] = choice
        for account in [wide, unread] {
            XCTAssertFalse(draft.leaveUnofferedModel(of: .claudeCode, on: account, catalogs: catalogs))
            XCTAssertEqual(draft.modelChoices[.claudeCode], choice)
            XCTAssertNil(draft.notice)
        }
        XCTAssertTrue(draft.leaveUnofferedModel(of: .claudeCode, on: narrow, catalogs: catalogs))
        XCTAssertEqual(draft.modelChoices[.claudeCode], NewTaskModelChoice(model: nil, permissionMode: "plan"))
        XCTAssertTrue(draft.notice?.contains("Mythos 5.1") == true)
        XCTAssertFalse(draft.leaveUnofferedModel(of: .claudeCode, on: narrow, catalogs: catalogs))
        draft.modelChoices[.claudeCode] = NewTaskModelChoice(model: "claude-opus-4-1")
        XCTAssertFalse(draft.leaveUnofferedModel(of: .claudeCode, on: narrow, catalogs: catalogs))
    }

    func testAnOldListTakesNoModelAway() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "old-models-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "models.json")
        let account = ProviderConnection(id: "own", name: "own", harness: .claudeCode, providerID: nil, homePath: nil,
                                         credentialSelector: nil)
        let earlier = HarnessModelCatalogStore(fileURL: file, environment: [:])
        earlier.recordClaude([.init(value: "opus", name: "Opus")], for: account)
        earlier.recordClaude([.init(value: "claude-mythos-5-1", name: "Mythos 5.1")], for: nil)
        await StateFileWriter.shared.flushed()

        let catalogs = HarnessModelCatalogStore(fileURL: file, environment: [:]), draft = NewTaskDraft()
        draft.modelChoices[.claudeCode] = NewTaskModelChoice(model: "claude-mythos-5-1")
        XCTAssertEqual(catalogs.offers("claude-mythos-5-1", harness: .claudeCode, connection: account), false)
        XCTAssertFalse(draft.leaveUnofferedModel(of: .claudeCode, on: account, catalogs: catalogs))
        XCTAssertNil(draft.notice)
        catalogs.recordClaude([.init(value: "opus", name: "Opus")], for: account)
        XCTAssertTrue(draft.leaveUnofferedModel(of: .claudeCode, on: account, catalogs: catalogs))
    }

    func testAModelIsKnownByEachOfItsNames() {
        func saved(_ id: String) -> ProviderConnection {
            ProviderConnection(id: id, name: id, harness: .claudeCode, providerID: nil, homePath: nil, credentialSelector: nil)
        }
        func option(_ value: String, _ resolved: String? = nil) -> HarnessModelOption {
            HarnessModelOption(value: value, name: value, resolvedModel: resolved)
        }
        let own = saved("own"), older = saved("older"), other = saved("other")
        let catalogs = HarnessModelCatalogStore(environment: [:])
        func offers(_ model: String, _ account: ProviderConnection) -> Bool? {
            catalogs.offers(model, harness: .claudeCode, connection: account)
        }
        catalogs.recordClaude([option("default", "claude-opus-5-5-20260901"), option("sonnet", "claude-sonnet-5-6")], for: own)
        catalogs.recordClaude([option("default"), option("opus")], for: older)
        catalogs.recordClaude([option("default"), option("opus", "claude-opus-5-5"), option("haiku", "claude-haiku-5-5"),
                               option("claude-opus-4-1")], for: other)
        XCTAssertNil(offers("default", own))
        XCTAssertEqual(offers("opus", own), true)
        XCTAssertEqual(offers("claude-opus-5-5", own), true)
        XCTAssertEqual(offers("claude-opus-5-5[1m]", own), true)
        XCTAssertEqual(offers("claude-opus-4-1", own), false)
        XCTAssertEqual(offers("haiku", own), false)
        XCTAssertNil(offers("claude-opus-5-5", older))
        XCTAssertEqual(offers("claude-haiku-5-5", older), false)
        XCTAssertNil(offers("claude-opus-3-0", own))
    }

    func testAnOldNoticeDoesNotStandInFrontOfANewFailure() throws {
        let draft = NewTaskDraft()
        draft.chooseChat()
        draft.harness = .claudeCode
        draft.text = "Build it"
        draft.notice = "Earlier"
        let submission = try XCTUnwrap(draft.beginSubmission(runtimeURL: URL(filePath: "C:\\Tools\\claude.exe")))
        XCTAssertNil(draft.notice)
        draft.complete(submission, succeeded: false, error: "No account")
        XCTAssertTrue(draft.creationFailed)
        XCTAssertNil(draft.notice)
    }

    func testASearchThatFindsOnlyAccountsToAddDoesNotSayNothingMatches() {
        XCTAssertNil(AccountListProjection.emptyText(.manage, choices: [], search: "work", findsAddable: true))
        XCTAssertEqual(AccountListProjection.emptyText(.manage, choices: [], search: "work", findsAddable: false),
                       L10n.string("No matching accounts."))
        XCTAssertEqual(AccountListProjection.emptyText(.manage, choices: [], findsAddable: true),
                       L10n.string("Connect a harness to use an account."))
    }

    func testAHostsAccountsShowWhatIsLeftAndWhichOneStarts() throws {
        let accounts = [account("own", current: true), account("second")]
        let first = NewTaskAccountPicker.State.host(accounts, chosen: nil, harness: .claudeCode, isChecking: false)
        XCTAssertNil(first.automatic)
        XCTAssertEqual(rows(first).map(\.isSelected), [true, false])
        XCTAssertTrue(rows(first).allSatisfy { $0.showsBars && !$0.usage.isEmpty && $0.freshness?.isChecking == false })
        XCTAssertEqual(rows(first).first?.selectedValue, L10n.string("Selected for new tasks"))
        XCTAssertEqual(rows(first).first?.usage.first?.metrics.map(\.detail), [L10n.format("%.0f%% remaining", 60.0)])
        let second = NewTaskAccountPicker.State.host(accounts, chosen: "second", harness: .claudeCode, isChecking: true)
        XCTAssertEqual(rows(second).map(\.isSelected), [false, true])
        XCTAssertTrue(rows(second).allSatisfy { $0.freshness?.isChecking == true })
    }

    func testAHostsLimitMayBeAnyNumber() {
        var host = account("own")
        host.usage = [Int.min, 40, .max].map { RemoteAccount.Usage(label: "5h", usedPercent: $0) }
        XCTAssertEqual(host.choice(harness: .codex).snapshot?.usage.map(\.detail),
                       [100.0, 60, 0].map { L10n.format("%.0f%% remaining", $0) })
    }

    func testAHostsAccountIsChosenByTheRuleOfTheMac() {
        let accounts = [account("ready"), account("gone", state: .unavailable), account("closed", available: false),
                        account("unknown", available: nil), account("older", state: nil)]
        let state = NewTaskAccountPicker.State.host(accounts, chosen: nil, harness: .codex, isChecking: false)
        XCTAssertEqual(rows(state).map(\.canChoose), [true, false, false, false, true])
        XCTAssertFalse(rows(state).contains(where: \.connects))
    }

    func testAutomaticStandsOverAHostsAccounts() {
        let automatic = RemoteAccount(id: AppModelRemoteBridge.automaticAccountID, name: "Automatic", current: true, available: true)
        let accounts = [automatic, account("own")]
        let state = NewTaskAccountPicker.State.host(accounts, chosen: nil, harness: .claudeCode, isChecking: false)
        XCTAssertEqual(state.automatic, true)
        XCTAssertEqual(rows(state).map(\.isSelected), [false])
        let chosen = NewTaskAccountPicker.State.host(accounts, chosen: "own", harness: .claudeCode, isChecking: false)
        XCTAssertEqual(chosen.automatic, false)
        XCTAssertEqual(rows(chosen).map(\.isSelected), [true])
    }
}
