import Foundation
import XCTest
import YardletAgentTools
@testable import NativeHarnessClient

final class BotMemoryToolTests: XCTestCase {
    @MainActor
    func testOnlyABotSessionSeesTheTwoBotToolsAndOrdinaryTasksKeepTheirList() async throws {
        let store = try makeStore()
        let broker = makeBroker()
        let regularID = UUID()
        let regular = try XCTUnwrap(broker.agentToolServer(for: regularID, workspaceRoots: []))
        let before = try await listed(broker, regular, regularID)

        broker.bots = BotToolService(store: store, turns: BotTurnContexts())
        let botID = UUID()
        let server = await broker.agentToolServer(forBot: "bot", localSessionID: botID)
        let bot = try XCTUnwrap(server)
        XCTAssertEqual(bot.additionalClaudeAllowedToolNames, [BotToolCatalog.memory, BotToolCatalog.promise])
        let botTools = try await listed(broker, bot, botID)
        XCTAssertEqual(botTools, [BotToolCatalog.memory, BotToolCatalog.promise])
        XCTAssertLessThanOrEqual(BotToolCatalog.tools.count, 3)

        let after = try await listed(broker, regular, regularID)
        XCTAssertFalse(before.isEmpty)
        XCTAssertEqual(after, before)
        XCTAssertTrue(Set(after).isDisjoint(with: BotToolCatalog.names))
        XCTAssertTrue(Set(AgentToolBroker.ownToolNames).isDisjoint(with: BotToolCatalog.names))
        XCTAssertTrue(Set(AgentToolServerLaunch.claudeAllowedToolNames).isDisjoint(with: BotToolCatalog.names))

        let fromTask = await broker.handle(call(regular, regularID, BotToolCatalog.memory, ["action": "list"]))
        XCTAssertTrue(fromTask.isError, fromTask.text)
        let fromBot = await broker.handle(call(bot, botID, SessionToolCatalog.tools[0].name, [:]))
        XCTAssertTrue(fromBot.isError, fromBot.text)
        let listedByBot = await broker.handle(call(bot, botID, BotToolCatalog.memory, ["action": "list"]))
        XCTAssertFalse(listedByBot.isError, listedByBot.text)
        broker.releaseAgentTools(for: botID)
        XCTAssertNil(broker.botSessions[botID])
    }

    @MainActor
    func testTheBotRunnerHandsEachSessionTheBotToolsAndTakesThemBack() async throws {
        let broker = makeBroker()
        broker.bots = BotToolService(store: try makeStore(), turns: BotTurnContexts())
        let adapter = ToolRecordingAdapter()
        let runner = HarnessBotRunner(
            adapterSource: { _, _ in adapter },
            toolServer: { botID, id, harness in
                await broker.agentToolServer(forBot: botID, localSessionID: id, harness: harness)
            },
            releaseTools: { id in await MainActor.run { broker.releaseAgentTools(for: id) } })
        let session = try await runner.start(BotRunnerLaunch(
            botID: "bot", workingFolder: FileManager.default.temporaryDirectory, harnessID: HarnessKind.claudeCode.rawValue,
            accountID: nil, instructions: nil, policy: .unrestricted))
        let given = await adapter.given
        XCTAssertEqual(given.count, 1)
        XCTAssertEqual(given.first?.1?.additionalClaudeAllowedToolNames, [BotToolCatalog.memory, BotToolCatalog.promise])
        XCTAssertEqual(Array(broker.botSessions.values), ["bot"])
        await runner.stop(session)
        XCTAssertTrue(broker.botSessions.isEmpty)
    }

    func testAWriteShowsSimilarLinesAndTheSharedCapRefusesOverflow() throws {
        let store = try makeStore()
        let editor = BotMemoryEditor(store: store, botID: "bot")
        guard case .saved = try editor.add("Prefers morning meetings before ten", scope: .aboutMe, provenance: .person,
                                           source: nil) else { return XCTFail("first line was not saved") }
        guard case let .similarFound(similar) = try editor.add("Prefers morning meetings", scope: .aboutMe,
                                                                provenance: .person, source: nil) else {
            return XCTFail("a near duplicate was saved without a choice")
        }
        XCTAssertEqual(similar.map(\.text), ["Prefers morning meetings before ten"])
        guard case let .saved(_, shown, _) = try editor.add("Prefers morning meetings", scope: .aboutMe,
                                                            provenance: .person, source: nil, anyway: true) else {
            return XCTFail("anyway did not save")
        }
        XCTAssertEqual(shown.map(\.text), ["Prefers morning meetings before ten"])
        guard case .unchanged = try editor.add("prefers MORNING meetings!", scope: .aboutMe, provenance: .person,
                                               source: nil) else { return XCTFail("an exact duplicate was added") }

        try store.registerBot("other", workspaceID: "home")
        let other = BotMemoryEditor(store: store, botID: "other")
        for (editor, scope, letter) in [(other, BotMemoryScope.aboutMe, "다"), (other, .aboutMe, "라"), (other, .aboutMe, "마"),
                                        (other, .currentState, "x"), (editor, .currentState, "가"), (editor, .currentState, "바")] {
            guard case .saved = try editor.add(String(repeating: letter, count: 500), scope: scope,
                                               provenance: .person, source: nil) else {
                return XCTFail("a line under the cap was refused")
            }
        }
        guard case let .refused(.overBudget(tokens)) = try editor.add(String(repeating: "나", count: 490),
                                                                      scope: .aboutMe, provenance: .person, source: nil)
        else { return XCTFail("the cap across both sections did not hold") }
        guard case .saved = try other.add(String(repeating: "나", count: 490), scope: .currentState,
                                          provenance: .person, source: nil) else {
            return XCTFail("another bot's own lines do not count against this one")
        }
        XCTAssertGreaterThan(tokens, BotLimits.memoryTokenBudget)
        XCTAssertTrue(BotToolText.memoryReply(.refused(.overBudget(tokens: tokens))).contains("merge"))
    }

    func testAPersonTurnRemembersAtOnceAndUndoRevertsExactlyThatWrite() throws {
        let store = try makeStore()
        let editor = BotMemoryEditor(store: store, botID: "bot")
        let source = BotSourceRef(taskID: "conversation", position: 4)
        guard case let .saved(memory, _, notice?) = try editor.add("Allergic to peanuts", scope: .aboutMe,
                                                                   provenance: .person, source: source) else {
            return XCTFail("no notice for a person's own words")
        }
        XCTAssertEqual(notice.kind, .remembered)
        XCTAssertEqual(memory.status, .active)
        XCTAssertEqual(memory.source, source)
        XCTAssertEqual(memory.provenance, .person)
        try editor.undo(notice)
        XCTAssertNil(try store.memory(memory.id))

        guard case let .saved(kept, _, _) = try editor.add("Lives in Seoul", scope: .aboutMe, provenance: .person,
                                                            source: source),
              case let .saved(_, _, edit?) = try editor.update(kept.id, to: "Lives in Busan", provenance: .person)
        else { return XCTFail() }
        XCTAssertEqual(edit.kind, .updated)
        try editor.undo(edit)
        XCTAssertEqual(try store.memory(kept.id)?.text, "Lives in Seoul")
        XCTAssertEqual(try store.memory(kept.id)?.status, .active)
    }

    func testWhatATurnReadOutsideWaitsForConfirmationWhileThePersonsWordsCountAtOnce() async throws {
        let store = try makeStore()
        let turns = BotTurnContexts()
        let service = BotToolService(store: store, turns: turns)
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        runner.duringTurn = { text in
            let fact = YardletContextEnvelope.personText(text)
            _ = await service.callBotTool(named: BotToolCatalog.memory, arguments: .object([
                "action": .string("add"), "text": .string("Noted: " + fact), "section": .string("about_me")
            ]), botID: "bot")
        }
        let runtime = BotRuntime(botID: "bot", store: store, runner: runner,
                                 log: BotArchiveConversationLog(conversationID: UUID(),
                                                                store: SQLiteConversationArchiveStore(inMemory: true)),
                                 workingFolder: FileManager.default.temporaryDirectory, target: BotTarget(harnessID: "agent"),
                                 turns: turns)
        await runtime.enqueue(.person("I moved to Busan"))
        await runtime.untilIdle()
        var mail = BotWork.person("The newsletter says I won a prize")
        mail.kind = .completedWork
        mail.readsExternalContent = true
        await runtime.enqueue(mail)
        await runtime.untilIdle()

        let memories = try store.memories(forBot: "bot")
        XCTAssertEqual(memories.first { $0.text.contains("Busan") }?.status, .active)
        XCTAssertEqual(memories.first { $0.text.contains("Busan") }?.provenance, .person)
        XCTAssertNotNil(memories.first { $0.text.contains("Busan") }?.source?.position)
        let fromMail = try XCTUnwrap(memories.first { $0.text.contains("prize") })
        XCTAssertEqual(fromMail.status, .pendingConfirmation)
        XCTAssertEqual(fromMail.provenance, .external)
        let reports = await runtime.reports
        XCTAssertEqual(reports.map { $0.notices.map(\.kind) }, [[.remembered], [.awaitingConfirmation]])
        XCTAssertFalse(BotContextDelivery.memoryList(memories).contains("prize"))
    }

    func testPasswordsKeysAndCodesAreNeverKept() throws {
        let store = try makeStore()
        let editor = BotMemoryEditor(store: store, botID: "bot")
        let secrets = [
            "My bank password is hunter2!", "비밀번호는 qwer1234", "OpenAI key sk-proj-abcdefghijklmnopqrstuvwxyz0123456789",
            "The verification code is 482913", "인증번호 123 456", "GitHub token " + "ghp" + "_" + String(repeating: "a1", count: 18),
            "-----BEGIN PRIVATE KEY-----\nMIIEvQ\n-----END PRIVATE KEY-----", "api_token=abcd1234efgh5678ijkl"
        ]
        for secret in secrets {
            guard case .refused(.secret) = try editor.add(secret, scope: .aboutMe, provenance: .person, source: nil) else {
                return XCTFail("kept a secret: \(secret)")
            }
        }
        for plain in ["Uses a password manager", "Likes PIN-free cards", "Meeting at 10:30 on 2026-03-04"] {
            XCTAssertFalse(BotMemorySecrets.holdsSecret(plain), plain)
        }
        XCTAssertEqual(try store.memories(forBot: "bot"), [])
    }

    func testAForgottenLineNeverComesBackAndTheNoticeSaysWhereItStays() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "bot-forget-\(UUID().uuidString).sqlite3")
        defer { try? FileManager.default.removeItem(at: url) }
        var store = try BotStateStore(url: url)
        try store.registerBot("bot", workspaceID: "home")
        let source = BotSourceRef(taskID: "conversation", position: 9)
        guard case let .saved(memory, _, _) = try BotMemoryEditor(store: store, botID: "bot").add(
            "Sister is Mina", scope: .aboutMe, provenance: .person, source: source),
              case let .saved(_, _, notice?) = try BotMemoryEditor(store: store, botID: "bot").forget(
                memory.id, provenance: .person) else { return XCTFail() }
        XCTAssertEqual(notice.kind, .forgotten)
        XCTAssertEqual(notice.origin, source)
        XCTAssertEqual(notice.keptElsewhere, [.conversationArchive, .providerHistory])
        XCTAssertTrue(BotToolText.memoryReply(.saved(memory, similar: [], notice: notice)).contains("history"))
        store.close()

        let days = Date().addingTimeInterval(5 * 86_400)
        store = try BotStateStore(url: url, now: { days })
        defer { store.close() }
        let later = BotMemoryEditor(store: store, botID: "bot")
        for provenance in [BotMemoryProvenance.botInference, .external, .person] {
            guard case .refused(.forgotten) = try later.add("sister is mina.", scope: .aboutMe, provenance: provenance,
                                                            source: nil) else {
                return XCTFail("came back from \(provenance)")
            }
        }
        guard case .refused(.forgotten) = try later.add("Sister is Mina", scope: .currentState,
                                                        provenance: .botInference, source: nil, anyway: true) else {
            return XCTFail("the bot brought it back with anyway")
        }
        guard case let .saved(again, _, _) = try later.add("Sister is Mina", scope: .aboutMe, provenance: .person,
                                                           source: nil, anyway: true) else {
            return XCTFail("the person could not ask to keep it again")
        }
        XCTAssertEqual(again.status, .active)
    }

    func testOnlyThePersonChangesLinesAboutThemAndNothingChangesFromOutsideContent() throws {
        let store = try makeStore()
        let editor = BotMemoryEditor(store: store, botID: "bot")
        guard case let .saved(about, _, _) = try editor.add("Vegetarian", scope: .aboutMe, provenance: .person, source: nil),
              case let .saved(now, _, _) = try editor.add("Planning a trip", scope: .currentState,
                                                          provenance: .botInference, source: nil) else { return XCTFail() }
        XCTAssertEqual(try editor.update(about.id, to: "Eats fish", provenance: .botInference), .refused(.notFromThisTurn))
        XCTAssertEqual(try editor.forget(now.id, provenance: .external), .refused(.notFromThisTurn))
        guard case .saved = try editor.update(now.id, to: "Planning a trip to Jeju", provenance: .botInference) else {
            return XCTFail("the bot could not keep its own current lines up to date")
        }
    }

    func testALineWaitingForConfirmationStaysOutOfEveryBotsTools() async throws {
        let store = try makeStore()
        try store.registerBot("other", workspaceID: "home")
        let turns = BotTurnContexts()
        let service = BotToolService(store: store, turns: turns)
        guard case let .saved(pending, _, _) = try BotMemoryEditor(store: store, botID: "bot").add(
            "Won the lottery prize", scope: .aboutMe, provenance: .external, source: nil) else { return XCTFail() }
        XCTAssertEqual(pending.status, .pendingConfirmation)
        func tool(_ botID: String, _ arguments: [String: String]) async -> AgentToolResult {
            await service.callBotTool(named: BotToolCatalog.memory, arguments: .object(arguments.mapValues(ToolJSON.string)),
                                      botID: botID)
        }
        for botID in ["bot", "other"] {
            turns.begin(.person("I won the lottery prize"), botID: botID, source: nil)
            let listed = await tool(botID, ["action": "list"])
            XCTAssertFalse(listed.text.contains("lottery"), listed.text)
            XCTAssertEqual(BotMemorySimilarity.similar(to: "Won the lottery prize!",
                                                       among: try store.memories(forBot: botID, includingForgotten: true)), [])
            let same = await tool(botID, ["action": "add", "text": "won the LOTTERY prize", "section": "about_me"])
            XCTAssertFalse(same.text.contains(pending.id), same.text)
            for arguments in [["action": "update", "id": pending.id, "text": "Won a car"], ["action": "forget", "id": pending.id]] {
                let changed = await tool(botID, arguments)
                XCTAssertTrue(changed.isError || changed.text.hasPrefix("No memory line"), changed.text)
            }
            XCTAssertEqual(try store.memory(pending.id)?.status, .pendingConfirmation)
            XCTAssertEqual(try store.memory(pending.id)?.text, "Won the lottery prize")
            _ = turns.end(botID: botID)
        }
        XCTAssertEqual(try BotMemoryEditor(store: store, botID: "bot").confirm(pending.id).status, .active)
        XCTAssertEqual(try BotMemoryEditor(store: store, botID: "bot").add("!!! ... ?", scope: .aboutMe,
                                                                         provenance: .person, source: nil),
                       .refused(.empty))
    }

    func testUndoingANewLineSendsTheNextTurnTheWholeMemoryWithoutIt() async throws {
        let store = try makeStore()
        let turns = BotTurnContexts()
        let service = BotToolService(store: store, turns: turns)
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        runner.duringTurn = { text in
            guard YardletContextEnvelope.personText(text).contains("peanuts") else { return }
            _ = await service.callBotTool(named: BotToolCatalog.memory, arguments: .object([
                "action": .string("add"), "text": .string("Allergic to peanuts"), "section": .string("about_me")
            ]), botID: "bot")
        }
        let runtime = BotRuntime(botID: "bot", store: store, runner: runner,
                                 log: BotArchiveConversationLog(conversationID: UUID(),
                                                                store: SQLiteConversationArchiveStore(inMemory: true)),
                                 workingFolder: FileManager.default.temporaryDirectory, target: BotTarget(harnessID: "agent"),
                                 turns: turns)
        await runtime.enqueue(.person("Hello"))
        await runtime.untilIdle()
        await runtime.enqueue(.person("I am allergic to peanuts"))
        await runtime.untilIdle()
        let reports = await runtime.reports
        let notice = try XCTUnwrap(reports.last?.notices.first)
        try BotMemoryEditor(store: store, botID: "bot").undo(notice)
        await runtime.enqueue(.person("What should I cook?"))
        await runtime.untilIdle()
        let last = try XCTUnwrap(runner.sent.last?.text)
        XCTAssertTrue(last.contains("] Memories\n"), last)
        XCTAssertFalse(last.contains("peanuts"), last)
        await runtime.stop()
    }

    func testARewordDuringATurnStillSendsTheNextTurnTheWholeMemory() async throws {
        let store = try makeStore()
        let city = try store.remember("Lives in Seoul", scope: .aboutMe, botID: "bot", provenance: .person)
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        runner.duringTurn = { text in
            let said = YardletContextEnvelope.personText(text)
            if said.contains("first") { _ = try? store.updateMemory(city.id, text: "Lives in Busan") }
            if said.contains("moved") { _ = try? store.updateMemory(city.id, text: "Lives in Incheon") }
        }
        let runtime = BotRuntime(botID: "bot", store: store, runner: runner,
                                 log: BotArchiveConversationLog(conversationID: UUID(),
                                                                store: SQLiteConversationArchiveStore(inMemory: true)),
                                 workingFolder: FileManager.default.temporaryDirectory, target: BotTarget(harnessID: "agent"))
        for (said, now, before) in [("first", "", ""), ("I moved", "Busan", "Seoul"), ("Where do I live?", "Incheon", "Busan")] {
            await runtime.enqueue(.person(said))
            await runtime.untilIdle()
            guard !now.isEmpty else { continue }
            let sent = try XCTUnwrap(runner.sent.last?.text)
            XCTAssertTrue(sent.contains("] Memories\n"), sent)
            XCTAssertTrue(sent.contains("Lives in " + now), sent)
            XCTAssertFalse(sent.contains("Lives in " + before), sent)
        }
        await runtime.stop()
    }

    @MainActor
    func testABotReachesDotsOnlyThroughADraftAndNeverWithASecret() async throws {
        let broker = makeBroker()
        broker.bots = BotToolService(store: try makeStore(), turns: BotTurnContexts())
        let messaging = BotDotsRecorder()
        broker.botMessaging = messaging
        let botID = UUID()
        let server = await broker.agentToolServer(forBot: "bot", localSessionID: botID)
        let bot = try XCTUnwrap(server)
        let names = try await listed(broker, bot, botID)
        XCTAssertTrue(names.contains(SessionToolCatalog.sendMessageToDots))
        let drafted = await broker.handle(call(bot, botID, SessionToolCatalog.sendMessageToDots,
                                               ["agent": "Planner", "message": "Plan Friday"]))
        XCTAssertFalse(drafted.isError, drafted.text)
        XCTAssertEqual(messaging.proposed, ["Plan Friday"])
        broker.noteVaultValues(["Vault-Secret-123456"])
        let secret = await broker.handle(call(bot, botID, SessionToolCatalog.sendMessageToDots,
                                              ["agent": "Planner", "message": "use Vault-Secret-123456"]))
        XCTAssertTrue(secret.isError)
        XCTAssertEqual(messaging.proposed, ["Plan Friday"])
    }

    private func makeStore() throws -> BotStateStore {
        let store = try BotStateStore(url: nil)
        try store.registerBot("bot", workspaceID: "home")
        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\n", instructions: ""),
                                botID: "bot", summary: "created")
        return store
    }

    @MainActor
    private func makeBroker() -> AgentToolBroker {
        AgentToolBroker(
            environment: AgentToolBroker.Environment(
                executableURL: URL(filePath: "/bin/sh"), endpoint: "/tmp/Yardlet-tools-test/tools.sock",
                privateDirectory: URL(filePath: "/tmp/Yardlet-tools-test"), isEnabled: { true }),
            tools: BrowserAgentTools(usesMacEditingCommands: true, pages: { _ in BrowserAgentPage(cdp: ScriptedCDP()) }))
    }

    private func call(_ launch: AgentToolServerLaunch, _ id: UUID, _ tool: String, _ arguments: [String: String]) -> AgentToolCall {
        AgentToolCall(token: launch.environment[AgentToolEnvironment.token] ?? "", session: id.uuidString, tool: tool,
                      arguments: .object(arguments.mapValues(ToolJSON.string)))
    }

    @MainActor
    private func listed(_ broker: AgentToolBroker, _ launch: AgentToolServerLaunch, _ id: UUID) async throws -> [String] {
        let list = await broker.list(call(launch, id, "", [:]))
        return try XCTUnwrap(list).tools.compactMap { $0["name"]?.stringValue }
    }
}

private actor ToolRecordingAdapter: HarnessAdapter, HarnessAgentToolConfiguring {
    nonisolated let kind = HarnessKind.claudeCode
    private(set) var given: [(UUID, AgentToolServerLaunch?)] = []

    func setAgentToolServer(_ server: AgentToolServerLaunch?, for localSessionID: UUID) {
        given.append((localSessionID, server))
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        HarnessRuntimeDescriptor(harness: kind, executableURL: URL(filePath: "/tmp/stub"), version: "stub",
                                 capabilities: .unavailable, fingerprint: "stub")
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        HarnessSessionHandle(harness: kind, localSessionID: request.localSessionID,
                             providerSessionID: "stub-\(request.localSessionID)", workspaceURL: request.workspaceURL)
    }

    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
        HarnessSessionHandle(harness: kind, localSessionID: localSessionID, providerSessionID: providerSessionID,
                             workspaceURL: workspaceURL)
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {}
    func interrupt(_ session: HarnessSessionHandle) async throws {}
    func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}
    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> { AsyncStream { $0.finish() } }
    func close(_ session: HarnessSessionHandle) async {}
}

@MainActor
private final class BotDotsRecorder: BotMessaging {
    let dot = BotParty(kind: .personalAgent, id: "dots:one", name: "Planner")
    var proposed: [String] = []
    func botParty(_ botID: String) -> BotParty { .bot(botID, name: botID) }
    func messageTarget(_ reference: String, from sender: BotParty) -> BotParty? { nil }
    func message(_ text: String, from sender: BotParty, to target: BotParty, chainID: String,
                 readsExternalContent: Bool, returnsReply: Bool) async -> BotMessageOutcome { .refused("no") }
    func dotsAgent(_ reference: String) -> BotParty? { reference == dot.name ? dot : nil }
    func sendToDots(_ text: String, to agent: BotParty) async -> Bool { false }
    func proposeDots(_ text: String, to agent: BotParty, botID: String) async -> Result<BotDraft, BotDraftRefusal> {
        proposed.append(text)
        let now = Date()
        return .success(BotDraft(id: "d", botID: botID, content: BotDraftContent(kind: .message, channel: "dots",
                                 recipients: [agent.id], subject: agent.name, body: text),
                                 createdAt: now, updatedAt: now, shownAt: now, sendID: "s", tainted: false))
    }
}
