import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class RemoteHarnessSwitchSafetyTests: RemoteHarnessSwitchTestCase {
    private let codex = HarnessKind.codex.rawValue
    private let bypass = [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.bypassPermissions]
    private let custom = [CodexRunLocation.storageKey: CodexRunLocation.custom.rawValue]

    func testReturningToCodexWithItsOwnConfigNeedsFullAccess() async throws {
        XCTAssertTrue(HarnessSwitchPermissions.runsWithoutAsking(.codex, options: custom))
        XCTAssertFalse(HarnessSwitchPermissions.runsWithoutAsking(.codex, options: [:]))
        let (host, task, _) = try fixture(origin: .codex, target: .claudeCode, options: custom, phase: .prepared)
        let (client, server, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        let refused = await client.response(to: .harnessSwitch(taskID: id, .choose(harness: codex)))
        XCTAssertEqual(refused.error?.reason, .terminal)
        XCTAssertEqual(host.store.session(task.id)?.harness, .claudeCode)
        try await server.setPermission(.terminal, allowed: true, for: try XCTUnwrap(client.host.deviceID))
        await client.switchHarness(id, .choose(harness: codex))
        XCTAssertEqual(host.store.session(task.id)?.harness, .codex)
    }

    func testAPlannedSwitchReadsItsDevicesPairingAndPermissionWhenItStarts() async throws {
        for removes in [false, true] {
            let (host, task, adapter) = try fixture(options: removes ? [:] : bypass)
            _ = try await host.store.changeSessionChain(id: task.id) { $0.status = .running }
            let (client, server, close) = try await connect(to: host)
            defer { close() }
            let id = task.id.uuidString, device = try XCTUnwrap(client.host.deviceID)
            if !removes { try await server.setPermission(.terminal, allowed: true, for: device) }
            try await open(id, in: client)
            await client.switchHarness(id, .choose(harness: codex))
            XCTAssertEqual(client.harnessSwitchState(id)?.stage, RemoteHarnessSwitchStage.planned)
            if removes {
                try await server.revoke(device)
            } else {
                try await server.setPermission(.terminal, allowed: false, for: device)
            }
            _ = try await host.store.changeSessionChain(id: task.id) { $0.status = .ready }
            host.taskMayHaveSettled(task.id)
            let draft = host.composerDrafts.tasks.draft(for: task.id)
            try await waitUntil { draft.plannedSwitchFailed && !draft.startsPlannedSwitch }
            let error = removes ? HarnessSwitchError.deviceRemoved : .needsFullAccess
            XCTAssertEqual(draft.notice, error.localizedDescription)
            XCTAssertEqual(host.store.session(task.id)?.harness, .claudeCode)
            let sends = await adapter.sends
            XCTAssertTrue(sends.isEmpty)
        }
    }

    func testAnOldCancelDoesNotReachANewPlanForTheSameAI() async throws {
        let (host, task, _) = try fixture()
        _ = try await host.store.changeSessionChain(id: task.id) { $0.status = .running }
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        await client.switchHarness(id, .choose(harness: codex))
        let first = try XCTUnwrap(client.harnessSwitchState(id)?.id)
        await client.switchHarness(id, .cancel(switchID: first))
        await client.switchHarness(id, .choose(harness: codex))
        XCTAssertNotEqual(client.harnessSwitchState(id)?.id, first)
        let late = await client.response(to: .harnessSwitch(taskID: id, .cancel(switchID: first)))
        XCTAssertEqual(late.error?.code, .requestNotFound)
        XCTAssertEqual(host.composerDrafts.tasks.draft(for: task.id).plannedSwitch, .codex)
    }

    func testOnlyOneAnswerSettlesAnUncertainDelivery() async throws {
        let gate = SwitchSaveGate()
        let (host, task, _) = try fixture(phase: .uncertain, saves: gate)
        let bubble = showMessages(in: host, of: task)
        await gate.hold(.codex)
        let keep = Task { await host.keepHarnessSwitch(task.id) }
        try await waitUntil { await gate.isHolding }
        let undo = await host.undoHarnessSwitch(task.id)
        XCTAssertEqual(undo, .busy)
        await gate.release()
        let kept = await keep.value
        XCTAssertEqual(kept, .settled)
        XCTAssertEqual(host.store.session(task.id)?.harness, .codex)
        XCTAssertEqual(host.store.session(task.id)?.sessionChain?.pending?.phase, .deliveredWithoutReply)
        XCTAssertEqual(host.transcriptBySessionID[task.id]?.last?.id, bubble)
        let late = await host.undoHarnessSwitch(task.id)
        XCTAssertEqual(late, .gone)
        XCTAssertEqual(host.composerDrafts.tasks.draft(for: task.id).text, "")
    }

    func testAnUndoThatCannotBeSavedKeepsTheConversation() async throws {
        let gate = SwitchSaveGate()
        let (host, task, _) = try fixture(phase: .uncertain, saves: gate)
        let bubble = showMessages(in: host, of: task)
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        let switchID = try XCTUnwrap(client.harnessSwitchState(id)?.id)
        await gate.setFailingAll(true)
        let refused = await client.switchHarness(id, .resolve(.undo, switchID: switchID))
        XCTAssertEqual(refused.error?.code, .unavailable)
        XCTAssertNil(refused.returnedMessage)
        XCTAssertEqual(host.transcriptBySessionID[task.id]?.last?.id, bubble)
        XCTAssertEqual(host.store.session(task.id)?.sessionChain?.pending?.phase, .uncertain)
        await gate.setFailingAll(false)
        let undone = await client.switchHarness(id, .resolve(.undo, switchID: switchID))
        XCTAssertEqual(undone.returnedMessage, "Use plan A")
        XCTAssertNotEqual(host.transcriptBySessionID[task.id]?.last?.id, bubble)
        XCTAssertEqual(host.store.session(task.id)?.harness, .claudeCode)
    }

    func testATaskOnCodexKeepsTheEarlierConversationAndItsDivider() async throws {
        let (host, task, _) = try fixture(phase: .prepared)
        _ = try await host.store.changeSessionChain(id: task.id) { $0.sessionChain?.confirm(at: Date()) }
        let before = Date().addingTimeInterval(-500)
        host.mutateTranscript(for: task.id, publishImmediately: true) { builder in
            builder = TranscriptBuilder(entries: [
                TranscriptEntry(createdAt: before, content: .user(text: "Asked Claude")),
                TranscriptEntry(createdAt: before.addingTimeInterval(1), content: .assistant(text: "Claude answered", isStreaming: false))
            ], limit: 100)
        }
        host.codexPresentations[task.id] = try Self.codexThread(asking: "Asked Codex", at: Date().addingTimeInterval(5))
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        let conversation = try XCTUnwrap(client.conversations[id])
        let turns = conversation.presentation.turns
        XCTAssertEqual(turns.count, 2)
        XCTAssertEqual(turns.last?.id, "turn-1")
        XCTAssertEqual(turns.map { turn in
            turn.prompt.contains { if case let .userMessage(text, _) = $0.kind { text == "Asked Claude" } else { false } }
        }, [true, false])
        XCTAssertEqual(conversation.switchMarks.mapValues { $0.harness }, ["turn-1": .codex])
    }

    func testTheFirstMessageAfterASwitchIsNeverRepeatedAfterALostConnection() async throws {
        for prepares in [true, false] {
            let (host, task, adapter) = try fixture()
            let (client, server, close) = try await connect(to: host)
            defer { close() }
            let id = task.id.uuidString
            try await open(id, in: client)
            if prepares { await client.switchHarness(id, .choose(harness: codex)) }
            XCTAssertEqual(client.holdsHarnessSwitch(id), prepares)
            await server.shutdown(reason: "test")
            await server.start()
            try await waitUntil { !client.isConnected }
            XCTAssertNil(client.harnessSwitchState(id), "A lost connection leaves no switch to act on")
            let request = RemoteRequest.sendMessage(taskID: id, text: "Go on", clientMessageID: "m1")
            if prepares {
                let sent = await client.sendMessage(request) { true }
                XCTAssertFalse(sent)
            } else {
                try await waitUntil(timeout: .seconds(40)) { client.isConnected && client.isListCurrent }
            }
            let goes = await client.goesToSameHarness(request)
            XCTAssertEqual(goes, !prepares)
            XCTAssertEqual(client.harnessSwitchState(id)?.stage,
                           prepares ? RemoteHarnessSwitchStage.prepared : RemoteHarnessSwitchStage.none)
            let sends = await adapter.sends
            XCTAssertTrue(sends.isEmpty)
        }
    }

    func testEveryDeviceThatFollowsTheTaskHearsAChangeAnotherOneMade() async throws {
        let (host, task, _) = try fixture()
        let stack = try await LoopbackStack(name: "Mac Studio", bridge: AppModelRemoteBridge(model: host))
        let (first, closeFirst) = try await pair(with: stack)
        let (second, closeSecond) = try await pair(with: stack)
        defer {
            closeFirst()
            closeSecond()
            stack.stop()
        }
        let id = task.id.uuidString
        try await open(id, in: first)
        try await open(id, in: second)
        await first.switchHarness(id, .choose(harness: codex))
        try await waitUntil { second.harnessSwitchState(id)?.stage == RemoteHarnessSwitchStage.prepared }
        await second.switchHarness(id, .cancel(switchID: try XCTUnwrap(second.harnessSwitchState(id)?.id)))
        try await waitUntil { first.harnessSwitchState(id)?.stage == RemoteHarnessSwitchStage.none }
    }

    func testARowThatNeedsFullAccessIsOffWithItsReasonUntilTheDeviceHasIt() async throws {
        let (host, task, _) = try fixture(options: bypass)
        let (client, server, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString, device = try XCTUnwrap(client.host.deviceID)
        try await open(id, in: client)
        func row() -> ModelPickerLayout.HarnessRow? {
            let choices = HarnessSwitchChoice.remote(client.harnessSwitchState(id)?.choices ?? [], host: "Mac Studio", here: [])
            return ModelPickerLayout.make(
                harness: .claudeCode, isNewTask: false, menu: nil, isLoading: false, harnesses: [], usage: [:], recents: [],
                switching: choices, canFix: false).harnesses.first { $0.harness == .codex }
        }
        XCTAssertEqual(row()?.isEnabled, false)
        XCTAssertEqual(row()?.note, L10n.string("Full access needed"))
        try await server.setPermission(.terminal, allowed: true, for: device)
        try await waitUntil { row()?.isEnabled == true }
        try await server.setPermission(.terminal, allowed: false, for: device)
        try await waitUntil { row()?.isEnabled == false }
        try await server.revoke(device)
        try await waitUntil { client.connection == .removed }
        XCTAssertFalse(client.offersHarnessSwitch)
        XCTAssertNil(client.composerStates[id]?.harnessSwitch)
    }

    private func showMessages(in host: AppModel, of task: SessionRecord) -> UUID {
        let bubble = TranscriptEntry(createdAt: Date(), content: .user(text: "Use plan A"))
        host.mutateTranscript(for: task.id, publishImmediately: true) { builder in
            builder = TranscriptBuilder(entries: [
                TranscriptEntry(createdAt: Date().addingTimeInterval(-400), content: .user(text: "Earlier")), bubble
            ], limit: 100)
        }
        return bubble.id
    }

    private static func codexThread(asking text: String, at date: Date) throws -> CodexTaskState {
        let decoder = CodexTaskDecoder()
        var thread = try XCTUnwrap(decoder.thread(from: .object(["id": .string("codex-thread")])))
        thread.turns = [try XCTUnwrap(decoder.turn(from: .object([
            "id": .string("turn-1"), "status": .string("completed"), "startedAt": .integer(Int64(date.timeIntervalSince1970)),
            "items": .array([.object(["id": .string("u1"), "type": .string("userMessage"),
                                      "content": .array([.object(["type": .string("text"), "text": .string(text)])])])])
        ]), fallbackID: "turn-1"))]
        return CodexTaskState(thread: thread)
    }
}
