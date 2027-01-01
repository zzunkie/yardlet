import Foundation
import XCTest
@testable import NativeHarnessClient
import YardletRemote

@MainActor final class TurnByTurnFollowUpTests: XCTestCase {
    private func makeFixture(
        _ name: String,
        emitReadyOnInterrupt: Bool = false,
        suspendInterrupt: Bool = false
    ) async throws -> (adapter: TurnRecordingAdapter, defaults: UserDefaults, model: AppModel, task: SessionRecord) {
        let adapter = TurnRecordingAdapter(emitReadyOnInterrupt: emitReadyOnInterrupt, suspendInterrupt: suspendInterrupt)
        let root = FileManager.default.temporaryDirectory.appending(path: "turn-by-turn-\(name)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("TurnByTurn\(name)")))
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults, discoversRuntimes: false),
            registry: HarnessRegistry { _, _ in adapter },
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults, keyPrefix: "queue."),
            preferences: defaults,
            restoresIndexOnLaunch: false
        )
        addTeardownBlock { await model.shutdown() }
        let created = await model.createSession(harness: .antigravityCLI, workspaceURL: root,
                                                runtimeExecutableURL: URL(filePath: "/usr/bin/true"), title: name)
        let task = try XCTUnwrap(created, model.errorBySessionID.values.first ?? "Missing task")
        return (adapter, defaults, model, task)
    }

    func testAntigravityHoldsAMessageSentWhileItsTurnRunsAndSendsItWhenTheTurnEnds() async throws {
        let (adapter, defaults, model, task) = try await makeFixture("FollowUps")

        await model.send(HarnessUserInput(text: "Build the site"), to: task)
        await adapter.emit(.sessionStatusChanged(.running))
        try await waitUntil { model.store.sessions.first?.status == .running }

        defaults.set(FollowUpMode.steer.rawValue, forKey: FollowUpMode.preferenceKey)
        await model.send(HarnessUserInput(text: "Then deploy it"), to: task)
        await model.submitFollowUp(HarnessUserInput(text: "And post the link"), action: .steer, to: task)
        let held = model.followUps.queue(for: task.id)
        XCTAssertEqual(held.map(\.draft.text), ["Then deploy it", "And post the link"])
        XCTAssertEqual(held.map(\.state), [.pending, .pending])
        let sentWhileRunning = await adapter.sent
        XCTAssertEqual(sentWhileRunning.count, 1, "Nothing reaches the runtime while its turn runs")
        let interrupts = await adapter.interrupts
        XCTAssertEqual(interrupts, 0, "Nothing stops the turn")
        XCTAssertFalse(userLines(model, task).contains("Then deploy it"), "No sent bubble before it goes")

        await model.sendQueuedNow(held[0].id, for: task)
        let sentAfterChip = await adapter.sent
        XCTAssertEqual(sentAfterChip.count, 1)

        await adapter.emit(.assistantMessageCompleted("Built."))
        await adapter.emit(.turnCompleted)
        await adapter.emit(.sessionStatusChanged(.ready))
        try await waitUntil { await adapter.sent.count == 2 }
        let next = await adapter.sent.last
        XCTAssertEqual(next, "Then deploy it")
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.draft.text), ["And post the link"])
        try await waitUntil { self.userLines(model, task).last == "Then deploy it" }

        await adapter.emit(.sessionStatusChanged(.running))
        await adapter.emit(.assistantMessageCompleted("Deployed."))
        await adapter.emit(.turnCompleted)
        await adapter.emit(.sessionStatusChanged(.ready))
        try await waitUntil { await adapter.sent.count == 3 }
        try await waitUntil { model.followUps.queue(for: task.id).isEmpty }
        XCTAssertEqual(userLines(model, task), ["Build the site", "Then deploy it", "And post the link"])
    }

    func testTwoAnswersToOneApprovalReachTheRuntimeOnceWithoutAnError() async throws {
        let (adapter, _, model, task) = try await makeFixture("Answers")
        await model.send(HarnessUserInput(text: "Build the site"), to: task)
        await adapter.emit(.permissionRequested(
            PermissionRequest(id: "ask", title: "Run", detail: nil, command: "make site")))
        try await waitUntil { model.transcriptBySessionID[task.id]?.permissionState(of: "ask") == .pending }

        async let here = model.respond(to: "ask", decision: .allow, in: task)
        async let elsewhere = model.respond(to: "ask", decision: .deny, in: task)
        let first = await [here, elsewhere]
        XCTAssertEqual(first.filter { $0 }.count, 1)
        let late = await model.respond(to: "ask", decision: .deny, in: task)
        XCTAssertFalse(late)
        let answers = await adapter.answers
        XCTAssertEqual(answers.count, 1)
        XCTAssertNil(model.errorBySessionID[task.id])
        XCTAssertNotEqual(model.transcriptBySessionID[task.id]?.permissionState(of: "ask"), .pending)
    }

    func testAMessageSentWhileARequestWaitsDeclinesItAndStopsTheTurnUnlessItWaitsForTheTurn() async throws {
        let permanent = PermissionRequest(id: "ask", title: "Run", detail: nil, command: "make site", actions: [
            .init(id: "allow_once", label: "Allow", decision: .allow, kind: "allow_once"),
            .init(id: "reject_always", label: "Never", decision: .deny, kind: "reject_always")
        ])
        let plain = PermissionRequest(id: "ask", title: "Run", detail: nil, command: "make site")
        let remoteReturn = AppModelRemoteBridge.composerAction(followUp: nil, status: .waitingForApproval)
        let remoteQueue = AppModelRemoteBridge.composerAction(followUp: .queue, status: .waitingForApproval)
        for (name, request, action, fromRemote) in [
            ("Declines", plain, CodexComposerAction.automatic, false), ("Queue", plain, .queue, false),
            ("Permanent", permanent, .automatic, false), ("Declines", plain, remoteReturn, true),
            ("Queue", plain, remoteQueue, true)
        ] {
            let (adapter, _, model, task) = try await makeFixture("WaitSend\(name)\(fromRemote)")
            await model.send(HarnessUserInput(text: "Build the site"), to: task)
            await adapter.emit(.sessionStatusChanged(.running))
            await adapter.emit(.permissionRequested(request))
            try await waitUntil { model.transcriptBySessionID[task.id]?.permissionState(of: "ask") == .pending }
            let current = try XCTUnwrap(model.store.sessions.first)
            XCTAssertEqual(model.approvalWaitSend(for: current),
                           name == "Permanent" ? .mustAnswerFirst : .declinesAndStopsTurn, name)

            await model.sendPersonsMessage(HarnessUserInput(text: "Use the staging server"), action: action, to: current,
                                           fromRemote: fromRemote)
            XCTAssertEqual(model.followUps.queue(for: task.id).map(\.draft.text), ["Use the staging server"], name)
            let answers = await adapter.answers
            let interrupts = await adapter.interrupts
            guard name == "Declines" else {
                XCTAssertEqual(answers, [], name)
                XCTAssertEqual(interrupts, 0, name)
                XCTAssertEqual(model.transcriptBySessionID[task.id]?.permissionState(of: "ask"), .pending, name)
                continue
            }
            XCTAssertEqual(answers, [.deny])
            XCTAssertEqual(interrupts, 1)
            await adapter.emit(.turnCompleted)
            await adapter.emit(.sessionStatusChanged(.ready))
            try await waitUntil { await adapter.sent.count == 2 }
            let sent = await adapter.sent
            XCTAssertEqual(sent, ["Build the site", "Use the staging server"])
            try await waitUntil { model.followUps.queue(for: task.id).isEmpty }
        }
    }

    func testStopAndSendInterruptsTurnMovesChosenItemFirstAndStartsItWhenReady() async throws {
        let (adapter, _, model, task) = try await makeFixture("StopAndSend")

        await model.send(HarnessUserInput(text: "Build the site"), to: task)
        await adapter.emit(.sessionStatusChanged(.running))
        try await waitUntil { model.store.sessions.first?.status == .running }

        await model.send(HarnessUserInput(text: "Then deploy it"), to: task)
        await model.send(HarnessUserInput(text: "Fix the broken test first"), to: task)
        let held = model.followUps.queue(for: task.id)
        XCTAssertEqual(held.map(\.draft.text), ["Then deploy it", "Fix the broken test first"])

        await model.stopAndSendQueued(held[1].id, for: task)
        let interruptCount = await adapter.interrupts
        XCTAssertEqual(interruptCount, 1)
        XCTAssertFalse(model.followUps.isPaused(task.id))
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.draft.text),
                       ["Fix the broken test first", "Then deploy it"])
        model.moveQueued(held[0].id, in: task, to: 0)
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.draft.text),
                       ["Then deploy it", "Fix the broken test first"])
        let sentBeforeReady = await adapter.sent
        XCTAssertEqual(sentBeforeReady, ["Build the site"], "Waits until the cancelled turn finishes")

        await adapter.emit(.turnCompleted)
        await adapter.emit(.sessionStatusChanged(.ready))
        try await waitUntil { await adapter.sent.count == 2 }
        let sentAfterReady = await adapter.sent
        XCTAssertEqual(sentAfterReady, ["Build the site", "Fix the broken test first"])
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.draft.text), ["Then deploy it"])

        await adapter.emit(.sessionStatusChanged(.running))
        await adapter.emit(.turnCompleted)
        await adapter.emit(.sessionStatusChanged(.ready))
        try await waitUntil { await adapter.sent.count == 3 }
        try await waitUntil { model.followUps.queue(for: task.id).isEmpty }
        XCTAssertEqual(userLines(model, task), ["Build the site", "Fix the broken test first", "Then deploy it"])
    }

    func testStopAndSendDrainsEvenWhenTurnReportsReadyBeforeInterruptReturns() async throws {
        let (adapter, _, model, task) = try await makeFixture("StopAndSendSync", emitReadyOnInterrupt: true)

        await model.send(HarnessUserInput(text: "First"), to: task)
        await adapter.emit(.sessionStatusChanged(.running))
        try await waitUntil { model.store.sessions.first?.status == .running }

        await model.send(HarnessUserInput(text: "Urgent"), to: task)
        let item = try XCTUnwrap(model.followUps.queue(for: task.id).first)

        await model.stopAndSendQueued(item.id, for: task)
        try await waitUntil { await adapter.sent.count == 2 }
        let sent = await adapter.sent
        XCTAssertEqual(sent, ["First", "Urgent"])
        XCTAssertTrue(model.followUps.queue(for: task.id).isEmpty)
    }

    func testAStopAndSendThatEndsAfterAnotherAIWasChosenLetsTheSwitchGoAndSendsThereOnce() async throws {
        let (adapter, _, model, task) = try await makeFixture("StopAndSendPlanned", suspendInterrupt: true)
        model.runtimeSelections.select(URL(filePath: "/usr/bin/true"), for: .grokBuild)

        await model.send(HarnessUserInput(text: "Initial"), to: task)
        await adapter.emit(.sessionStatusChanged(.running))
        try await waitUntil { model.store.sessions.first?.status == .running }
        await model.send(HarnessUserInput(text: "Urgent"), to: task)
        let item = try XCTUnwrap(model.followUps.queue(for: task.id).first)

        let press = Task { await model.stopAndSendQueued(item.id, for: task) }
        try await waitUntil { await adapter.interrupts == 1 }
        try await model.chooseHarnessForNextMessage(.grokBuild, in: task.id)
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: task.id).plannedSwitch, .grokBuild)
        await adapter.emit(.turnCompleted)
        await adapter.emit(.sessionStatusChanged(.ready))
        try await waitUntil { model.store.sessions.first?.status == .ready }
        await adapter.resumeInterrupt()
        await press.value

        try await waitUntil { await adapter.sent.count == 2 }
        let sent = await adapter.sent
        XCTAssertTrue(sent.last?.hasSuffix("Urgent") == true)
        XCTAssertEqual(model.store.session(task.id)?.harness, .grokBuild)
        XCTAssertTrue(model.followUps.queue(for: task.id).isEmpty)
    }

    func testConcurrentStopAndSendDoesNotFireDuplicateInterrupts() async throws {
        let (adapter, _, model, task) = try await makeFixture("StopAndSendConcurrent", suspendInterrupt: true)

        await model.send(HarnessUserInput(text: "Initial"), to: task)
        await adapter.emit(.sessionStatusChanged(.running))
        try await waitUntil { model.store.sessions.first?.status == .running }

        await model.send(HarnessUserInput(text: "First queued"), to: task)
        await model.send(HarnessUserInput(text: "Second queued"), to: task)
        let held = model.followUps.queue(for: task.id)

        let firstCall = Task { await model.stopAndSendQueued(held[0].id, for: task) }
        try await waitUntil { await adapter.interrupts == 1 }
        await model.stopAndSendQueued(held[1].id, for: task)
        await adapter.emit(.turnCompleted)
        await adapter.emit(.sessionStatusChanged(.ready))
        try await waitUntil { model.store.sessions.first?.status == .ready }
        await model.stopAndSendQueued(held[1].id, for: task)
        let interruptsDuringFlight = await adapter.interrupts
        XCTAssertEqual(interruptsDuringFlight, 1)
        let sentBeforeResume = await adapter.sent
        XCTAssertEqual(sentBeforeResume, ["Initial"])
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.draft.text), ["First queued", "Second queued"])

        await adapter.resumeInterrupt()
        await firstCall.value
        try await waitUntil { await adapter.sent.count == 2 }
        let sent = await adapter.sent
        XCTAssertEqual(sent, ["Initial", "First queued"])
    }

    func testAMessageArrivingWhileATurnStartsWaitsForItInEitherOrder() async throws {
        for reportFirst in [false, true] {
            let (adapter, _, model, task) = try await makeFixture("StartTogether\(reportFirst)")
            let report = TaskMessage(senderID: UUID().uuidString, senderName: "Child", body: "Report")
            let sendReport = { @MainActor in _ = await model.deliverTaskMessage(report, to: task) }
            let sendPersons = { @MainActor in await model.sendPersonsMessage(HarnessUserInput(text: "Question"), to: task) }

            await adapter.holdSends()
            let first = Task { if reportFirst { await sendReport() } else { await sendPersons() } }
            try await waitUntil { await adapter.starts == 1 }
            if reportFirst { await sendPersons() } else { await sendReport() }
            XCTAssertEqual(model.followUps.queue(for: task.id).count, 1)
            await adapter.releaseSends()
            await first.value

            let sent = await adapter.sent
            XCTAssertEqual(sent.count, 1)
            XCTAssertEqual(sent.first?.contains(reportFirst ? "Report" : "Question"), true)
            XCTAssertNil(model.errorBySessionID[task.id])
            XCTAssertFalse(model.followUps.isTurnStarting(task.id))

            await adapter.emit(.turnCompleted)
            await adapter.emit(.sessionStatusChanged(.ready))
            try await waitUntil { await adapter.sent.count == 2 }
            let last = await adapter.sent.last
            XCTAssertEqual(last?.contains(reportFirst ? "Question" : "Report"), true)
            try await waitUntil { model.followUps.queue(for: task.id).isEmpty }
        }
    }

    func testAMessageHeldByAStartThatFailsIsSentByItself() async throws {
        let (adapter, _, model, task) = try await makeFixture("StartFails")
        await adapter.holdSends()
        let first = Task { await model.sendPersonsMessage(HarnessUserInput(text: "First"), to: task) }
        try await waitUntil { await adapter.starts == 1 }
        await model.sendPersonsMessage(HarnessUserInput(text: "Second"), to: task, fromRemote: true)
        await adapter.failNextSend()
        await adapter.releaseSends()
        await first.value
        try await waitUntil { await adapter.sent == ["Second"] }
        try await waitUntil { model.followUps.queue(for: task.id).isEmpty && !model.followUps.isTurnStarting(task.id) }
    }

    func testAPersonsMessageThatDidNotStartStandsInTheBoxAgain() async throws {
        let (adapter, _, model, task) = try await makeFixture("GivenBack")
        let draft = model.composerDrafts.tasks.draft(for: task.id)
        await adapter.failNextSend()
        await model.sendPersonsMessage(HarnessUserInput(text: "First"), to: task)
        XCTAssertEqual(draft.text, "First")
        XCTAssertEqual(userLines(model, task), [], "The message stands in the box and not in the conversation too")
        XCTAssertNotNil(draft.notice)
        XCTAssertNil(model.errorBySessionID[task.id], "The message box says it, and nothing else does")
        XCTAssertTrue(model.followUps.queue(for: task.id).isEmpty)
        let failed = try XCTUnwrap(model.store.sessions.first)
        await model.retryTurn("", in: failed)
        let retried = await adapter.starts
        XCTAssertEqual(retried, 1)

        draft.clear()
        await model.sendPersonsMessage(HarnessUserInput(text: "First"), to: failed)
        let sent = await adapter.sent
        XCTAssertEqual(sent, ["First"])
        XCTAssertEqual(userLines(model, task), ["First"])
        XCTAssertFalse((model.transcriptBySessionID[task.id] ?? []).contains { $0.isUnsent == true })
        XCTAssertEqual(draft.text, "")
    }

    func testAMessageThatCameBackLeavesTheTurnBeforeAsItEnded() async throws {
        let (adapter, _, model, task) = try await makeFixture("GivenBackAfter")
        let draft = model.composerDrafts.tasks.draft(for: task.id)
        await model.sendPersonsMessage(HarnessUserInput(text: "First"), to: task)
        await adapter.emit(.turnCompleted)
        await adapter.emit(.sessionStatusChanged(.ready))
        try await waitUntil {
            model.store.sessions.first?.status == .ready && model.store.sessions.first?.completionState == .completed
        }
        let entries = model.transcriptBySessionID[task.id] ?? []
        await adapter.failNextSend()
        await model.sendPersonsMessage(HarnessUserInput(text: "Second"), to: try XCTUnwrap(model.store.sessions.first))
        XCTAssertEqual(draft.text, "Second")
        XCTAssertNotNil(draft.notice)
        XCTAssertNil(model.errorBySessionID[task.id])
        XCTAssertEqual((model.transcriptBySessionID[task.id] ?? []).map(\.id), entries.map(\.id))
        XCTAssertEqual(model.store.sessions.first?.status, .ready)
        XCTAssertEqual(model.store.sessions.first?.completionState, .completed)
    }

    func testAMessageThatDidNotStartWaitsInTheQueueWhenTheBoxIsInUse() async throws {
        let (adapter, _, model, task) = try await makeFixture("GivenBackBeside")
        let draft = model.composerDrafts.tasks.draft(for: task.id)
        await adapter.holdSends()
        let first = Task { await model.sendPersonsMessage(HarnessUserInput(text: "First"), to: task) }
        try await waitUntil { await adapter.starts == 1 }
        draft.text = "Typed meanwhile"
        await adapter.failNextSend()
        await adapter.releaseSends()
        await first.value
        XCTAssertEqual(draft.text, "Typed meanwhile")
        XCTAssertEqual(userLines(model, task), [])
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.draft.text), ["First"])
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.state), [.failed])
    }

    func testRetrySendsTheWordsOfAMessageThatNeverLeft() async throws {
        let (adapter, _, model, task) = try await makeFixture("RetryUnsent")
        await adapter.failNextSend()
        await model.send(HarnessUserInput(text: "Fix the check"), to: task)
        XCTAssertEqual(userLines(model, task), ["Fix the check"])
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: task.id).text, "")
        await model.retryTurn("", in: try XCTUnwrap(model.store.sessions.first))
        let sent = await adapter.sent
        XCTAssertEqual(sent, ["Fix the check"])
        XCTAssertEqual(userLines(model, task), ["Fix the check"])
    }

    func testRetrySendsTheMessageAgainWhenTheAgentEndedWithoutAWord() async throws {
        for answers in [false, true] {
            let (adapter, _, model, task) = try await makeFixture("RetryUnanswered\(answers)")
            await model.send(HarnessUserInput(text: "Fix the check"), to: task)
            if answers { await adapter.emit(.assistantMessageCompleted("Looking at it.")) }
            await adapter.emit(.error(message: "The agent ended", recoverable: true))
            await adapter.emit(.sessionStatusChanged(.failed))
            await adapter.endEvents()
            try await waitUntil { !model.isAttached(task.id) && model.store.sessions.first?.status == .failed }
            await model.retryTurn("", in: try XCTUnwrap(model.store.sessions.first))
            let sent = await adapter.sent
            XCTAssertEqual(sent, ["Fix the check", answers ? RestartContinuation.claudeRetry : "Fix the check"])
            XCTAssertEqual(userLines(model, task).filter { $0 == "Fix the check" }.count, 1)
        }
    }

    func testAReplyCountsAsSentWhenItsMessageIsTaken() async throws {
        let (adapter, _, model, task) = try await makeFixture("Taken")
        let draft = model.composerDrafts.tasks.draft(for: task.id)
        var taken = 0
        draft.text = "Look at this"
        draft.attachments = [.localImage(URL(filePath: "/tmp/missing-\(UUID().uuidString).png"))]
        await model.sendDraft(of: task, taken: { taken += 1 })?.value
        XCTAssertEqual(taken, 0, "A file that can't be read keeps the message in the box")
        XCTAssertEqual(draft.text, "Look at this")
        XCTAssertNotNil(draft.notice)

        draft.attachments = []
        let sending = model.sendDraft(of: task, taken: { taken += 1 })
        XCTAssertEqual(taken, 1)
        await sending?.value
        XCTAssertEqual(taken, 1)
        let sent = await adapter.sent
        XCTAssertEqual(sent, ["Look at this"])
    }

    private func userLines(_ model: AppModel, _ task: SessionRecord) -> [String] {
        (model.transcriptBySessionID[task.id] ?? []).compactMap { entry in
            if case let .user(text, _) = entry.content { return text }
            return nil
        }
    }
}

private actor TurnRecordingAdapter: HarnessAdapter {
    nonisolated let kind = HarnessKind.antigravityCLI
    private let emitReadyOnInterrupt: Bool
    private let suspendInterrupt: Bool
    private var interruptGate: CheckedContinuation<Void, Never>?
    private var sendGate: CheckedContinuation<Void, Never>?
    private var holdsSends = false
    private var failsNextSend = false
    private(set) var starts = 0
    private(set) var answers: [PermissionDecision] = []
    private(set) var sent: [String] = []
    private(set) var interrupts = 0
    private var session: HarnessSessionHandle?
    private var continuation: AsyncStream<HarnessEventEnvelope>.Continuation?
    private var sequence: UInt64 = 0

    init(emitReadyOnInterrupt: Bool = false, suspendInterrupt: Bool = false) {
        self.emitReadyOnInterrupt = emitReadyOnInterrupt
        self.suspendInterrupt = suspendInterrupt
    }

    func resumeInterrupt() {
        interruptGate?.resume()
        interruptGate = nil
    }

    func holdSends() { holdsSends = true }

    func failNextSend() { failsNextSend = true }

    func releaseSends() {
        holdsSends = false
        sendGate?.resume()
        sendGate = nil
    }

    func probeRuntime() async throws -> HarnessRuntimeDescriptor {
        HarnessRuntimeDescriptor(harness: kind, executableURL: URL(filePath: "/usr/bin/true"), version: "stub",
                                 capabilities: .unavailable, fingerprint: "stub")
    }

    func createSession(_ request: CreateHarnessSessionRequest) async throws -> HarnessSessionHandle {
        let handle = HarnessSessionHandle(harness: kind, localSessionID: request.localSessionID,
                                          providerSessionID: request.localSessionID.uuidString,
                                          workspaceURL: request.workspaceURL)
        session = handle
        return handle
    }

    func resumeSession(providerSessionID: String, localSessionID: UUID, workspaceURL: URL) async throws
        -> HarnessSessionHandle {
        try await createSession(CreateHarnessSessionRequest(localSessionID: localSessionID, workspaceURL: workspaceURL,
                                                            initialPrompt: nil))
    }

    func send(_ prompt: String, to session: HarnessSessionHandle) async throws {
        starts += 1
        if holdsSends { await withCheckedContinuation { sendGate = $0 } }
        if failsNextSend {
            failsNextSend = false
            throw HarnessAdapterError.capabilityUnavailable("The turn did not start")
        }
        sent.append(prompt)
    }

    func interrupt(_ session: HarnessSessionHandle) async throws {
        interrupts += 1
        if suspendInterrupt {
            await withCheckedContinuation { interruptGate = $0 }
        }
        if emitReadyOnInterrupt {
            emit(.turnCompleted)
            emit(.sessionStatusChanged(.ready))
        }
    }
    func respond(to permissionRequestID: String, decision: PermissionDecision,
                 in session: HarnessSessionHandle) async throws {
        answers.append(decision)
        await Task.yield()
    }

    func events(for session: HarnessSessionHandle) async -> AsyncStream<HarnessEventEnvelope> {
        let stream = AsyncStream<HarnessEventEnvelope>.makeStream()
        continuation = stream.continuation
        return stream.stream
    }

    func close(_ session: HarnessSessionHandle) async {}

    func endEvents() { continuation?.finish() }

    func emit(_ payload: HarnessEventPayload) {
        guard let session else { return }
        sequence += 1
        continuation?.yield(HarnessEventEnvelope(localSessionID: session.localSessionID, sequence: sequence,
                                                 payload: payload))
    }
}
