import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class HarnessSwitchSendTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "switch-send-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
    }

    private func fixture(origin: HarnessKind = .claudeCode, target: HarnessKind, phase: PendingHarnessSwitch.Phase? = nil, returnsTo providerID: String? = nil,
                         switching: Bool = true, returnBoundary: TaskArchiveBoundary = .start,
                         adapter: SwitchScriptedAdapter) throws -> (AppModel, SessionRecord) {
        let runtime = root.appending(path: "runtime")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: runtime)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtime.path)
        var record = SessionRecord(harness: origin, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: "claude-origin")
        var chain = TaskSessionChain.starting(from: record, device: TaskSessionChain.thisDevice,
                                              at: Date().addingTimeInterval(-600))
        let switchTarget = HarnessSwitchTarget(harness: target, runtimeExecutableURL: runtime)
        if let providerID {
            _ = try chain.prepareSwitch(to: switchTarget, workspaceURL: root, options: nil, boundary: .start, context: "",
                                        device: TaskSessionChain.thisDevice, originContext: nil,
                                        at: Date().addingTimeInterval(-500))
            chain.noteTargetSession(providerID)
            chain.confirm(at: Date().addingTimeInterval(-500))
            record.sessionChain = chain
            if let entry = chain.activeEntry { record.use(entry) }
            let back = HarnessSwitchTarget(harness: origin, runtimeExecutableURL: runtime)
            _ = try chain.prepareSwitch(to: back, workspaceURL: root, options: nil, boundary: .start, context: "",
                                        device: TaskSessionChain.thisDevice, originContext: nil,
                                        at: Date().addingTimeInterval(-400))
            chain.confirm(at: Date().addingTimeInterval(-400))
        }
        if switching {
            _ = try chain.prepareSwitch(to: switchTarget, workspaceURL: root, options: nil, boundary: returnBoundary,
                                        context: "<yardlet-context source=\"handoff\">Earlier</yardlet-context>",
                                        device: TaskSessionChain.thisDevice, originContext: nil, at: Date())
        }
        if let phase, phase != .prepared {
            chain.markSent(PendingSwitchSend(
                targetHarness: target, targetProviderSessionID: "target-1",
                targetStorageLocation: TaskStorageLocation(scope: .native, connection: nil, runtimeExecutableURL: runtime,
                                                           workspaceURL: root),
                clientMessageUUID: UUID().uuidString.lowercased(), promptFingerprint: "x", startedAt: Date(),
                receivedFirstReply: false, messageText: "Use plan A"))
            chain.pending?.phase = phase
        }
        if switching || providerID != nil {
            record.sessionChain = chain
            if let entry = chain.entryInUse { record.use(entry) }
        }
        let suite = testDefaultsSuite("NativeHarnessClientTests.HarnessSwitchSend")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let model = AppModel(store: SessionStore(sessions: [record], repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry { _, _ in adapter },
            modelCatalogs: HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
                claudeConfigDirectory: root.appending(path: "claude"), codexHome: root.appending(path: "codex-home"),
                codexYardletHome: root.appending(path: "codex-yardlet")), environment: [:]),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults),
            preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
            sessionTitleResolver: { _ in nil },
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        model.runtimeSelections.select(runtime, for: target)
        model.runtimeSelections.select(runtime, for: origin)
        model.antigravityConversationStore = AntigravityConversationStore(root: root.appending(path: "agy"))
        return (model, record)
    }

    func testAnUncertainOrUnsettledSwitchRefusesEverySendWithoutReachingTheAgent() async throws {
        for (phase, error) in [(PendingHarnessSwitch.Phase.uncertain, HarnessSwitchError.deliveryUnknown),
                               (.sent, .alreadySwitching)] {
            let adapter = SwitchScriptedAdapter(kind: .grokBuild)
            let (model, record) = try fixture(target: .grokBuild, phase: phase, adapter: adapter)
            XCTAssertEqual(model.sendRefusal(for: record), .switchUnsettled(error))
            let sent = await model.send(HarnessUserInput(text: "Use plan A"), to: record, returning: .composer)
            XCTAssertFalse(sent)
            let sends = await adapter.sends
            XCTAssertTrue(sends.isEmpty)
            XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.phase, phase)
            do {
                _ = try await model.harnessSwitchWillSend(record.id, sending: "Use plan A", person: "Use plan A")
                XCTFail("expected a refusal")
            } catch {
                XCTAssertEqual(error as? HarnessSwitchError, phase == .sent ? .alreadySwitching : .deliveryUnknown)
            }
        }
    }

    func testAFailedFirstSendIsCheckedBeforeTheDraftComesBack() async throws {
        let uncertain = SwitchScriptedAdapter(kind: .grokBuild, failsSend: true)
        let (model, record) = try fixture(target: .grokBuild, adapter: uncertain)
        let sent = await model.send(HarnessUserInput(text: "Use plan A"), to: record, returning: .composer)
        XCTAssertFalse(sent)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.phase, .uncertain)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).text, "")
        let again = await model.send(HarnessUserInput(text: "Use plan A"), to: record, returning: .composer)
        XCTAssertFalse(again)
        let sends = await uncertain.sends
        XCTAssertEqual(sends.count, 1)
        XCTAssertTrue(sends.first?.text.contains("source=\"handoff\"") == true)
        XCTAssertNotNil(sends.first?.clientMessageID)

        let lost = SwitchScriptedAdapter(kind: .antigravityCLI, failsSend: true)
        let (other, task) = try fixture(target: .antigravityCLI, adapter: lost)
        let delivered = await other.send(HarnessUserInput(text: "Use plan B"), to: task, returning: .composer)
        XCTAssertFalse(delivered)
        XCTAssertEqual(other.store.session(task.id)?.harness, .claudeCode)
        XCTAssertEqual(other.store.session(task.id)?.providerSessionID, "claude-origin")
        XCTAssertNil(other.store.session(task.id)?.sessionChain?.pending)
        XCTAssertEqual(other.composerDrafts.tasks.draft(for: task.id).text, "Use plan B")
    }

    func testTheSameMessageIsNotSentAgainAfterItArrivedWithoutAReply() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(target: .grokBuild, phase: .deliveredWithoutReply, adapter: adapter)
        XCTAssertNil(model.sendRefusal(for: record))
        do {
            _ = try await model.harnessSwitchWillSend(record.id, sending: "Use  plan A", person: "Use  plan A")
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? HarnessSwitchError, .alreadyDelivered)
        }
        let uuid = try await model.harnessSwitchWillSend(record.id, sending: "Now plan B", person: "Now plan B")
        XCTAssertNil(uuid)
        XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
    }

    func testAReturnWhoseSessionCannotBeLoadedStartsANewSessionWithTheWholeConversation() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild, failsResume: true)
        let (model, record) = try fixture(target: .grokBuild, returnsTo: "grok-old", adapter: adapter)
        XCTAssertEqual(record.providerSessionID, "grok-old")
        XCTAssertEqual(record.sessionChain?.pending?.isReturn, true)
        try await model.attach(record, resumesExistingSession: true)
        let resumes = await adapter.resumes
        let creates = await adapter.creates
        XCTAssertEqual(resumes, ["grok-old"])
        XCTAssertEqual(creates, 1)
        let chain = try XCTUnwrap(model.store.session(record.id)?.sessionChain)
        XCTAssertEqual(chain.entries.first { $0.providerSessionID == "grok-old" }?.sessionGone, true)
        XCTAssertEqual(chain.pending?.isReturn, false)
        XCTAssertEqual(chain.pending?.phase, .prepared)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
        XCTAssertNotEqual(model.store.session(record.id)?.providerSessionID, "grok-old")
    }

    func testQueuedMessagesWaitForAnUnsettledSwitchAndTheFirstCarriesTheContextOnce() async throws {
        for phase in [PendingHarnessSwitch.Phase.uncertain, .sent] {
            let adapter = SwitchScriptedAdapter(kind: .grokBuild)
            let (model, record) = try fixture(target: .grokBuild, phase: phase, adapter: adapter)
            let item = QueuedFollowUp(draft: CodexComposerDraft("Queued while unsettled"))
            model.followUps.append(item, to: record.id)
            await model.sendQueuedNow(item.id, for: record)
            await model.stopAndSendQueued(item.id, for: record)
            model.scheduleFollowUpDrain(for: record.id)
            try await Task.sleep(for: .milliseconds(300))
            let sends = await adapter.sends
            let creates = await adapter.creates
            XCTAssertTrue(sends.isEmpty, "\(phase)")
            XCTAssertEqual(creates, 0, "\(phase)")
            XCTAssertEqual(model.followUps.item(item.id, in: record.id)?.state, .pending)
            XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.phase, phase)
            let queued = await model.submitFollowUp(HarnessUserInput(text: "Queue this"), action: .queue, to: record)
            XCTAssertFalse(queued)
            XCTAssertEqual(model.followUps.queue(for: record.id).count, 1)
            let remote = await AppModelRemoteBridge(model: model).perform(.actOnQueued(
                taskID: record.id.uuidString, itemID: "queued:\(item.id.uuidString)", action: .sendNow))
            XCTAssertEqual(remote?.code, .busy)

            let codex = SwitchScriptedAdapter(kind: .codex)
            let (codexModel, codexTask) = try fixture(target: .codex, phase: phase, adapter: codex)
            let codexQueued = await codexModel.submitFollowUp(HarnessUserInput(text: "Queue this"), action: .queue, to: codexTask)
            XCTAssertFalse(codexQueued)
            XCTAssertTrue(codexModel.followUps.queue(for: codexTask.id).isEmpty)

            let claude = SwitchScriptedAdapter(kind: .claudeCode)
            let (shellModel, shellTask) = try fixture(origin: .grokBuild, target: .claudeCode, phase: phase, adapter: claude)
            shellModel.runShellCommand("echo refused", in: shellTask)
            XCTAssertNil(shellModel.runningShellCommandBySessionID[shellTask.id])
            XCTAssertEqual(shellModel.composerDrafts.tasks.draft(for: shellTask.id).notice,
                           shellModel.sendRefusal(for: shellTask)?.message)
        }

        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(target: .grokBuild, adapter: adapter)
        let item = QueuedFollowUp(draft: CodexComposerDraft("Use plan A"))
        model.followUps.append(item, to: record.id)
        await model.sendQueuedNow(item.id, for: record)
        try await waitUntil { await !adapter.sends.isEmpty }
        let sends = await adapter.sends
        XCTAssertEqual(sends.count, 1)
        XCTAssertEqual(sends.first?.text.components(separatedBy: "<yardlet-context").count, 2)
        XCTAssertTrue(sends.first?.text.hasSuffix("Use plan A") == true)
        let pending = try XCTUnwrap(model.store.session(record.id)?.sessionChain?.pending)
        XCTAssertEqual(pending.phase, .sent)
        XCTAssertEqual(pending.send?.messageText, "Use plan A")
        XCTAssertNotNil(pending.send?.clientMessageUUID)
        XCTAssertEqual(sends.first?.clientMessageID, pending.send?.clientMessageUUID)
    }

    func testANotDeliveredSwitchGivesTheMessageBackBeforeTheQueueMoves() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(target: .grokBuild, phase: .sent, adapter: adapter)
        let later = QueuedFollowUp(draft: CodexComposerDraft("Then plan B"))
        model.followUps.append(later, to: record.id)
        await model.settleHarnessSwitch(record.id, as: .notDelivered, restoring: "Use plan A")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).text, "Use plan A")
        XCTAssertEqual(model.store.session(record.id)?.harness, .claudeCode)
        let sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
        XCTAssertEqual(model.followUps.item(later.id, in: record.id)?.state, .pending)
    }

    func testAShellCommandThatIsTheFirstMessageAfterASwitchIsJournaled() async throws {
        let adapter = SwitchScriptedAdapter(kind: .claudeCode)
        let (model, record) = try fixture(origin: .grokBuild, target: .claudeCode, adapter: adapter)
        model.runShellCommand("echo shell-output", in: record)
        try await waitUntil { await !adapter.sends.isEmpty }
        let sends = await adapter.sends
        XCTAssertEqual(sends.count, 1)
        XCTAssertEqual(sends.first?.text.components(separatedBy: "<yardlet-context").count, 2)
        let pending = try XCTUnwrap(model.store.session(record.id)?.sessionChain?.pending)
        XCTAssertEqual(pending.phase, .sent)
        XCTAssertNotNil(pending.send?.clientMessageUUID)
        XCTAssertEqual(sends.first?.clientMessageID, pending.send?.clientMessageUUID)
    }

    func testEditsCommandsAndRetriesWaitForTheSwitchToFinish() async throws {
        let finish = L10n.string("Send a message to finish switching to this AI first.")
        for phase in [PendingHarnessSwitch.Phase.uncertain, .sent, .prepared] {
            let claude = SwitchScriptedAdapter(kind: .claudeCode)
            let (model, record) = try fixture(origin: .grokBuild, target: .claudeCode, phase: phase, adapter: claude)
            let refusal = model.sendRefusal(for: record)?.message ?? finish
            let edited = await model.editMessage(.claudeMessage("Use plan A"), to: "Use plan B", in: record)
            XCTAssertEqual(edited, refusal, "\(phase)")
            XCTAssertNil(model.composerDrafts.tasks.draft(for: record.id).editState)

            let codex = SwitchScriptedAdapter(kind: .codex)
            let (codexModel, task) = try fixture(target: .codex, phase: phase, returnsTo: "thread-1", adapter: codex)
            XCTAssertEqual(task.providerSessionID, "thread-1")
            let compacted = await codexModel.submitFollowUp(HarnessUserInput(text: "/compact"), action: .automatic, to: task)
            XCTAssertFalse(compacted)
            await codexModel.runCodexComposerCommand(.compact, in: task)
            XCTAssertEqual(codexModel.composerDrafts.tasks.draft(for: task.id).notice,
                           codexModel.sendRefusal(for: task)?.message ?? finish)

            let state = CodexTaskState(thread: CodexTaskDecoder().thread(from: .object([
                "id": .string("thread-1"), "status": .object(["type": .string("idle")]),
                "turns": .array([.object(["id": .string("failed-turn"), "status": .string("failed"),
                                          "error": .object(["codexErrorInfo": .string("serverOverloaded")]),
                                          "items": .array([])])])
            ])))
            codexModel.composerDrafts.tasks.draft(for: task.id).notice = nil
            await codexModel.startCodexReview(.uncommittedChanges, in: task)
            XCTAssertEqual(codexModel.composerDrafts.tasks.draft(for: task.id).notice,
                           codexModel.sendRefusal(for: task)?.message ?? finish)
            let remote = await AppModelRemoteBridge(model: codexModel).runComposerCommand(
                taskID: task.id.uuidString, command: "compact", arguments: nil)
            if case let .failure(error) = remote { XCTAssertEqual(error.code, .busy) } else { XCTFail("\(phase)") }

            XCTAssertTrue(CodexTurnRecoveryProjection.canRetryNatively("failed-turn", in: state))
            codexModel.codexPresentations[task.id] = state
            await codexModel.retryTurn("failed-turn", in: task)
            let resumes = await codex.resumes
            let creates = await codex.creates
            let sends = await codex.sends
            XCTAssertEqual(resumes, [], "\(phase)")
            XCTAssertEqual(creates, 0, "\(phase)")
            XCTAssertEqual(sends.count, 0, "\(phase)")
            XCTAssertEqual(codexModel.store.session(task.id)?.sessionChain?.pending?.phase, phase)
        }
    }

    func testOnlyTurnsInTheCurrentHarnessesRangeCanBeEdited() async throws {
        let adapter = SwitchScriptedAdapter(kind: .claudeCode)
        let (model, record) = try fixture(origin: .grokBuild, target: .claudeCode, adapter: adapter)
        _ = try await model.store.changeSessionChain(id: record.id) { $0.sessionChain?.confirm(at: Date()) }
        let earlier = TranscriptEntry(createdAt: Date().addingTimeInterval(-300), content: .user(text: "Asked the other AI"))
        model.mutateTranscript(for: record.id, publishImmediately: true) { builder in
            builder = TranscriptBuilder(entries: [earlier], limit: 100)
        }
        let edited = await model.editMessage(.claudeMessage("Asked the other AI"), to: "Changed", in: record)
        XCTAssertEqual(edited, L10n.string("This message can no longer be edited."))
        XCTAssertNil(model.composerDrafts.tasks.draft(for: record.id).editState)
        XCTAssertFalse(model.harnessSwitchAllowsEdit(of: record, turnAt: earlier.createdAt))
        XCTAssertTrue(model.harnessSwitchAllowsEdit(of: record, turnAt: Date()))
    }

    func testASwitchWaitsForARunningShellCommand() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(target: .grokBuild, switching: false, adapter: adapter)
        model.runShellCommand("sleep 2", in: record)
        XCTAssertNotNil(model.runningShellCommandBySessionID[record.id])
        do {
            _ = try await model.switchHarness(of: record, to: HarnessSwitchTarget(harness: .grokBuild,
                                                                                  runtimeExecutableURL: record.runtimeExecutableURL))
            XCTFail("expected the switch to wait")
        } catch {
            XCTAssertEqual(error as? HarnessSwitchError, .busy)
        }
        XCTAssertNil(model.store.session(record.id)?.sessionChain)
    }

    func testStartingOverAfterAGoneSessionLeavesTheMessageInFlightOutOfTheContext() async throws {
        let earlier = TranscriptEntry(createdAt: Date().addingTimeInterval(-300), content: .user(text: "Earlier plan"))
        let inFlight = TranscriptEntry(createdAt: Date(), content: .user(text: "Message in flight"))
        let boundary = TaskArchiveBoundary(sequence: 1, itemKey: earlier.id.uuidString)
        let adapter = SwitchScriptedAdapter(kind: .grokBuild, failsResume: true)
        let (model, record) = try fixture(target: .grokBuild, returnsTo: "grok-old", returnBoundary: boundary, adapter: adapter)
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: record.harness.rawValue, providerSessionID: record.providerSessionID,
            enrolledReason: .started))
        _ = try await model.conversationArchive.store.syncItems(
            taskID: record.id, items: ConversationArchiveProjection.records(from: [earlier, inFlight]), anchorKey: nil,
            droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        let stored = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertEqual(stored.map(\.sequence), [1, 2])

        try await Task.sleep(for: .milliseconds(20))
        let sentAt = Date()
        try await Task.sleep(for: .milliseconds(20))
        try await model.attach(record, resumesExistingSession: true)
        let chain = try XCTUnwrap(model.store.session(record.id)?.sessionChain)
        let pending = try XCTUnwrap(chain.pending)
        XCTAssertEqual(pending.isReturn, false)
        XCTAssertEqual(chain.entry(pending.targetEntryID)?.ranges.first?.contains(sentAt), true)
        XCTAssertEqual(chain.entry(pending.originEntryID)?.ranges.last?.contains(sentAt), false)
        XCTAssertEqual(pending.boundary, boundary)
        XCTAssertTrue(pending.context.contains("Earlier plan"), pending.context)
        XCTAssertFalse(pending.context.contains("Message in flight"), pending.context)
    }

    func testPassingThroughAHarnessWithoutApprovalsKeepsTheStageThePersonChose() async throws {
        let adapter = SwitchScriptedAdapter(kind: .pi)
        let (model, record) = try fixture(target: .pi, switching: false, adapter: adapter)
        let runtime = record.runtimeExecutableURL
        model.runtimeSelections.select(runtime, for: .codex)
        let onPi = try await model.switchHarness(of: record, to: HarnessSwitchTarget(harness: .pi, runtimeExecutableURL: runtime))
        XCTAssertEqual(onPi.sessionChain?.entryInUse?.carriedStage, String(PermissionStage.asks.rawValue))
        _ = try await model.harnessSwitchWillSend(record.id, sending: "Go", person: "Go")
        _ = try await model.store.changeSessionChain(id: record.id) { $0.sessionChain?.confirm(at: Date()) }
        let onCodex = try await model.switchHarness(of: try XCTUnwrap(model.store.session(record.id)),
                                                    to: HarnessSwitchTarget(harness: .codex, runtimeExecutableURL: runtime))
        XCTAssertEqual(onCodex.harness, .codex)
        XCTAssertEqual(onCodex.providerOptions[CodexRunLocation.storageKey], CodexRunLocation.askForApproval.rawValue)
    }

    func testClaudesOwnRewindIsUsedOnlyInTheSessionTheTurnRanIn() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(target: .grokBuild, returnsTo: "grok-old", adapter: adapter)
        var claude = record
        let origin = try XCTUnwrap(record.sessionChain?.entries.first { $0.harness == .claudeCode })
        claude.use(origin)
        let earlier = Date().addingTimeInterval(-550)
        XCTAssertEqual(model.fileRewindRoute(for: claude, turnStartedAt: earlier),
                       FileRewindCenter.route(harnessRewindsFiles: true))
        claude.providerSessionID = "another-claude-session"
        XCTAssertEqual(model.fileRewindRoute(for: claude, turnStartedAt: earlier),
                       FileRewindCenter.route(harnessRewindsFiles: false))
        XCTAssertEqual(model.fileRewindRoute(for: record, turnStartedAt: Date().addingTimeInterval(-450)),
                       FileRewindCenter.route(harnessRewindsFiles: false))
    }
}

actor SwitchScriptedAdapter: HarnessAdapter {
    nonisolated let kind: HarnessKind
    private let failsSend: Bool
    private let failsResume: Bool
    private(set) var sends: [HarnessUserInput] = []
    private(set) var resumes: [String] = []
    private(set) var creates = 0

    init(kind: HarnessKind, failsSend: Bool = false, failsResume: Bool = false) {
        self.kind = kind
        self.failsSend = failsSend
        self.failsResume = failsResume
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        HarnessRuntimeDescriptor(harness: kind, executableURL: URL(filePath: "/tmp/stub"), version: "stub",
                                 capabilities: .unavailable, fingerprint: "stub")
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        creates += 1
        return HarnessSessionHandle(harness: kind, localSessionID: request.localSessionID,
                                    providerSessionID: "new-\(creates)", workspaceURL: request.workspaceURL)
    }

    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
        resumes.append(providerSessionID)
        if failsResume {
            throw HarnessAdapterError.capabilityUnavailable("\(kind.displayName) does not advertise ACP session loading")
        }
        return HarnessSessionHandle(harness: kind, localSessionID: localSessionID, providerSessionID: providerSessionID,
                                    workspaceURL: workspaceURL)
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        try await send(HarnessUserInput(text: prompt), to: session)
    }

    func send(_ input: HarnessUserInput, to session: HarnessSessionHandle) async throws {
        sends.append(input)
        if failsSend { throw HarnessAdapterError.invalidProviderEvent("The connection closed") }
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {}
    func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}
    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> { AsyncStream { _ in } }
    func close(_ session: HarnessSessionHandle) async {}
}
