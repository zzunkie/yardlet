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

    func testAPaidSubscriptionIsToldApartFromASignIn() {
        let store = ProviderConnectionStore()
        var told: [String] = []
        store.onSignedIn = { _, _, _ in told.append("signed in") }
        store.onSubscriptionPaid = { harness, connection in told.append("\(harness.rawValue) paid \(connection == nil)") }
        store.recordSubscriptionPayment(required: true, for: nil)
        XCTAssertEqual(told, [])
        store.recordSubscriptionPayment(required: false, for: nil)
        XCTAssertEqual(told, ["\(HarnessKind.claudeCode.rawValue) paid true"])
        store.recordSubscriptionPayment(required: false, for: nil)
        XCTAssertEqual(told.count, 1)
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

    private func claude(_ id: String, used: Double, resetsIn seconds: Double, probeFailed: Bool?,
                        now: Date) -> HarnessAccountSnapshot {
        let window = AccountUsageMetric(id: "weekly", label: "7 day limit", usedFraction: used, detail: "",
                                        resetsAt: now.addingTimeInterval(seconds), evidence: .exactQuota,
                                        windowMinutes: 10_080)
        return HarnessAccountSnapshot(id: id, harness: .claudeCode, providerID: nil, state: .signedIn,
                                      accountLabel: "\(id)@example.test", usageProbeFailed: probeFailed, detail: "",
                                      credentialOwner: "", checkedAt: now, usage: [window], canLogin: false, canLogout: false)
    }

    func testAnAccountThatCannotBeReadDoesNotWinWithALimitThatHasReset() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func candidate(_ snapshot: HarnessAccountSnapshot) -> AccountRouting.Candidate {
            let saved = ProviderConnection(id: snapshot.id, name: snapshot.id, harness: .claudeCode, providerID: nil,
                                           homePath: nil, credentialSelector: nil)
            return AccountRouting.Candidate(choice: AccountChoice(harness: .claudeCode, connection: saved, snapshot: snapshot),
                                            runningTasks: 0, isNewTaskAccount: false)
        }
        let busy = candidate(claude("busy", used: 0.6, resetsIn: 302_400, probeFailed: false, now: now))
        func chosen(over probeFailed: Bool?, resetsIn seconds: Double) -> String? {
            let other = candidate(claude("ended", used: 0.9, resetsIn: seconds, probeFailed: probeFailed, now: now))
            return AccountRouting.ranked([other, busy], model: nil, now: now)?.choice.connection?.id
        }
        XCTAssertEqual(chosen(over: true, resetsIn: -60), "busy")
        XCTAssertEqual(chosen(over: false, resetsIn: -60), "ended")
        XCTAssertEqual(chosen(over: nil, resetsIn: -60), "ended")
        XCTAssertEqual(claude("ended", used: 0.2, resetsIn: 60, probeFailed: true, now: now).usageStillKnown(at: now).count, 1)
    }

    func testOnlyAReadLimitProvesThatASubscriptionIsPaid() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let read = claude("read", used: 0.1, resetsIn: 60, probeFailed: false, now: now)
        XCTAssertTrue(read.provesPaidSubscription())
        XCTAssertFalse(read.replacingUsage([]).provesPaidSubscription())
        XCTAssertTrue(read.replacingUsage([]).provesPaidSubscription(afterSignIn: true))
        let kept = claude("kept", used: 0.1, resetsIn: 60, probeFailed: true, now: now)
        XCTAssertFalse(kept.provesPaidSubscription())
        XCTAssertFalse(kept.provesPaidSubscription(afterSignIn: true))
    }

    func testANoticeGoesWithTheHarnessItWasAbout() {
        let draft = NewTaskDraft()
        draft.harness = .claudeCode
        draft.notice = L10n.string("Unsupported attachment type")
        XCTAssertFalse(draft.switchHarness(to: .claudeCode))
        XCTAssertNotNil(draft.notice)
        XCTAssertTrue(draft.switchHarness(to: .codex))
        XCTAssertNil(draft.notice)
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

    func testAShortNameNobodyListsIsKnownByItsFamily() {
        func saved(_ id: String) -> ProviderConnection {
            ProviderConnection(id: id, name: id, harness: .claudeCode, providerID: nil, homePath: nil, credentialSelector: nil)
        }
        func option(_ value: String, _ resolved: String) -> HarnessModelOption {
            HarnessModelOption(value: value, name: value, resolvedModel: resolved)
        }
        let wide = saved("wide"), narrow = saved("narrow"), unread = saved("unread")
        let catalogs = HarnessModelCatalogStore(environment: [:])
        catalogs.recordClaude([option("default", "claude-opus-5-5"), option("sonnet", "claude-sonnet-5-6")], for: wide)
        catalogs.recordClaude([option("default", "claude-sonnet-5-6"), option("haiku", "claude-haiku-5-5")], for: narrow)
        func offers(_ model: String, _ account: ProviderConnection) -> Bool? {
            catalogs.offers(model, harness: .claudeCode, connection: account)
        }
        XCTAssertEqual(offers("opus", wide), true)
        XCTAssertEqual(offers("opus", narrow), false)
        XCTAssertNil(offers("opus", unread))
        XCTAssertNil(offers("mythos", wide))
        XCTAssertNil(offers("claude-opus-4-1", narrow))
        XCTAssertTrue(catalogs.surelyLacks("opus", harness: .claudeCode, connection: narrow))
        XCTAssertFalse(catalogs.surelyLacks(nil, harness: .claudeCode, connection: narrow))
    }

    func testAnAccountWhoseListWasNeverReadIsReadBeforeItIsChosen() {
        func saved(_ id: String, _ harness: HarnessKind = .claudeCode) -> ProviderConnection {
            ProviderConnection(id: id, name: id, harness: harness, providerID: nil, homePath: nil, credentialSelector: nil)
        }
        let read = saved("read"), unread = saved("unread")
        let catalogs = HarnessModelCatalogStore(environment: [:])
        catalogs.recordClaude([HarnessModelOption(value: "default", name: "Default"),
                               HarnessModelOption(value: "claude-mythos-5-1", name: "Mythos 5.1")], for: read)
        XCTAssertFalse(catalogs.mayLack("claude-mythos-5-1", harness: .claudeCode, connection: read))
        XCTAssertTrue(catalogs.mayLack("claude-mythos-5-1", harness: .claudeCode, connection: unread))
        XCTAssertFalse(catalogs.surelyLacks("claude-mythos-5-1", harness: .claudeCode, connection: unread))
        XCTAssertFalse(catalogs.mayLack("default", harness: .claudeCode, connection: unread))
        XCTAssertTrue(catalogs.mayLack("gpt-5.6", harness: .codex, connection: saved("codex", .codex)))
        XCTAssertFalse(catalogs.mayLack("gemini", harness: .antigravityCLI, connection: saved("agy", .antigravityCLI)))
        catalogs.recordClaude([HarnessModelOption(value: "default", name: "Default")], for: unread)
        XCTAssertTrue(catalogs.mayLack("claude-mythos-5-1", harness: .claudeCode, connection: unread))
        XCTAssertTrue(catalogs.surelyLacks("claude-mythos-5-1", harness: .claudeCode, connection: unread))
    }

    func testAListThatDidNotComeIsNotWaitedForAtEveryStart() async {
        let account = ProviderConnection(id: "own", name: "own", harness: .claudeCode, providerID: nil, homePath: nil,
                                         credentialSelector: nil)
        let catalogs = HarnessModelCatalogStore(environment: [:]), start = Date()
        func gaveNoAnswer(after seconds: Double) -> Bool {
            catalogs.gaveNoAnswer(for: .claudeCode, connection: account, now: start.addingTimeInterval(seconds))
        }
        XCTAssertFalse(gaveNoAnswer(after: 60))
        await catalogs.refreshIfStale(for: .claudeCode, connection: account) {
            catalogs.noteNotAsked(for: .claudeCode, connection: account)
        }
        XCTAssertFalse(gaveNoAnswer(after: 60), "an account that could not be asked is asked at the next start")
        await catalogs.refreshIfStale(for: .claudeCode, connection: account) {
            XCTAssertFalse(gaveNoAnswer(after: 2), "a second start may still wait for the same read")
            XCTAssertTrue(gaveNoAnswer(after: 60))
        }
        XCTAssertTrue(gaveNoAnswer(after: 2), "a read that failed at once isn't tried again at the next start")
        XCTAssertTrue(gaveNoAnswer(after: 60))
        XCTAssertFalse(gaveNoAnswer(after: 1_000))
        XCTAssertFalse(gaveNoAnswer(after: -3_600), "a clock that was set back doesn't keep the account from being asked")
        await catalogs.refreshIfStale(for: .claudeCode, connection: account) {
            catalogs.recordClaude([HarnessModelOption(value: "opus", name: "Opus")], for: account)
        }
        XCTAssertFalse(gaveNoAnswer(after: 60))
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

    func testATaskStartsWithTheWordsOfItsPressAndOnlyTheyLeaveTheBox() throws {
        let runtime = URL(filePath: "C:\\Tools\\claude.exe")
        let sent = CodexUserInput.mention(name: "a.txt", path: URL(filePath: "C:\\a.txt"))
        let later = CodexUserInput.mention(name: "b.txt", path: URL(filePath: "C:\\b.txt"))
        func draft(_ text: String) -> NewTaskDraft {
            let draft = NewTaskDraft()
            draft.chooseChat()
            draft.harness = .claudeCode
            draft.text = text
            draft.attachments = [sent]
            return draft
        }
        for (typed, left) in [("Build it", ""), ("Build it and te", "and te"), ("Something else", "Something else"), ("", "")] {
            let draft = draft(typed)
            let submission = try XCTUnwrap(draft.beginSubmission(runtimeURL: runtime, saying: "Build it"), typed)
            XCTAssertEqual(submission.prompt, "Build it")
            draft.attachments.append(later)
            draft.complete(submission, succeeded: true)
            XCTAssertEqual(draft.text, left)
            XCTAssertEqual(draft.attachments, [later], typed)
        }
        let anew = draft("Build it")
        let first = try XCTUnwrap(anew.beginSubmission(runtimeURL: runtime))
        anew.text = ""
        anew.text = "Build it again"
        anew.complete(first, succeeded: true)
        XCTAssertEqual(anew.text, "Build it again", "these words were never sent")
        let failing = draft("Build it and te")
        failing.complete(try XCTUnwrap(failing.beginSubmission(runtimeURL: runtime, saying: "Build it")), succeeded: false)
        XCTAssertEqual(failing.text, "Build it and te")
        XCTAssertEqual(failing.attachments, [sent])
        XCTAssertNil(draft("typed later").beginSubmission(runtimeURL: runtime, saying: ""))
    }

    func testARefusedAttachmentLeavesTheFailureOnceItIsTakenOff() throws {
        let draft = NewTaskDraft(), runtime = URL(filePath: "C:\\Tools\\claude.exe")
        draft.chooseChat()
        draft.harness = .claudeCode
        draft.text = "Build it"
        let files = [CodexUserInput.mention(name: "a.bin", path: URL(filePath: "C:\\a.bin")),
                     .mention(name: "b.txt", path: URL(filePath: "C:\\b.txt"))]
        let refusal = AttachmentRefusal.empty("a.bin")
        draft.attachments = files
        draft.fail(try XCTUnwrap(draft.beginSubmission(runtimeURL: runtime)), with: refusal)
        XCTAssertEqual(draft.creationError, refusal.localizedDescription)
        draft.attachments.append(.mention(name: "c.txt", path: URL(filePath: "C:\\c.txt")))
        XCTAssertTrue(draft.creationFailed, "nothing was taken off")
        draft.removeAttachment(at: 0)
        XCTAssertFalse(draft.creationFailed)
        XCTAssertNil(draft.creationError)

        draft.attachments = files
        let removedMeanwhile = try XCTUnwrap(draft.beginSubmission(runtimeURL: runtime))
        draft.removeAttachment(at: 0)
        draft.fail(removedMeanwhile, with: refusal)
        XCTAssertFalse(draft.creationFailed)
        XCTAssertFalse(draft.isCreating)

        draft.attachments = files
        draft.fail(try XCTUnwrap(draft.beginSubmission(runtimeURL: runtime)), with: ProviderConnectionError.paymentRequired)
        draft.removeAttachment(at: 0)
        XCTAssertTrue(draft.creationFailed, "another reason stays")
    }

    func testANoticeAboutAnAttachmentGoesWithIt() {
        let draft = TaskComposerDraft()
        draft.attachments = [.mention(name: "a.bin", path: URL(filePath: "C:\\a.bin"))]
        draft.refuseAttachment("Too large")
        draft.removeAttachment(at: 0)
        XCTAssertNil(draft.notice)
        draft.attachments = [.mention(name: "a.bin", path: URL(filePath: "C:\\a.bin"))]
        draft.notice = "Something else"
        draft.removeAttachment(at: 0)
        XCTAssertEqual(draft.notice, "Something else")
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
