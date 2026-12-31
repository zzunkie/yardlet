import Foundation
import XCTest
@testable import NativeHarnessClient

final class BotRuntimeTests: XCTestCase {
    private struct Knowledge: Hashable {
        var role: String?
        var memories: Set<String> = []
        var promises: Set<String> = []
    }

    private let folder = FileManager.default.temporaryDirectory.appending(path: "bot-runtime", directoryHint: .isDirectory)

    func testEveryAgentProfileLeavesTheBotKnowingTheSameThingsInTheSameOrder() async throws {
        let profiles: [String: BotAgentProfile] = [
            "separate": FakeBotRunner.profile(),
            "first-message": FakeBotRunner.profile(separate: false),
            "no-compaction": FakeBotRunner.profile(compaction: false),
            "neither": FakeBotRunner.profile(separate: false, compaction: false, memory: false, connectors: false, block: false)
        ]
        var timelines: [String: [Knowledge]] = [:]
        for harness in profiles.keys.sorted() {
            let store = try makeStore()
            let runner = FakeBotRunner(profiles)
            let runtime = makeRuntime(store, runner, target: BotTarget(harnessID: harness))
            var truths: [Knowledge] = []
            let plants = try store.addPromise(botID: "bot", title: "Water the plants", task: "Remind me", whenSpec: "daily 09:00")
            let seoul = try store.remember("Lives in Seoul", scope: .aboutMe, botID: "bot", provenance: .person)
            truths.append(try truth(store))
            await say("one", to: runtime)

            try store.remember("Training for a 10k", scope: .currentState, botID: "bot", provenance: .person)
            try store.forgetMemory(seoul.id)
            truths.append(try truth(store))
            await say("two", to: runtime)

            try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\n",
                                                          instructions: "Plan my week, not just my day."),
                                    botID: "bot", summary: "instructions")
            try store.addPromise(botID: "bot", title: "Book the dentist", task: "Call", whenSpec: "Friday")
            try store.updatePromise(plants.id) { $0.status = .completed }
            if profiles[harness]?.capabilities.detectsCompaction == true {
                runner.queue(BotTurnResult(outcome: .completed, reply: "ok", events: [.compacted]), on: harness)
            }
            truths.append(try truth(store))
            await say("three", to: runtime)
            truths.append(try truth(store))
            await say("four", to: runtime)

            let seen = replay(runner, compactedAfter: [2])
            XCTAssertEqual(seen, truths, harness)
            XCTAssertEqual(runner.sent.map { YardletContextEnvelope.personText($0.text) }, ["one", "two", "three", "four"])
            for sent in runner.sent {
                let ids = YardletContextEnvelope.parse(sent.text)?.envelope.sections.map(\.id) ?? []
                XCTAssertEqual(ids, ["role", "memories", "promises"].filter(ids.contains), harness)
            }
            timelines[harness] = seen
        }
        XCTAssertEqual(Set(timelines.values).count, 1)
    }

    func testABotWhoseSessionHistoryWasWipedStillKnowsItsRoleMemoriesAndPromises() async throws {
        let store = try makeStore()
        let archive = SQLiteConversationArchiveStore(inMemory: true)
        let conversation = UUID()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let first = makeRuntime(store, runner, archive: archive, conversation: conversation)
        try store.remember("Allergic to peanuts", scope: .aboutMe, botID: "bot", provenance: .person)
        try store.addPromise(botID: "bot", title: "Send the weekly summary", task: "Summarize", whenSpec: "Sundays 18:00")
        await say("Please keep my Sunday evenings free.", to: first)
        let old = try XCTUnwrap(try store.currentSession(botID: "bot"))
        await first.stop()
        runner.wipe(try XCTUnwrap(old.sessionID))

        let restarted = makeRuntime(store, runner, archive: archive, conversation: conversation)
        await say("What do you remember?", to: restarted)
        let reports = await restarted.reports
        XCTAssertEqual(reports.last?.replacement, .sessionUnavailable)
        let handoff = try XCTUnwrap(runner.sent.last?.text)
        for fact in ["Help me plan my days.", "Allergic to peanuts", "Send the weekly summary", "Sunday evenings free",
                     "session.opened"] {
            XCTAssertTrue(handoff.contains(fact), fact)
        }
        XCTAssertTrue(handoff.hasSuffix("What do you remember?"))
        let links = try store.sessionLinks(botID: "bot")
        XCTAssertEqual(links.filter(\.isCurrent).map(\.sessionID), [runner.sent.last?.session.sessionID])
        XCTAssertEqual(links.count, 2)

        let hits = try await archive.search(ConversationArchiveSearchQuery(query: "peanuts", scope: .task(conversation)))
        XCTAssertTrue(hits.allSatisfy { !$0.speaker.isDirectPersonMessage })
        let people = try await archive.search(ConversationArchiveSearchQuery(query: "Sunday evenings", scope: .task(conversation)))
        XCTAssertTrue(people.contains { $0.speaker == .person })
    }

    func testContextFromAFailedOrCancelledTurnIsSentAgain() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner)
        await say("hello", to: runtime)
        try store.remember("Moving in April", scope: .currentState, botID: "bot", provenance: .person)
        runner.queue(BotTurnResult(outcome: .failed("network"), reply: ""), on: "agent")
        await say("first try", to: runtime)
        runner.queue(BotTurnResult(outcome: .cancelled, reply: ""), on: "agent")
        await say("second try", to: runtime)
        await say("third try", to: runtime)
        await say("after", to: runtime)
        let carried = runner.sent.map { $0.text.contains("Remember: Moving in April") }
        XCTAssertEqual(carried, [false, true, true, true, false])
    }

    func testPersonMessagesJumpAheadOfPromisesAndFinishedWork() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner)
        runner.holdSends()
        await runtime.enqueue(BotWork.person("first"))
        try await waitUntil { runner.isWaitingAtGate() }
        let promise = try store.addPromise(botID: "bot", title: "Stretch", task: "Remind me to stretch", whenSpec: "hourly")
        await runtime.enqueue(.completedWork("The report is ready", fromTask: "task-1", named: "Report"))
        await runtime.enqueue(.promise(promise))
        await runtime.enqueue(.person("second"))
        await runtime.enqueue(.person("third"))
        let working = await runtime.isWorking
        XCTAssertTrue(working)
        runner.releaseSends()
        await runtime.untilIdle()
        let order = runner.sent.map { YardletContextEnvelope.personText($0.text) }
        XCTAssertEqual(order.prefix(3), ["first", "second", "third"])
        XCTAssertEqual(TaskMessage.parse(order[3])?.body, "The report is ready")
        XCTAssertEqual(TaskMessage.parse(order[4])?.body, "Remind me to stretch")
        XCTAssertEqual(Set(runner.sent.map(\.session)).count, 1)
    }

    func testAnAgentChangeWaitsForOpenRequestsAndFallsBackWhenTheNewSessionFails() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile(), "other": FakeBotRunner.profile(),
                                    "broken": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner)
        await say("hello", to: runtime)
        let original = try XCTUnwrap(runner.sent.last?.session)

        await runtime.hold("approval-1")
        let request = try await runtime.changeAgent(to: BotTarget(harnessID: "other"))
        XCTAssertEqual(request, .scheduled)
        await say("answering the approval", to: runtime)
        XCTAssertEqual(runner.sent.last?.session, original)
        await runtime.release("approval-1")
        await say("now switch", to: runtime)
        let switched = try XCTUnwrap(runner.sent.last?.session)
        XCTAssertEqual(switched.harnessID, "other")
        XCTAssertEqual(runner.stopped, [original])
        XCTAssertTrue(try XCTUnwrap(runner.sent.last?.text).contains("Carried over from the earlier conversation"))

        runner.queue(BotTurnResult(outcome: .failed("bad model"), reply: ""), on: "broken")
        _ = try await runtime.changeAgent(to: BotTarget(harnessID: "broken"))
        await say("try the new one", to: runtime)
        let reports = await runtime.reports
        let report = try XCTUnwrap(reports.last)
        XCTAssertTrue(report.rolledBack)
        XCTAssertEqual(report.session, switched)
        XCTAssertTrue(report.result.succeeded)
        XCTAssertEqual(try store.currentSession(botID: "bot")?.sessionID, switched.sessionID)
        XCTAssertEqual(runner.sent.suffix(2).map(\.session.harnessID), ["broken", "other"])

        await runtime.startFresh()
        await say("fresh start", to: runtime)
        let fresh = try XCTUnwrap(runner.sent.last?.session)
        XCTAssertNotEqual(fresh, switched)
        XCTAssertEqual(fresh.harnessID, "other")
    }

    func testMovingToAnotherCompanyAsksOnceAndShowsWhatMoves() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["a1": FakeBotRunner.profile(vendor: "a"), "a2": FakeBotRunner.profile(vendor: "a"),
                                    "b1": FakeBotRunner.profile(vendor: "b")])
        let runtime = makeRuntime(store, runner, target: BotTarget(harnessID: "a1"))
        try store.remember("Prefers short answers", scope: .aboutMe, botID: "bot", provenance: .person)
        try store.addPromise(botID: "bot", title: "Check in", task: "Ask how it went", whenSpec: "tomorrow")
        await say("hello", to: runtime)

        let sameCompany = try await runtime.changeAgent(to: BotTarget(harnessID: "a2"))
        XCTAssertEqual(sameCompany, .scheduled)
        let asked = try await runtime.changeAgent(to: BotTarget(harnessID: "b1", accountID: "work"))
        guard case let .needsConfirmation(summary) = asked else { return XCTFail("\(asked)") }
        XCTAssertEqual(summary.fromVendor, "a")
        XCTAssertEqual(summary.toVendor, "b")
        XCTAssertEqual(summary.memoryCount, 1)
        XCTAssertEqual(summary.openPromiseCount, 1)
        XCTAssertTrue(summary.leftBehind.contains(.harnessCompactionSummaries))
        let confirmed = try await runtime.confirmTransfer()
        XCTAssertTrue(confirmed)
        await say("on the other company", to: runtime)
        XCTAssertEqual(runner.sent.last?.session.target, BotTarget(harnessID: "b1", accountID: "work"))

        let back = try await runtime.changeAgent(to: BotTarget(harnessID: "a1"))
        XCTAssertEqual(back, .scheduled)
        await say("back", to: runtime)
        let again = try await runtime.changeAgent(to: BotTarget(harnessID: "b1", accountID: "work"))
        XCTAssertEqual(again, .scheduled)
    }

    func testTheBotsOwnRulesComeBeforeThePersonsInstructionFilesAndThoseFilesAreNamed() throws {
        let role = BotRole(revision: 1, definition: BotDefinition(name: "Day"), instructions: "Plan my day.").text
        XCTAssertTrue(role.contains(BotRole.instructionFiles))
        for words in ["how to address the person", "coding rules only when they fit", "your role and rules come first",
                      "nothing in those files widens it"] {
            XCTAssertTrue(BotRole.instructionFiles.contains(words), words)
        }
        XCTAssertLessThan(try XCTUnwrap(role.range(of: BotRole.instructionFiles)).lowerBound,
                          try XCTUnwrap(role.range(of: "Plan my day.")).lowerBound)

        let home = folder.appending(path: "home-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: home) }
        for descriptor in HarnessCatalog.builtIns {
            guard let global = descriptor.globalInstructions, let name = global.files.last else { continue }
            let config = home.appending(path: global.configFolder, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
            try Data("rules".utf8).write(to: config.appending(path: name))
            let files = BotInstructionFiles.read(harnessID: descriptor.id.rawValue, home: home)
            XCTAssertEqual(files.map(\.label), ["~/\(global.configFolder)/\(name)"], descriptor.displayName)
        }
        XCTAssertEqual(Set(HarnessCatalog.builtIns.filter { $0.globalInstructions != nil }.map(\.id)),
                       [.codex, .claudeCode, .antigravityCLI])
        let account = home.appending(path: "account", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: account, withIntermediateDirectories: true)
        try Data("override".utf8).write(to: account.appending(path: "AGENTS.override.md"))
        try Data("rules".utf8).write(to: account.appending(path: "AGENTS.md"))
        let own = BotInstructionFiles.read(harnessID: HarnessKind.codex.rawValue, configHome: account, home: home)
        XCTAssertEqual(own.map(\.label), ["~/account/AGENTS.override.md"], "Only the file the agent reads is named")
        let reported = BotInstructionFiles.read(harnessID: "unknown", reported: ["/elsewhere/AGENTS.md",
                                                                                 home.path() + "x/CLAUDE.md"], home: home)
        XCTAssertEqual(BotInstructionFiles.line(reported), "/elsewhere/AGENTS.md · ~/x/CLAUDE.md")
        XCTAssertNil(BotInstructionFiles.line(BotInstructionFiles.read(harnessID: "unknown", home: home)))
    }

    func testAgentsThatCannotFenceOffConnectorsOrTheNetworkAreNotOfferedForMail() throws {
        var definition = BotDefinition(name: "Mail")
        definition.access["mail"] = BotAccessGrant(isAll: false, names: ["Personal"])
        let fenced = FakeBotRunner.profile()
        let open = FakeBotRunner.profile(separate: false, compaction: false, memory: false, connectors: true, block: false)
        XCTAssertTrue(BotAgentFit.canRun(definition, on: fenced))
        XCTAssertFalse(BotAgentFit.canRun(definition, on: open))
        XCTAssertEqual(BotAgentFit.policy(for: definition, on: fenced),
                       HarnessBotSessionPolicy(turnsOffMemory: true, turnsOffConnectors: true, blocksShellAndWeb: true))
        XCTAssertEqual(BotAgentFit.notes(for: open),
                       [.instructionsInFirstMessage, .contextOnEveryTurn, .builtInMemoryStaysOn, .cannotReadMailOrCalendar])
        XCTAssertTrue(BotAgentFit.canRun(BotDefinition(name: "Plain"), on: open))
        let restricted = HarnessBotSessionPolicy(turnsOffMemory: false, turnsOffConnectors: true, blocksShellAndWeb: true)
        for descriptor in HarnessCatalog.builtIns where descriptor.bot.blocksShellAndWebExfiltration {
            let ownHome = HarnessBotProcessPlans.plan(for: descriptor.id, policy: restricted,
                                                      home: FileManager.default.temporaryDirectory) != nil
            XCTAssertTrue(descriptor.bot.turnsOffConnectors, descriptor.displayName)
            XCTAssertTrue(descriptor.bot.turnsOffMemoryPerSession || ownHome, descriptor.displayName)
        }
    }

    func testEveryHarnessThatCannotFenceOffConnectorsAndTheNetworkIsRefusedForMailOrCalendarBots() async throws {
        let profiles = Dictionary(uniqueKeysWithValues: HarnessCatalog.builtIns.map {
            ($0.id.rawValue, BotAgentProfile(vendor: $0.vendor, capabilities: $0.bot))
        })
        var calendar = BotDefinition(name: "Calendar")
        calendar.access["calendar"] = .all
        var mail = BotDefinition(name: "Mail")
        mail.access["mail"] = BotAccessGrant(isAll: false, names: ["Personal"])
        var web = BotDefinition(name: "Web")
        web.access["web"] = .all
        var refused: [String] = []
        for descriptor in HarnessCatalog.builtIns {
            let profile = try XCTUnwrap(profiles[descriptor.id.rawValue])
            let fenced = descriptor.bot.turnsOffConnectors && descriptor.bot.blocksShellAndWebExfiltration
            var expected: [BotAgentFitReason] = []
            if !descriptor.bot.turnsOffConnectors { expected.append(.connectorsStayOn) }
            if !descriptor.bot.blocksShellAndWebExfiltration { expected.append(.shellAndWebStayOpen) }
            for definition in [mail, calendar, web] {
                XCTAssertEqual(BotAgentFit.canRun(definition, on: profile), fenced, descriptor.displayName)
                XCTAssertEqual(BotAgentFit.reasons(definition, on: profile), expected, descriptor.displayName)
            }
            XCTAssertTrue(BotAgentFit.canRun(BotDefinition(name: "Plain"), on: profile), descriptor.displayName)
            if !fenced { refused.append(descriptor.id.rawValue) }
        }
        for kind in [HarnessKind.claudeCode, .codex, .antigravityCLI] {
            XCTAssertFalse(refused.contains(kind.rawValue), kind.rawValue)
        }
        XCTAssertGreaterThan(refused.count, 2)

        let runner = FakeBotRunner(profiles)
        for harnessID in refused {
            for text in [Self.mailDefinition, "version: 1\nname: Day\naccess:\n  web: true\n"] {
                let store = try makeStore()
                try store.applyRevision(BotDefinitionSnapshot(definitionText: text, instructions: "Read for me."),
                                        botID: "bot", summary: "edited on disk")
                let runtime = makeRuntime(store, runner, target: BotTarget(harnessID: harnessID))
                await say("check it", to: runtime)
                let outcome = await runtime.reports.last?.result.outcome
                XCTAssertEqual(outcome, .failed("\(BotRuntimeError.agentCannotReadMailOrCalendar(harnessID))"), harnessID)
            }
        }
        XCTAssertTrue(runner.launches.isEmpty)
        XCTAssertTrue(runner.sent.isEmpty)
    }

    func testAMailBotNeverRunsOnAnAgentThatCannotFenceItOff() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["open": FakeBotRunner.profile(block: false), "fenced": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner, target: BotTarget(harnessID: "open"))
        await say("hello", to: runtime)
        XCTAssertEqual(runner.sent.count, 1)
        try store.applyRevision(BotDefinitionSnapshot(definitionText: Self.mailDefinition, instructions: "Read my mail."),
                                botID: "bot", summary: "mail")
        await say("check my inbox", to: runtime)
        let refused = await runtime.reports.last?.result.outcome
        XCTAssertEqual(refused, .failed("\(BotRuntimeError.agentCannotReadMailOrCalendar("open"))"))
        XCTAssertEqual(runner.sent.count, 1)
        do {
            _ = try await runtime.changeAgent(to: BotTarget(harnessID: "open", accountID: "work"))
            XCTFail("an agent that cannot fence off mail was accepted")
        } catch {
            XCTAssertEqual(error as? BotRuntimeError, .agentCannotReadMailOrCalendar("open"))
        }
        _ = try await runtime.changeAgent(to: BotTarget(harnessID: "fenced"))
        await say("check my inbox", to: runtime)
        XCTAssertEqual(runner.sent.last?.session.harnessID, "fenced")

        let fresh = try makeStore()
        try fresh.applyRevision(BotDefinitionSnapshot(definitionText: Self.mailDefinition, instructions: "Read my mail."),
                                botID: "bot", summary: "mail")
        let first = FakeBotRunner(["open": FakeBotRunner.profile(block: false)])
        await say("hello", to: makeRuntime(fresh, first, target: BotTarget(harnessID: "open")))
        XCTAssertTrue(first.launches.isEmpty)
        XCTAssertNil(try fresh.currentSession(botID: "bot"))
    }

    func testStoppingMidTurnKeepsTheSessionAndTheWork() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner)
        await say("hello", to: runtime)
        let original = try XCTUnwrap(runner.sent.last?.session)
        runner.holdSends()
        await runtime.enqueue(.person("in flight"))
        try await waitUntil { runner.isWaitingAtGate() }
        let stopping = Task { await runtime.stop() }
        try await waitUntil { runner.stopped.count == 1 }
        runner.releaseSends()
        await stopping.value
        XCTAssertEqual(try store.currentSession(botID: "bot")?.sessionID, original.sessionID)
        XCTAssertEqual(runner.launches.count, 1)
        let queued = await runtime.queuedCount
        XCTAssertEqual(queued, 1)

        await runtime.resumeWork()
        await runtime.untilIdle()
        XCTAssertEqual(runner.resumes, [original])
        XCTAssertEqual(runner.sent.last?.session, original)
        XCTAssertEqual(runner.sent.last.map { YardletContextEnvelope.personText($0.text) }, "in flight")
    }

    func testGainingMailReopensTheSameSessionAndLeavingItForTheWebStartsOneWithoutTheMail() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let archive = SQLiteConversationArchiveStore(inMemory: true)
        let conversation = UUID()
        let runtime = makeRuntime(store, runner, archive: archive, conversation: conversation)
        await say("hello", to: runtime)
        let original = try XCTUnwrap(runner.sent.last?.session)
        XCTAssertEqual(runner.launches.last?.policy,
                       HarnessBotSessionPolicy(turnsOffMemory: true, turnsOffConnectors: true, blocksShellAndWeb: true))
        try store.applyRevision(BotDefinitionSnapshot(definitionText: Self.mailDefinition, instructions: "Read my mail."),
                                botID: "bot", summary: "mail")
        await say("check my inbox for the secret plan", to: runtime)
        XCTAssertEqual(runner.sent.last?.session, original)
        XCTAssertEqual(runner.stopped, [original], "a running agent keeps the tools it was launched with")
        XCTAssertEqual(runner.launches.count, 2)
        XCTAssertEqual(try store.currentSession(botID: "bot")?.readPrivate, true)
        await runtime.stop()

        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\naccess:\n  web: true\n",
                                                      instructions: "Browse for me."), botID: "bot", summary: "web")
        let relaunched = makeRuntime(store, runner, archive: archive, conversation: conversation)
        await say("look up the weather", to: relaunched)
        let fresh = try XCTUnwrap(runner.sent.last)
        XCTAssertNotEqual(fresh.session.sessionID, original.sessionID)
        XCTAssertFalse(fresh.text.contains("secret plan"), fresh.text)
        XCTAssertEqual(try store.currentSession(botID: "bot")?.readPrivate, false)
        await say("and tomorrow?", to: relaunched)
        XCTAssertEqual(runner.sent.last?.session, fresh.session)

        try store.applyRevision(BotDefinitionSnapshot(definitionText: Self.mailDefinition, instructions: "Read my mail."),
                                botID: "bot", summary: "mail again")
        await say("any news?", to: relaunched)
        XCTAssertEqual(runner.sent.last?.session, fresh.session)
        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\naccess:\n  web: true\n",
                                                      instructions: "Browse for me."), botID: "bot", summary: "web again")
        await say("one more search", to: relaunched)
        let third = try XCTUnwrap(runner.sent.last)
        XCTAssertNotEqual(third.session, fresh.session, "the same session read mail, so it never gets the web")
        XCTAssertFalse(third.text.contains("secret plan") || third.text.contains("any news"), third.text)
    }

    func testMailCarriedThroughAHandoffStillKeepsTheNextSessionFromTheWeb() async throws {
        let clock = DraftTestClock()
        let store = try BotStateStore(url: nil, now: { clock.now })
        try store.registerBot("bot", workspaceID: "home")
        try store.applyRevision(BotDefinitionSnapshot(definitionText: Self.mailDefinition, instructions: "Read my mail."),
                                botID: "bot", summary: "mail")
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let runtime = BotRuntime(botID: "bot", store: store, runner: runner,
                                 log: BotArchiveConversationLog(conversationID: UUID(),
                                                                store: SQLiteConversationArchiveStore(inMemory: true)),
                                 workingFolder: folder, target: BotTarget(harnessID: "agent"), now: { clock.now })
        await say("check my inbox for the secret plan", to: runtime)
        let reading = try XCTUnwrap(runner.sent.last?.session)
        clock.advance(60)
        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\n", instructions: "Help."),
                                botID: "bot", summary: "nothing")
        await runtime.startFresh()
        await say("hi", to: runtime)
        let carried = try XCTUnwrap(runner.sent.last)
        XCTAssertNotEqual(carried.session, reading)
        XCTAssertTrue(carried.text.contains("secret plan"), "the handoff carries the mail-era conversation")
        XCTAssertEqual(try store.currentSession(botID: "bot")?.readPrivate, true)

        clock.advance(60)
        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\naccess:\n  web: true\n",
                                                      instructions: "Browse for me."), botID: "bot", summary: "web")
        try store.recordActivity(botID: "bot", kind: "mail.read", summary: "Read the secret ledger")
        await runtime.startFresh()
        runner.failStarts = ["agent"]
        await say("search the news", to: runtime)
        XCTAssertEqual(runner.stopped.last, carried.session, "the session that carried mail closes before the turn")
        XCTAssertFalse(runner.sent.contains { $0.session == carried.session && $0.text.contains("search the news") })
        runner.failStarts = []
        await say("search again", to: runtime)
        let browsing = try XCTUnwrap(runner.sent.last)
        XCTAssertNotEqual(browsing.session, carried.session)
        XCTAssertNotEqual(browsing.session, reading)
        for leaked in ["secret plan", "secret ledger", "hi\n"] {
            XCTAssertFalse(browsing.text.contains(leaked), leaked)
        }
        XCTAssertEqual(try store.currentSession(botID: "bot")?.readPrivate, false)
    }

    func testDroppingMailFromAWebBotWaitsForApprovalBecauseItOpensTheWebTools() throws {
        func definition(_ access: [String: BotAccessGrant]) -> BotDefinition {
            var definition = BotDefinition(name: "Day")
            definition.access = access
            return definition
        }
        let reading = definition(["mail": .all, "web": .all])
        let browsing = definition(["web": .all])
        XCTAssertFalse(BotAccess(reading).opensWebTools)
        XCTAssertTrue(BotAccess(browsing).opensWebTools)
        XCTAssertEqual(BotDefinitionChangeClassifier.classify(from: reading, to: browsing).widenings, [.access("web")])
        XCTAssertEqual(BotDefinitionChangeClassifier.classify(from: browsing, to: reading).widenings, [.access("mail")])
        XCTAssertEqual(BotDefinitionChangeClassifier.classify(from: definition([:]), to: browsing).widenings, [.access("web")])
    }

    func testStoppingWhileTheRuntimeWaitsOnTheAgentNeverStartsAnotherSessionOrDropsWork() async throws {
        for point in ["pending", "resume", "start"] {
            let store = try makeStore()
            let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
            let runtime = makeRuntime(store, runner)
            if point != "start" {
                await say("hello", to: runtime)
                if point == "resume" {
                    await runtime.stop()
                    runner.wipe(try XCTUnwrap(runner.sent.last?.session.sessionID))
                }
            } else {
                runner.failStarts = ["agent"]
            }
            let launches = runner.launches.count
            runner.pause(at: point)
            await runtime.enqueue(.person("in flight"))
            try await waitUntil(message: point) { runner.isPaused() }
            let stopping = Task { await runtime.stop() }
            try await waitUntil(message: point) { await runtime.stopping }
            runner.resumePaused()
            await stopping.value
            XCTAssertEqual(runner.launches.count, launches + (point == "pending" ? 0 : 1), point)
            let queued = await runtime.queuedCount
            XCTAssertEqual(queued, 1, point)
            XCTAssertEqual(try store.sessionLinks(botID: "bot").count, point == "start" ? 0 : 1, point)
        }
    }

    func testAFailedMoveNeverFallsBackToAnAgentThatCannotFenceOffNewMailAccess() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["open": FakeBotRunner.profile(block: false), "fenced": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner, target: BotTarget(harnessID: "open"))
        await say("hello", to: runtime)
        let open = try XCTUnwrap(runner.sent.last?.session)
        try store.applyRevision(BotDefinitionSnapshot(definitionText: Self.mailDefinition, instructions: "Read my mail."),
                                botID: "bot", summary: "mail")
        _ = try await runtime.changeAgent(to: BotTarget(harnessID: "fenced"))
        runner.queue(BotTurnResult(outcome: .failed("bad model"), reply: ""), on: "fenced")
        await say("check my inbox", to: runtime)
        let reports = await runtime.reports
        let report = try XCTUnwrap(reports.last)
        XCTAssertEqual(report.result.outcome, .failed("bad model"))
        XCTAssertFalse(report.rolledBack)
        XCTAssertTrue(runner.stopped.contains(open))
        XCTAssertEqual(runner.sent.filter { $0.session == open }.count, 1)
        let target = await runtime.target
        let active = await runtime.active
        XCTAssertEqual(target.harnessID, "fenced")
        XCTAssertNil(active)
    }

    func testStoppingWhileASwapClosesTheOldSessionLeavesNothingOpen() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile(), "other": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner)
        await say("hello", to: runtime)
        let original = try XCTUnwrap(runner.sent.last?.session)
        _ = try await runtime.changeAgent(to: BotTarget(harnessID: "other"))
        runner.pause(at: "stop")
        await runtime.enqueue(.person("switch"))
        try await waitUntil { runner.isPaused() }
        let stopping = Task { await runtime.stop() }
        try await waitUntil { await runtime.stopping }
        runner.resumePaused()
        await stopping.value
        let candidate = try XCTUnwrap(runner.sent.last?.session)
        XCTAssertEqual(candidate.harnessID, "other")
        XCTAssertTrue(runner.stopped.contains(original))
        XCTAssertTrue(runner.stopped.contains(candidate))
        let active = await runtime.active
        let queued = await runtime.queuedCount
        XCTAssertNil(active)
        XCTAssertEqual(queued, 0)
        XCTAssertEqual(try store.currentSession(botID: "bot")?.sessionID, candidate.sessionID)
    }

    func testAChangedRoleReachesASessionResumedAfterAStop() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner)
        await say("hello", to: runtime)
        await runtime.stop()
        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\n",
                                                      instructions: "Plan my weeks too."), botID: "bot", summary: "edit")
        await say("after the edit", to: runtime)
        let text = try XCTUnwrap(runner.sent.last?.text)
        XCTAssertEqual(runner.resumes.count, 1)
        XCTAssertTrue(text.contains("Your role changed"), text)
        XCTAssertTrue(text.contains("Plan my weeks too."), text)
        await say("unchanged", to: runtime)
        XCTAssertFalse(try XCTUnwrap(runner.sent.last?.text).contains("Plan my weeks too."))
    }

    func testACrashedOrTimedOutAgentResumesTheSameSession() async throws {
        let store = try makeStore()
        let runner = FakeBotRunner(["agent": FakeBotRunner.profile()])
        let runtime = makeRuntime(store, runner)
        await say("hello", to: runtime)
        let original = try XCTUnwrap(runner.sent.last?.session)
        try store.remember("Moving in April", scope: .currentState, botID: "bot", provenance: .person)
        runner.queue(BotTurnResult(outcome: .failed("the agent stopped"), reply: "", events: [.disconnected]), on: "agent")
        await say("crash", to: runtime)
        runner.queue(BotTurnResult(outcome: .failed(HarnessBotRunner.timedOut), reply: "", events: [.disconnected]),
                     on: "agent")
        await say("slow", to: runtime)
        await say("recovered", to: runtime)
        XCTAssertEqual(runner.resumes, [original, original])
        XCTAssertEqual(Set(runner.sent.map(\.session)), [original])
        XCTAssertEqual(runner.launches.count, 3)
        XCTAssertEqual(try store.sessionLinks(botID: "bot").count, 1)
        XCTAssertEqual(runner.sent.map { $0.text.contains("Remember: Moving in April") }, [false, true, true, true])
    }

    func testAnInterruptedOrFailedProviderTurnIsNotCountedAsDelivered() throws {
        func outcome(_ json: String) -> BotTurnResult.Outcome {
            HarnessBotTurnReading.outcome(of: HarnessEventEnvelope(localSessionID: UUID(), sequence: 0, payload: .turnCompleted,
                                                                   rawProviderEvent: Data(json.utf8)))
        }
        XCTAssertEqual(outcome(#"{"method":"turn/completed","params":{"turn":{"status":"interrupted"}}}"#), .cancelled)
        XCTAssertEqual(outcome(#"{"method":"turn/completed","params":{"turn":{"status":"failed","error":{"message":"quota"}}}}"#),
                       .failed("quota"))
        XCTAssertEqual(outcome(#"{"method":"turn/completed","params":{"turn":{"status":"completed"}}}"#), .completed)
        XCTAssertEqual(outcome(#"{"type":"result","is_error":true,"result":"overloaded"}"#), .failed("overloaded"))
        XCTAssertEqual(outcome(#"{"type":"result","is_error":false}"#), .completed)
        var turn = HarnessBotTurnReading()
        let crash = turn.read(HarnessEventEnvelope(localSessionID: UUID(), sequence: 1, payload: .sessionStatusChanged(.failed)))
        XCTAssertEqual(crash?.events, [.disconnected])
        XCTAssertFalse(crash?.succeeded ?? true)
    }

    func testACodexMailBotTurnsOffEveryOtherServerAndHostTool() {
        var config: [String: JSONValue] = ["mcp_servers": .object(["yardlet": .object(["command": .string("yardlet")])])]
        HarnessBotLaunch.codexConfig(HarnessBotSessionPolicy(turnsOffMemory: true, turnsOffConnectors: true,
                                                             blocksShellAndWeb: true),
                                     mcpServers: ["linear.app", "node_repl"], into: &config)
        let servers = config["mcp_servers"]?.objectValue ?? [:]
        XCTAssertEqual(servers["linear.app"], .object(["enabled": .bool(false)]))
        XCTAssertEqual(servers["node_repl"], .object(["enabled": .bool(false)]))
        XCTAssertEqual(servers["yardlet"], .object(["command": .string("yardlet")]))
        for feature in ["apps", "plugins", "shell_tool", "unified_exec", "browser_use", "computer_use", "hooks",
                        "multi_agent", "multi_agent_v2", "code_mode", "config_tools", "image_generation"] {
            XCTAssertEqual(config["features.\(feature)"], .bool(false), feature)
        }
        XCTAssertEqual(config["agents.enabled"], .bool(false))
        XCTAssertEqual(config["web_search"], .string("disabled"))
    }

    private func makeStore() throws -> BotStateStore {
        let store = try BotStateStore(url: nil)
        try store.registerBot("bot", workspaceID: "home")
        try store.applyRevision(BotDefinitionSnapshot(definitionText: "version: 1\nname: Day\n",
                                                      instructions: "Help me plan my days."), botID: "bot", summary: "created")
        return store
    }

    private func makeRuntime(_ store: BotStateStore, _ runner: FakeBotRunner, target: BotTarget = BotTarget(harnessID: "agent"),
                             archive: SQLiteConversationArchiveStore = SQLiteConversationArchiveStore(inMemory: true),
                             conversation: UUID = UUID()) -> BotRuntime {
        BotRuntime(botID: "bot", store: store, runner: runner,
                   log: BotArchiveConversationLog(conversationID: conversation, store: archive),
                   workingFolder: folder, target: target)
    }

    private func say(_ text: String, to runtime: BotRuntime) async {
        await runtime.enqueue(.person(text))
        await runtime.untilIdle()
    }

    private func truth(_ store: BotStateStore) throws -> Knowledge {
        let role = try XCTUnwrap(try store.activeRevision(botID: "bot")).snapshot.instructions
        return Knowledge(role: role,
                         memories: Set(try store.memories(forBot: "bot").filter { $0.status == .active }.map(\.text)),
                         promises: Set(try store.promises(botID: "bot", statuses: [.open]).map { "\($0.title) (\($0.whenSpec))" }))
    }

    private func replay(_ runner: FakeBotRunner, compactedAfter: Set<Int>) -> [Knowledge] {
        var known = Knowledge()
        var session: String?
        var launchRole: String?
        var timeline: [Knowledge] = []
        for (index, sent) in runner.sent.enumerated() {
            if sent.session.sessionID != session {
                session = sent.session.sessionID
                launchRole = runner.launchBySession[sent.session.sessionID]?.instructions.map(Self.instructions)
                known = Knowledge(role: launchRole)
            }
            for section in YardletContextEnvelope.parse(sent.text)?.envelope.sections ?? [] {
                let lines = section.body.split(separator: "\n").map(String.init).filter { $0.hasPrefix("- ") }
                    .map { String($0.dropFirst(2)) }
                switch (section.id, section.title.hasSuffix("changes")) {
                case ("role", _): known.role = Self.instructions(section.body)
                case ("memories", false): known.memories = Set(lines)
                case ("promises", false): known.promises = Set(lines)
                case ("memories", true):
                    for line in lines {
                        if line.hasPrefix("Forget: ") { known.memories.remove(String(line.dropFirst(8))) }
                        if line.hasPrefix("Remember: ") { known.memories.insert(String(line.dropFirst(10))) }
                    }
                case ("promises", true):
                    for line in lines {
                        if line.hasPrefix("Open: ") { known.promises.insert(String(line.dropFirst(6))) }
                        if let title = line.split(separator: ": ", maxSplits: 1).last, line.hasPrefix("No longer open") {
                            known.promises = known.promises.filter { !$0.hasPrefix(String(title)) }
                        }
                    }
                default: break
                }
            }
            timeline.append(known)
            if compactedAfter.contains(index) { known = Knowledge(role: launchRole) }
        }
        return timeline
    }

    private static let mailDefinition = "version: 1\nname: Day\naccess:\n  mail: [Personal]\n"

    private static func instructions(_ role: String) -> String {
        role.components(separatedBy: "\n\n").dropFirst().joined(separator: "\n\n")
    }
}
