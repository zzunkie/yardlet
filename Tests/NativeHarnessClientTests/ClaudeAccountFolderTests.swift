import XCTest
@testable import NativeHarnessClient

@MainActor final class ClaudeAccountFolderTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
        super.tearDown()
    }

    func testUsageRowsKeepEachWindowAndModelLimit() throws {
        let response = try json(#"""
        {"rate_limits_available":true,"rate_limits":{"five_hour":{"utilization":3},"limits":[
          {"kind":"session","group":"session","percent":2,"resets_at":"2026-10-06T18:00:00.123456+00:00"},
          {"kind":"weekly_all","group":"weekly","percent":95,"resets_at":"2026-10-12T05:00:00+00:00"},
          {"kind":"weekly_scoped","group":"weekly","percent":3,"scope":{"model":{"id":null,"display_name":"Fable"}}},
          {"kind":"spend","group":"monthly","percent":10}]}}
        """#)
        let usage = try XCTUnwrap(ClaudeUsageProbe.usage(from: response))
        XCTAssertEqual(usage.map(\.label), [
            HarnessAccountBroker.usageWindowLabel(minutes: 300, fallback: ""),
            HarnessAccountBroker.usageWindowLabel(minutes: 10_080, fallback: ""),
            "Fable · " + HarnessAccountBroker.usageWindowLabel(minutes: 10_080, fallback: "")
        ], "The newer rows win and an unknown window is not shown as a plan limit")
        XCTAssertEqual(usage.map(\.usedFraction), [0.02, 0.95, 0.03])
        XCTAssertEqual(try XCTUnwrap(usage[0].resetsAt).timeIntervalSince1970, 1_791_309_600.123456, accuracy: 0.001)
        XCTAssertEqual(usage[1].resetsAt, Date(timeIntervalSince1970: 1_791_781_200))
        XCTAssertNil(usage[2].resetsAt)
        XCTAssertTrue(usage.allSatisfy { $0.evidence == .exactQuota })
    }

    func testOlderUsageObjectsAndLoginsWithoutPlanLimits() throws {
        let older = try json(#"""
        {"rate_limits":{"five_hour":{"utilization":40,"resets_at":null},"seven_day":{"utilization":100},
          "model_scoped":[{"display_name":"Fable","utilization":7}]}}
        """#)
        XCTAssertEqual(ClaudeUsageProbe.usage(from: older)?.map(\.usedFraction), [0.4, 1, 0.07])
        XCTAssertNil(ClaudeUsageProbe.usage(from: try json(#"{"rate_limits_available":false,"rate_limits":null}"#)))
        XCTAssertNil(ClaudeUsageProbe.usage(from: nil))
    }

    func testUsageProbeAsksTheCLIFromAPrivateFolderWithoutAModelRequest() async throws {
        let root = try directory()
        let record = root.appending(path: "record")
        let cli = try script(root, """
        printf '%s|%s|%s\\n' "$PWD" "${CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC-unset}" "$*" > "$PROBE_RECORD"
        read first; read second
        printf '%s\\n%s\\n' "$first" "$second" >> "$PROBE_RECORD"
        echo '{"type":"control_response","response":{"subtype":"success","request_id":"init","response":{}}}'
        echo '{"type":"control_response","response":{"subtype":"success","request_id":"usage","response":{"rate_limits_available":true,"rate_limits":{"seven_day":{"utilization":25}}}}}'
        sleep 30
        """)
        let reading = await ClaudeUsageProbe.read(executableURL: cli, environment: [
            "PROBE_RECORD": record.path, "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"])
        guard case let .limits(usage) = reading else { return XCTFail("Expected subscription limits") }
        XCTAssertEqual(usage.map(\.usedFraction), [0.25])
        let lines = try String(contentsOf: record, encoding: .utf8).split(separator: "\n").map(String.init)
        let fields = lines[0].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        XCTAssertTrue(fields[0].contains("Yardlet-ClaudeUsage-"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fields[0]), "The private folder is removed")
        XCTAssertEqual(fields[1], "unset")
        XCTAssertTrue(fields[2].contains("--strict-mcp-config"))
        XCTAssertEqual(lines.dropFirst().map { try? json($0)["request"]?["subtype"]?.stringValue }, ["initialize", "get_usage"])
    }

    func testOnlyAccountsSharingTheConversationFolderCanTakeOverATask() throws {
        let shared = try directory()
        let projects = shared.appending(path: "projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let first = try account(linkingTo: projects), second = try account(linkingTo: projects)
        let separate = try directory()
        try FileManager.default.createDirectory(at: separate.appending(path: "projects"), withIntermediateDirectories: true)
        let missing = try directory()
        let session = SessionRecord(harness: .claudeCode, workspaceURL: shared,
            runtimeExecutableURL: URL(filePath: "/tmp/claude"), title: "Task", connection: connection(first))

        XCTAssertTrue(ClaudeConversationStorage.isShared(connection(first), connection(second)))
        XCTAssertTrue(ClaudeConversationStorage.isShared(connection(shared), connection(second)),
            "The folder that owns the history shares it with every account linked to it")
        XCTAssertFalse(ClaudeConversationStorage.isShared(connection(first), connection(separate)))
        XCTAssertFalse(ClaudeConversationStorage.isShared(connection(missing), connection(missing)))
        XCTAssertTrue(TaskAccountSwitch.allows(connection(second), for: session))
        XCTAssertFalse(TaskAccountSwitch.allows(connection(first), for: session))
        XCTAssertTrue(TaskAccountSwitch.allows(TaskAccountSwitch.defaultClaudeCode, for: session,
                                               environment: ["CLAUDE_CONFIG_DIR": shared.path]))
        XCTAssertFalse(TaskAccountSwitch.allows(TaskAccountSwitch.defaultClaudeCode, for: session,
                                                environment: ["CLAUDE_CONFIG_DIR": separate.path]))
        var onDefault = session
        onDefault.connection = nil
        XCTAssertFalse(TaskAccountSwitch.allows(TaskAccountSwitch.defaultClaudeCode, for: onDefault,
                                                environment: ["CLAUDE_CONFIG_DIR": shared.path]))
        XCTAssertTrue(TaskAccountSwitch.allows(connection(second), for: onDefault,
                                               environment: ["CLAUDE_CONFIG_DIR": shared.path]))
        XCTAssertFalse(TaskAccountSwitch.allows(connection(separate), for: session))
        XCTAssertFalse(TaskAccountSwitch.allows(ProviderConnection(id: "pi", name: "Pi", harness: .pi, providerID: nil,
            homePath: second.path, credentialSelector: nil), for: session))
    }

    func testSwitchingToTheDefaultClaudeLoginUsesItsEnvironmentAndHandlesRemovedAccounts() async throws {
        let shared = try directory()
        let projects = shared.appending(path: "projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let saved = try account(linkingTo: projects, signedIn: true)
        let removed = try account(linkingTo: projects, signedIn: true)
        let separate = try directory()
        try FileManager.default.createDirectory(at: separate.appending(path: "projects"), withIntermediateDirectories: true)
        let envLog = shared.appending(path: "auth-env.log")
        let cli = try script(shared, """
        [ "$DISABLE_AUTOUPDATER" = 1 ] || exit 8
        if [ "$1" = "auth" ]; then
          printf '%s|%s\\n' "${CLAUDE_CONFIG_DIR-unset}" "${YARDLET_ACCOUNT_ENVIRONMENT-unset}" >> "\(envLog.path)"
          if [ "${YARDLET_ACCOUNT_ENVIRONMENT-}" = "isolated" ]; then dir="$CLAUDE_CONFIG_DIR"; else dir="\(shared.path)"; fi
          if [ -f "$dir/.signed-in" ]; then echo '{"loggedIn":true}'; else echo '{"loggedIn":false}'; fi
        fi
        """)
        try Data().write(to: shared.appending(path: ".signed-in"))

        let connections = ProviderConnectionStore()
        connections.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": shared.path]
        try connections.save(connection(saved))
        try connections.save(connection(separate))
        connections.publishDefaults([HarnessAccountSnapshot(id: "claude-code", harness: .claudeCode, providerID: nil,
            state: .signedIn, accountLabel: "default@example.test", accountOrganization: "default@example.test's Organization",
            detail: "", credentialOwner: "", checkedAt: Date(), usage: [
                AccountUsageMetric(id: "session", label: "5 hour limit", usedFraction: 0.1, detail: "90% remaining",
                                   resetsAt: nil, evidence: .exactQuota)
            ], canLogin: false, canLogout: true)])
        connections.publish(HarnessAccountSnapshot(id: saved.lastPathComponent, harness: .claudeCode, providerID: nil,
            state: .signedIn, accountLabel: "saved@example.test", detail: "", credentialOwner: "", checkedAt: Date(),
            usage: [
                AccountUsageMetric(id: "session", label: "5 hour limit", usedFraction: 0.6, detail: "40% remaining",
                                   resetsAt: nil, evidence: .exactQuota)
            ], canLogin: false, canLogout: true), for: connection(saved))
        connections.publish(HarnessAccountSnapshot(id: separate.lastPathComponent, harness: .claudeCode, providerID: nil,
            state: .signedIn, accountLabel: "separate@example.test", detail: "", credentialOwner: "", checkedAt: Date(),
            usage: [], canLogin: false, canLogout: true), for: connection(separate))

        let adapters = AdapterLog()
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false),
            registry: HarnessRegistry { kind, _ in adapters.make(kind) }, connections: connections,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }

        let separateTask = SessionRecord(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli,
            title: "Separate", providerSessionID: UUID().uuidString.lowercased(), connection: connection(separate))
        let separateChoices = AccountListProjection.choices(.switchTask(separateTask), store: connections)
        XCTAssertFalse(separateChoices.contains { $0.connection == nil })
        XCTAssertTrue(connections.taskMoveTargets(for: connection(separate)).isEmpty)

        let created = await model.createSession(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli,
            title: "Saved task", connection: connection(saved))
        let task = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        let providerID = try XCTUnwrap(task.providerSessionID)

        connections.recordSubscriptionPayment(required: true, for: nil)
        await model.switchAccount(to: TaskAccountSwitch.defaultClaudeCode, for: task)
        XCTAssertEqual(model.store.sessions.first?.connection, connection(saved))
        XCTAssertEqual(model.errorBySessionID[task.id], ProviderConnectionError.paymentRequired.localizedDescription)
        let beforeRecovery = await adapters.resumedIDs()
        XCTAssertEqual(beforeRecovery, [])

        connections.recordSubscriptionPayment(required: false, for: nil)
        await model.chooseAccount(TaskAccountSwitch.defaultClaudeCode, for: task)
        let switched = try XCTUnwrap(model.store.sessions.first { $0.id == task.id })
        XCTAssertNil(switched.connection)
        XCTAssertEqual(switched.providerSessionID, providerID)
        XCTAssertNil(model.errorBySessionID[task.id])
        XCTAssertTrue(model.isAttached(task.id))
        let resumed = await adapters.resumedIDs()
        XCTAssertEqual(resumed, [providerID])
        let envLines = try String(contentsOf: envLog, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertFalse(envLines.isEmpty)
        XCTAssertTrue(envLines.allSatisfy { $0.hasSuffix("|unset") && !$0.hasPrefix(saved.path + "|") })

        let createdOrphan = await model.createSession(harness: .claudeCode, workspaceURL: shared,
            runtimeExecutableURL: cli, title: "Removed account task", connection: connection(removed))
        let orphaned = try XCTUnwrap(createdOrphan)
        let orphanedID = try XCTUnwrap(orphaned.providerSessionID)
        let mode = AccountListMode.switchTask(orphaned)
        let choices = AccountListProjection.choices(mode, store: connections)
        XCTAssertEqual(choices.map(\.id), [AccountChoice.nativeID(for: .claudeCode), connection(saved).id, connection(removed).id])
        let defaultChoice = try XCTUnwrap(choices.first { $0.connection == nil })
        XCTAssertEqual(defaultChoice.switchTarget, TaskAccountSwitch.defaultClaudeCode)
        XCTAssertTrue(AccountListProjection.canChoose(defaultChoice, mode: mode))
        XCTAssertEqual(AccountListProjection.checkScope(mode, choices: choices).defaults, [.claudeCode])

        await model.chooseAccount(try XCTUnwrap(defaultChoice.switchTarget), for: orphaned)
        let movedOrphan = try XCTUnwrap(model.store.sessions.first { $0.id == orphaned.id })
        XCTAssertNil(movedOrphan.connection)
        XCTAssertEqual(movedOrphan.providerSessionID, orphanedID)
        let allResumed = await adapters.resumedIDs()
        XCTAssertEqual(allResumed, [providerID, orphanedID])
    }

    func testSwitchResumesTheSameSessionOnlyUnderASignedInSharedAccount() async throws {
        let shared = try directory()
        let projects = shared.appending(path: "projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let first = try account(linkingTo: projects, signedIn: true)
        let signedOut = try account(linkingTo: projects, signedIn: false)
        let next = try account(linkingTo: projects, signedIn: true)
        let separate = try directory()
        try FileManager.default.createDirectory(at: separate.appending(path: "projects"), withIntermediateDirectories: true)
        try Data().write(to: separate.appending(path: ".signed-in"))
        let cli = try script(shared, """
        [ "$DISABLE_AUTOUPDATER" = 1 ] || exit 8
        if [ "$1" = "auth" ] && [ -f "$CLAUDE_CONFIG_DIR/.signed-in" ]; then echo '{"loggedIn":true}'; else echo '{"loggedIn":false}'; fi
        """)
        let adapters = AdapterLog()
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false),
            registry: HarnessRegistry { kind, _ in adapters.make(kind) }, restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        let created = await model.createSession(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli,
            title: "Task", connection: connection(first))
        let task = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        let providerID = try XCTUnwrap(task.providerSessionID)
        model.composerDrafts.tasks.draft(for: task.id).text = "Keep my draft"

        await model.switchAccount(to: connection(separate), for: task)
        XCTAssertEqual(model.store.sessions.first?.connection, connection(first), "Another history folder is refused")
        XCTAssertNil(model.errorBySessionID[task.id])

        await model.switchAccount(to: connection(next), for: task)
        let switched = try XCTUnwrap(model.store.sessions.first)
        XCTAssertNil(model.errorBySessionID[task.id])
        XCTAssertEqual(switched.connection, connection(next))
        XCTAssertEqual(switched.providerSessionID, providerID)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: task.id).text, "Keep my draft")
        let resumed = await adapters.resumedIDs()
        XCTAssertEqual(resumed, [providerID], "The task reattaches to its own session under the new account")

        await model.switchAccount(to: connection(signedOut), for: switched)
        XCTAssertEqual(model.store.sessions.first?.connection, connection(next))
        XCTAssertEqual(model.errorBySessionID[task.id], ProviderConnectionError.signedOut.localizedDescription)
        let afterRefusal = await adapters.resumedIDs()
        XCTAssertEqual(afterRefusal, [providerID], "A refused switch leaves the attached session alone")

        await adapters.emit(.assistantDelta("Done"), in: task.id)
        try await waitUntil { model.transcriptBySessionID[task.id]?.isEmpty == false }
        let draft = model.composerDrafts.tasks.draft(for: task.id)
        XCTAssertNil(draft.notice)
        await model.chooseAccount(connection(signedOut), for: switched)
        XCTAssertEqual(model.store.sessions.first?.connection, connection(next))
        XCTAssertEqual(draft.notice, ProviderConnectionError.signedOut.localizedDescription, "The person is told why")
        XCTAssertEqual(draft.text, "Keep my draft")
        await model.chooseAccount(connection(next), for: switched)
        XCTAssertNil(draft.notice, "The next choice takes the old reason away")

        func turn(_ status: SessionStatus) async throws {
            await adapters.emit(.sessionStatusChanged(status), in: task.id)
            try await waitUntil { model.store.sessions.first?.status == status }
        }
        try await turn(.running)
        await model.chooseAccount(connection(first), for: switched)
        XCTAssertEqual(model.accountSwitchesAfterTurn[task.id], connection(first))
        model.cancelAccountSwitchAfterTurn(for: task.id)
        try await turn(.ready)
        XCTAssertEqual(model.store.sessions.first?.connection, connection(next), "A cancelled choice leaves the task")

        try await turn(.running)
        await model.chooseAccount(connection(first), for: switched)
        await adapters.emit(.permissionRequested(PermissionRequest(id: "move-ask", title: "Run", detail: nil,
                                                                   command: "make site")), in: task.id)
        try await waitUntil { model.transcriptBySessionID[task.id]?.permissionState(of: "move-ask") == .pending }
        await model.sendPersonsMessage(HarnessUserInput(text: "After the move"), to: switched)
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.state), [.pending], "The message waits for the move")
        XCTAssertEqual(model.transcriptBySessionID[task.id]?.permissionState(of: "move-ask"), .pending,
                       "and leaves the waiting request to be answered")
        await model.respond(to: "move-ask", decision: .allow, in: try XCTUnwrap(model.store.sessions.first))
        try await turn(.waitingForApproval)
        try await turn(.running)
        XCTAssertEqual(model.store.sessions.first?.connection, connection(next), "A turn is not cut off")
        let duringTurn = await adapters.resumedIDs()
        XCTAssertEqual(duringTurn, [providerID])
        await adapters.emit(.sessionStatusChanged(.ready), in: task.id)
        try await waitUntil { await adapters.sent() == [[], [], ["After the move"]] }
        XCTAssertEqual(model.store.sessions.first?.connection, connection(first))
        XCTAssertNil(model.accountSwitchesAfterTurn[task.id])
        let afterTurn = await adapters.resumedIDs()
        XCTAssertEqual(afterTurn, [providerID, providerID], "The task resumes its own session under the account chosen")

        let moved = try XCTUnwrap(model.store.sessions.first)
        await model.chooseAccount(connection(signedOut), for: moved)
        await model.send(HarnessUserInput(text: "Held"), to: moved)
        await adapters.emit(.sessionStatusChanged(.ready), in: task.id)
        try await waitUntil { model.errorBySessionID[task.id] == ProviderConnectionError.signedOut.localizedDescription }
        XCTAssertEqual(model.store.sessions.first?.connection, connection(first))
        XCTAssertTrue(model.followUps.isPaused(task.id))
        XCTAssertEqual(draft.notice, ProviderConnectionError.signedOut.localizedDescription)
        let afterRefusedMove = await adapters.sent()
        XCTAssertEqual(afterRefusedMove, [[], [], ["After the move"]])
    }

    func testAContextLimitRestartsOnlyAnIdleTaskOnItsOwnConversation() async throws {
        let root = try directory()
        let cli = try script(root, "exit 0")
        let adapters = AdapterLog()
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("ContextLimitRestart")))
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false),
            registry: HarnessRegistry { kind, _ in adapters.make(kind) }, preferences: defaults,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        let created = await model.createSession(harness: .claudeCode, workspaceURL: root, runtimeExecutableURL: cli,
                                                title: "Task")
        let task = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        let providerID = try XCTUnwrap(task.providerSessionID)
        let key = ClaudeLaunchOption.contextLimit
        func saved() -> String? { model.store.sessions.first?.providerOptions[key] }
        func current() throws -> SessionRecord { try XCTUnwrap(model.store.sessions.first) }
        func turn(_ status: SessionStatus) async throws {
            await adapters.emit(.sessionStatusChanged(status), in: task.id)
            try await waitUntil { model.store.sessions.first?.status == status }
        }

        XCTAssertEqual(model.composerProviderCapabilities(for: task)?.offersContextLimit, true)
        let sideChat = try await model.store.createSession(harness: .claudeCode, workspaceURL: root,
            runtimeExecutableURL: cli, title: "Side chat", titleOrigin: .automatic, selectsSession: false, isTemporary: true)
        XCTAssertEqual(model.composerProviderCapabilities(for: sideChat)?.offersContextLimit, false)
        try await model.store.discardSession(id: sideChat.id)
        XCTAssertNotEqual(model.composerProviderCapabilities(for: ComposerUnificationFixtures.session(.openCode))?.offersContextLimit, true)

        model.followClaudeContextLimit()
        XCTAssertNil(model.composerProviderCapabilities(for: task)?.defaultContextLimit)
        defaults.set("600000", forKey: ClaudeContextLimitPreference.key)
        try await waitUntil { model.composerProviderCapabilities(for: task)?.defaultContextLimit == 600_000 }
        defaults.set(ClaudeLaunchOption.defaultContextLimit, forKey: ClaudeContextLimitPreference.key)
        try await waitUntil { model.composerProviderCapabilities(for: task)?.defaultContextLimit == nil }
        XCTAssertNil(saved())
        let afterSetting = await adapters.resumedIDs()
        XCTAssertEqual(afterSetting, [])

        await model.setProviderOption(key, value: "123", for: task)
        XCTAssertNil(saved(), "Only a limit the menu offers is kept")
        let notOffered = await adapters.resumedIDs()
        XCTAssertEqual(notOffered, [])

        await model.setProviderOption(key, value: "200000", for: task)
        XCTAssertEqual(saved(), "200000")
        let idle = await adapters.resumedIDs()
        XCTAssertEqual(idle, [providerID])
        let launched = await adapters.launchOptions()
        XCTAssertEqual(launched.last?[key], "200000")
        XCTAssertFalse(try XCTUnwrap(model.composerProviderCapabilities(for: current())).contextLimitAppliesLater)

        try await turn(.running)
        await model.setProviderOption(key, value: ClaudeLaunchOption.defaultContextLimit, for: try current())
        XCTAssertNil(saved(), "Default leaves nothing with the task")
        XCTAssertTrue(try XCTUnwrap(model.composerProviderCapabilities(for: current())).contextLimitAppliesLater)
        let duringTurn = await adapters.resumedIDs()
        XCTAssertEqual(duringTurn, [providerID], "A turn is not cut off")
        try await turn(.ready)
        try await waitUntil { await adapters.resumedIDs().count == 2 }
        try await waitUntil { !model.switchingAccounts.contains(task.id) }
        let afterTurn = await adapters.launchOptions()
        XCTAssertNil(afterTurn.last?[key])
        XCTAssertFalse(try XCTUnwrap(model.composerProviderCapabilities(for: current())).contextLimitAppliesLater)

        try await turn(.running)
        await model.setProviderOption(key, value: "400000", for: try current())
        await model.setProviderOption(key, value: ClaudeLaunchOption.defaultContextLimit, for: try current())
        XCTAssertFalse(try XCTUnwrap(model.composerProviderCapabilities(for: current())).contextLimitAppliesLater)
        try await turn(.ready)
        await model.restartForContextLimit(task.id)
        let takenBack = await adapters.resumedIDs()
        XCTAssertEqual(takenBack.count, 2, "The runtime already has what is chosen")
        let sent = await adapters.sent()
        XCTAssertEqual(sent.joined().count, 0)

        let underLimit = HarnessProtocolUsage(inputTokens: nil, cachedInputTokens: nil, outputTokens: nil,
            reasoningTokens: nil, totalCostUSD: nil, contextWindowTokens: 200_000, contextUsedTokens: 50_000,
            extensionValues: [:], contextBreakdown: HarnessContextBreakdown(categories: [], windowTokens: 200_000,
                autoCompactThresholdTokens: 167_000, isAutoCompactEnabled: true, autoCompactSource: "env"),
            contextWindowModel: "claude-opus-5-5")
        let turnResult = HarnessProtocolUsage(inputTokens: nil, cachedInputTokens: nil, outputTokens: 7,
            reasoningTokens: nil, totalCostUSD: nil, contextWindowTokens: 1_000_000, contextUsedTokens: nil,
            extensionValues: [:])
        await adapters.emit(.usageUpdated(underLimit), in: task.id)
        try await waitUntil { model.providerUsageBySessionID[task.id]?.contextWindowTokens == 200_000 }
        await adapters.emit(.usageUpdated(turnResult), in: task.id)
        try await waitUntil { model.providerUsageBySessionID[task.id]?.outputTokens == 7 }
        XCTAssertEqual(model.providerUsageBySessionID[task.id]?.contextWindowTokens, 200_000)
        XCTAssertNil(model.modelCatalogs.claudeContextWindows["claude-opus-5-5"])

        let bridge = AppModelRemoteBridge(model: model)
        _ = try await bridge.setTaskSetting(taskID: task.id.uuidString, setting: key, value: "400000", confirmed: false).get()
        XCTAssertEqual(saved(), "400000")
    }

    func testMovingAnAccountsTasksKeepsTheirSessionsAndRemovesItOnceAllMoved() async throws {
        let shared = try directory()
        let projects = shared.appending(path: "projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let owner = #"{"loggedIn":true,"authMethod":"claude.ai","email":"owner@example.test","orgId":"personal","orgName":"owner@example.test's Organization"}"#
        let old = try account(linkingTo: projects, login: owner)
        let new = try account(linkingTo: projects, login: #"{"loggedIn":true,"authMethod":"claude.ai","email":"new@example.test","orgId":"team","orgName":"Example Team"}"#)
        let inactive = try account(linkingTo: projects, login: owner), out = try account(linkingTo: projects, login: owner)
        let team = try account(linkingTo: projects,
            login: #"{"loggedIn":true,"authMethod":"claude.ai","email":"owner@example.test","orgId":"team","orgName":"Example Team"}"#)
        let impostor = try account(linkingTo: projects, login: #"{"loggedIn":true,"authMethod":"claude.ai","email":"other@example.test","orgId":"other"}"#)
        let separate = try directory()
        try FileManager.default.createDirectory(at: separate.appending(path: "projects"), withIntermediateDirectories: true)
        try Data(owner.utf8).write(to: separate.appending(path: ".signed-in"))
        let cli = try script(shared, """
        if [ "$1" = "auth" ] && [ -f "$CLAUDE_CONFIG_DIR/.signed-in" ]; then cat "$CLAUDE_CONFIG_DIR/.signed-in"; else echo '{"loggedIn":false}'; fi
        """)
        let connections = ProviderConnectionStore()
        connections.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": shared.path]
        for (home, organization) in [(old, "owner@example.test's Organization"), (new, "Example Team"),
                                     (team, "Example Team"), (impostor, "owner@example.test's Organization"),
                                     (inactive, "Example Team"), (out, "Example Team"), (separate, "Example Team")] {
            try connections.save(connection(home))
            connections.publish(HarnessAccountSnapshot(id: home.lastPathComponent, harness: .claudeCode, providerID: nil,
                state: home == out ? .signedOut : .signedIn, accountLabel: home == new ? "new@example.test" : "owner@example.test",
                accountOrganization: organization, detail: "",
                credentialOwner: "", checkedAt: Date(), usage: [], canLogin: false, canLogout: true), for: connection(home))
        }
        connections.recordSubscriptionPayment(required: true, for: connection(inactive))
        XCTAssertEqual(connections.taskMoveTargets(for: connection(old)), [connection(impostor), connection(new), connection(team)],
            "Same login first, then other active accounts sharing the same history")

        func record(_ title: String, on home: URL) -> SessionRecord {
            SessionRecord(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli, title: title,
                providerSessionID: UUID().uuidString.lowercased(), connection: connection(home))
        }
        let detached = record("Detached", on: old), archived = record("Archived", on: old)
        let working = record("Working", on: old), teamTask = record("Team", on: team)
        let repository = InMemorySessionRepository(sessions: [detached, archived, working, teamTask])
        try await repository.archive(id: archived.id)
        let store = SessionStore(repository: repository)
        try await store.restore()
        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        runtime.select(cli, for: .claudeCode)
        let adapters = AdapterLog()
        let model = AppModel(store: store, runtimeSelections: runtime,
            registry: HarnessRegistry { kind, _ in adapters.make(kind) }, connections: connections,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        let created = await model.createSession(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli,
            title: "Attached", connection: connection(old))
        let attached = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        let ownTasks = [attached, detached, archived, working]
        XCTAssertTrue(model.isAttached(attached.id))
        XCTAssertEqual(model.accountTasks(on: connection(old)), AccountTaskCount(listed: 3, archived: 1, working: 0))
        connections.selection[.claudeCode] = connection(old).id
        var destination = ScheduleDestination(harness: .claudeCode)
        destination.accountID = connection(old).id
        model.scheduledTasks.create(ScheduledTask(name: "Nightly", prompt: "Check.",
            trigger: .daily(ScheduleTime(hour: 2, minute: 0)), destination: destination))
        func automaticChoices() -> [String] { model.automaticAssignmentCandidates(harness: .claudeCode, model: nil).map(\.choice.id) }

        await model.moveTasks(from: connection(old), to: connection(impostor))
        XCTAssertNotNil(connections.taskMoves[connection(old).id]?.failure)
        XCTAssertEqual(model.accountTasks(on: connection(old)).total, 4, "Nothing moves to an unexpected login")
        XCTAssertEqual(connections.selection[.claudeCode], connection(old).id, "Nor do new tasks")
        XCTAssertTrue(automaticChoices().contains(connection(old).id))
        XCTAssertEqual(model.scheduledTasks.schedules.first?.destination.accountID, connection(old).id)

        connections.recordSubscriptionPayment(required: true, for: connection(old))
        XCTAssertTrue(connections.taskMoveTargets(for: connection(old)).contains(connection(new)))

        model.taskWaitTiming.moveFallback = testWaitLimit * 2
        model.taskWaitTiming.moveSpacing = testWaitLimit * 2
        try await store.updateSession(id: working.id, status: .running)
        await adapters.emit(.sessionStatusChanged(.running), in: attached.id)
        try await waitUntil { store.sessions.first { $0.id == attached.id }?.status == .running }
        let move = Task { await model.moveTasks(from: connection(old), to: connection(new)) }
        try await waitUntil { connections.taskMoves[connection(old).id]?.waiting == 2 }
        XCTAssertEqual(store.sessions.first { $0.id == working.id }?.connection, connection(old), "A turn is not cut off")
        XCTAssertEqual(connections.selection[.claudeCode], connection(new).id, "New tasks start on the folder they move to")
        XCTAssertFalse(automaticChoices().contains(connection(old).id), "Automatic assignment leaves the account out")
        XCTAssertTrue(automaticChoices().contains(connection(new).id))
        XCTAssertFalse(connections.choices(for: [.claudeCode]).contains { $0.connection == connection(old) })
        guard case let .success(named) = model.requestedAccount(connection(old).id, harness: .claudeCode) else {
            return XCTFail("An agent that names the account gets the folder its tasks move to")
        }
        XCTAssertEqual(named.connection, connection(new))
        let started = await model.createSession(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli,
            title: "Started", connection: connection(old))
        XCTAssertEqual(started?.connection, connection(new), "A task started on the account starts on the target")
        XCTAssertEqual(model.scheduledTasks.schedules.first?.destination.accountID, connection(new).id)
        XCTAssertEqual(store.archivedSessions?.first { $0.id == archived.id }?.session.connection, connection(new))
        let archivedNow = try await repository.loadArchivedSessions()
        XCTAssertEqual(archivedNow.map(\.session.connection), [connection(new)],
            "The archived task stays archived, with its new binding saved")
        XCTAssertTrue(connections.connections.contains(connection(old)), "The account stays until every task moved")

        try await store.updateSession(id: working.id, status: .ready)
        await adapters.emit(.sessionStatusChanged(.ready), in: attached.id)
        try await waitUntil { !connections.connections.contains(connection(old)) }
        await move.value
        XCTAssertFalse(connections.connections.contains(connection(old)))
        XCTAssertNil(connections.taskMoves[connection(old).id])
        XCTAssertEqual(connections.selection[.claudeCode], connection(new).id, "New tasks start on the folder they moved to")
        let moved = store.sessions + (store.archivedSessions ?? []).map(\.session)
        for task in ownTasks {
            let now = try XCTUnwrap(moved.first { $0.id == task.id })
            XCTAssertEqual(now.connection, connection(new), task.title)
            XCTAssertEqual(now.providerSessionID, task.providerSessionID, task.title)
            XCTAssertEqual(now.environmentScope, task.environmentScope, task.title)
        }
        XCTAssertEqual(moved.first { $0.id == teamTask.id }?.connection, connection(team))
        let resumed = await adapters.resumedIDs()
        XCTAssertEqual(resumed, [try XCTUnwrap(attached.providerSessionID)], "Only the task that had a runtime starts one again")
        XCTAssertTrue(model.isAttached(attached.id))
        XCTAssertFalse(model.isAttached(detached.id))
    }

    func testAMoveAQuitCutOffGoesOnAtTheNextLaunch() async throws {
        let shared = try directory()
        let projects = shared.appending(path: "projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let owner = #"{"loggedIn":true,"authMethod":"claude.ai","email":"owner@example.test","orgId":"personal","orgName":"owner@example.test's Organization"}"#
        let old = try account(linkingTo: projects, login: owner), new = try account(linkingTo: projects, login: owner)
        let cli = try script(shared, """
        if [ "$1" = "auth" ] && [ -f "$CLAUDE_CONFIG_DIR/.signed-in" ]; then cat "$CLAUDE_CONFIG_DIR/.signed-in"; else echo '{"loggedIn":false}'; fi
        """)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("account-task-moves")))
        func launchConnections() -> ProviderConnectionStore {
            ProviderConnectionStore(fileURL: shared.appending(path: "provider-connections.json"),
                snapshotCacheURL: shared.appending(path: "account-snapshots.json"), defaults: defaults)
        }
        let connections = launchConnections()
        for home in [old, new] {
            try connections.save(connection(home))
            connections.publish(HarnessAccountSnapshot(id: home.lastPathComponent, harness: .claudeCode, providerID: nil,
                state: .signedIn, accountLabel: "owner@example.test", accountOrganization: "owner@example.test's Organization",
                detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: false, canLogout: true),
                for: connection(home))
        }
        let working = SessionRecord(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli, title: "Working",
            providerSessionID: UUID().uuidString.lowercased(), connection: connection(old))
        let repository = InMemorySessionRepository(sessions: [working])
        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        runtime.select(cli, for: .claudeCode)
        func launch(_ connections: ProviderConnectionStore) async throws -> AppModel {
            let store = SessionStore(repository: repository)
            try await store.restore()
            let model = AppModel(store: store, runtimeSelections: runtime,
                registry: HarnessRegistry { kind, _ in AdapterLog().make(kind) }, connections: connections,
                restoresIndexOnLaunch: false)
            addTeardownBlock { await model.shutdown() }
            return model
        }

        let first = try await launch(connections)
        try await first.store.updateSession(id: working.id, status: .running)
        let move = Task { await first.moveTasks(from: connection(old), to: connection(new)) }
        try await waitUntil { connections.taskMoves[connection(old).id]?.waiting == 1 }
        move.cancel()
        await move.value
        await first.shutdown()

        let saved = try await repository.loadSessions()
        var ended = try XCTUnwrap(saved.first { $0.id == working.id })
        ended.status = .ready
        try await repository.upsert(ended)
        let relaunched = launchConnections()
        XCTAssertTrue(relaunched.isMovingAway(connection(old)))
        XCTAssertEqual(relaunched.startConnection(connection(old)), connection(new))
        XCTAssertFalse(relaunched.choices(for: [.claudeCode]).contains { $0.connection == connection(old) },
            "The account takes no new task before the move goes on")
        let second = try await launch(relaunched)
        await relaunched.inspectRegistrations(for: .claudeCode, runtimeSelections: runtime)
        XCTAssertEqual(relaunched.duplicateOwners[connection(old).id], connection(new).id)
        second.continueAccountTaskMoves()
        try await waitUntil { !relaunched.connections.contains(connection(old)) }
        let moved = try XCTUnwrap(second.store.sessions.first { $0.id == working.id })
        XCTAssertEqual(moved.connection, connection(new))
        XCTAssertEqual(moved.providerSessionID, working.providerSessionID)
        XCTAssertNil(defaults.object(forKey: ProviderConnectionStore.taskMovesKey), "A finished move leaves nothing behind")
    }

    func testRemovingASavedClaudeAccountMovesItsTasksAndSchedulesToTheDefaultLoginAcrossRelaunch() async throws {
        let shared = try directory()
        let projects = shared.appending(path: "projects")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let personal = #"{"loggedIn":true,"authMethod":"claude.ai","email":"owner@example.test","orgId":"personal","orgName":"owner@example.test's Organization"}"#
        let wrong = #"{"loggedIn":true,"authMethod":"claude.ai","email":"other@example.test","orgId":"other","orgName":"Other Team"}"#
        let sourceHome = try account(linkingTo: projects, login: personal)
        let teamHome = try account(linkingTo: projects,
            login: #"{"loggedIn":true,"authMethod":"claude.ai","email":"team@example.test","orgId":"team","orgName":"Example Team"}"#)
        let separate = try directory()
        try FileManager.default.createDirectory(at: separate.appending(path: "projects"), withIntermediateDirectories: true)
        try Data(wrong.utf8).write(to: shared.appending(path: ".signed-in"))

        let cli = try script(shared, """
        if [ "$1" = "auth" ]; then
          if [ "${YARDLET_ACCOUNT_ENVIRONMENT-}" = "isolated" ]; then dir="$CLAUDE_CONFIG_DIR"; else dir="\(shared.path)"; fi
          if [ -f "$dir/.signed-in" ]; then cat "$dir/.signed-in"; else echo '{"loggedIn":false}'; fi
        fi
        """)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("claude-default-task-moves")))
        func makeConnections() -> ProviderConnectionStore {
            let store = ProviderConnectionStore(fileURL: shared.appending(path: "provider-connections.json"),
                snapshotCacheURL: shared.appending(path: "account-snapshots.json"), defaults: defaults)
            store.defaultLoginEnvironment = ["CLAUDE_CONFIG_DIR": shared.path]
            return store
        }
        let connections = makeConnections()
        let source = connection(sourceHome), team = connection(teamHome), apart = connection(separate)
        for item in [source, team, apart] { try connections.save(item) }
        connections.publishDefaults([HarnessAccountSnapshot(id: "claude-code", harness: .claudeCode, providerID: nil,
            state: .signedIn, accountLabel: "owner@example.test", accountOrganization: "owner@example.test's Organization",
            detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: false, canLogout: true)])
        connections.publish(HarnessAccountSnapshot(id: source.id, harness: .claudeCode, providerID: nil, state: .signedIn,
            accountLabel: "owner@example.test", accountOrganization: "owner@example.test's Organization",
            detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: false, canLogout: true), for: source)
        connections.publish(HarnessAccountSnapshot(id: team.id, harness: .claudeCode, providerID: nil, state: .signedIn,
            accountLabel: "team@example.test", accountOrganization: "Example Team",
            detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: false, canLogout: true), for: team)
        connections.publish(HarnessAccountSnapshot(id: apart.id, harness: .claudeCode, providerID: nil, state: .signedIn,
            accountLabel: "owner@example.test", accountOrganization: "owner@example.test's Organization",
            detail: "", credentialOwner: "", checkedAt: Date(), usage: [], canLogin: false, canLogout: true), for: apart)

        XCTAssertEqual(connections.taskMoveTargets(for: source), [TaskAccountSwitch.defaultClaudeCode, team])
        XCTAssertFalse(connections.canMoveTasks(from: TaskAccountSwitch.defaultClaudeCode, to: team))
        XCTAssertTrue(connections.taskMoveTargets(for: apart).isEmpty)
        XCTAssertEqual(connections.displayName(of: TaskAccountSwitch.defaultClaudeCode),
                       "owner@example.test (\(L10n.string("Personal")))")

        let idle = SessionRecord(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli, title: "Idle",
            providerSessionID: UUID().uuidString.lowercased(), connection: source)
        let working = SessionRecord(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli, title: "Working",
            providerSessionID: UUID().uuidString.lowercased(), connection: source)
        let archived = SessionRecord(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli, title: "Archived",
            providerSessionID: UUID().uuidString.lowercased(), connection: source)
        let repository = InMemorySessionRepository(sessions: [idle, working, archived])
        try await repository.archive(id: archived.id)
        let runtime = RuntimeSelectionStore(discoversRuntimes: false)
        runtime.select(cli, for: .claudeCode)
        func launch(_ store: ProviderConnectionStore) async throws -> AppModel {
            let sessions = SessionStore(repository: repository)
            try await sessions.restore()
            let model = AppModel(store: sessions, runtimeSelections: runtime,
                registry: HarnessRegistry { kind, _ in AdapterLog().make(kind) }, connections: store,
                restoresIndexOnLaunch: false)
            addTeardownBlock { await model.shutdown() }
            return model
        }

        let first = try await launch(connections)
        connections.selection[.claudeCode] = source.id
        var destination = ScheduleDestination(harness: .claudeCode)
        destination.accountID = source.id
        first.scheduledTasks.create(ScheduledTask(name: "Daily", prompt: "Check.",
            trigger: .daily(ScheduleTime(hour: 9, minute: 0)), destination: destination))

        await first.moveTasks(from: source, to: TaskAccountSwitch.defaultClaudeCode)
        XCTAssertNotNil(connections.taskMoves[source.id]?.failure)
        XCTAssertEqual(first.store.sessions.first { $0.id == idle.id }?.connection, source)
        XCTAssertEqual(first.scheduledTasks.schedules.first?.destination.accountID, source.id)

        try Data(personal.utf8).write(to: shared.appending(path: ".signed-in"))
        first.taskWaitTiming.moveFallback = testWaitLimit * 2
        try await first.store.updateSession(id: working.id, status: .running)
        let move = Task { await first.moveTasks(from: source, to: TaskAccountSwitch.defaultClaudeCode) }
        try await waitUntil { connections.taskMoves[source.id]?.waiting == 1 }
        XCTAssertNil(connections.selection[.claudeCode])
        XCTAssertNil(connections.startConnection(source))
        guard case let .success(named) = first.requestedAccount(source.id, harness: .claudeCode) else {
            return XCTFail("An agent naming the source account gets the default login")
        }
        XCTAssertNil(named.connection)
        XCTAssertEqual(first.scheduledTasks.schedules.first?.destination.accountID,
                       AccountChoice.nativeID(for: .claudeCode))
        XCTAssertNil(first.store.sessions.first { $0.id == idle.id }?.connection)
        XCTAssertNil(first.store.archivedSessions?.first { $0.id == archived.id }?.session.connection)
        XCTAssertEqual(first.store.sessions.first { $0.id == working.id }?.connection, source)

        move.cancel()
        await move.value
        await first.shutdown()

        let saved = try await repository.loadSessions()
        var ended = try XCTUnwrap(saved.first { $0.id == working.id })
        ended.status = .ready
        try await repository.upsert(ended)

        let relaunched = makeConnections()
        XCTAssertTrue(relaunched.isMovingAway(source))
        XCTAssertEqual(relaunched.taskMoves[source.id]?.target, TaskAccountSwitch.defaultClaudeCode)
        XCTAssertNil(relaunched.startConnection(source))
        let second = try await launch(relaunched)
        second.continueAccountTaskMoves()
        try await waitUntil { !relaunched.connections.contains(source) }
        XCTAssertNil(second.store.sessions.first { $0.id == working.id }?.connection)
        XCTAssertEqual(second.store.sessions.first { $0.id == working.id }?.providerSessionID, working.providerSessionID)
        let archivedAfterMove = try await repository.loadArchivedSessions()
        XCTAssertEqual(archivedAfterMove.map(\.session.connection), [nil])
        XCTAssertNil(defaults.object(forKey: ProviderConnectionStore.taskMovesKey))
    }

    func testASignInLetsATaskThatFailedForItGoOnWithoutQuitting() async throws {
        let shared = try directory()
        let cli = try script(shared, "echo '{\"loggedIn\":true}'")
        let connections = ProviderConnectionStore()
        connections.usesFixtureSnapshots = true
        let adapters = AdapterLog()
        let model = AppModel(store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(discoversRuntimes: false),
            registry: HarnessRegistry { kind, _ in adapters.make(kind) }, connections: connections,
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        let created = await model.createSession(harness: .claudeCode, workspaceURL: shared, runtimeExecutableURL: cli,
            title: "Imported")
        let task = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        let providerID = try XCTUnwrap(task.providerSessionID)

        func reading(_ state: AccountAuthState) -> HarnessAccountSnapshot {
            HarnessAccountSnapshot(id: "claudeCode", harness: .claudeCode, providerID: nil, state: state, accountLabel: nil,
                detail: "", credentialOwner: "Claude Code", checkedAt: Date(), usage: [], canLogin: true, canLogout: false)
        }
        connections.publishDefaults([reading(.signedOut)])
        try await waitUntil {
            await adapters.emit(.error(message: "Not logged in · Please run /login", recoverable: true, transient: nil), in: task.id)
            return model.store.sessions.first?.status == .failed
        }
        XCTAssertTrue(model.isAttached(task.id), "The CLI that found no login is still running")

        connections.publishDefaults([reading(.signedIn)])
        try await waitUntil { !model.isAttached(task.id) && model.store.sessions.first?.status == .ready }
        XCTAssertNil(model.errorBySessionID[task.id])
        XCTAssertEqual(model.store.sessions.first?.connection, nil, "Only the process changes: the task keeps its login")

        connections.publishDefaults([reading(.signedOut)])
        var current = try XCTUnwrap(model.store.sessions.first)
        await model.send(HarnessUserInput(text: "Signed out"), to: current)
        XCTAssertEqual(model.errorBySessionID[task.id], ProviderSignIn.prompt)
        var resumed = await adapters.resumedIDs()
        XCTAssertEqual(resumed, [], "A login read as signed out starts no CLI and no turn")

        connections.publishDefaults([reading(.signedIn)])
        try await waitUntil { model.store.sessions.first?.status == .ready }
        current = try XCTUnwrap(model.store.sessions.first)
        await model.send(HarnessUserInput(text: "Signed in"), to: current)
        resumed = await adapters.resumedIDs()
        XCTAssertEqual(resumed, [providerID], "The conversation goes on under its own ID")
    }

    func testLiveAccountFolderReportsUsageAndSharesHistory() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let home = environment["NHC_CLAUDE_ACCOUNT_LIVE"] else {
            throw XCTSkip("Set NHC_CLAUDE_ACCOUNT_LIVE to a signed-in Claude config folder")
        }
        let cli = URL(filePath: NSHomeDirectory()).appending(path: ".local/bin/claude")
        let account = connection(URL(filePath: home))
        let descriptor = try XCTUnwrap(HarnessCatalog.descriptor(for: .claudeCode))
        let snapshot = await HarnessAccountBroker(connection: account).snapshot(for: descriptor, executableURL: cli)
        XCTAssertEqual(snapshot.state, .signedIn, snapshot.detail)
        let quota = snapshot.usage.filter { $0.evidence == .exactQuota }
        XCTAssertFalse(quota.isEmpty, snapshot.usage.map(\.detail).joined(separator: "; "))
        print("Claude account usage:", quota.map { "\($0.label) \($0.detail)" })
        let original = ProviderConnection(id: "native", name: "native", harness: .claudeCode, providerID: nil,
            homePath: NSHomeDirectory() + "/.claude", credentialSelector: nil)
        XCTAssertTrue(ClaudeConversationStorage.isShared(account, original))
        if let session = environment["NHC_CLAUDE_ACCOUNT_LIVE_SESSION"] {
            let transcript = try XCTUnwrap(ClaudeSubagentTranscriptReader(configDirectory: URL(filePath: home))
                .readConversation(sessionID: session))
            XCTAssertFalse(transcript.entries.isEmpty)
        }
    }

    private final class AdapterLog: @unchecked Sendable {
        private let lock = NSLock()
        private var adapters: [RecordingAdapter] = []
        func make(_ kind: HarnessKind) -> any HarnessAdapter {
            let adapter = RecordingAdapter(kind: kind)
            lock.withLock { adapters.append(adapter) }
            return adapter
        }
        func launchOptions() async -> [[String: String]] {
            var result: [[String: String]] = []
            for adapter in lock.withLock({ adapters }) { result += await adapter.launchOptions }
            return result
        }
        func resumedIDs() async -> [String] {
            var result: [String] = []
            for adapter in lock.withLock({ adapters }) { result += await adapter.resumed }
            return result
        }
        func emit(_ payload: HarnessEventPayload, in id: UUID) async {
            for adapter in lock.withLock({ adapters }) { await adapter.emit(payload, in: id) }
        }
        func sent() async -> [[String]] {
            var result: [[String]] = []
            for adapter in lock.withLock({ adapters }) { result.append(await adapter.sent) }
            return result
        }
    }

    private actor RecordingAdapter: HarnessAdapter, HarnessFollowUpQueueing, HarnessLaunchOptionConfiguring {
        nonisolated let kind: HarnessKind
        private(set) var resumed: [String] = []
        private(set) var sent: [String] = []
        private(set) var launchOptions: [[String: String]] = []
        private var streams: [UUID: AsyncStream<HarnessEventEnvelope>.Continuation] = [:]
        init(kind: HarnessKind) { self.kind = kind }

        func setLaunchOptions(_ options: [String: String], for localSessionID: UUID) { launchOptions.append(options) }
        func probeRuntime() async throws -> HarnessRuntimeDescriptor {
            HarnessRuntimeDescriptor(harness: kind, executableURL: URL(filePath: "/tmp/stub"), version: "stub",
                                     capabilities: .unavailable, fingerprint: "stub")
        }
        func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
            HarnessSessionHandle(harness: kind, localSessionID: request.localSessionID,
                                 providerSessionID: UUID().uuidString.lowercased(), workspaceURL: request.workspaceURL)
        }
        func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
            resumed.append(providerSessionID)
            return HarnessSessionHandle(harness: kind, localSessionID: localSessionID, providerSessionID: providerSessionID,
                                        workspaceURL: workspaceURL)
        }
        func send(_ prompt: String, to session: HarnessSessionHandle) async throws { sent.append(prompt) }
        func sendFollowUp(_ input: HarnessUserInput, messageID: String, priority: HarnessFollowUpPriority,
                          to session: HarnessSessionHandle) async throws { sent.append(input.text) }
        func cancelFollowUp(messageID: String, in session: HarnessSessionHandle) async throws -> Bool { true }
        func canSendFollowUpNow(in session: HarnessSessionHandle) async -> Bool { false }
        func sendFollowUpNow(messageID: String, in session: HarnessSessionHandle) async throws -> HarnessFollowUpSendNow? { nil }
        func interrupt(_ session: HarnessSessionHandle) async throws {}
        func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}
        func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
            let (stream, continuation) = AsyncStream.makeStream(of: HarnessEventEnvelope.self)
            streams[session.localSessionID] = continuation
            return stream
        }
        func close(_ session: HarnessSessionHandle) async { streams.removeValue(forKey: session.localSessionID)?.finish() }
        private var sequence: UInt64 = 0
        func emit(_ payload: HarnessEventPayload, in id: UUID) {
            guard let stream = streams[id] else { return }
            sequence += 1
            stream.yield(HarnessEventEnvelope(localSessionID: id, sequence: sequence, payload: payload))
        }
    }

    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "claude-account-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        roots.append(root)
        return root
    }

    private func account(linkingTo projects: URL, signedIn: Bool = false, login: String? = nil) throws -> URL {
        let root = try directory()
        try FileManager.default.createSymbolicLink(at: root.appending(path: "projects"), withDestinationURL: projects)
        if signedIn || login != nil { try Data((login ?? "").utf8).write(to: root.appending(path: ".signed-in")) }
        return root
    }

    private func connection(_ home: URL) -> ProviderConnection {
        ProviderConnection(id: home.lastPathComponent, name: home.lastPathComponent, harness: .claudeCode,
            providerID: nil, homePath: home.path, credentialSelector: nil)
    }

    private func script(_ root: URL, _ body: String) throws -> URL {
        let url = root.appending(path: "claude-\(UUID().uuidString.prefix(6))")
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        return url
    }

    private func json(_ text: String) throws -> JSONValue {
        try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }
}
