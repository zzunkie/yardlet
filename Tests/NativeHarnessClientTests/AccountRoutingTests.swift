import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor final class AccountRoutingTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    func testThePaceOfEachWindowDecidesAndRunningTasksSpreadTheStarts() throws {
        let soon = choice("soon", windows: [session(used: 0), weekly(used: 0.4, resetsIn: 1)])
        let later = choice("later", windows: [session(used: 0), weekly(used: 0.2, resetsIn: 6)])
        let pick = try XCTUnwrap(AccountRouting.pick([candidate(soon), candidate(later)], model: nil, now: now))
        XCTAssertEqual(pick.choice.id, "soon")
        XCTAssertEqual(pick.basis, .headroom)

        let busy = try XCTUnwrap(AccountRouting.pick([candidate(soon, running: 2), candidate(later)], model: nil, now: now))
        XCTAssertEqual(busy.choice.id, "later", "Two tasks already on it divide its headroom by three")

        let reset = choice("reset", windows: [session(used: 1, resetsIn: -0.01), weekly(used: 0.1, resetsIn: 6)])
        XCTAssertEqual(AccountRouting.pick([candidate(reset), candidate(later)], model: nil, now: now)?.choice.id, "reset",
                       "A window whose reset has passed is full again, whatever the last reading said")
    }

    func testNearlySpentAccountsComeLastAndTheOneThatFreesUpFirstWins() throws {
        let spentSoon = choice("spent-soon", windows: [session(used: 0.95, resetsIn: 3 / 24), weekly(used: 0.1, resetsIn: 5)])
        let spentLong = choice("spent-long", windows: [session(used: 0.2), weekly(used: 0.92, resetsIn: 2)])
        let tight = choice("tight", windows: [session(used: 0.6), weekly(used: 0.5, resetsIn: 3)])
        XCTAssertEqual(AccountRouting.pick([candidate(spentSoon), candidate(spentLong), candidate(tight)],
                                           model: nil, now: now)?.choice.id, "tight")

        let unread = AccountChoice(harness: .claudeCode, connection: connection("unread"),
                                   snapshot: snapshot("unread", windows: []))
        XCTAssertEqual(AccountRouting.pick([candidate(spentSoon), candidate(unread)], model: nil, now: now)?.basis,
                       .noReading)

        let last = try XCTUnwrap(AccountRouting.pick([candidate(spentLong), candidate(spentSoon)], model: nil, now: now))
        XCTAssertEqual(last.choice.id, "spent-soon")
        XCTAssertEqual(last.basis, .nearlySpent)
        let assignment = AccountAssignment(choice: last.choice, origin: .automatic, pick: last, at: now)
        XCTAssertEqual(assignment.freesUpAt, now.addingTimeInterval(3 * 3600))
        XCTAssertEqual(assignment.usedFraction, 0.95, "The reason names the window that is nearly spent")

        let root = FileManager.default.temporaryDirectory.appending(path: "AccountRoutingTests-\(UUID().uuidString)")
        roots.append(root)
        let file = root.appending(path: AccountAssignmentLog.fileName)
        let log = AccountAssignmentLog(fileURL: file), task = UUID()
        let disk = DispatchSemaphore(value: 0)
        StateFileWriter.shared.write(root.appending(path: "busy")) { _ = disk.wait(timeout: .now() + 10) }
        log.record(assignment, for: task)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "The line is written on the writer's queue")
        disk.signal()
        XCTAssertEqual(AccountAssignmentLog(fileURL: file).assignment(for: task), assignment)

        let usedUp = choice("used-up", windows: [session(used: 0), weekly(used: 1, resetsIn: 1)])
        let usedUpLater = choice("used-up-later", windows: [weekly(used: 1, resetsIn: 3)])
        XCTAssertEqual(AccountRouting.pick([candidate(usedUp), candidate(usedUpLater), candidate(spentLong)],
                                           model: nil, now: now)?.choice.id, "spent-long",
                       "A task on a used up window stops at once: an account with some left goes first, though it frees up later")
        XCTAssertNil(AccountRouting.pick([candidate(usedUpLater), candidate(usedUp)], model: nil, now: now))
        XCTAssertEqual(PlanLimit(usedUp, model: nil, now: now)?.resetsAt, now.addingTimeInterval(86400))
        XCTAssertNil(PlanLimit(usedUp, model: nil, now: now.addingTimeInterval(86400)))
    }

    func testCreditsChangeOnlyTheWarningAndOnlyExhaustedWindowsDelaySending() throws {
        let usage = HarnessAccountBroker.codexRateLimitUsage(from: .object([
            "credits": .object(["hasCredits": .bool(true), "balance": .string("12.50"), "unlimited": .bool(false)]),
            "rateLimits": .object(["credits": .null,
                "primary": .object(["usedPercent": .integer(100), "resetsAt": .number(now.timeIntervalSince1970 + 600)]),
                "secondary": .object(["usedPercent": .integer(96), "resetsAt": .number(now.timeIntervalSince1970 + 86400)])
            ])
        ]))
        let account = choice("work", windows: usage)
        let limit = try XCTUnwrap(PlanLimit(account, model: nil, now: now))
        XCTAssertTrue(limit.hasCredits)
        XCTAssertEqual(limit.resetsAt, now.addingTimeInterval(600))
        XCTAssertNil(PlanLimit(account, model: nil, now: now.addingTimeInterval(600)))
        let unknown = try XCTUnwrap(PlanLimit(choice("other", windows: [
            AccountUsageMetric(id: "cap", label: "Plan", usedFraction: 1, detail: "", resetsAt: nil, evidence: .exactQuota)
        ]), model: nil, now: now))
        XCTAssertNil(unknown.resetsAt)
        XCTAssertFalse(unknown.hasCredits)
        XCTAssertEqual(unknown.notice, L10n.format("%@ has 0%% of its plan limit remaining. Reset time unavailable.",
                                                   unknown.accountName))
        XCTAssertEqual(unknown.errorDescription, L10n.format("%@ has used 100%% of its plan limit. Reset time unavailable.",
                                                             unknown.accountName),
                       "An agent reading the error sees the share used, as the protocol counts it")
    }

    func testAModelsOwnLimitCountsOnlyForThatModel() {
        let fableSpent = choice("fable-spent", windows: [session(used: 0), weekly(used: 0, resetsIn: 6),
                                                         weekly(used: 1, resetsIn: 6, model: "Fable")])
        let half = choice("half", windows: [session(used: 0.5), weekly(used: 0.5, resetsIn: 6)])
        let candidates = [candidate(fableSpent), candidate(half)]
        XCTAssertEqual(AccountRouting.pick(candidates, model: "claude-fable-5-1", now: now)?.choice.id, "half")
        XCTAssertEqual(AccountRouting.pick(candidates, model: "opus", now: now)?.choice.id, "fable-spent")
        XCTAssertEqual(AccountRouting.pick(candidates, model: nil, now: now)?.choice.id, "half")
    }

    func testAGroupsLimitCountsOnlyForTheModelsInIt() throws {
        func basis(_ windows: [AccountUsageMetric], _ model: String?) -> AccountRouting.Basis? {
            AccountRouting.pick([candidate(choice("account", windows: windows))], model: model, now: now)?.basis
        }
        let geminiSpent = [pool("Gemini", used: 0.95), pool("Claude and GPT", used: 0.02)]
        let claudeSpent = [pool("Gemini", used: 0.02), pool("Claude and GPT", used: 0.95)]
        for model in ["claude-opus-5-5", "gpt-6-astra", "CLAUDE-OPUS-4-6-THINKING"] {
            XCTAssertEqual(basis(geminiSpent, model), .headroom, model)
            XCTAssertEqual(basis(claudeSpent, model), .nearlySpent, model)
        }
        for model in ["gemini-4-argon", "gemini-3.8-flash-low"] {
            XCTAssertEqual(basis(geminiSpent, model), .nearlySpent, model)
            XCTAssertEqual(basis(claudeSpent, model), .headroom, model)
        }
        for model in [nil, "", "default"] {
            XCTAssertEqual(basis(geminiSpent, model), .nearlySpent, "Its group is not known: \(String(describing: model))")
            XCTAssertEqual(basis(claudeSpent, model), .nearlySpent, "Its group is not known: \(String(describing: model))")
        }
        XCTAssertEqual(basis([pool("Gemini", used: 0.95)], "claude-opus-5-5"), .nearlySpent,
                       "A reading that leaves the model's group out says nothing about it")
        XCTAssertEqual(basis([weekly(used: 0.95, resetsIn: 6)] + claudeSpent, "gemini-4-argon"), .nearlySpent,
                       "A limit every model shares stops a model whose group has room")

        let spent = choice("gemini-spent", windows: geminiSpent)
        let half = choice("half", windows: [pool("Gemini", used: 0.5), pool("Claude and GPT", used: 0.5)])
        let candidates = [candidate(spent), candidate(half)]
        let claude = try XCTUnwrap(AccountRouting.pick(candidates, model: "claude-opus-5-5", now: now))
        XCTAssertEqual(claude.choice.id, "gemini-spent")
        XCTAssertEqual(claude.headroom?.deciding?.label, "Claude and GPT · 7 day limit", "The reason names the model's own group")
        XCTAssertEqual(AccountRouting.pick(candidates, model: "gemini-4-argon", now: now)?.choice.id, "half")
        XCTAssertEqual(AccountRouting.pick(candidates, model: nil, now: now)?.choice.id, "half")

        let sparkSpent = [pool("Codex", used: 0.2), pool("Spark", used: 0.95)]
        XCTAssertEqual(basis(sparkSpent, "gpt-5.5-codex"), .headroom, "Codex's buckets are groups too")
        XCTAssertEqual(basis(sparkSpent, "gpt-5.3-codex-spark-high"), .nearlySpent)
        XCTAssertEqual(basis(sparkSpent, "gpt-6-astra"), .nearlySpent)
    }

    func testMostRoomReadsEachGroupOfModelsApart() throws {
        func most(_ choices: AccountChoice...) -> AccountRouting.Window? {
            AccountRouting.mostRoom(choices.map { candidate($0) }, now: now)
        }
        let geminiSpent = choice("gemini-spent", windows: [pool("Gemini", used: 1), pool("Claude and GPT", used: 0.02)])
        XCTAssertEqual(most(geminiSpent)?.label, "Claude and GPT · 7 day limit")
        XCTAssertEqual(most(choice("both", windows: [pool("Gemini", used: 0.3), pool("Claude and GPT", used: 0.6)]))?.label,
                       "Gemini · 7 day limit")
        XCTAssertNil(most(choice("all-spent", windows: [pool("Gemini", used: 0.95), pool("Claude and GPT", used: 1)])))

        let fableSpent = choice("fable-spent", windows: [session(used: 0.1), weekly(used: 0.3, resetsIn: 6),
                                                         weekly(used: 1, resetsIn: 6, model: "Fable")])
        XCTAssertEqual(most(fableSpent)?.label, "7 day limit")
        XCTAssertEqual(most(fableSpent)?.usedFraction, 0.3, "The window that decides, not the one with the most left")
        XCTAssertNil(most(choice("week-spent", windows: [weekly(used: 0.95, resetsIn: 6), weekly(used: 0, resetsIn: 6, model: "Fable")])),
                     "A limit every model shares stops a model that has room of its own")

        let unread = AccountChoice(harness: .claudeCode, connection: connection("unread"), snapshot: snapshot("unread", windows: []))
        XCTAssertNil(most(unread))
        XCTAssertEqual(most(unread, choice("half", windows: [weekly(used: 0.5, resetsIn: 6)]), fableSpent)?.usedFraction, 0.3)
    }

    func testATaskMovesOnlyWhenItsCacheIsLostAnywayOrALimitStoppedIt() {
        let hour = AccountRouting.promptCacheLifetime
        let alive = now.addingTimeInterval(10 * 60), expired = now.addingTimeInterval(-60)
        func move(_ state: AccountRouting.MoveState, expires: Date, room: Bool) -> AccountRouting.Move {
            AccountRouting.move(state, cacheExpiresAt: expires, hasRoomElsewhere: room, now: now)
        }
        XCTAssertEqual(hour, 3600)
        XCTAssertEqual(move(.nearlySpent, expires: alive, room: true), .stay, "Its cache lives: it goes on until a limit stops it")
        XCTAssertEqual(move(.nearlySpent, expires: expired, room: true), .move)
        XCTAssertEqual(move(.nearlySpent, expires: expired, room: false), .stay)

        let resetsBefore = AccountRouting.MoveState.stoppedByLimit(resetsAt: alive.addingTimeInterval(-60))
        let resetsAfter = AccountRouting.MoveState.stoppedByLimit(resetsAt: alive.addingTimeInterval(60))
        XCTAssertEqual(move(resetsBefore, expires: alive, room: true), .waitForReset, "The cache is still there at the reset")
        XCTAssertEqual(move(resetsAfter, expires: alive, room: true), .move)
        XCTAssertEqual(move(resetsAfter, expires: expired, room: true), .move)
        XCTAssertEqual(move(resetsAfter, expires: alive, room: false), .waitForReset)
        XCTAssertEqual(move(.stoppedByLimit(resetsAt: nil), expires: alive, room: true), .move)
        XCTAssertEqual(move(.stoppedByLimit(resetsAt: nil), expires: alive, room: false), .stay)
    }

    func testAccountsSharingTheDefaultLoginsHistoryAreInByDefaultAndThePersonDecidesTheRest() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "account-routing-\(UUID().uuidString)")
        roots.append(root)
        let native = root.appending(path: "native")
        try FileManager.default.createDirectory(at: native.appending(path: "projects"), withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("account-routing")))
        let file = root.appending(path: "provider-connections.json")
        let store = ProviderConnectionStore(fileURL: file, defaults: defaults)
        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": native.path]
        func account(_ name: String, harness: HarnessKind = .claudeCode, linked: Bool) throws -> AccountChoice {
            let home = root.appending(path: name)
            try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
            if linked {
                try FileManager.default.createSymbolicLink(at: home.appending(path: "projects"),
                                                           withDestinationURL: native.appending(path: "projects"))
            } else {
                try FileManager.default.createDirectory(at: home.appending(path: "projects"), withIntermediateDirectories: true)
            }
            let connection = ProviderConnection(id: name, name: name, harness: harness, providerID: nil,
                                                homePath: home.path, credentialSelector: nil)
            try store.save(connection)
            return AccountChoice(harness: harness, connection: connection, snapshot: nil)
        }
        let shared = try account("shared", linked: true)
        let separate = try account("separate", linked: false)
        let codex = try account("codex-other", harness: .codex, linked: false)
        XCTAssertTrue(store.isInAutomaticAssignment(AccountChoice(harness: .claudeCode, connection: nil, snapshot: nil)))
        XCTAssertTrue(store.isInAutomaticAssignment(AccountChoice(harness: .codex, connection: nil, snapshot: nil)),
                      "The default login is always in by default")
        XCTAssertTrue(store.isInAutomaticAssignment(shared))
        XCTAssertFalse(store.isInAutomaticAssignment(separate))
        XCTAssertFalse(store.isInAutomaticAssignment(codex), "Another CODEX_HOME keeps its own history")

        store.setInAutomaticAssignment(true, for: codex)
        store.setInAutomaticAssignment(false, for: shared)
        XCTAssertTrue(store.isInAutomaticAssignment(codex))
        XCTAssertFalse(store.isInAutomaticAssignment(shared))
        let reopened = ProviderConnectionStore(defaults: defaults)
        XCTAssertEqual(reopened.automaticAssignment, ["codex-other": true, "shared": false])

        try store.save(ProviderConnection(id: "agy-work", name: "agy-work", harness: .antigravityCLI, providerID: nil,
                                          homePath: nil, credentialSelector: nil))
        defaults.set(["codex-other": true, "shared": false, "agy-work": true, AccountChoice.nativeID(for: .antigravityCLI): true],
                     forKey: ProviderConnectionStore.automaticAssignmentKey)
        let barred = ProviderConnectionStore(fileURL: file, defaults: defaults)
        func signedIn(_ id: String) -> HarnessAccountSnapshot {
            HarnessAccountSnapshot(id: id, harness: .antigravityCLI, providerID: nil, state: .signedIn, accountLabel: "\(id)@example.test",
                                   detail: "", credentialOwner: "", checkedAt: now, usage: [], canLogin: false, canLogout: false)
        }
        barred.publishDefaults([signedIn("antigravity-cli")])
        barred.publish(signedIn("agy-work"), for: try XCTUnwrap(barred.connections(for: .antigravityCLI).first))
        let antigravity = barred.choices(for: [.antigravityCLI])
        XCTAssertEqual(antigravity.filter { $0.snapshot?.state == .signedIn }.count, 2)
        XCTAssertFalse(antigravity.contains(where: barred.isInAutomaticAssignment))
        XCTAssertFalse(barred.offersAutomaticNewTaskAccount(for: .antigravityCLI), "No Automatic to start new tasks on")
        XCTAssertEqual(defaults.dictionary(forKey: ProviderConnectionStore.automaticAssignmentKey) as? [String: Bool],
                       ["codex-other": true, "shared": false], "What was stored for Antigravity CLI is forgotten")
        for choice in antigravity { barred.setInAutomaticAssignment(true, for: choice) }
        XCTAssertFalse(antigravity.contains(where: barred.isInAutomaticAssignment))
        XCTAssertEqual(barred.automaticAssignment, ["codex-other": true, "shared": false])

        store.setInAutomaticAssignment(true, for: shared)
        store.setInAutomaticAssignment(false, for: codex)
        XCTAssertNil(defaults.object(forKey: ProviderConnectionStore.automaticAssignmentKey),
                     "Answers equal to the default leave nothing behind")
    }

    func testThePersonsNewTasksStartOnAutomaticUntilTheyChooseAnAccountOrTurnItOff() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "account-routing-\(UUID().uuidString)")
        roots.append(root)
        let native = root.appending(path: "native")
        try FileManager.default.createDirectory(at: native.appending(path: "projects"), withIntermediateDirectories: true)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("new-task-automatic")))
        let store = ProviderConnectionStore(defaults: defaults)
        store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": native.path]
        let nativeChoice = AccountChoice(harness: .claudeCode, connection: nil, snapshot: nil)
        XCTAssertFalse(store.offersAutomaticNewTaskAccount(for: .claudeCode), "One account: nothing to choose among")

        let home = root.appending(path: "work")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.appending(path: "projects"),
                                                   withDestinationURL: native.appending(path: "projects"))
        let work = ProviderConnection(id: "work", name: "work", harness: .claudeCode, providerID: nil,
                                      homePath: home.path, credentialSelector: nil)
        try store.save(work)
        XCTAssertTrue(store.startsNewTasksAutomatically(for: .claudeCode))
        XCTAssertFalse(store.startsNewTasksAutomatically(for: .codex))

        store.choose(AccountChoice(harness: .claudeCode, connection: work, snapshot: nil))
        XCTAssertFalse(store.startsNewTasksAutomatically(for: .claudeCode), "The account the person chose stands")
        XCTAssertEqual(store.selection[.claudeCode], "work")
        XCTAssertFalse(ProviderConnectionStore(defaults: defaults).startsNewTasksAutomatically(for: .claudeCode),
                       "The choice is remembered")
        store.chooseAutomaticNewTaskAccount(for: .claudeCode)
        XCTAssertTrue(store.startsNewTasksAutomatically(for: .claudeCode))
        XCTAssertNil(defaults.object(forKey: ProviderConnectionStore.chosenNewTaskAccountsKey))

        store.choose(nativeChoice)
        store.setPicksNewTaskAccount(false)
        XCTAssertFalse(store.offersAutomaticNewTaskAccount(for: .claudeCode))
        store.choose(AccountChoice(harness: .claudeCode, connection: work, snapshot: nil))
        XCTAssertEqual(defaults.object(forKey: ProviderConnectionStore.picksNewTaskAccountKey) as? Bool, false)
        XCTAssertNil(defaults.object(forKey: ProviderConnectionStore.chosenNewTaskAccountsKey),
                     "Off keeps only the setting: no account chosen instead of Automatic")
        store.setPicksNewTaskAccount(true)
        XCTAssertTrue(store.startsNewTasksAutomatically(for: .claudeCode))
        XCTAssertNil(defaults.object(forKey: ProviderConnectionStore.picksNewTaskAccountKey))
    }

    private func session(used: Double, resetsIn days: Double? = nil) -> AccountUsageMetric {
        metric("session", label: "5 hour limit", used: used, resetsIn: days ?? 4.5 / 24, minutes: 300)
    }

    private func weekly(used: Double, resetsIn days: Double, model: String? = nil) -> AccountUsageMetric {
        metric("weekly:\(model ?? "")", label: model.map { "\($0) · 7 day limit" } ?? "7 day limit", used: used,
               resetsIn: days, minutes: 10_080, model: model)
    }

    private func pool(_ group: String, used: Double) -> AccountUsageMetric {
        metric("weekly:\(group)", label: "\(group) · 7 day limit", used: used, resetsIn: 6, minutes: 10_080, modelGroup: group)
    }

    private func metric(_ id: String, label: String, used: Double, resetsIn days: Double, minutes: Double,
                        model: String? = nil, modelGroup: String? = nil) -> AccountUsageMetric {
        AccountUsageMetric(id: id, label: label, usedFraction: used, detail: "", resetsAt: now.addingTimeInterval(days * 86_400),
                           evidence: .exactQuota, windowMinutes: minutes, model: model, modelGroup: modelGroup)
    }

    private func connection(_ id: String) -> ProviderConnection {
        ProviderConnection(id: id, name: id, harness: .claudeCode, providerID: nil, homePath: "/tmp/\(id)",
                           credentialSelector: nil)
    }

    private func snapshot(_ id: String, windows: [AccountUsageMetric]) -> HarnessAccountSnapshot {
        HarnessAccountSnapshot(id: id, harness: .claudeCode, providerID: nil, state: .signedIn,
                               accountLabel: "\(id)@example.test", detail: "", credentialOwner: "", checkedAt: now,
                               usage: windows, canLogin: false, canLogout: false)
    }

    private func choice(_ id: String, windows: [AccountUsageMetric]) -> AccountChoice {
        AccountChoice(harness: .claudeCode, connection: connection(id), snapshot: snapshot(id, windows: windows))
    }

    private func candidate(_ choice: AccountChoice, running: Int = 0) -> AccountRouting.Candidate {
        AccountRouting.Candidate(choice: choice, runningTasks: running, isNewTaskAccount: false)
    }
}

extension HarnessAccountSnapshot {
    static func exhaustedPlan(for task: SessionRecord, model: String? = nil) -> Self {
        let window = AccountUsageMetric(id: "weekly", label: "Weekly", usedFraction: 1, detail: "",
            resetsAt: Date().addingTimeInterval(3600), evidence: .exactQuota, model: model)
        return Self(id: task.connection?.id ?? task.harness.rawValue, harness: task.harness, providerID: nil,
            state: .signedIn, accountLabel: "work@example.test", detail: "", credentialOwner: "", checkedAt: Date(),
            usage: [window], canLogin: false, canLogout: false)
    }
}
