import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class RemoteHarnessSwitchTurnTests: RemoteHarnessSwitchTestCase {
    private static let changes: Set<String> = ["edit", "fork", "retry"]

    private func say(_ texts: [(text: String, at: Date, fails: Bool)], in host: AppModel, _ id: UUID) {
        host.mutateTranscript(for: id, publishImmediately: true) { builder in
            builder = TranscriptBuilder(entries: texts.flatMap { said in
                [TranscriptEntry(createdAt: said.at, content: .user(text: said.text)),
                 TranscriptEntry(createdAt: said.at.addingTimeInterval(1), content: said.fails
                     ? .error(message: "The connection was lost", recoverable: true) : .assistant(text: "Done", isStreaming: false))]
            }, limit: 100)
        }
    }

    private func offered(_ host: AppModel, _ id: UUID) throws -> [(id: String, options: Set<String>)] {
        try XCTUnwrap(AppModelRemoteBridge(model: host).conversation(of: id.uuidString)).turns.map { turn in
            (turn.id, Set(turn.items.first { $0.kind == .turn }?.options ?? []).intersection(Self.changes))
        }
    }

    private func assertHeld(_ host: AppModel, _ id: UUID, _ name: String) async throws {
        let bridge = AppModelRemoteBridge(model: host), turns = try offered(host, id)
        XCTAssertFalse(turns.isEmpty, name)
        for turn in turns {
            XCTAssertEqual(turn.options, [], name)
            let task = id.uuidString
            guard case let .failure(fork) = await bridge.forkTask(taskID: task, turnID: turn.id) else { return XCTFail(name) }
            XCTAssertEqual(fork.reason, .changing, name)
            let edit = await bridge.editMessage(taskID: task, turnID: turn.id, text: "Other words")
            XCTAssertEqual(edit?.reason, .changing, name)
            let retry = await bridge.nextStep(taskID: task, turnID: turn.id, action: .retry, text: nil)
            XCTAssertEqual(retry?.reason, .changing, name)
        }
    }

    private func finish(_ id: UUID, in host: AppModel, session: String) async throws {
        _ = try await host.store.changeSessionChain(id: id) { record in
            record.sessionChain?.confirm(at: Date())
            record.providerSessionID = session
        }
    }

    private func goBack(_ id: UUID, to harness: HarnessKind, in host: AppModel) async throws {
        let runtime = try XCTUnwrap(host.runtimeSelections.selectedURL(for: harness))
        _ = try await host.store.changeSessionChain(id: id) { record in
            guard var chain = record.sessionChain,
                  let entry = try? chain.prepareSwitch(
                      to: HarnessSwitchTarget(harness: harness, runtimeExecutableURL: runtime), workspaceURL: record.workspaceURL,
                      options: nil, boundary: .start, context: "", device: TaskSessionChain.thisDevice, originContext: nil,
                      at: Date()) else { return }
            record.sessionChain = chain
            record.use(entry)
        }
        XCTAssertEqual(host.store.session(id)?.harness, harness)
        XCTAssertEqual(host.store.session(id)?.sessionChain?.pending?.phase, .prepared)
    }

    func testNoTurnCanBeChangedUntilTheSwitchToClaudeIsFinished() async throws {
        for fails in [false, true] {
            let (host, task, _) = try fixture(origin: .codex, target: .claudeCode, phase: .prepared)
            let bridge = AppModelRemoteBridge(model: host), before = Date().addingTimeInterval(-500)
            say([("Asked Codex", before, fails)], in: host, task.id)
            try await assertHeld(host, task.id, "fails: \(fails)")

            try await finish(task.id, in: host, session: "target-1")
            XCTAssertEqual(try offered(host, task.id).map(\.options), [[]], "a turn Codex made")
            let turn = try XCTUnwrap(offered(host, task.id).first).id
            let edit = await bridge.editMessage(taskID: task.id.uuidString, turnID: turn, text: "Other words")
            XCTAssertEqual(edit?.code, .notAllowed)
            let retry = await bridge.nextStep(taskID: task.id.uuidString, turnID: turn, action: .retry, text: nil)
            XCTAssertEqual(retry?.code, .notAllowed)

            say([("Asked Codex", before, fails), ("Asked Claude", Date().addingTimeInterval(5), fails)], in: host, task.id)
            let turns = try offered(host, task.id)
            XCTAssertEqual(turns.first?.options, [])
            XCTAssertTrue(turns.last?.options.contains(fails ? "retry" : "edit") == true, "a turn Claude made")
        }
    }

    func testReturningToClaudeOffersNoChangeOfACodexTurn() async throws {
        let (host, task, _) = try fixture(phase: .prepared)
        try await finish(task.id, in: host, session: "codex-thread")
        say([("Asked Claude", Date().addingTimeInterval(-500), false), ("Asked Codex", Date(), false)], in: host, task.id)
        try await goBack(task.id, to: .claudeCode, in: host)
        try await assertHeld(host, task.id, "back on Claude")
        let record = try XCTUnwrap(host.store.session(task.id))
        XCTAssertFalse(host.canBranch(record))
        let forked = await host.branch(record, at: .latest, placement: .sidebarInBackground)
        XCTAssertNil(forked)
    }

    func testOldCodexTurnsCannotBeChangedWhileASwitchToCodexWaits() async throws {
        let (host, task, _) = try fixture(origin: .codex, target: .claudeCode, phase: .prepared)
        try await finish(task.id, in: host, session: "claude-1")
        host.codexPresentations[task.id] = try Self.codexThread(asking: "Asked Codex", at: Date().addingTimeInterval(-500), id: "origin-1")
        try await goBack(task.id, to: .codex, in: host)
        XCTAssertEqual(host.store.session(task.id)?.providerSessionID, "origin-1")
        try await assertHeld(host, task.id, "back on Codex")
        try await finish(task.id, in: host, session: "origin-1")
        XCTAssertEqual(try offered(host, task.id).first { $0.id == "turn-1" }?.options.contains("fork"), true)
    }

    func testTurnsOfAnotherCodexThreadCannotBeChanged() async throws {
        let (host, task, _) = try fixture(phase: .prepared)
        host.codexPresentations[task.id] = try Self.codexThread(asking: "Asked Codex", at: Date().addingTimeInterval(-500))
        let bridge = AppModelRemoteBridge(model: host)
        try await assertHeld(host, task.id, "a new Codex session")
        try await finish(task.id, in: host, session: "another-thread")
        XCTAssertEqual(try offered(host, task.id).map(\.options), [[]])
        guard case let .failure(refused) = await bridge.forkTask(taskID: task.id.uuidString, turnID: "turn-1") else {
            return XCTFail("the fork of another thread's turn started")
        }
        XCTAssertEqual(refused.code, .notAllowed)
        try await finish(task.id, in: host, session: "codex-thread")
        XCTAssertEqual(try offered(host, task.id).first?.options.contains("fork"), true)
    }

    func testTheMacsConversationOffersNoForkOfAnEarlierClaudeTurn() throws {
        let asked = Date().addingTimeInterval(-500)
        let claude = TranscriptTurns([TranscriptEntry(createdAt: asked, content: .user(text: "Asked Claude")),
                                      TranscriptEntry(createdAt: asked + 1, content: .assistant(text: "Done", isStreaming: false))])
        let alone = ConversationProjectionCache().transcript(claude, harness: .claudeCode, status: .ready, latestTurnIsComplete: true)
        XCTAssertEqual(alone.turns.last?.actions.canFork, true)
        let timeline = ConversationTimeline(
            source: .codex(try Self.codexThread(asking: "Asked Codex", at: Date()), workspaceURL: URL(filePath: "/tmp"),
                           historySelection: nil),
            renderState: ConversationRenderState(),
            interleaved: ChainedConversationTurns(turns: claude, harness: .claudeCode))
        let turns = timeline.project().turns
        XCTAssertEqual(turns.map(\.actions.canFork), [false, true])
        XCTAssertNil(turns.first?.actions.editLatest)
    }

    func testChoosingTheAIInUseIsRefusedButAPlanCanBeTakenBack() async throws {
        let (claude, codex) = (HarnessKind.claudeCode.rawValue, HarnessKind.codex.rawValue)
        for (phase, inUse) in [(nil, claude), (PendingHarnessSwitch.Phase.prepared, codex)] {
            let (host, task, _) = try fixture(phase: phase)
            let (client, _, close) = try await connect(to: host)
            defer { close() }
            let id = task.id.uuidString
            try await open(id, in: client)
            let refused = await client.response(to: .harnessSwitch(taskID: id, .choose(harness: inUse)))
            XCTAssertFalse(refused.ok)
            XCTAssertEqual(refused.error?.code, .notAllowed)
            XCTAssertEqual(refused.error?.reason, .harness)
            XCTAssertEqual(host.store.session(task.id)?.sessionChain?.pending?.phase, phase)
        }
        let (host, task, _) = try fixture()
        _ = try await host.store.changeSessionChain(id: task.id) { $0.status = .running }
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        await client.switchHarness(id, .choose(harness: codex))
        XCTAssertEqual(client.harnessSwitchState(id)?.stage, RemoteHarnessSwitchStage.planned)
        let back = await client.response(to: .harnessSwitch(taskID: id, .choose(harness: claude)))
        XCTAssertTrue(back.ok)
        XCTAssertNil(host.composerDrafts.tasks.draft(for: task.id).plannedSwitch)
    }

    func testAnotherAIAsksForItsOwnCommands() async throws {
        let (host, task, _) = try fixture()
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        let before = client.composerCommandsKey(id)
        XCTAssertEqual(before, client.composerCommandsKey(id))
        await client.switchHarness(id, .choose(harness: HarnessKind.codex.rawValue))
        try await waitUntil { client.task(id)?.harness == HarnessKind.codex.rawValue }
        XCTAssertNotEqual(client.composerCommandsKey(id), before)
    }
}
