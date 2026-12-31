import XCTest
@testable import NativeHarnessClient

@MainActor
final class TaskCallDeliveryTests: XCTestCase {
    private final class UnreadCalls: AgentToolLaunchProviding {
        var ids: [String] = []
        private(set) var read: [[String]] = []

        func agentToolServer(for localSessionID: UUID, workspaceRoots: [URL],
                             connectorScope: ConnectorTaskScope?) -> AgentToolServerLaunch? { nil }
        func releaseAgentTools(for localSessionID: UUID) {}

        func unreadCallContext(for localSessionID: UUID) -> TaskCallContext? {
            guard !ids.isEmpty else { return nil }
            let section = YardletContextEnvelope.Section(id: "calls", title: "Calls", body: "Ben answered: ok")
            return TaskCallContext(taskID: localSessionID.uuidString,
                                   envelope: YardletContextEnvelope(source: BotCallText.contextSource, sections: [section]),
                                   ids: ids)
        }

        func callsWereRead(_ context: TaskCallContext) {
            read.append(context.ids)
            ids.removeAll { context.ids.contains($0) }
        }
    }

    private func task(_ harness: HarnessKind, queues: Bool = false) async throws
        -> (AppModel, FakeHarnessAdapter, UnreadCalls, SessionRecord) {
        let adapter = FakeHarnessAdapter(kind: harness)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: testDefaultsSuite("NativeHarnessClientTests.taskCalls")))
        if queues { defaults.set(CodexFollowUpMode.queue.rawValue, forKey: CodexFollowUpMode.preferenceKey) }
        let model = AppModel(
            store: SessionStore(repository: InMemorySessionRepository()),
            runtimeSelections: RuntimeSelectionStore(defaults: defaults),
            registry: HarnessRegistry { _, _ in adapter },
            codexQueueRepository: UserDefaultsCodexQueueRepository(defaults: defaults, keyPrefix: "queue."),
            preferences: defaults
        )
        let calls = UnreadCalls()
        model.agentTools = calls
        let created = await model.createSession(harness: harness, workspaceURL: URL(filePath: "/tmp/task-calls"),
                                                runtimeExecutableURL: URL(filePath: "/tmp/agent"), title: "Calls")
        return (model, adapter, calls, try XCTUnwrap(created, model.bootstrapError ?? "Missing task"))
    }

    func testUnreadCallsGoOnlyWithAMessageThatReachedTheAgentAndNeverBackIntoTheDraft() async throws {
        let (model, adapter, calls, task) = try await task(.openCode)
        calls.ids = ["call-1"]
        await adapter.failNextSend()
        let failed = await model.send(HarnessUserInput(text: "Go"), to: task, returning: .composer)
        XCTAssertFalse(failed)
        let composer = model.composerDrafts.tasks.draft(for: task.id)
        XCTAssertEqual(composer.text, "Go")
        XCTAssertTrue(calls.read.isEmpty)

        composer.clear()
        let retried = try XCTUnwrap(model.store.sessions.first)
        _ = await model.send(HarnessUserInput(text: "Go again"), to: retried, returning: .composer)
        let prompt = try XCTUnwrapAsync(await adapter.sentPrompts.last)
        XCTAssertTrue(prompt.hasPrefix("<" + YardletContextEnvelope.tag), prompt)
        XCTAssertTrue(prompt.hasSuffix("Go again"), prompt)
        XCTAssertEqual(calls.read, [["call-1"]])
        XCTAssertFalse(composer.text.contains(YardletContextEnvelope.tag))
        await model.shutdown()
    }

    func testAQueuedMessageCarriesUnreadCallsOnlyWhenItIsSent() async throws {
        let (model, adapter, calls, task) = try await task(.codex, queues: true)
        await model.send("first", to: task)
        calls.ids = ["call-1"]
        await model.send("second", to: task)
        await model.send("third", to: task)
        XCTAssertEqual(model.followUps.queue(for: task.id).map(\.draft.text), ["second", "third"])
        XCTAssertTrue(calls.read.isEmpty)

        let second = try XCTUnwrap(model.followUps.queue(for: task.id).first?.id)
        let edited = try XCTUnwrap(model.editQueued(second, for: try XCTUnwrap(model.store.sessions.first)))
        XCTAssertEqual(edited.text, "second")
        XCTAssertEqual(model.composerDrafts.tasks.draft(for: task.id).text, "second")
        XCTAssertTrue(calls.read.isEmpty)

        await model.interrupt(try XCTUnwrap(model.store.sessions.first))
        await adapter.emit(.sessionStatusChanged(.ready), for: task.id, sequence: 1)
        try await waitUntil { model.store.sessions.first?.status == .ready }
        let third = try XCTUnwrap(model.followUps.queue(for: task.id).first?.id)
        await model.sendQueuedNow(third, for: try XCTUnwrap(model.store.sessions.first))
        let started = try XCTUnwrapAsync(await adapter.codexSubmissions.last)
        XCTAssertEqual(started.1, .start)
        XCTAssertTrue(started.0.text.hasPrefix("<" + YardletContextEnvelope.tag), started.0.text)
        XCTAssertTrue(started.0.text.hasSuffix("third"), started.0.text)
        XCTAssertEqual(calls.read, [["call-1"]])
        await model.shutdown()
    }

    func testSteeringIntoARunningTurnCarriesUnreadCallsAndReadsThemOnceTheAgentHasThem() async throws {
        let (model, adapter, calls, task) = try await task(.codex)
        await model.send("first", to: task)
        await adapter.emit(.sessionStatusChanged(.waitingForApproval), for: task.id, sequence: 1)
        try await waitUntil { model.store.sessions.first?.status == .waitingForApproval }
        calls.ids = ["call-1"]
        await adapter.suspendNextCodexSubmissionUntilReleased()
        let running = try XCTUnwrap(model.store.sessions.first)
        let steering = Task { await model.send("second", to: running) }
        try await waitUntil { await adapter.isCodexSubmissionBlocked }
        XCTAssertTrue(calls.read.isEmpty)
        await adapter.releaseSuspendedCodexSubmission()
        await steering.value

        let steered = try XCTUnwrapAsync(await adapter.codexSubmissions.last)
        XCTAssertEqual(steered.1, .steer(expectedTurnID: "fake-turn-1"))
        XCTAssertTrue(steered.0.text.hasPrefix("<" + YardletContextEnvelope.tag), steered.0.text)
        XCTAssertTrue(steered.0.text.hasSuffix("second"), steered.0.text)
        XCTAssertEqual(calls.read, [["call-1"]])
        XCTAssertTrue(model.followUps.queue(for: task.id).isEmpty)
        await model.shutdown()
    }
}
