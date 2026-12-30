import Foundation
import XCTest
@testable import NativeHarnessClient

@MainActor
final class WindowsTogetherTests: XCTestCase {
    private let task = UUID()

    private func followUps() -> FollowUpQueueStore { FollowUpQueueStore(repository: ForgettingQueueRepository()) }

    func testOneTurnStartsAtATimeAndSaysThatAMessageWaited() {
        let store = followUps()
        XCTAssertTrue(store.beginTurnStart(task))
        XCTAssertFalse(store.beginTurnStart(task))
        XCTAssertTrue(store.beginTurnStart(UUID()))
        XCTAssertFalse(store.takeHeldByStart(task))
        store.endTurnStart(task)
        XCTAssertFalse(store.isTurnStarting(task))
        XCTAssertTrue(store.takeHeldByStart(task))
        XCTAssertFalse(store.takeHeldByStart(task))
        XCTAssertTrue(store.beginTurnStart(task))
    }

    func testAStartThatNobodyWaitedForLeavesNothingBehind() {
        let store = followUps()
        XCTAssertFalse(store.waitsForTurnStart(task))
        XCTAssertTrue(store.beginTurnStart(task))
        store.endTurnStart(task)
        XCTAssertFalse(store.takeHeldByStart(task))
    }

    func testAQueuedMessageSentNowDuringAStartGoesIntoThatTurn() {
        let store = followUps()
        let item = QueuedFollowUp(draft: CodexComposerDraft("Then deploy it"))
        store.append(item, to: task)
        store.steerNext(item.id, in: task)
        XCTAssertEqual(store.item(item.id, in: task)?.waitsToBeSteered, true)
    }

    func testAHeldReplyOutlivesARestartAndIsTakenOnce() throws {
        let suite = "WindowsTogetherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let child = UUID()
        SessionToolCenter(defaults: defaults).hold(.init(callerTaskID: task, senderID: child, senderName: "Child", body: "Done"))
        let center = SessionToolCenter(defaults: defaults)
        let reply = try XCTUnwrap(center.nextReply(to: task))
        XCTAssertEqual(reply.body, "Done")
        XCTAssertNotNil(center.takeReply(reply.id))
        XCTAssertNil(center.takeReply(reply.id))
        XCTAssertTrue(SessionToolCenter(defaults: defaults).heldReplies.isEmpty)
    }

    func testForgettingRepliesKeepsThoseOfOtherTasks() throws {
        let suite = "WindowsTogetherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = SessionToolCenter(defaults: defaults)
        let (first, second, other) = (UUID(), UUID(), UUID())
        for (caller, sender) in [(task, first), (task, second), (other, first)] {
            center.hold(.init(callerTaskID: caller, senderID: sender, body: "Done"))
        }
        center.forgetReplies(to: task, from: first)
        XCTAssertEqual(center.heldReplies.map(\.senderID), [second, first])
        center.forgetReplies(to: task)
        XCTAssertEqual(center.heldReplies.map(\.callerTaskID), [other])
    }

    func testAReplyToAStoppedTaskWaitsUntilItIsReleased() throws {
        let suite = "WindowsTogetherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = SessionToolCenter(defaults: defaults)
        center.hold(.init(callerTaskID: task, senderID: UUID(), body: "Done", waitsForPerson: true))
        XCTAssertNil(center.nextReply(to: task))
        XCTAssertFalse(center.releaseReplies(to: UUID()))
        let later = SessionToolCenter(defaults: defaults)
        XCTAssertNil(later.nextReply(to: task), "It still waits after a restart")
        XCTAssertTrue(later.releaseReplies(to: task))
        XCTAssertEqual(later.nextReply(to: task)?.body, "Done")
        XCTAssertFalse(later.releaseReplies(to: task))
    }

    func testAReplyThatCouldNotBeDeliveredWaitsForAChangeAndGoesFirst() throws {
        let suite = "WindowsTogetherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = SessionToolCenter(defaults: defaults)
        center.hold(.init(callerTaskID: task, senderID: UUID(), body: "Later"))
        center.holdUndelivered(.init(callerTaskID: task, senderID: UUID(), body: "First"), untilChange: true)
        XCTAssertNil(center.nextReply(to: task), "It is not tried again at once")
        XCTAssertTrue(center.tookNoReply(task))
        XCTAssertEqual(SessionToolCenter(defaults: defaults).nextReply(to: task)?.body, "First", "The next start tries again")
        XCTAssertTrue(center.mayTakeReplies(task))
        XCTAssertFalse(center.mayTakeReplies(task))
        XCTAssertEqual(center.nextReply(to: task)?.body, "First")
        center.holdUndelivered(.init(callerTaskID: task, senderID: UUID(), body: "Again"), untilChange: false)
        XCTAssertEqual(center.nextReply(to: task)?.body, "Again")
    }

    func testAReplyHeldForMoreThanADayWaitsForThePerson() throws {
        let suite = "WindowsTogetherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let now = Date(), center = SessionToolCenter(defaults: defaults)
        center.hold(.init(callerTaskID: task, senderID: UUID(), body: "Old"), now: now.addingTimeInterval(-RestartResumePolicy.maxAge))
        center.hold(.init(callerTaskID: task, senderID: UUID(), body: "New"), now: now.addingTimeInterval(-60))
        let later = SessionToolCenter(defaults: defaults)
        later.keepOldRepliesForPerson(now: now)
        XCTAssertEqual(later.nextReply(to: task)?.body, "New")
        XCTAssertEqual(later.heldReplies.map(\.waitsForPerson), [true, nil])
        XCTAssertTrue(later.releaseReplies(to: task))
        XCTAssertEqual(later.nextReply(to: task)?.body, "Old")
    }

    func testAnOldTurnReportIsMarkedUntilTheNextTurn() throws {
        let suite = "WindowsTogetherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let child = UUID(), center = SessionToolCenter(defaults: defaults)
        func arm() {
            center.armTurnEndReport(for: child, callerTaskID: task, priorTurnID: nil, requiresTurnAdvance: false, awaitsNewTurn: false)
        }
        center.markOldTurnReport(for: child)
        XCTAssertNil(center.pendingTurnReport(for: child))
        arm()
        XCTAssertNil(center.pendingTurnReport(for: child)?.isOld)
        center.markOldTurnReport(for: child)
        XCTAssertEqual(SessionToolCenter(defaults: defaults).pendingTurnReport(for: child)?.isOld, true)
        arm()
        XCTAssertNil(center.pendingTurnReport(for: child)?.isOld)
    }

    func testOnlyAChildTaskThatWaitsForAPlaceOffersStop() {
        let child = SessionRecord(harness: .claudeCode, workspaceURL: URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory),
                                  runtimeExecutableURL: URL(filePath: #"C:\none\claude.exe"#), title: "Child", parentTaskID: task)
        func canStop(isQueued: Bool) -> Bool? {
            SessionRailAgents.make(harness: .claudeCode, entries: [], codexState: nil,
                                   children: [.init(child, wait: nil, isQueued: isQueued)])?.agents.first?.canStop
        }
        XCTAssertEqual(canStop(isQueued: true), true)
        XCTAssertEqual(canStop(isQueued: false), false)
    }

    func testAnApprovalIsBeingAnsweredFromOnePlaceAtATime() throws {
        let suite = "WindowsTogetherTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let center = SessionToolCenter(defaults: defaults)
        XCTAssertTrue(center.beginAnswering("i:4", in: task))
        XCTAssertFalse(center.beginAnswering("i:4", in: task))
        XCTAssertTrue(center.beginAnswering("i:5", in: task))
        XCTAssertTrue(center.beginAnswering("i:4", in: UUID()))
        center.endAnswering("i:4", in: task)
        XCTAssertTrue(center.beginAnswering("i:4", in: task))
    }

    func testTwoAnswersToOneApprovalReachCodexOnce() async throws {
        let (transport, adapter, handle) = try await askingCodex()
        await transport.holdAnswers()
        let first = Task { try await adapter.respond(to: "i:4", decision: .allow, in: handle) }
        try await waitUntil { await transport.answers.count == 1 }
        await isAnswered { try await adapter.respond(to: "i:4", decision: .deny, in: handle) }
        await transport.releaseAnswers()
        try await first.value
        await isAnswered { try await adapter.respond(to: "i:4", decision: .deny, in: handle) }
        let answers = await transport.answers
        XCTAssertEqual(answers.map(\.result), [.object(["decision": .string("accept")])])
    }

    func testAnApprovalNobodyAnsweredEndsWithItsTurn() async throws {
        let (transport, adapter, handle) = try await askingCodex()
        await transport.tell("turn/completed", .object([
            "threadId": .string("thread-1"),
            "turn": .object(["id": .string("turn-1"), "status": .string("completed"), "items": .array([])])
        ]))
        try await waitUntil {
            try await adapter.presentationState(for: handle).serverRequestsByID["i:4"]?.resolution != .pending
        }
        await isAnswered { try await adapter.respond(to: "i:4", decision: .allow, in: handle) }
        try await adapter.interrupt(handle)
        let answers = await transport.answers
        XCTAssertTrue(answers.isEmpty, "Codex waits for none of them any more")
    }

    func testAnApprovalWhoseAnswerDidNotArriveCanBeAnsweredAgain() async throws {
        let (transport, adapter, handle) = try await askingCodex()
        await transport.failNextAnswer()
        do {
            try await adapter.respond(to: "i:4", decision: .allow, in: handle)
            XCTFail("An answer that was not sent must say so")
        } catch {}
        try await adapter.respond(to: "i:4", decision: .deny, in: handle)
        let answers = await transport.answers
        XCTAssertEqual(answers.map(\.result), [.object(["decision": .string("decline")])])
    }

    func testTasksOfOneFolderThatAskWithTheSameNumberEachGetTheirOwnAnswer() async throws {
        let (transports, adapter, handles) = try await askingOpenCode(tasks: 2)
        try await adapter.respond(to: "acp-permission-0", decision: .allow, in: handles[0])
        try await adapter.respond(to: "acp-permission-0", decision: .deny, in: handles[1])
        let answers = [await transports[0].sent, await transports[1].sent]
        XCTAssertEqual(answers, [[ACPProtocol.permissionResponse(id: .integer(0), optionID: "yes")],
                                 [ACPProtocol.permissionResponse(id: .integer(0), optionID: "no")]])
    }

    func testAnAnswerThatDidNotReachTheProgramCanBeGivenAgainAndOneAfterStopSaysSo() async throws {
        let (transports, adapter, handles) = try await askingOpenCode(tasks: 1)
        await transports[0].failNextAnswer()
        do {
            try await adapter.respond(to: "acp-permission-0", selectedActionID: "yes", in: handles[0])
            XCTFail("An answer that was not sent must say so")
        } catch {
            XCTAssertFalse(error is HarnessRequestAlreadyAnswered)
        }
        try await adapter.interrupt(handles[0])
        await isAnswered { try await adapter.respond(to: "acp-permission-0", decision: .allow, in: handles[0]) }
        let sent = await transports[0].sent
        XCTAssertEqual(sent.first, ACPProtocol.permissionResponse(id: .integer(0), optionID: nil))
        XCTAssertEqual(sent.count, 2, "Stop's own message and nothing else")
    }

    func testASecondAnswerOrOneAfterStopSaysSoToTheAppToo() async throws {
        let (transports, inner) = openCode(tasks: 2)
        let adapter = YHPProviderCompatibilityAdapter(adapter: inner, manifest: HarnessProtocolCompatibilityManifest.acp(.openCode))
        let handles = try await asking(transports, adapter)
        try await adapter.respond(to: "acp-permission-0", decision: .allow, in: handles[0])
        await isAnswered { try await adapter.respond(to: "acp-permission-0", decision: .deny, in: handles[0]) }
        await isAnswered { try await adapter.respond(to: "acp-permission-0", selectedActionID: "yes", in: handles[0]) }
        try await adapter.interrupt(handles[1])
        await isAnswered { try await adapter.respond(to: "acp-permission-0", decision: .allow, in: handles[1]) }
        let answers = await transports[0].sent
        XCTAssertEqual(answers, [ACPProtocol.permissionResponse(id: .integer(0), optionID: "yes")])
    }

    private func isAnswered(_ answer: () async throws -> Void) async {
        do {
            try await answer()
            XCTFail("The answer was taken a second time")
        } catch {
            XCTAssertTrue(error is HarnessRequestAlreadyAnswered, "\(error)")
        }
    }

    private func askingOpenCode(tasks: Int) async throws -> ([AskingAgent], ACPAdapter, [HarnessSessionHandle]) {
        let (transports, adapter) = openCode(tasks: tasks)
        return (transports, adapter, try await asking(transports, adapter))
    }

    private func openCode(tasks: Int) -> ([AskingAgent], ACPAdapter) {
        let transports = (0..<tasks).map { AskingAgent(name: "session-\($0)") }, next = NSLock()
        nonisolated(unsafe) var left = transports
        let adapter = ACPAdapter(kind: .openCode, executableURL: URL(filePath: #"C:\none\opencode.exe"#), transportFactory: {
            next.withLock { left.removeFirst() }
        })
        return (transports, adapter)
    }

    private func asking(_ transports: [AskingAgent], _ adapter: any HarnessAdapter) async throws -> [HarnessSessionHandle] {
        var handles: [HarnessSessionHandle] = [], events: [Task<Void, Never>] = []
        for transport in transports {
            let handle = try await adapter.createSession(CreateHarnessSessionRequest(
                localSessionID: UUID(), workspaceURL: URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory),
                initialPrompt: nil))
            let stream = await adapter.events(for: handle)
            events.append(Task {
                for await event in stream { if case .permissionRequested = event.payload { return } }
            })
            await transport.ask()
            handles.append(handle)
        }
        for event in events { await event.value }
        return handles
    }

    private func askingCodex() async throws -> (AskingTransport, CodexAdapter, HarnessSessionHandle) {
        let transport = AskingTransport()
        let adapter = CodexAdapter(executableURL: URL(filePath: #"C:\none\codex.exe"#), transport: transport)
        let handle = try await adapter.createSession(CreateHarnessSessionRequest(
            localSessionID: UUID(), workspaceURL: URL(filePath: #"C:\work\shop"#, directoryHint: .isDirectory),
            initialPrompt: nil))
        await transport.ask()
        try await waitUntil { try await adapter.presentationState(for: handle).serverRequestsByID["i:4"] != nil }
        return (transport, adapter, handle)
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<500 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Nothing happened in five seconds")
    }
}

private actor AskingAgent: ACPTransport {
    private let frames = AsyncStream<ACPRawFrame>.makeStream()
    private let name: String
    private var fails = false
    private(set) var sent: [JSONValue] = []

    init(name: String) { self.name = name }

    func start(_ configuration: ACPLaunchConfiguration) async throws {}

    func request(_ value: JSONValue, id: Int64) async throws -> JSONValue {
        value["method"]?.stringValue == "initialize"
            ? .object(["protocolVersion": .integer(1), "agentCapabilities": .object([:])])
            : .object(["sessionId": .string(name)])
    }

    func send(_ value: JSONValue) async throws {
        if fails {
            fails = false
            throw CocoaError(.fileWriteUnknown)
        }
        sent.append(value)
    }

    func ask() {
        func option(_ id: String, _ kind: String) -> JSONValue {
            .object(["optionId": .string(id), "name": .string(id), "kind": .string(kind)])
        }
        frames.continuation.yield(ACPRawFrame(value: .object([
            "jsonrpc": .string("2.0"), "id": .integer(0), "method": .string("session/request_permission"),
            "params": .object([
                "sessionId": .string(name),
                "toolCall": .object(["toolCallId": .string("tool-1"), "title": .string("dir"), "kind": .string("execute")]),
                "options": .array([option("yes", "allow_once"), option("no", "reject_once")])
            ])
        ]), data: Data("{}".utf8)))
    }

    func failNextAnswer() { fails = true }

    func messages() async -> AsyncStream<ACPRawFrame> { frames.stream }

    func stop() async { frames.continuation.finish() }
}

private actor AskingTransport: CodexTransport {
    private let frames = AsyncStream<CodexRawFrame>.makeStream()
    private var gate: CheckedContinuation<Void, Never>?
    private var holds = false
    private var fails = false
    private(set) var answers: [CodexRPCResponse] = []

    func start() async throws {}

    func request(_ request: CodexRPCRequest) async throws -> CodexRPCIncomingMessage {
        CodexRPCIncomingMessage(id: request.id, method: nil, params: nil, result: .object([
            "platformOs": .string("windows"), "thread": .object(["id": .string("thread-1")])
        ]), error: nil, emittedAtMs: nil)
    }

    func ask() {
        let params: JSONValue = .object([
            "threadId": .string("thread-1"), "turnId": .string("turn-1"), "itemId": .string("item-1"),
            "command": .string("dir")
        ])
        frames.continuation.yield(CodexRawFrame(message: CodexRPCIncomingMessage(
            id: .integer(4), method: "item/commandExecution/requestApproval", params: params, result: nil, error: nil,
            emittedAtMs: nil), data: Data("{}".utf8)))
    }

    func tell(_ method: String, _ params: JSONValue) {
        frames.continuation.yield(CodexRawFrame(message: CodexRPCIncomingMessage(
            id: nil, method: method, params: params, result: nil, error: nil, emittedAtMs: nil), data: Data("{}".utf8)))
    }

    func holdAnswers() { holds = true }

    func releaseAnswers() {
        holds = false
        gate?.resume()
        gate = nil
    }

    func failNextAnswer() { fails = true }

    func sendResponse(_ response: CodexRPCResponse) async throws {
        if fails {
            fails = false
            throw CocoaError(.fileWriteUnknown)
        }
        answers.append(response)
        if holds { await withCheckedContinuation { gate = $0 } }
    }

    func sendErrorResponse(_ response: CodexRPCErrorResponse) async throws {}

    func notifications() async -> AsyncStream<CodexRawFrame> { frames.stream }

    func stop() async {}
}

private struct ForgettingQueueRepository: CodexQueueRepository {
    func load(for sessionID: UUID) -> [QueuedFollowUp] { [] }
    func save(_ queue: [QueuedFollowUp], for sessionID: UUID) {}
    func remove(for sessionID: UUID) {}
    func isPaused(for sessionID: UUID) -> Bool { false }
    func setPaused(_ paused: Bool, for sessionID: UUID) {}
    func loadShellDeliveries(for sessionID: UUID) -> [ClaudeShellDelivery] { [] }
    func saveShellDeliveries(_ deliveries: [ClaudeShellDelivery], for sessionID: UUID) {}
}
