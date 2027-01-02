import Foundation
import XCTest
@testable import NativeHarnessClient
@testable import YardletRemote

@MainActor
final class RemoteHarnessSwitchTests: RemoteHarnessSwitchTestCase {
    func testChoosingReadingShorteningAndCancellingASwitchFromAnotherComputer() async throws {
        let (host, task, adapter) = try fixture()
        try await host.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: task.id, harness: HarnessKind.claudeCode.rawValue, providerSessionID: "origin-1", enrolledReason: .started))
        _ = try await host.conversationArchive.store.syncItems(
            taskID: task.id, items: ConversationArchiveProjection.records(from: host.transcriptBySessionID[task.id] ?? []),
            anchorKey: nil, droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        let idle = try XCTUnwrap(client.harnessSwitchState(id))
        XCTAssertEqual(idle.stage, RemoteHarnessSwitchStage.none)
        XCTAssertNil(idle.id)
        XCTAssertEqual(Set(idle.choices.filter { $0.blocker == nil }.map(\.harness)),
                       Set([HarnessKind.claudeCode, .codex].map(\.rawValue)))
        XCTAssertEqual(idle.choices.first { $0.harness == HarnessKind.grokBuild.rawValue }?.blocker,
                       RemoteHarnessSwitchBlocker.notInstalled)
        let missing = await client.response(to: .harnessSwitch(taskID: id, .choose(harness: HarnessKind.grokBuild.rawValue)))
        XCTAssertEqual(missing.error?.reason, .harness)

        await client.switchHarness(id, .choose(harness: HarnessKind.codex.rawValue))
        XCTAssertNil(client.commandError)
        let prepared = try XCTUnwrap(client.harnessSwitchState(id))
        XCTAssertEqual(prepared.stage, RemoteHarnessSwitchStage.prepared)
        XCTAssertEqual(prepared.targetHarness, HarnessKind.codex.rawValue)
        XCTAssertEqual(prepared.carry?.mode, "full")
        XCTAssertEqual(host.store.session(task.id)?.harness, .codex)
        try await waitUntil { client.conversations[id]?.harness == .codex }
        let switchID = try XCTUnwrap(prepared.id)
        let context = try XCTUnwrap(host.store.session(task.id)?.sessionChain?.pending?.context)
        XCTAssertFalse(context.isEmpty)
        let preview = await client.readHandoff(id, switchID: switchID, mode: "full")
        XCTAssertEqual(preview, RemoteHarnessSwitchPreview(id: switchID, mode: "full", text: context))
        XCTAssertEqual(HarnessHandoffState(prepared).barSummary, HarnessHandoffState.make(
            record: try XCTUnwrap(host.store.session(task.id)), planned: nil).barSummary)

        for stale in [RemoteHarnessSwitchAction.cancel(switchID: "old"), .setMode(.none, switchID: "old"),
                      .readPreview(switchID: "old"), .resolve(.undo, switchID: switchID)] {
            let refused = await client.response(to: .harnessSwitch(taskID: id, stale))
            XCTAssertEqual(refused.error?.code, .requestNotFound, stale.type)
        }
        await client.switchHarness(id, .setMode(.none, switchID: switchID))
        XCTAssertEqual(client.harnessSwitchState(id)?.carry?.mode, "none")
        let outdated = await client.readHandoff(id, switchID: switchID, mode: "full")
        XCTAssertNil(outdated, "An answer for another choice is not shown")
        let empty = await client.readHandoff(id, switchID: switchID, mode: "none")
        XCTAssertEqual(empty?.text, "")

        await client.switchHarness(id, .cancel(switchID: switchID))
        XCTAssertEqual(client.harnessSwitchState(id)?.stage, RemoteHarnessSwitchStage.none)
        XCTAssertEqual(host.store.session(task.id)?.harness, .claudeCode)
        let sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
    }

    func testChoosingAnotherAIUpdatesTaskSettingsToTheChosenHarness() async throws {
        let (host, task, _) = try fixture()
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)

        let before = await client.response(to: .taskSettings(taskID: id, prepare: false))
        XCTAssertTrue(before.ok)
        let claudePermission = try XCTUnwrap(before.settings?.first { $0.role == "permission" })
        XCTAssertEqual(claudePermission.id, ClaudeLaunchOption.permissionMode)

        await client.switchHarness(id, .choose(harness: HarnessKind.codex.rawValue))
        XCTAssertNil(client.commandError)
        let switchID = try XCTUnwrap(client.harnessSwitchState(id)?.id)

        let after = await client.response(to: .taskSettings(taskID: id, prepare: false))
        XCTAssertTrue(after.ok)
        let codexPermission = try XCTUnwrap(after.settings?.first { $0.role == "permission" })
        XCTAssertEqual(codexPermission.id, NewTaskModelProjection.codexPermissionID)
        XCTAssertNotEqual(codexPermission.id, claudePermission.id)

        await client.switchHarness(id, .cancel(switchID: switchID))
        let restored = await client.response(to: .taskSettings(taskID: id, prepare: false))
        XCTAssertTrue(restored.ok)
        XCTAssertEqual(restored.settings?.first { $0.role == "permission" }?.id, ClaudeLaunchOption.permissionMode)
    }

    func testASwitchChosenWhileTheTaskWorksWaitsAndCanBeCancelled() async throws {
        let (host, task, adapter) = try fixture()
        _ = try await host.store.changeSessionChain(id: task.id) { $0.status = .running }
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        await client.switchHarness(id, .choose(harness: HarnessKind.codex.rawValue))
        let planned = try XCTUnwrap(client.harnessSwitchState(id))
        XCTAssertEqual(planned.stage, RemoteHarnessSwitchStage.planned)
        XCTAssertEqual(planned.targetHarness, HarnessKind.codex.rawValue)
        XCTAssertEqual(host.store.session(task.id)?.harness, .claudeCode)
        await client.switchHarness(id, .cancel(switchID: try XCTUnwrap(planned.id)))
        XCTAssertEqual(client.harnessSwitchState(id)?.stage, RemoteHarnessSwitchStage.none)
        XCTAssertNil(host.composerDrafts.tasks.draft(for: task.id).plannedSwitch)

        await client.switchHarness(id, .choose(harness: HarnessKind.codex.rawValue))
        _ = try await host.store.changeSessionChain(id: task.id) { $0.status = .ready }
        host.taskMayHaveSettled(task.id)
        try await waitUntil { client.harnessSwitchState(id)?.stage == RemoteHarnessSwitchStage.prepared }
        let sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
    }

    func testADeviceWithoutTerminalNeverReachesAnAIThatRunsWithoutAsking() async throws {
        let bypass = [ClaudeLaunchOption.permissionMode: ClaudePermissionMode.bypassPermissions]
        let (host, task, _) = try fixture(options: bypass)
        let (client, server, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        XCTAssertEqual(client.harnessSwitchState(id)?.choices.first { $0.harness == HarnessKind.codex.rawValue }?.needsTerminal, true)
        let refused = await client.response(to: .harnessSwitch(taskID: id, .choose(harness: HarnessKind.codex.rawValue)))
        XCTAssertEqual(refused.error?.reason, .terminal)
        XCTAssertEqual(host.store.session(task.id)?.harness, .claudeCode)
        XCTAssertNil(host.store.session(task.id)?.sessionChain?.pending)

        try await server.setPermission(.terminal, allowed: true, for: try XCTUnwrap(client.host.deviceID))
        await client.switchHarness(id, .choose(harness: HarnessKind.codex.rawValue))
        XCTAssertEqual(host.store.session(task.id).map(TaskPermissionLevel.isElevated), true)
        try await server.setPermission(.terminal, allowed: false, for: try XCTUnwrap(client.host.deviceID))
        let switchID = try XCTUnwrap(client.harnessSwitchState(id)?.id)
        _ = try await host.store.changeSessionChain(id: task.id) {
            $0.providerOptions[CodexRunLocation.storageKey] = CodexRunLocation.askForApproval.rawValue
        }
        let back = await client.response(to: .harnessSwitch(taskID: id, .cancel(switchID: switchID)))
        XCTAssertEqual(back.error?.reason, .terminal, "Going back would raise what the task may do")
        _ = try await host.store.changeSessionChain(id: task.id) {
            $0.providerOptions[CodexRunLocation.storageKey] = CodexRunLocation.dangerFullAccess.rawValue
        }
        let same = await client.response(to: .harnessSwitch(taskID: id, .cancel(switchID: switchID)))
        XCTAssertTrue(same.ok, "The task already ran without asking")
    }

    func testAPlannedSwitchChecksTheDevicesPermissionAgainWhenItStarts() async throws {
        let (host, task, adapter) = try fixture()
        _ = try await host.store.changeSessionChain(id: task.id) { $0.status = .running }
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        await client.switchHarness(id, .choose(harness: HarnessKind.codex.rawValue))
        XCTAssertEqual(client.harnessSwitchState(id)?.stage, RemoteHarnessSwitchStage.planned)
        _ = try await host.store.changeSessionChain(id: task.id) {
            $0.providerOptions[ClaudeLaunchOption.permissionMode] = ClaudePermissionMode.bypassPermissions
            $0.status = .ready
        }
        host.taskMayHaveSettled(task.id)
        let draft = host.composerDrafts.tasks.draft(for: task.id)
        try await waitUntil { draft.plannedSwitchFailed && !draft.startsPlannedSwitch }
        XCTAssertEqual(host.store.session(task.id)?.harness, .claudeCode)
        XCTAssertEqual(draft.notice, HarnessSwitchError.needsFullAccess.localizedDescription)
        try await waitUntil { client.harnessSwitchState(id)?.failed == true }
        let sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
    }

    func testAnUncertainDeliveryIsSettledOnceAndUndoBringsTheMessageBack() async throws {
        for decision in RemoteHarnessSwitchAction.Decision.allCases {
            let (host, task, adapter) = try fixture(phase: .uncertain)
            let (client, _, close) = try await connect(to: host)
            defer { close() }
            let id = task.id.uuidString
            try await open(id, in: client)
            let state = try XCTUnwrap(client.harnessSwitchState(id))
            XCTAssertEqual(state.stage, RemoteHarnessSwitchStage.uncertain)
            let other = await client.response(to: .harnessSwitch(taskID: id, .choose(harness: HarnessKind.claudeCode.rawValue)))
            XCTAssertEqual(other.error?.reason, .changing)
            let switchID = try XCTUnwrap(state.id), draft = TaskComposerDraft()
            if decision == .undo {
                await client.undoHarnessSwitch(id, switchID, into: draft)
                XCTAssertEqual(draft.text, "Use plan A")
                XCTAssertEqual(host.store.session(task.id)?.harness, .claudeCode)
            } else {
                await client.switchHarness(id, .resolve(.keep, switchID: switchID))
                XCTAssertEqual(host.store.session(task.id)?.harness, .codex)
                XCTAssertEqual(client.harnessSwitchState(id)?.stage, RemoteHarnessSwitchStage.deliveredWithoutReply)
            }
            let again = await client.response(to: .harnessSwitch(taskID: id, .resolve(decision, switchID: switchID)))
            XCTAssertEqual(again.error?.code, .requestNotFound)
            let sends = await adapter.sends
            XCTAssertTrue(sends.isEmpty)
        }
    }

    func testUndoPutsTheMessageBeforeWhatWasTypedMeanwhile() async throws {
        let (host, task, _) = try fixture(phase: .uncertain)
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        let switchID = try XCTUnwrap(client.harnessSwitchState(id)?.id), draft = TaskComposerDraft()
        draft.text = "And the tests"
        await client.undoHarnessSwitch(id, switchID, into: draft)
        XCTAssertEqual(draft.text, "Use plan A\n\nAnd the tests")
    }

    func testTheDividerStandsOnTheFirstTurnAfterTheSwitchAndItsRecordIsReadOnDemand() async throws {
        let (host, task, _) = try fixture(origin: .codex, target: .claudeCode, phase: .prepared)
        _ = try await host.store.changeSessionChain(id: task.id) { $0.sessionChain?.confirm(at: Date()) }
        host.mutateTranscript(for: task.id, publishImmediately: true) { builder in
            builder = TranscriptBuilder(entries: [
                TranscriptEntry(createdAt: Date().addingTimeInterval(-500), content: .user(text: "Before")),
                TranscriptEntry(createdAt: Date().addingTimeInterval(-499), content: .assistant(text: "Done", isStreaming: false)),
                TranscriptEntry(createdAt: Date().addingTimeInterval(5), content: .user(text: "After")),
                TranscriptEntry(createdAt: Date().addingTimeInterval(6), content: .assistant(text: "Done too", isStreaming: false))
            ], limit: 100)
        }
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client)
        let conversation = try XCTUnwrap(client.conversations[id])
        let last = try XCTUnwrap(conversation.presentation.turns.last)
        XCTAssertEqual(Array(conversation.switchMarks.keys), [last.id])
        let mark = try XCTUnwrap(conversation.switchMarks[last.id])
        XCTAssertEqual(mark.harness, .claudeCode)
        let read = await client.readHandoff(id, markID: mark.id)
        XCTAssertEqual(read?.text, Self.record)
        let unknown = await client.response(to: .harnessSwitch(taskID: id, .readMark(markID: "gone")))
        XCTAssertEqual(unknown.error?.code, .requestNotFound)
    }

    func testAHostWithoutTheNewDesignOffersNothing() async throws {
        NewDesign.isOn = false
        let (host, task, _) = try fixture(phase: .prepared)
        let (client, _, close) = try await connect(to: host)
        defer { close() }
        let id = task.id.uuidString
        try await open(id, in: client, offersSwitch: false)
        XCTAssertFalse(client.offersHarnessSwitch)
        XCTAssertNil(client.composerStates[id]?.harnessSwitch)
        XCTAssertEqual(client.conversations[id]?.switchMarks.isEmpty, true)
        NewDesign.isOn = true
        XCTAssertNil(client.harnessSwitchState(id), "An older host's task shows no switch controls")
        NewDesign.isOn = false
        let refused = await client.response(to: .harnessSwitch(taskID: id, .choose(harness: HarnessKind.claudeCode.rawValue)))
        XCTAssertEqual(refused.error?.code, .notAllowed)
    }

    func testAPreviewStaysWithinItsBoundOnACharacterAndNewWordsDoNotBreakAClient() throws {
        XCTAssertNil(RemoteHarnessSwitchPreview(id: "a", text: "가나").truncated)
        let long = RemoteHarnessSwitchPreview(id: "a", text: String(repeating: "가", count: RemoteHarnessSwitchPreview.maxBytes / 2))
        XCTAssertEqual(long.truncated, true)
        XCTAssertLessThanOrEqual(long.text.utf8.count, RemoteHarnessSwitchPreview.maxBytes)
        XCTAssertTrue(long.text.allSatisfy { $0 == "가" })

        let later = Data("""
        {"stage":"paused","originHarness":"codex","originName":"Codex","targetHarness":"new-ai","targetName":"New AI",
         "carry":{"mode":"outline","userMessages":2},"extra":1,
         "choices":[{"harness":"codex","harnessName":"Codex","blocker":"maintenance"},{"harness":"new-ai","harnessName":"New AI"}]}
        """.utf8)
        let state = try JSONDecoder().decode(RemoteHarnessSwitchState.self, from: later)
        XCTAssertEqual(HarnessHandoffState(state).stage, .none)
        let choices = HarnessSwitchChoice.remote(state.choices, host: "Mac Studio", here: [])
        XCTAssertEqual(choices.map(\.harness), [.codex])
        XCTAssertNotNil(choices.first?.blocker, "A reason this client does not know still blocks")
    }
}
