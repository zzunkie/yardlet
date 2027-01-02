import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class HarnessSwitchSendTests: XCTestCase {
    private var root: URL!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "switch-send-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { [root] in try? FileManager.default.removeItem(at: root!) }
    }

    private func fixture(origin: HarnessKind = .claudeCode, target: HarnessKind, phase: PendingHarnessSwitch.Phase? = nil, returnsTo providerID: String? = nil,
                         switching: Bool = true, returnBoundary: TaskArchiveBoundary = .start, saves: SwitchSaveGate? = nil,
                         providerSessionID: String = "claude-origin", drafts: (any ComposerDraftRepository)? = nil,
                         adapter: SwitchScriptedAdapter, others: [HarnessKind: SwitchScriptedAdapter] = [:],
                         registry: HarnessRegistry? = nil) throws -> (AppModel, SessionRecord) {
        let runtime = root.appending(path: "runtime")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: runtime)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtime.path)
        var record = SessionRecord(harness: origin, workspaceURL: root, runtimeExecutableURL: runtime, title: "Switch",
                                   createdAt: Date().addingTimeInterval(-600), providerSessionID: providerSessionID)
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
        self.defaults = defaults
        let repository: any SessionRepository = saves.map { SwitchSaveFailingRepository(gate: $0) } ?? InMemorySessionRepository()
        let model = makeModel(record, repository: repository, adapter: adapter, drafts: drafts, others: others, registry: registry)
        model.runtimeSelections.select(runtime, for: target)
        model.runtimeSelections.select(runtime, for: origin)
        return (model, record)
    }

    private func makeModel(_ record: SessionRecord, repository: any SessionRepository, adapter: SwitchScriptedAdapter,
                           drafts: (any ComposerDraftRepository)?, others: [HarnessKind: SwitchScriptedAdapter] = [:],
                           registry: HarnessRegistry? = nil) -> AppModel {
        let defaults: UserDefaults = self.defaults
        let model = AppModel(store: SessionStore(sessions: [record], repository: repository),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: registry ?? HarnessRegistry { kind, _ in others[kind] ?? adapter },
            modelCatalogs: HarnessModelCatalogStore(locations: HarnessModelSettingsLocations(
                claudeConfigDirectory: root.appending(path: "claude"), codexHome: root.appending(path: "codex-home"),
                codexYardletHome: root.appending(path: "codex-yardlet")), environment: [:]),
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults),
            preferences: defaults,
            codexPendingRequestRepository: UserDefaultsCodexPendingServerRequestRepository(defaults: defaults),
            codexTimelineItemRepository: UserDefaultsCodexTimelineItemRepository(defaults: defaults),
            codexHistorySelectionRepository: UserDefaultsCodexHistorySelectionRepository(defaults: defaults),
            transcriptRepository: UserDefaultsTranscriptRepository(defaults: defaults),
            composerDraftRepository: drafts ?? InMemoryComposerDraftRepository(),
            sessionTitleResolver: { _ in nil },
            restoresIndexOnLaunch: false)
        addTeardownBlock { await model.shutdown() }
        model.antigravityConversationStore = AntigravityConversationStore(root: root.appending(path: "agy"))
        return model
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
                _ = try await model.harnessSwitchWillSend(record.id, sending: "Use plan A", person: CodexComposerDraft("Use plan A"))
                XCTFail("expected a refusal")
            } catch {
                XCTAssertEqual(error as? HarnessSwitchError, phase == .sent ? .alreadySwitching : .deliveryUnknown)
            }
        }
    }

    func testThePersonChoosesWhatGoesAndChoosingTheFirstAIAgainUndoesTheSwitch() async throws {
        let adapter = SwitchScriptedAdapter(kind: .claudeCode)
        let (model, record) = try fixture(origin: .cursorAgent, target: .claudeCode, switching: false, adapter: adapter)
        let image = root.appending(path: "login.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: image)
        let entries = [
            TranscriptEntry(createdAt: Date().addingTimeInterval(-300), content: .user(
                text: "Fix the login", images: [TranscriptImageAttachment(url: image, name: "login.png")])),
            TranscriptEntry(createdAt: Date().addingTimeInterval(-299), content: .assistant(text: "Fixed it", isStreaming: false)),
        ]
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.cursorAgent.rawValue, providerSessionID: "claude-origin",
            enrolledReason: .started))
        _ = try await model.conversationArchive.store.syncItems(
            taskID: record.id, items: ConversationArchiveProjection.records(from: entries), anchorKey: nil,
            droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        func pending() throws -> PendingHarnessSwitch { try XCTUnwrap(model.store.session(record.id)?.sessionChain?.pending) }

        try await model.chooseHarnessForNextMessage(.claudeCode, in: record.id)
        let carry = try XCTUnwrap(pending().carry)
        XCTAssertEqual(carry.mode, .full)
        XCTAssertEqual(carry.userMessages, 1)
        XCTAssertFalse(carry.readsOriginAppTurns)
        XCTAssertTrue(try pending().context.contains("Fix the login"))
        XCTAssertTrue(try pending().context.contains(image.path(percentEncoded: false)))
        XCTAssertEqual(model.harnessSwitchImages(for: record.id), [image])

        try await model.setHarnessSwitchMode(.none, for: record.id)
        XCTAssertEqual(try pending().context, "")
        XCTAssertNil(model.harnessSwitchContext(for: record.id))
        XCTAssertTrue(model.harnessSwitchImages(for: record.id).isEmpty)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.entryInUse?.ranges.last?.handoff, "")

        try await model.chooseHarnessForNextMessage(.cursorAgent, in: record.id)
        XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending)
        XCTAssertEqual(model.store.session(record.id)?.harness, .cursorAgent)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.entries.count, 1)

        try await model.chooseHarnessForNextMessage(.claudeCode, in: record.id)
        XCTAssertEqual(try pending().carry?.mode, .full)
        let current = try XCTUnwrap(model.store.session(record.id))
        let leaves = model.chooseHarnessSwitchMode(.none, for: record.id)
        let sentAlone = await model.send(HarnessUserInput(text: "Only this"), to: current, returning: .composer)
        try await leaves.value
        XCTAssertEqual(try pending().carry?.mode, HarnessSwitchContextMode.none)
        XCTAssertTrue(sentAlone)
        let alone = await adapter.sends
        XCTAssertEqual(alone.map(\.text), ["Only this"])
        XCTAssertTrue(alone.first?.images.isEmpty == true)
    }

    func testATaskThatWasNeverOpenedHereHandsItsConversationOver() async throws {
        let adapter = SwitchScriptedAdapter(kind: .claudeCode)
        let (model, record) = try fixture(origin: .cursorAgent, target: .claudeCode, switching: false, adapter: adapter)
        model.mutateTranscript(for: record.id, publishImmediately: true) { builder in
            builder = TranscriptBuilder(entries: [
                TranscriptEntry(createdAt: Date().addingTimeInterval(-300), content: .user(text: "Fix the login", images: [])),
                TranscriptEntry(createdAt: Date().addingTimeInterval(-299), content: .assistant(text: "Fixed it", isStreaming: false)),
            ], limit: 10)
        }
        await model.flushConversationArchive()
        let isKnown = try await model.conversationArchive.isEnrolled(record.id)
        XCTAssertFalse(isKnown)

        try await model.chooseHarnessForNextMessage(.claudeCode, in: record.id)
        let pending = try XCTUnwrap(model.store.session(record.id)?.sessionChain?.pending)
        XCTAssertTrue(pending.context.contains("Fix the login"))
        XCTAssertTrue(pending.context.contains("Fixed it"))
        XCTAssertEqual(pending.carry?.userMessages, 1)
    }

    func testAChoiceThatCouldNotBeSavedStopsTheMessageInsteadOfSendingTheWholeRecord() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let gate = SwitchSaveGate()
        let (model, record) = try fixture(origin: .cursorAgent, target: .grokBuild, switching: false, saves: gate,
                                          adapter: adapter)
        let entries = [TranscriptEntry(createdAt: Date().addingTimeInterval(-300), content: .user(text: "Fix the login", images: []))]
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.cursorAgent.rawValue, providerSessionID: "claude-origin",
            enrolledReason: .started))
        _ = try await model.conversationArchive.store.syncItems(
            taskID: record.id, items: ConversationArchiveProjection.records(from: entries), anchorKey: nil,
            droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.carry?.mode, .full)
        await gate.setFailing(true)
        let change = model.chooseHarnessSwitchMode(.short, for: record.id)
        let current = try XCTUnwrap(model.store.session(record.id))
        let sent = await model.send(HarnessUserInput(text: "Review it"), to: current, returning: .composer)
        XCTAssertFalse(sent)
        do {
            try await change.value
            XCTFail("expected the save to fail")
        } catch {}
        let sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.phase, .prepared)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.carry?.mode, .full)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).text, "Review it")
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).notice, HarnessSwitchError.modeNotSaved.errorDescription)

        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).switchMode, .short)
        model.runtimeSelections.select(record.runtimeExecutableURL, for: .cursorAgent)
        do {
            try await model.chooseHarnessForNextMessage(.cursorAgent, in: record.id)
            XCTFail("expected the save to fail")
        } catch {}
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).switchMode, .short)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.carry?.mode, .full)
        let again = await model.send(HarnessUserInput(text: "Review it"), to: current, returning: .composer)
        XCTAssertFalse(again)
        let none = await adapter.sends
        XCTAssertTrue(none.isEmpty)
    }

    func testAChoiceOnASwitchPreparedWithoutAKnownHandoffIsNeverSentAsTheOldOne() async throws {
        for (mode, returnsTo) in [(HarnessSwitchContextMode.none, nil), (.short, nil), (.none, "grok-old"), (.short, "grok-old")] {
            let label = "\(mode) \(returnsTo ?? "new")"
            let adapter = SwitchScriptedAdapter(kind: .grokBuild, failsResume: returnsTo != nil)
            let (model, record) = try fixture(target: .grokBuild, returnsTo: returnsTo, adapter: adapter)
            XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending?.carry)
            model.composerDrafts.tasks.draft(for: record.id).switchMode = mode
            let sent = await model.send(HarnessUserInput(text: "Use plan A"), to: record, returning: .composer)
            XCTAssertFalse(sent, label)
            let sends = await adapter.sends
            XCTAssertTrue(sends.isEmpty, label)
            XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending, label)
            XCTAssertEqual(model.store.session(record.id)?.harness, .claudeCode, label)
            XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).text, "Use plan A", label)
            if returnsTo == nil {
                XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).notice,
                               HarnessSwitchError.modeNotSaved.errorDescription)
            }
        }
    }

    func testImagesGoAgainOnlyWhenTheNewAISaidItTakesThem() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(origin: .cursorAgent, target: .grokBuild, switching: false, adapter: adapter)
        let image = root.appending(path: "login.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: image)
        let entries = [TranscriptEntry(createdAt: Date().addingTimeInterval(-300), content: .user(
            text: "Fix the login", images: [TranscriptImageAttachment(url: image, name: "login.png")]))]
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.cursorAgent.rawValue, providerSessionID: "claude-origin",
            enrolledReason: .started))
        _ = try await model.conversationArchive.store.syncItems(
            taskID: record.id, items: ConversationArchiveProjection.records(from: entries), anchorKey: nil,
            droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        XCTAssertEqual(model.harnessSwitchImages(for: record.id), [image])
        var refuses = ProviderCapabilityState.empty
        refuses.acceptsImageInput = false
        model.providerCapabilitiesBySessionID[record.id] = refuses
        XCTAssertTrue(model.harnessSwitchImages(for: record.id).isEmpty)
        let current = try XCTUnwrap(model.store.session(record.id))
        let state = HarnessHandoffState.make(record: current, planned: nil, negotiatedImageInput: false)
        XCTAssertTrue(state.notes.contains(L10n.string("This AI doesn't take images, so only their locations go.")))
        let sent = await model.send(HarnessUserInput(text: "Review it"), to: current, returning: .composer)
        XCTAssertTrue(sent)
        let sends = await adapter.sends
        XCTAssertTrue(sends.first?.images.isEmpty == true)
        XCTAssertTrue(sends.first?.text.contains(image.path(percentEncoded: false)) == true)
        XCTAssertTrue(sends.first?.text.contains("Fix the login") == true)
        XCTAssertTrue(model.store.session(record.id)?.sessionChain?.entryInUse?.ranges.last?.handoff?
            .contains("Fix the login") == true)
    }

    func testAChoiceMadeWhileTheTurnRunsWaitsUntilTheTaskIsIdle() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(origin: .cursorAgent, target: .grokBuild, switching: false, adapter: adapter)
        _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .running }
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        XCTAssertEqual(draft.plannedSwitch, .grokBuild)
        XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending)
        let running = try XCTUnwrap(model.store.session(record.id))
        XCTAssertEqual(HarnessHandoffState.make(record: running, planned: draft.plannedSwitch).stage, .planned)

        let queued = QueuedFollowUp(draft: CodexComposerDraft("After the switch"))
        model.followUps.append(queued, to: record.id)
        XCTAssertFalse(model.sendsQueueNext(record.id))
        await model.sendQueuedNow(queued.id, for: running)
        await model.stopAndSendQueued(queued.id, for: running)
        var sent = await adapter.sends
        XCTAssertTrue(sent.isEmpty)
        XCTAssertEqual(model.followUps.item(queued.id, in: record.id)?.state, .pending)

        _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .ready }
        model.taskMayHaveSettled(record.id)
        XCTAssertTrue(draft.startsPlannedSwitch)
        XCTAssertFalse(model.sendsQueueNext(record.id))
        let idle = try XCTUnwrap(model.store.session(record.id))
        await model.sendQueuedNow(queued.id, for: idle)
        await model.stopAndSendQueued(queued.id, for: idle)
        sent = await adapter.sends
        XCTAssertTrue(sent.isEmpty)
        model.taskMayHaveSettled(record.id)
        try await waitUntil { await !adapter.sends.isEmpty || draft.notice != nil }
        XCTAssertNil(draft.notice)
        XCTAssertNil(draft.plannedSwitch)
        let sends = await adapter.sends
        XCTAssertEqual(sends.count, 1)
        XCTAssertTrue(sends.first?.text.hasSuffix("After the switch") == true)
        let now = try XCTUnwrap(model.store.session(record.id))
        XCTAssertEqual(now.harness, .grokBuild)
        XCTAssertEqual(now.sessionChain?.pending?.send?.messageText, "After the switch")
    }

    func testAQueuedMessageThatWasConnectingWhenAnotherAIWasChosenWaitsAndGoesOnceToIt() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild, resumeDelay: .milliseconds(400))
        let (model, record) = try fixture(origin: .cursorAgent, target: .grokBuild, switching: false, adapter: adapter)
        let queued = QueuedFollowUp(draft: CodexComposerDraft("After the switch"))
        model.followUps.append(queued, to: record.id)
        let sending = Task { await model.sendQueuedNow(queued.id, for: record) }
        try await waitUntil { await adapter.resumes.count == 1 }
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        XCTAssertEqual(draft.plannedSwitch, .grokBuild)
        await sending.value
        var sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
        XCTAssertEqual(model.followUps.queue(for: record.id).map(\.id), [queued.id])
        XCTAssertEqual(model.followUps.item(queued.id, in: record.id)?.state, .pending)
        XCTAssertEqual(model.store.session(record.id)?.harness, .cursorAgent)

        try await waitUntil { await !adapter.sends.isEmpty }
        sends = await adapter.sends
        XCTAssertEqual(sends.count, 1)
        XCTAssertTrue(sends.first?.text.hasSuffix("After the switch") == true)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
        XCTAssertTrue(model.followUps.queue(for: record.id).isEmpty)
    }

    func testAQueuedMessageStopsAfterItsJournalWhenAnotherAIIsChosenMeanwhile() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let gate = SwitchSaveGate()
        let (model, record) = try fixture(target: .grokBuild, saves: gate, adapter: adapter)
        let item = QueuedFollowUp(draft: CodexComposerDraft("Use plan A"))
        model.followUps.append(item, to: record.id)
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        await gate.setOnSaving { saved in
            if saved.sessionChain?.pending?.phase == .sent { draft.plannedSwitch = .pi }
        }
        await model.sendQueuedNow(item.id, for: record)
        let sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
        let pending = model.store.session(record.id)?.sessionChain?.pending
        XCTAssertEqual(pending?.phase, .prepared)
        XCTAssertNil(pending?.send)
        XCTAssertEqual(model.followUps.queue(for: record.id).map(\.state), [.pending])
        XCTAssertEqual(draft.plannedSwitch, .pi)
    }

    func testAQueuedMessageWhoseJournalCannotBeTakenBackStaysQueuedAndIsNotSent() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let gate = SwitchSaveGate()
        let (model, record) = try fixture(target: .grokBuild, saves: gate, adapter: adapter)
        let item = QueuedFollowUp(draft: CodexComposerDraft("Use plan A"))
        model.followUps.append(item, to: record.id)
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        await gate.setFailingTakeBack(true)
        await gate.setOnSaving { saved in
            if saved.sessionChain?.pending?.phase == .sent { draft.plannedSwitch = .pi }
        }
        await model.sendQueuedNow(item.id, for: record)
        let sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
        XCTAssertNotNil(draft.notice)
        XCTAssertEqual(model.followUps.queue(for: record.id).map(\.id), [item.id])
        XCTAssertEqual(model.followUps.queue(for: record.id).map(\.state), [.pending])
        XCTAssertNil(model.errorBySessionID[record.id])
        try await waitUntil { draft.plannedSwitchFailed }
        XCTAssertEqual(draft.plannedSwitch, .pi)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)

        await gate.setFailingTakeBack(false)
        await gate.setOnSaving { _ in }
        model.runtimeSelections.select(record.runtimeExecutableURL, for: .pi)
        try await model.chooseHarnessForNextMessage(.pi, in: record.id)
        try await waitUntil { await !adapter.sends.isEmpty }
        let sent = await adapter.sends
        XCTAssertEqual(sent.count, 1)
        XCTAssertTrue(sent.first?.text.hasSuffix("Use plan A") == true)
        XCTAssertEqual(model.store.session(record.id)?.harness, .pi)
        XCTAssertNil(draft.plannedSwitch)
    }

    func testCancellingAPlannedSwitchWhileItIsBeingPreparedLeavesTheTaskWithItsAI() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let gate = SwitchSaveGate()
        let (model, record) = try fixture(origin: .cursorAgent, target: .grokBuild, switching: false, saves: gate,
                                          adapter: adapter)
        _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .running }
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        await gate.setOnSaving { saved in
            if saved.harness == .grokBuild { model.endPlannedHarnessSwitch(record.id) }
        }
        _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .ready }
        model.taskMayHaveSettled(record.id)
        XCTAssertTrue(draft.startsPlannedSwitch)
        try await waitUntil { !draft.startsPlannedSwitch }
        XCTAssertNil(draft.plannedSwitch)
        XCTAssertNil(draft.notice)
        XCTAssertEqual(model.store.session(record.id)?.harness, .cursorAgent)
        XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending)
        let sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
    }

    func testReplacingAPreparedSwitchWhoseNewSaveFailsKeepsTheFirstOne() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let gate = SwitchSaveGate()
        let (model, record) = try fixture(origin: .cursorAgent, target: .grokBuild, switching: false, saves: gate,
                                          adapter: adapter)
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        try await model.chooseHarnessSwitchMode(.short, for: record.id).value
        model.runtimeSelections.select(record.runtimeExecutableURL, for: .pi)
        await gate.setFailingHarness(.pi)
        do {
            try await model.chooseHarnessForNextMessage(.pi, in: record.id)
            XCTFail("expected the save to fail")
        } catch {}
        let now = try XCTUnwrap(model.store.session(record.id))
        XCTAssertEqual(now.harness, .grokBuild)
        XCTAssertEqual(now.sessionChain?.pending?.phase, .prepared)
        XCTAssertEqual(now.sessionChain?.pending?.carry?.mode, .short)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).switchMode, .short)
        let sent = await model.send(HarnessUserInput(text: "Review it"), to: now, returning: .composer)
        XCTAssertTrue(sent)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.send?.targetHarness, .grokBuild)
    }

    private enum FailedSwitchRetry {
        case switches, cancelled, backOnTheCurrentAI, cancelledButNotRestored, backToTheFirstAI, backToTheFirstAIButNotRestored

        var returnsToTheFirstAI: Bool { self == .backToTheFirstAI || self == .backToTheFirstAIButNotRestored }
    }

    func testCancellingAReplacementWhileItIsSavedBringsBackTheFirstSwitchOrHoldsTheQueue() async throws {
        let runs: [(Bool, FailedSwitchRetry)] = [(false, .switches), (true, .switches), (true, .cancelled),
                                                 (true, .backOnTheCurrentAI), (true, .cancelledButNotRestored),
                                                 (true, .backToTheFirstAI), (true, .backToTheFirstAIButNotRestored)]
        for (restoreFails, retrying) in runs {
            let adapter = SwitchScriptedAdapter(kind: .grokBuild)
            let pi = SwitchScriptedAdapter(kind: .pi), cursor = SwitchScriptedAdapter(kind: .cursorAgent)
            let others: [HarnessKind: SwitchScriptedAdapter] = [.pi: pi, .cursorAgent: cursor]
            let sends = { () async -> [HarnessKind: [String]] in
                [.grokBuild: await adapter.sends.map(\.text), .pi: await pi.sends.map(\.text),
                 .cursorAgent: await cursor.sends.map(\.text)]
            }
            let nothing: [HarnessKind: [String]] = [.grokBuild: [], .pi: [], .cursorAgent: []]
            let gate = SwitchSaveGate()
            let drafts = InMemoryComposerDraftRepository()
            let (model, record) = try fixture(origin: .cursorAgent, target: .grokBuild, switching: false, saves: gate,
                                              drafts: drafts, adapter: adapter, others: others)
            try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
            model.runtimeSelections.select(record.runtimeExecutableURL, for: .pi)
            _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .running }
            try await model.chooseHarnessForNextMessage(.pi, in: record.id)
            let draft = model.composerDrafts.tasks.draft(for: record.id)
            XCTAssertEqual(draft.plannedSwitch, .pi)
            let queued = QueuedFollowUp(draft: CodexComposerDraft("After the switch"))
            if restoreFails { model.followUps.append(queued, to: record.id) }
            await gate.setOnSaving { saved in
                if saved.harness == .pi { model.endPlannedHarnessSwitch(record.id) }
            }
            _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .ready }
            if restoreFails { await gate.setFailingHarness(.grokBuild) }
            model.taskMayHaveSettled(record.id)
            try await waitUntil { !draft.startsPlannedSwitch }
            model.scheduleFollowUpDrain(for: record.id)
            try await Task.sleep(for: .milliseconds(200))
            let before = await sends()
            XCTAssertEqual(before, nothing)
            let now = try XCTUnwrap(model.store.session(record.id))
            if restoreFails {
                XCTAssertEqual(draft.notice, "The task could not be saved.")
                XCTAssertTrue(draft.plannedSwitchFailed)
                XCTAssertFalse(model.sendsQueueNext(record.id))
                XCTAssertEqual(model.followUps.item(queued.id, in: record.id)?.state, .pending)
                await model.sendPersonsMessage(HarnessUserInput(text: "Another one"), to: now)
                XCTAssertEqual(draft.text, "Another one")

                model.composerDrafts.persistNow()
                let relaunched = makeModel(now, repository: InMemorySessionRepository(), adapter: adapter, drafts: drafts,
                                           others: others)
                let kept = relaunched.composerDrafts.tasks.draft(for: record.id)
                XCTAssertEqual(kept.plannedSwitch, .grokBuild)
                XCTAssertTrue(kept.plannedSwitchFailed)
                relaunched.followUps.append(queued, to: record.id)
                relaunched.taskMayHaveSettled(record.id)
                relaunched.scheduleFollowUpDrain(for: record.id)
                await relaunched.sendPersonsMessage(HarnessUserInput(text: "After restarting"), to: now)
                try await Task.sleep(for: .milliseconds(200))
                let after = await sends()
                XCTAssertEqual(after, nothing)
                XCTAssertFalse(relaunched.sendsQueueNext(record.id))

                await gate.setFailingHarness(nil)
                await gate.setOnSaving { _ in }
                let retried: HarnessKind = retrying.returnsToTheFirstAI ? .cursorAgent : .grokBuild
                await gate.hold(retried)
                addTeardownBlock { await gate.release() }
                let retry = Task { try await model.chooseHarnessForNextMessage(retried, in: record.id) }
                try await waitUntil { await gate.isHolding }
                do {
                    try await model.chooseHarnessForNextMessage(retried == .grokBuild ? .cursorAgent : .grokBuild,
                                                                in: record.id)
                    XCTFail("expected another AI to be refused while the retry is saved")
                } catch {
                    XCTAssertEqual(error as? HarnessSwitchError, .busy)
                }
                switch retrying {
                case .switches: break
                case .backOnTheCurrentAI, .backToTheFirstAI: try await model.chooseHarnessForNextMessage(.pi, in: record.id)
                case .backToTheFirstAIButNotRestored:
                    try await model.chooseHarnessForNextMessage(.pi, in: record.id)
                    await gate.setFailingHarness(.pi)
                case .cancelled: model.endPlannedHarnessSwitch(record.id)
                case .cancelledButNotRestored:
                    model.endPlannedHarnessSwitch(record.id)
                    await gate.setFailingHarness(.pi)
                }
                let sending = Task { await model.sendPersonsMessage(HarnessUserInput(text: "During the retry"), to: now) }
                try await Task.sleep(for: .milliseconds(200))
                let during = await sends()
                XCTAssertEqual(during, nothing)
                XCTAssertTrue(draft.plannedSwitchFailed)
                XCTAssertEqual(model.composerDrafts.tasks.heldSwitches[record.id], .grokBuild)
                XCTAssertTrue(model.waitsForPlannedSwitch(record.id))
                await gate.release()
                let outcome = await retry.result
                await sending.value
                switch retrying {
                case .switches:
                    XCTAssertNoThrow(try outcome.get())
                    XCTAssertFalse(draft.plannedSwitchFailed)
                    XCTAssertNil(draft.plannedSwitch)
                    XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
                case .cancelled, .backOnTheCurrentAI, .backToTheFirstAI:
                    XCTAssertNoThrow(try outcome.get())
                    XCTAssertFalse(draft.plannedSwitchFailed)
                    XCTAssertNil(model.composerDrafts.tasks.heldSwitches[record.id])
                    XCTAssertEqual(model.store.session(record.id)?.harness, .pi)
                    try await waitUntil { await pi.sends.count == 1 }
                    let sent = await sends()
                    XCTAssertEqual(sent, [.grokBuild: [], .pi: ["After the switch"], .cursorAgent: []])
                case .cancelledButNotRestored, .backToTheFirstAIButNotRestored:
                    XCTAssertThrowsError(try outcome.get())
                    if retrying == .backToTheFirstAIButNotRestored {
                        XCTAssertEqual(model.store.session(record.id)?.harness, .cursorAgent)
                        XCTAssertEqual(draft.plannedSwitch, .pi)
                    }
                    XCTAssertTrue(draft.plannedSwitchFailed)
                    XCTAssertNotNil(model.composerDrafts.tasks.heldSwitches[record.id])
                    XCTAssertFalse(model.sendsQueueNext(record.id))
                    let none = await sends()
                    XCTAssertEqual(none, nothing)
                }
            } else {
                XCTAssertNil(draft.plannedSwitch)
                XCTAssertNil(draft.notice)
                XCTAssertEqual(now.harness, .grokBuild)
                XCTAssertEqual(now.sessionChain?.pending?.phase, .prepared)
            }
        }
    }

    func testReplacingAPreparedSwitchCarriesWhatTheFirstAIsOwnAppAddedMeanwhile() async throws {
        for (origin, first) in [(HarnessKind.pi, HarnessKind.grokBuild), (.pi, .codex), (.codex, .grokBuild)] {
            try await replaceAPreparedSwitch(from: origin, preparedFor: first, replacedBy: .cursorAgent)
        }
    }

    private func replaceAPreparedSwitch(from origin: HarnessKind, preparedFor first: HarnessKind,
                                        replacedBy second: HarnessKind) async throws {
        let adapter = SwitchScriptedAdapter(kind: first)
        let file = root.appending(path: "pi-session.jsonl")
        let added = "Added in the first AI's own app"
        let write = { (requests: [String]) async throws in
            if origin == .codex {
                await adapter.showCodexThread(Self.codexThread(requests))
                return
            }
            let lines = [#"{"type":"session","version":3,"id":"s","timestamp":"2026-12-01T00:00:00Z","cwd":"/repo"}"#]
                + requests.enumerated().map { index, text in
                    let parent = index == 0 ? "null" : "\"m\(index - 1)\""
                    return #"{"type":"message","id":"m\#(index)","parentId":\#(parent),"timestamp":"2026-12-01T00:00:0\#(index + 1)Z","message":{"role":"user","content":"\#(text)"}}"#
                }
            try Data(lines.joined(separator: "\n").utf8).write(to: file)
        }
        try await write(["Hello"])
        let providerID = origin == .codex ? "codex-thread" : file.path(percentEncoded: false)
        let (model, record) = try fixture(origin: origin, target: first, switching: false, providerSessionID: providerID,
                                          adapter: adapter)
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: origin.rawValue, providerSessionID: providerID, enrolledReason: .started))
        try await model.chooseHarnessForNextMessage(first, in: record.id)
        XCTAssertEqual(model.store.session(record.id)?.harness, first)
        try await write(["Hello", added])
        model.runtimeSelections.select(record.runtimeExecutableURL, for: second)
        try await model.chooseHarnessForNextMessage(second, in: record.id)
        let replaced = try XCTUnwrap(model.store.session(record.id))
        let label = "\(origin) then \(first)"
        XCTAssertEqual(replaced.harness, second, label)
        XCTAssertTrue((model.transcriptBySessionID[record.id] ?? []).contains { $0.content == .user(text: added) }, label)
        XCTAssertTrue(replaced.sessionChain?.pending?.context.contains(added) == true, label)
        XCTAssertEqual(replaced.sessionChain?.pending?.carry?.userMessages, 2, label)
    }

    func testReplacingAReturnToCodexCarriesWhatPiAddedWhileCodexsThreadIsShown() async throws {
        let adapter = SwitchScriptedAdapter(kind: .codex)
        let file = root.appending(path: "pi-session.jsonl")
        let added = "Added in Pi after the return was prepared"
        let write = { (requests: [String]) throws in
            let lines = [#"{"type":"session","version":3,"id":"s","timestamp":"2026-12-01T00:00:00Z","cwd":"/repo"}"#]
                + requests.enumerated().map { index, text in
                    let parent = index == 0 ? "null" : "\"m\(index - 1)\""
                    return #"{"type":"message","id":"m\#(index)","parentId":\#(parent),"timestamp":"2026-12-01T00:00:0\#(index + 1)Z","message":{"role":"user","content":"\#(text)"}}"#
                }
            try Data(lines.joined(separator: "\n").utf8).write(to: file)
        }
        try write(["Hello"])
        await adapter.showCodexThread(Self.codexThread(["Asked Codex"]))
        let (model, record) = try fixture(origin: .pi, target: .codex, returnsTo: "codex-thread", switching: false,
                                          providerSessionID: file.path(percentEncoded: false), adapter: adapter)
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.pi.rawValue, providerSessionID: record.providerSessionID,
            enrolledReason: .started))
        try await model.chooseHarnessForNextMessage(.codex, in: record.id)
        let returning = try XCTUnwrap(model.store.session(record.id))
        XCTAssertEqual(returning.harness, .codex)
        await model.readDetachedCodexThread(for: returning, afterChange: true)
        XCTAssertNotNil(model.codexPresentationBySessionID[record.id]?.thread)
        try write(["Hello", added])
        model.runtimeSelections.select(record.runtimeExecutableURL, for: .cursorAgent)
        try await model.chooseHarnessForNextMessage(.cursorAgent, in: record.id)
        let replaced = try XCTUnwrap(model.store.session(record.id))
        XCTAssertEqual(replaced.harness, .cursorAgent)
        XCTAssertTrue(replaced.sessionChain?.pending?.context.contains(added) == true)
        await model.flushConversationArchive()
        let archived = try await model.conversationArchive.loadItems(for: record.id)
        XCTAssertTrue(archived.contains { $0.payload.text == added })
        XCTAssertTrue(archived.filter { $0.sequence <= replaced.sessionChain?.pending?.boundary.sequence ?? 0 }
            .contains { $0.payload.text == added })
    }

    private static func codexThread(_ requests: [String]) -> CodexTaskState {
        let decoder = CodexTaskDecoder()
        var thread = decoder.thread(from: .object(["id": .string("codex-thread")]))!
        thread.turns = requests.enumerated().map { index, text in
            decoder.turn(from: .object([
                "id": .string("turn-\(index)"), "status": .string("completed"), "durationMs": .integer(1_000),
                "items": .array([.object(["id": .string("u\(index)"), "type": .string("userMessage"),
                                          "content": .array([.object(["type": .string("text"), "text": .string(text)])])])])
            ]), fallbackID: "turn-\(index)")!
        }
        return CodexTaskState(thread: thread)
    }

    func testShellOutputAQueuedMessageAndAPlannedSwitchEachGetTheirTurn() async throws {
        let adapter = SwitchScriptedAdapter(kind: .claudeCode)
        let (model, record) = try fixture(origin: .claudeCode, target: .grokBuild, switching: false, adapter: adapter)
        _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .running }
        let running = try XCTUnwrap(model.store.session(record.id))
        model.runShellCommand("echo shell-output", in: running)
        try await waitUntil { model.runningShellCommandBySessionID[record.id] == nil }
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        model.followUps.append(QueuedFollowUp(draft: CodexComposerDraft("After the switch")), to: record.id)
        await model.turnEnded(record.id, as: .completed, cause: .providerStatus)
        try await waitUntil { await adapter.sends.count == 1 }
        var sends = await adapter.sends
        XCTAssertTrue(sends.first?.text.contains("shell-output") == true)
        XCTAssertEqual(model.store.session(record.id)?.harness, .claudeCode)
        await model.turnEnded(record.id, as: .completed, cause: .providerStatus)
        try await waitUntil { await adapter.sends.count == 2 }
        sends = await adapter.sends
        XCTAssertTrue(sends.last?.text.hasSuffix("After the switch") == true)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
    }

    func testShellOutputHeldBehindAPausedQueueGoesOnceAnotherAIIsChosenAndTheQueueFollowsOnResume() async throws {
        let adapter = SwitchScriptedAdapter(kind: .claudeCode)
        let (model, record) = try fixture(origin: .claudeCode, target: .grokBuild, switching: false, adapter: adapter)
        let queued = QueuedFollowUp(draft: CodexComposerDraft("After the switch"))
        model.followUps.append(queued, to: record.id)
        XCTAssertTrue(model.followUps.pause(record.id))
        model.runShellCommand("echo shell-output", in: record)
        try await waitUntil { model.runningShellCommandBySessionID[record.id] == nil }
        try await Task.sleep(for: .milliseconds(200))
        var sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)

        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        try await waitUntil { await adapter.sends.count == 1 }
        sends = await adapter.sends
        XCTAssertTrue(sends.first?.text.contains("shell-output") == true)
        XCTAssertEqual(model.store.session(record.id)?.harness, .claudeCode)

        await model.turnEnded(record.id, as: .completed, cause: .providerStatus)
        try await waitUntil { model.store.session(record.id)?.harness == .grokBuild }
        sends = await adapter.sends
        XCTAssertEqual(sends.count, 1)
        model.resumeQueue(for: try XCTUnwrap(model.store.session(record.id)))
        try await waitUntil { await adapter.sends.count == 2 }
        sends = await adapter.sends
        XCTAssertTrue(sends.last?.text.hasSuffix("After the switch") == true)
    }

    func testAPlannedSwitchThatFailsKeepsTheQueueForThePersonInsteadOfTheOldAI() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let gate = SwitchSaveGate()
        let (model, record) = try fixture(origin: .cursorAgent, target: .grokBuild, switching: false, saves: gate,
                                          adapter: adapter)
        _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .running }
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        let queued = QueuedFollowUp(draft: CodexComposerDraft("After the switch"))
        model.followUps.append(queued, to: record.id)
        _ = try await model.store.changeSessionChain(id: record.id) { $0.status = .ready }
        await gate.setFailingAll(true)
        model.taskMayHaveSettled(record.id)
        try await waitUntil { draft.notice != nil && !draft.startsPlannedSwitch }
        model.taskMayHaveSettled(record.id)
        model.scheduleFollowUpDrain(for: record.id)
        try await Task.sleep(for: .milliseconds(300))
        var sends = await adapter.sends
        XCTAssertTrue(sends.isEmpty)
        XCTAssertEqual(draft.plannedSwitch, .grokBuild)
        XCTAssertTrue(draft.plannedSwitchFailed)
        XCTAssertFalse(model.sendsQueueNext(record.id))
        XCTAssertEqual(model.followUps.item(queued.id, in: record.id)?.state, .pending)
        XCTAssertEqual(model.store.session(record.id)?.harness, .cursorAgent)

        await gate.setFailingAll(false)
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        try await waitUntil { await !adapter.sends.isEmpty }
        sends = await adapter.sends
        XCTAssertEqual(sends.count, 1)
        XCTAssertTrue(sends.first?.text.hasSuffix("After the switch") == true)
        XCTAssertNil(draft.plannedSwitch)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
    }

    func testQuittingKeepsTheOtherAIsMessagesInACodexTasksSavedTranscript() async throws {
        let (model, task) = try fixture(target: .codex, returnsTo: "thread-1", adapter: SwitchScriptedAdapter(kind: .codex))
        XCTAssertEqual(task.harness, .codex)
        let claude = TranscriptEntry(createdAt: Date().addingTimeInterval(-550), content: .user(text: "Asked Claude", images: []))
        model.mutateTranscript(for: task.id, publishImmediately: true) { $0 = TranscriptBuilder(entries: [claude]) }
        model.codexPresentations[task.id] = CodexTaskState(thread: CodexTaskDecoder().thread(from: .object([
            "id": .string("thread-1"), "status": .object(["type": .string("idle")]), "turns": .array([]),
        ])))
        let saved = try XCTUnwrap(defaults)
        await model.shutdown()
        XCTAssertEqual(UserDefaultsTranscriptRepository(defaults: saved).load(for: task.id).map(\.id), [claude.id])
    }

    func testAQueueThatWaitsForAUsageLimitGoesOnWithTheNextAI() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(target: .grokBuild, switching: false, adapter: adapter)
        model.continuations.setUsageLimitAutoContinue(true, resetsAt: Date().addingTimeInterval(3_600), for: record)
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        XCTAssertNil(model.continuations.usageLimitHold(of: record.id))
        try await model.chooseHarnessForNextMessage(.claudeCode, in: record.id)
        XCTAssertNotNil(model.continuations.usageLimitHold(of: record.id), "the limit still holds for Claude")

        model.followUps.append(QueuedFollowUp(draft: CodexComposerDraft("Go on")), to: record.id)
        XCTAssertFalse(model.sendsQueueNext(record.id))
        try await model.chooseHarnessForNextMessage(.grokBuild, in: record.id)
        try await waitUntil { await !adapter.sends.isEmpty }
        let sends = await adapter.sends
        XCTAssertEqual(sends.count, 1)
        XCTAssertTrue(sends.first?.text.hasSuffix("Go on") == true)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
    }

    func testAReturnIsCheckedAgainstTheAccountItsSessionWasSavedIn() async throws {
        let (model, record) = try fixture(target: .grokBuild, returnsTo: "grok-old", switching: false,
                                          adapter: SwitchScriptedAdapter(kind: .grokBuild))
        let work = ProviderConnection(id: "grok-work", name: "Grok work", harness: .grokBuild, providerID: nil,
                                      homePath: root.appending(path: "grok-work").path, credentialSelector: nil)
        _ = try await model.store.changeSessionChain(id: record.id) { record in
            guard let index = record.sessionChain?.entries.firstIndex(where: { $0.harness == .grokBuild }) else { return }
            record.sessionChain?.entries[index].storage.connection = work
        }
        let current = try XCTUnwrap(model.store.session(record.id))
        XCTAssertEqual(current.harness, .claudeCode)
        XCTAssertEqual(model.harnessSwitchConnection(.grokBuild, for: current), work)
        XCTAssertEqual(model.harnessSwitchTarget(.grokBuild, for: current)?.connection, work)

        let (other, task) = try fixture(origin: .grokBuild, target: .claudeCode, returnsTo: "claude-old", switching: false,
                                        adapter: SwitchScriptedAdapter(kind: .claudeCode))
        let chosen = try other.connections.add(name: "Work", harness: .claudeCode, home: root.appending(path: "claude-work"))
        other.connections.selection[.claudeCode] = chosen.id
        XCTAssertEqual(other.connections.selected(for: .claudeCode), chosen)
        XCTAssertNil(other.harnessSwitchConnection(.claudeCode, for: task))
        XCTAssertNil(other.harnessSwitchTarget(.claudeCode, for: task)?.connection)
    }

    func testATaskArchivedWhileItsSwitchFailedSendsAgainOnceRestored() async throws {
        let adapter = SwitchScriptedAdapter(kind: .claudeCode)
        let (_, record) = try fixture(target: .grokBuild, switching: false, adapter: adapter)
        let model = makeModel(record, repository: InMemorySessionRepository(sessions: [record]), adapter: adapter, drafts: nil)
        let draft = model.composerDrafts.tasks.draft(for: record.id)
        draft.plannedSwitch = .grokBuild
        draft.plannedSwitchFailed = true
        await model.archive(record)
        await model.loadArchivedTasks()
        let archived = try XCTUnwrap(model.store.archivedSessions?.first { $0.session.id == record.id })
        await model.unarchive(archived)
        let restored = try XCTUnwrap(model.store.session(record.id))
        let kept = model.composerDrafts.tasks.draft(for: record.id)
        XCTAssertNil(kept.plannedSwitch)
        XCTAssertFalse(kept.plannedSwitchFailed)
        await model.sendPersonsMessage(HarnessUserInput(text: "Back again"), to: restored)
        try await waitUntil { await adapter.sends.count == 1 }
    }

    func testAnArchivedTaskShowsTheOtherHarnessesMessagesFromTheArchive() async throws {
        for current in [HarnessKind.grokBuild, .pi] {
        let (model, record) = try fixture(origin: current, target: .claudeCode, returnsTo: "claude-old", switching: false,
                                          adapter: SwitchScriptedAdapter(kind: current))
        let asked = TranscriptEntry(createdAt: Date().addingTimeInterval(-450), content: .user(text: "Asked Claude", images: []))
        let answered = TranscriptEntry(createdAt: Date().addingTimeInterval(-449), content: .assistant(text: "Claude answered", isStreaming: false))
        let back = TranscriptEntry(createdAt: Date().addingTimeInterval(-300), content: .user(text: "Back in Grok", images: []))
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.grokBuild.rawValue, providerSessionID: "claude-origin", enrolledReason: .started))
        _ = try await model.conversationArchive.store.syncItems(
            taskID: record.id, items: ConversationArchiveProjection.records(from: [asked, answered, back]), anchorKey: nil,
            droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        let sequences = try await model.archivedConversationItems(for: record.id).map(\.sequence)
        XCTAssertEqual(sequences.count, 3)
        var session = record
        let claude = try XCTUnwrap(session.sessionChain?.entries.firstIndex { $0.harness == .claudeCode })
        let grok = try XCTUnwrap(session.sessionChain?.entries.firstIndex { $0.harness == current })
        session.sessionChain?.entries[claude].ranges[0].end = TaskArchiveBoundary(sequence: sequences[1], itemKey: nil)
        session.sessionChain?.entries[grok].ranges[1].start = TaskArchiveBoundary(sequence: sequences[1], itemKey: nil)

        let reading = ArchivedTaskReading(record: ArchivedSessionRecord(session: session, archivedAt: Date(),
                                                                        isProviderArchived: false))
        XCTAssertEqual(reading.outcome, .reading)
        await model.readArchivedConversation(reading)
        XCTAssertEqual(reading.outcome, .shown)
        XCTAssertEqual(reading.transcript.entries.map(\.id), [asked.id, answered.id, back.id], "\(current.rawValue)")
        }
    }

    func testATaskOnAnotherAIGetsBackWhatItsSavedTranscriptLeftOut() async throws {
        let (model, record) = try fixture(target: .grokBuild, returnsTo: "grok-old", switching: false,
                                          adapter: SwitchScriptedAdapter(kind: .claudeCode))
        let entries = (0..<620).map { index in
            TranscriptEntry(createdAt: Date().addingTimeInterval(Double(index) - 700),
                            content: index.isMultiple(of: 2) ? .user(text: "Ask \(index)", images: [])
                                : .assistant(text: "Answer \(index)", isStreaming: false))
        }
        try await model.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: record.id, harness: HarnessKind.claudeCode.rawValue, providerSessionID: "claude-origin", enrolledReason: .started))
        _ = try await model.conversationArchive.store.syncItems(
            taskID: record.id, items: ConversationArchiveProjection.records(from: entries), anchorKey: nil,
            droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        let sequences = try await model.archivedConversationItems(for: record.id).map(\.sequence)
        _ = try await model.store.changeSessionChain(id: record.id) { record in
            guard var chain = record.sessionChain,
                  let grok = chain.entries.firstIndex(where: { $0.harness == .grokBuild }),
                  let claude = chain.entries.firstIndex(where: { $0.harness == .claudeCode }) else { return }
            chain.entries[claude].ranges[0].end = TaskArchiveBoundary(sequence: sequences[99], itemKey: nil)
            chain.entries[grok].ranges[0].start = TaskArchiveBoundary(sequence: sequences[99], itemKey: nil)
            chain.entries[grok].ranges[0].end = TaskArchiveBoundary(sequence: sequences[199], itemKey: nil)
            chain.entries[claude].ranges[1].start = TaskArchiveBoundary(sequence: sequences[199], itemKey: nil)
            record.sessionChain = chain
        }
        let saved = Array(entries.suffix(CodexTranscriptSnapshotProjection.limit))
        model.mutateTranscript(for: record.id, publishImmediately: true) { $0 = TranscriptBuilder(entries: saved) }
        await model.restoreChainedHistory(of: record.id)
        XCTAssertEqual(model.transcriptBySessionID[record.id]?.map(\.id), entries.map(\.id))

        let (toCodex, task) = try fixture(target: .codex, adapter: SwitchScriptedAdapter(kind: .codex))
        try await toCodex.conversationArchive.store.enrollTask(ConversationArchiveTaskIdentity(
            taskID: task.id, harness: HarnessKind.claudeCode.rawValue, providerSessionID: "claude-origin", enrolledReason: .started))
        _ = try await toCodex.conversationArchive.store.syncItems(
            taskID: task.id, items: ConversationArchiveProjection.records(from: entries), anchorKey: nil,
            droppedFromHead: 0, isFullSnapshot: true, timestamp: Date())
        let last = try await toCodex.archivedConversationItems(for: task.id).map(\.sequence).max()
        _ = try await toCodex.store.changeSessionChain(id: task.id) { record in
            guard let claude = record.sessionChain?.entries.firstIndex(where: { $0.harness == .claudeCode }) else { return }
            record.sessionChain?.entries[claude].ranges[0].end = TaskArchiveBoundary(sequence: last ?? 0, itemKey: nil)
        }
        XCTAssertEqual(toCodex.store.session(task.id)?.harness, .codex)
        XCTAssertNil(toCodex.codexPresentationBySessionID[task.id])
        toCodex.mutateTranscript(for: task.id, publishImmediately: true) { $0 = TranscriptBuilder(entries: saved) }
        await toCodex.restoreChainedHistory(of: task.id)
        XCTAssertEqual(toCodex.transcriptBySessionID[task.id]?.map(\.id), entries.map(\.id))
    }

    func testNoSwitchCanBePlannedWhileTheLastOneIsUnsettled() async throws {
        for phase in [PendingHarnessSwitch.Phase.sent, .uncertain, .deliveredWithoutReply] {
            let (model, record) = try fixture(target: .grokBuild, phase: phase, adapter: SwitchScriptedAdapter(kind: .grokBuild))
            do {
                try await model.chooseHarnessForNextMessage(.cursorAgent, in: record.id)
                XCTFail("expected a refusal")
            } catch {}
            XCTAssertNil(model.composerDrafts.tasks.existingDraft(for: record.id)?.plannedSwitch)
        }
    }

    func testAnUncertainSwitchIsKeptOrUndoneOnlyByThePersonAndNothingIsSentAgain() async throws {
        for keeps in [true, false] {
            let adapter = SwitchScriptedAdapter(kind: .grokBuild)
            let (model, record) = try fixture(target: .grokBuild, phase: .uncertain, adapter: adapter)
            let before = TranscriptEntry(createdAt: Date().addingTimeInterval(-60), content: .user(text: "Earlier", images: []))
            let bubble = TranscriptEntry(createdAt: Date(), content: .user(text: "Use plan A", images: []))
            model.mutateTranscript(for: record.id, publishImmediately: true) { $0 = TranscriptBuilder(entries: [before, bubble]) }
            XCTAssertEqual(HarnessHandoffState.make(record: record, planned: nil).stage, .uncertain)
            if keeps { await model.keepHarnessSwitch(record.id) } else { await model.undoHarnessSwitch(record.id) }
            let now = try XCTUnwrap(model.store.session(record.id))
            XCTAssertEqual(now.sessionChain?.pending?.phase, keeps ? .deliveredWithoutReply : nil)
            XCTAssertEqual(now.harness, keeps ? .grokBuild : .claudeCode)
            XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).text, keeps ? "" : "Use plan A")
            XCTAssertEqual(model.transcriptBySessionID[record.id]?.map(\.id), keeps ? [before.id, bubble.id] : [before.id])
            let sends = await adapter.sends
            XCTAssertTrue(sends.isEmpty)
        }
        let (model, record) = try fixture(target: .grokBuild, phase: .deliveredWithoutReply,
                                          adapter: SwitchScriptedAdapter(kind: .grokBuild))
        XCTAssertEqual(HarnessHandoffState.make(record: record, planned: nil).stage, .deliveredWithoutReply)
        await model.undoHarnessSwitch(record.id)
        XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.phase, .deliveredWithoutReply)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
    }

    func testUndoingRemovesTheBubbleOfTheMessageEvenWhenTheNewAIStartedSlowly() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild, failsSend: true, attachDelay: .milliseconds(1_300))
        let (model, record) = try fixture(target: .grokBuild, adapter: adapter)
        let before = TranscriptEntry(createdAt: Date().addingTimeInterval(-60), content: .user(text: "Earlier", images: []))
        model.mutateTranscript(for: record.id, publishImmediately: true) { $0 = TranscriptBuilder(entries: [before]) }
        let sent = await model.send(HarnessUserInput(text: "Use plan A"), to: record, returning: .composer)
        XCTAssertFalse(sent)
        let pending = try XCTUnwrap(model.store.session(record.id)?.sessionChain?.pending)
        XCTAssertEqual(pending.phase, .uncertain)
        let bubble = try XCTUnwrap(model.transcriptBySessionID[record.id]?.first {
            if case .user(text: "Use plan A", _) = $0.content { true } else { false }
        })
        XCTAssertEqual(pending.send?.transcriptEntryID, bubble.id)
        XCTAssertGreaterThan(try XCTUnwrap(pending.send?.startedAt).timeIntervalSince(bubble.createdAt), 1)
        await model.undoHarnessSwitch(record.id)
        XCTAssertEqual(model.transcriptBySessionID[record.id]?.map(\.id), [before.id])
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).text, "Use plan A")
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

    func testATurnThatEndsWithoutAPieceOfAnAnswerSettlesTheSwitch() async throws {
        let (answered, first) = try fixture(target: .grokBuild, phase: .sent, adapter: SwitchScriptedAdapter(kind: .grokBuild))
        await answered.turnEnded(first.id, as: .waitingForApproval, cause: .providerStatus)
        XCTAssertEqual(answered.store.session(first.id)?.sessionChain?.pending?.phase, .sent)
        try await answered.store.updateSession(id: first.id, completionState: .completed)
        await answered.turnEnded(first.id, as: .ready, cause: .providerStatus)
        XCTAssertNil(answered.store.session(first.id)?.sessionChain?.pending)
        XCTAssertEqual(answered.store.session(first.id)?.harness, .grokBuild)

        let (stopped, second) = try fixture(target: .grokBuild, phase: .sent, adapter: SwitchScriptedAdapter(kind: .grokBuild))
        await stopped.turnEnded(second.id, as: .ready, cause: .providerStatus)
        XCTAssertEqual(stopped.store.session(second.id)?.sessionChain?.pending?.phase, .uncertain)

        let (lost, third) = try fixture(target: .antigravityCLI, phase: .sent, adapter: SwitchScriptedAdapter(kind: .antigravityCLI))
        await lost.turnEnded(third.id, as: .ready, cause: .providerStatus)
        XCTAssertEqual(lost.store.session(third.id)?.harness, .claudeCode)
        XCTAssertNil(lost.store.session(third.id)?.sessionChain?.pending)
        XCTAssertEqual(lost.composerDrafts.tasks.draft(for: third.id).text, "Use plan A")

        let (kept, fourth) = try fixture(target: .grokBuild, adapter: SwitchScriptedAdapter(kind: .grokBuild))
        await kept.turnEnded(fourth.id, as: .ready, cause: .notStarted)
        XCTAssertEqual(kept.store.session(fourth.id)?.sessionChain?.pending?.phase, .prepared)
    }

    func testATurnThatCompletesAfterTheCheckStillConfirmsTheSwitch() async throws {
        for phase in [PendingHarnessSwitch.Phase.deliveredWithoutReply, .uncertain] {
            let (model, record) = try fixture(target: .grokBuild, phase: phase, adapter: SwitchScriptedAdapter(kind: .grokBuild))
            await model.turnEnded(record.id, as: .ready, cause: .providerStatus)
            XCTAssertEqual(model.store.session(record.id)?.sessionChain?.pending?.phase, phase)
            try await model.store.updateSession(id: record.id, completionState: .completed)
            await model.turnEnded(record.id, as: .ready, cause: .providerStatus)
            XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending)
            XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
        }
    }

    func testAMessageThatDidNotArriveComesBackWithItsPicture() async throws {
        let picture = CodexUserInput.localImage(root.appending(path: "plan.png"), detail: .auto)
        let message = CodexComposerDraft(inputs: [.text("Look at this"), picture])
        for other in ["", "Something else"] {
            let (model, record) = try fixture(target: .antigravityCLI, adapter: SwitchScriptedAdapter(kind: .antigravityCLI))
            _ = try await model.harnessSwitchWillSend(record.id, sending: "Look at this", person: message)
            let box = model.composerDrafts.tasks.draft(for: record.id)
            box.text = other
            await model.turnEnded(record.id, as: .ready, cause: .providerStatus)
            XCTAssertEqual(model.store.session(record.id)?.harness, .claudeCode)
            XCTAssertEqual(box.submission, other.isEmpty ? message : CodexComposerDraft(other))
            let waiting = model.followUps.queue(for: record.id)
            XCTAssertEqual(waiting.map(\.draft), other.isEmpty ? [] : [message])
            XCTAssertTrue(waiting.allSatisfy { $0.state == .failed })
        }
    }

    func testAMessageFromAnotherDeviceThatDidNotArriveWaitsInTheQueue() async throws {
        let message = CodexComposerDraft("Use plan A")
        let (model, record) = try fixture(target: .antigravityCLI, adapter: SwitchScriptedAdapter(kind: .antigravityCLI))
        _ = try await model.harnessSwitchWillSend(record.id, sending: "Use plan A", person: message, returning: .queue)
        await model.turnEnded(record.id, as: .ready, cause: .providerStatus)
        XCTAssertEqual(model.store.session(record.id)?.harness, .claudeCode)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: record.id).text, "")
        let waiting = model.followUps.queue(for: record.id)
        XCTAssertEqual(waiting.map(\.draft), [message])
        XCTAssertTrue(waiting.allSatisfy { $0.state == .failed })
    }

    func testAFailedSendAndTheEndOfItsTurnShareOneCheck() async throws {
        let (model, record) = try fixture(target: .antigravityCLI, phase: .sent, adapter: SwitchScriptedAdapter(kind: .antigravityCLI))
        async let ended: Void = model.turnEnded(record.id, as: .failed, cause: .providerError)
        let returned = await model.harnessSwitchSendWasReturned(record.id)
        await ended
        XCTAssertTrue(returned)
        XCTAssertEqual(model.store.session(record.id)?.harness, .claudeCode)
        let later = await model.harnessSwitchSendWasReturned(record.id)
        XCTAssertTrue(later)
        XCTAssertTrue(model.followUps.queue(for: record.id).isEmpty)
    }

    func testAProgramThatEndedIsNotAskedWhetherTheMessageArrived() async throws {
        let missing = CodexRPCRequestFailure(requestID: 1, payload: .object(["message": .string("no rollout found for thread id target-1")]))
        let ended = SwitchReadingCodex(hasEnded: true, failure: HarnessAdapterError.invalidProviderEvent("Connection to Codex ended."))
        let next = SwitchReadingCodex(hasEnded: false, failure: missing)
        let programs = SwitchPrograms([ended, next])
        let (model, record) = try fixture(target: .codex, phase: .sent, adapter: SwitchScriptedAdapter(kind: .codex),
                                          registry: HarnessRegistry { _, _ in programs.next() })
        await model.turnEnded(record.id, as: .failed, cause: .providerError)
        XCTAssertEqual(model.store.session(record.id)?.harness, .claudeCode)
        XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending)
        let asked = await (ended.reads, next.reads)
        XCTAssertEqual(asked.0, 0)
        XCTAssertEqual(asked.1, 1)
    }

    func testATaskThatMovedKeepsItsNameOnceItHasOne() async throws {
        for (origin, expected) in [(SessionTitleOrigin.automatic, "Switch"), (.provider, "Switch"), (.provisional, "Handed over")] {
            let (model, record) = try fixture(target: .grokBuild, phase: .sent, adapter: SwitchScriptedAdapter(kind: .grokBuild))
            try await model.store.renameSession(id: record.id, title: "Switch", titleOrigin: origin)
            await model.adoptProviderTitle("Handed over", for: record.id)
            XCTAssertEqual(model.store.session(record.id)?.title, expected)
            XCTAssertEqual(model.harnessSwitchTitle(of: record.id), expected)
        }
        let (plain, task) = try fixture(target: .grokBuild, switching: false, adapter: SwitchScriptedAdapter(kind: .grokBuild))
        try await plain.store.renameSession(id: task.id, title: "Switch", titleOrigin: .automatic)
        await plain.adoptProviderTitle("Handed over", for: task.id)
        XCTAssertEqual(plain.store.session(task.id)?.title, "Handed over")
        XCTAssertNil(plain.harnessSwitchTitle(of: task.id))
        let (named, limited) = try fixture(target: .grokBuild, phase: .sent, adapter: SwitchScriptedAdapter(kind: .grokBuild))
        named.mutateTranscript(for: limited.id, publishImmediately: true) { $0.appendUser("Sort the list", images: []) }
        let fallback = SessionTitleProjection.fallbackTitle(firstUserMessage: "Sort the list", workspaceURL: root,
                                                            home: named.projects.chatWorkspaceHome)
        try await named.store.renameSession(id: limited.id, title: fallback, titleOrigin: .automatic)
        await named.adoptProviderTitle("Handed over", for: limited.id)
        XCTAssertEqual(named.store.session(limited.id)?.title, "Handed over")
    }

    func testTheSameMessageIsNotSentAgainAfterItArrivedWithoutAReply() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild)
        let (model, record) = try fixture(target: .grokBuild, phase: .deliveredWithoutReply, adapter: adapter)
        XCTAssertNil(model.sendRefusal(for: record))
        do {
            _ = try await model.harnessSwitchWillSend(record.id, sending: "Use  plan A",
                                                         person: CodexComposerDraft("Use  plan A"))
            XCTFail("expected a refusal")
        } catch {
            XCTAssertEqual(error as? HarnessSwitchError, .alreadyDelivered)
        }
        let uuid = try await model.harnessSwitchWillSend(record.id, sending: "Now plan B",
                                                         person: CodexComposerDraft("Now plan B"))
        XCTAssertNil(uuid)
        XCTAssertNil(model.store.session(record.id)?.sessionChain?.pending)
        XCTAssertEqual(model.store.session(record.id)?.harness, .grokBuild)
    }

    func testAReturnWhoseSessionCannotBeLoadedStartsANewSessionWithTheWholeConversation() async throws {
        let adapter = SwitchScriptedAdapter(kind: .grokBuild, failsResume: true)
        let (model, record) = try fixture(target: .grokBuild, returnsTo: "grok-old", adapter: adapter)
        XCTAssertEqual(record.providerSessionID, "grok-old")
        XCTAssertEqual(record.sessionChain?.pending?.isReturn, true)
        _ = try await model.store.changeSessionChain(id: record.id) { record in
            record.sessionChain?.noteHandoff("", carry: HarnessSwitchCarry(
                mode: .none, origin: .claudeCode, target: .grokBuild, isReturn: true, returningAfter: .start,
                changedFiles: [], imagePaths: []))
        }
        try await model.attach(XCTUnwrap(model.store.session(record.id)), resumesExistingSession: true)
        let resumes = await adapter.resumes
        let creates = await adapter.creates
        XCTAssertEqual(resumes, ["grok-old"])
        XCTAssertEqual(creates, 1)
        let chain = try XCTUnwrap(model.store.session(record.id)?.sessionChain)
        XCTAssertEqual(chain.entries.first { $0.providerSessionID == "grok-old" }?.sessionGone, true)
        XCTAssertEqual(chain.pending?.isReturn, false)
        XCTAssertEqual(chain.pending?.phase, .prepared)
        XCTAssertEqual(chain.pending?.carry?.mode, HarnessSwitchContextMode.none)
        XCTAssertEqual(chain.pending?.context, "")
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
        let pending = try XCTUnwrap(record.sessionChain?.pending)
        await model.settleHarnessSwitch(record.id, pending, as: .notDelivered, restoring: "Use plan A")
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

    func testEditingTheFirstMessageAfterASwitchShowsOnlyThePersonsWords() async throws {
        let adapter = SwitchScriptedAdapter(kind: .codex)
        let (model, task) = try fixture(target: .codex, returnsTo: "thread-1", adapter: adapter)
        _ = try await model.store.changeSessionChain(id: task.id) { $0.sessionChain?.confirm(at: Date()) }
        let record = try XCTUnwrap(model.store.session(task.id))
        let context = YardletContextEnvelope(source: HarnessSwitchContext.deltaSource, sections: [
            .init(id: "handoff", title: "What happened", body: "Claude Code wrote plan A.")
        ]).text
        let asked = Date()
        let state = CodexTaskState(thread: CodexTaskDecoder().thread(from: .object([
            "id": .string("thread-1"), "status": .object(["type": .string("idle")]),
            "turns": .array([.object([
                "id": .string("moved-turn"), "status": .string("completed"),
                "startedAt": .integer(Int64(asked.timeIntervalSince1970.rounded(.up))),
                "items": .array([.object([
                    "id": .string("asked"), "type": .string("userMessage"),
                    "content": .array([context, "Use plan A"].map { .object(["type": .string("text"), "text": .string($0)]) })
                ])])
            ])])
        ])))
        model.codexPresentations[task.id] = state
        model.beginCodexEdit(try XCTUnwrap(state.thread?.turns.first), in: record)
        let box = model.composerDrafts.tasks.draft(for: task.id)
        XCTAssertNil(box.notice)
        XCTAssertEqual(box.text, "Use plan A")
        XCTAssertEqual(box.editState?.sentContext, context)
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
        _ = try await model.harnessSwitchWillSend(record.id, sending: "Go", person: CodexComposerDraft("Go"))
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

actor SwitchSaveGate {
    private(set) var failing = false
    private(set) var failingAll = false
    private(set) var failingHarness: HarnessKind?
    private(set) var failingTakeBack = false
    private(set) var onSaving: (@MainActor @Sendable (SessionRecord) -> Void)?

    func setFailing(_ value: Bool) { failing = value }
    func setFailingAll(_ value: Bool) { failingAll = value }
    func setFailingHarness(_ value: HarnessKind?) { failingHarness = value }
    func setFailingTakeBack(_ value: Bool) { failingTakeBack = value }
    func setOnSaving(_ value: @escaping @MainActor @Sendable (SessionRecord) -> Void) { onSaving = value }

    private var held: HarnessKind?
    private var waiting: CheckedContinuation<Void, Never>?
    var isHolding: Bool { waiting != nil }

    func hold(_ harness: HarnessKind) { held = harness }

    func pause(_ harness: HarnessKind) async {
        guard harness == held else { return }
        held = nil
        await withCheckedContinuation { waiting = $0 }
    }

    func release() {
        waiting?.resume()
        waiting = nil
    }
}

private struct SwitchSaveFailure: LocalizedError {
    var errorDescription: String? { "The task could not be saved." }
}

actor SwitchSaveFailingRepository: SessionRepository {
    private let storage = InMemorySessionRepository()
    private let gate: SwitchSaveGate

    init(gate: SwitchSaveGate) { self.gate = gate }

    func loadSessions() async throws -> [SessionRecord] { try await storage.loadSessions() }

    private var modes: [UUID: HarnessSwitchContextMode] = [:]
    private var phases: [UUID: PendingHarnessSwitch.Phase] = [:]

    func upsert(_ session: SessionRecord) async throws {
        let mode = session.sessionChain?.pending?.carry?.mode
        if await gate.failingAll { throw SwitchSaveFailure() }
        if let failing = await gate.failingHarness, session.harness == failing { throw SwitchSaveFailure() }
        await gate.pause(session.harness)
        if let saving = await gate.onSaving { await saving(session) }
        if let saved = modes[session.id], mode != saved, await gate.failing { throw SwitchSaveFailure() }
        let phase = session.sessionChain?.pending?.phase
        if phases[session.id] == .sent, phase == .prepared, await gate.failingTakeBack { throw SwitchSaveFailure() }
        try await storage.upsert(session)
        modes[session.id] = mode
        phases[session.id] = phase
    }

    func archive(id: UUID) async throws { try await storage.archive(id: id) }
}

actor SwitchScriptedAdapter: HarnessAdapter {
    nonisolated let kind: HarnessKind
    private let failsSend: Bool
    private let failsResume: Bool
    private let attachDelay: Duration
    private let resumeDelay: Duration
    private(set) var sends: [HarnessUserInput] = []
    private(set) var resumes: [String] = []
    private(set) var creates = 0
    private var codexThread: CodexTaskState?

    init(kind: HarnessKind, failsSend: Bool = false, failsResume: Bool = false, attachDelay: Duration = .zero,
         resumeDelay: Duration = .zero) {
        self.kind = kind
        self.resumeDelay = resumeDelay
        self.failsSend = failsSend
        self.failsResume = failsResume
        self.attachDelay = attachDelay
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        HarnessRuntimeDescriptor(harness: kind, executableURL: URL(filePath: "/tmp/stub"), version: "stub",
                                 capabilities: .unavailable, fingerprint: "stub")
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        creates += 1
        if attachDelay > .zero { try await Task.sleep(for: attachDelay) }
        return HarnessSessionHandle(harness: kind, localSessionID: request.localSessionID,
                                    providerSessionID: "new-\(creates)", workspaceURL: request.workspaceURL)
    }

    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
        resumes.append(providerSessionID)
        if resumeDelay > .zero { try await Task.sleep(for: resumeDelay) }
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

extension SwitchScriptedAdapter: CodexThreadReading {
    func showCodexThread(_ thread: CodexTaskState) { codexThread = thread }

    func readThreadPresentation(threadID: String, newestTurns: Int64?) async throws -> CodexTaskState {
        guard let codexThread, codexThread.thread?.id == threadID else { throw CancellationError() }
        return codexThread
    }

    func readThreadTurns(threadID: String, cursor: String?, limit: Int64) async throws -> CodexTurnPage {
        guard let thread = codexThread?.thread, thread.id == threadID else { throw CancellationError() }
        return CodexTurnPage(turns: thread.turns, nextCursor: nil, backwardsCursor: nil)
    }
}

final class SwitchPrograms: @unchecked Sendable {
    private let lock = NSLock()
    private var programs: [any HarnessAdapter]

    init(_ programs: [any HarnessAdapter]) { self.programs = programs }

    func next() -> any HarnessAdapter {
        lock.withLock { programs.count > 1 ? programs.removeFirst() : programs[0] }
    }
}

actor SwitchReadingCodex: HarnessAdapter, CodexThreadReading, CodexProgramEnding {
    nonisolated let kind = HarnessKind.codex
    let programHasEnded: Bool
    private let failure: any Error
    private(set) var reads = 0

    init(hasEnded: Bool, failure: any Error) {
        programHasEnded = hasEnded
        self.failure = failure
    }

    func readThreadPresentation(threadID: String, newestTurns: Int64?) async throws -> CodexTaskState {
        reads += 1
        throw failure
    }

    func readThreadTurns(threadID: String, cursor: String?, limit: Int64) async throws -> CodexTurnPage { throw failure }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor { throw failure }
    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle { throw failure }
    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws -> HarnessSessionHandle {
        throw failure
    }
    func send(_ prompt: String, to session: HarnessSessionHandle) async throws { throw failure }
    func interrupt(_ session: HarnessSessionHandle) async throws {}
    func respond(to permissionRequestID: String, decision: PermissionDecision, in session: HarnessSessionHandle) async throws {}
    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> { AsyncStream { _ in } }
    func close(_ session: HarnessSessionHandle) async {}
}
