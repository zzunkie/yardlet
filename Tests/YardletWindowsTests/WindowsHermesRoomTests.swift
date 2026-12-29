import Foundation
import XCTest
@testable import NativeHarnessClient

final class WindowsHermesRoomTests: XCTestCase {
    private var root = URL(filePath: "/")
    private let agent = PersonalAgent(id: PersonalAgentIdentity(accountID: "pc", userID: "local", agentID: "alpha", roomID: "alpha",
                                                                provider: .hermes),
                                      name: "Alpha", rootThreadID: nil, isPaused: false, isPrimary: true)

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "hermes-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root.appending(path: "profiles/alpha"), withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func service(_ gateway: RoomGateway, _ started: HermesStartedSessions) -> HermesPersonalAgentService {
        HermesPersonalAgentService(attacher: gateway, dialer: gateway,
            memory: HermesMemoryFiles(folders: HermesProfileFolders(root: root)),
            timing: HermesGatewayTiming(firstRetry: .milliseconds(20), longestRetry: .milliseconds(40),
                                        changeInterval: .milliseconds(5)), started: started)
    }

    private static func row(_ id: Int64, _ role: String, _ text: String) -> JSONValue {
        .object(["row_id": .integer(id), "role": .string(role), "text": .string(text)])
    }

    private func texts(_ service: HermesPersonalAgentService) async throws -> [String] {
        try await service.messages(for: agent, before: nil).messages.map(\.text)
    }

    func testAReplyStaysUntilTheHistoryHasItAndIsShownOnce() async throws {
        let gateway = RoomGateway(), started = HermesStartedSessions()
        started.note("s1", of: PathRules.current.path(of: root) + "|alpha")
        gateway.answer("session.resume", .object(["session_id": .string("s1"), "messages": .array([Self.row(1, "user", "질문")])]))
        let hermes = service(gateway, started)
        let first = try await texts(hermes)
        XCTAssertEqual(first, ["질문"])
        gateway.push(event: "message.start", session: "s1")
        gateway.push(event: "message.delta", session: "s1", payload: .object(["text": .string("긴 답")]))
        gateway.push(event: "message.complete", session: "s1")
        try await waitUntil { gateway.calls("session.history") == 1 }
        try await waitUntil {
            let ids = try await hermes.messages(for: self.agent, before: nil).messages.map(\.id)
            return ids.last?.hasPrefix("reply-") == true
        }
        let kept = try await texts(hermes)
        XCTAssertEqual(kept, ["질문", "긴 답"])
        do {
            try await hermes.rereadMessages(for: agent)
            XCTFail("A history that can't be read is said")
        } catch {
            XCTAssertEqual(error as? PersonalAgentFailure, .invalidResponse)
        }
        let still = try await texts(hermes)
        XCTAssertEqual(still, ["질문", "긴 답"])
        gateway.answer("session.history", .object(["messages": .array([Self.row(1, "user", "질문"), Self.row(2, "assistant", "긴 답")])]))
        try await hermes.rereadMessages(for: agent)
        let settled = try await hermes.messages(for: agent, before: nil).messages.map(\.id)
        XCTAssertEqual(settled, ["row-1", "row-2"])
        await hermes.stop()
    }

    func testRefreshSettlesAMessageWhoseDeliveryWasUnknown() async throws {
        let gateway = RoomGateway(), started = HermesStartedSessions()
        started.note("s1", of: PathRules.current.path(of: root) + "|alpha")
        gateway.answer("session.resume", .object(["session_id": .string("s1"), "messages": .array([Self.row(1, "user", "네")])]))
        gateway.dropsOn("prompt.submit")
        let hermes = service(gateway, started)
        _ = try await texts(hermes)
        let submission = PersonalAgentSubmission(text: "네")
        do {
            _ = try await hermes.send(submission, to: agent)
            XCTFail("A dropped connection leaves the delivery unknown")
        } catch {
            XCTAssertEqual(error as? PersonalAgentFailure, .deliveryUnknown)
        }
        try await waitUntil {
            _ = try? await self.texts(hermes)
            return gateway.calls("session.resume") == 2
        }
        gateway.answer("session.history", .object(["messages": .array([Self.row(1, "user", "네")])]))
        try await hermes.rereadMessages(for: agent)
        let before = try await hermes.messages(for: agent, before: nil).messages.compactMap(\.requestID)
        XCTAssertEqual(before, [])
        gateway.answer("session.history", .object(["messages": .array([Self.row(1, "user", "네"), Self.row(2, "user", "네")])]))
        try await hermes.rereadMessages(for: agent)
        let after = try await hermes.messages(for: agent, before: nil).messages
        XCTAssertEqual(after.map(\.id), ["row-1", "sent-" + submission.requestID])
        XCTAssertEqual(after.last?.requestID, submission.requestID)
        await hermes.stop()
    }

    func testASessionOneWindowStartsIsTheOneOfTheOtherAndOfTheWatch() async throws {
        let gateway = RoomGateway(), started = HermesStartedSessions()
        gateway.answer("session.create", .object(["session_id": .string("s1"), "messages": .array([])]))
        gateway.answer("session.resume", .object(["session_id": .string("s1"), "messages": .array([Self.row(1, "user", "안녕")])]))
        gateway.answer("prompt.submit", .object([:]))
        let left = service(gateway, started), right = service(gateway, started), watch = service(gateway, started)
        var updates = await watch.roomUpdates(for: [agent]).makeAsyncIterator()
        guard case .connected? = await updates.next() else { return XCTFail("The watch connects") }
        let empty = try await texts(right)
        XCTAssertEqual(empty, [])
        _ = try await left.send(PersonalAgentSubmission(text: "안녕"), to: agent)
        var changed = false
        while !changed, let update = await updates.next() { if case .changed = update { changed = true } }
        XCTAssertTrue(changed)
        try await waitUntil { try await self.texts(right) == ["안녕"] }
        _ = try await right.send(PersonalAgentSubmission(text: "하나 더"), to: agent)
        XCTAssertEqual(gateway.calls("session.create"), 1)
        for service in [left, right, watch] { await service.stop() }
    }

    func testARequestOfHermesItselfIsAnnouncedOnce() async throws {
        let gateway = RoomGateway(), started = HermesStartedSessions()
        started.note("s1", of: PathRules.current.path(of: root) + "|alpha")
        gateway.answer("session.resume", .object(["session_id": .string("s1"), "messages": .array([])]))
        let watch = service(gateway, started)
        let updates = await watch.roomUpdates(for: [agent])
        let counted = Counter()
        let reading = Task { for await update in updates { if case .changed = update { counted.add() } } }
        try await waitUntil { gateway.calls("session.resume") == 1 }
        _ = try await texts(watch)
        let approval = JSONValue.object(["request_id": .string("r1"), "command": .string("dir")])
        gateway.push(request: "q1", method: "approval", params: approval)
        try await waitUntil { counted.value == 1 }
        gateway.push(event: "approval.request", session: "s1", payload: .object(["kind": .string("approval"),
            "prompt_id": .string("r1"), "execution_generation": .integer(1), "command": .string("dir")]))
        gateway.push(request: "q1", method: "approval", params: approval)
        gateway.push(request: "q2", method: "approval", params: .object(["request_id": .string("r2"), "command": .string("cls")]))
        try await waitUntil { counted.value >= 2 }
        XCTAssertEqual(counted.value, 2)
        let shown = try await watch.messages(for: agent, before: nil).messages.map(\.id)
        XCTAssertEqual(shown, ["prompt-r1", "prompt-r2"])
        await watch.stop()
        reading.cancel()
    }

    @MainActor
    func testHalfAnAnswerIsNotAnnounced() async throws {
        let gateway = RoomGateway(), started = HermesStartedSessions(), hermes = service(gateway, started)
        gateway.answer("profiles.list", .object(["profiles": .array([.object([
            "name": .string("alpha"), "path": .string(root.appending(path: "profiles/alpha").nativePath)])])]))
        let watch = PersonalAgentWatch()
        var told: [String] = []
        watch.coalescing = .milliseconds(10)
        watch.announce = { told.append($0.preview) }
        watch.follow(.init(key: "pc", accountChoiceID: "pc")) { PersonalAgentRouter([(.hermes, hermes)]) }
        for _ in 0..<500 where gateway.calls("client.capabilities") < 2 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        gateway.answer("session.resume", .object(["session_id": .string("s1"), "running": .bool(true),
            "messages": .array([Self.row(1, "user", "질문")]),
            "inflight": .object(["assistant": .string("절반"), "streaming": .bool(true)])]))
        started.note("s1", of: PathRules.current.path(of: root) + "|alpha")
        for _ in 0..<500 where gateway.calls("session.resume") < 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(told, [])
        XCTAssertTrue(watch.unread.isEmpty)
        gateway.answer("session.history", .object(["messages": .array([Self.row(1, "user", "질문"),
                                                                       Self.row(2, "assistant", "절반과 나머지")])]))
        gateway.push(event: "message.complete", session: "s1")
        for _ in 0..<500 where told.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(told, ["절반과 나머지"])
        watch.stop()
        await hermes.stop()
    }

    @MainActor
    func testAMessageInACoveredWindowStaysUnreadUntilTheWindowIsSeen() async throws {
        let gateway = RoomGateway(), started = HermesStartedSessions(), hermes = service(gateway, started)
        gateway.answer("profiles.list", .object(["profiles": .array([.object([
            "name": .string("alpha"), "path": .string(root.appending(path: "profiles/alpha").nativePath)])])]))
        let watch = PersonalAgentWatch(), window = NSObject()
        var unseen: [ObjectIdentifier] = []
        watch.coalescing = .milliseconds(10)
        watch.isActive = { true }
        watch.canSee = { _ in false }
        watch.onUnseen = { unseen.append($0) }
        watch.follow(.init(key: "pc", accountChoiceID: "pc")) { PersonalAgentRouter([(.hermes, hermes)]) }
        for _ in 0..<500 where gateway.calls("client.capabilities") < 2 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(100))
        let agents = try await hermes.agents()
        let agent = try XCTUnwrap(agents.first)
        watch.setShown(agent.id, by: ObjectIdentifier(window))
        XCTAssertEqual(unseen, [ObjectIdentifier(window)], "a covered window is waited for from the start")
        gateway.answer("session.resume", .object(["session_id": .string("s1"), "running": .bool(true),
                                                  "messages": .array([Self.row(1, "user", "질문")])]))
        started.note("s1", of: PathRules.current.path(of: root) + "|alpha")
        for _ in 0..<500 where gateway.calls("session.resume") < 1 { try await Task.sleep(for: .milliseconds(10)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(watch.unread.isEmpty)
        unseen = []
        gateway.answer("session.history", .object(["messages": .array([Self.row(1, "user", "질문"),
                                                                       Self.row(2, "assistant", "답")])]))
        gateway.push(event: "message.complete", session: "s1")
        for _ in 0..<500 where watch.unread.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(watch.unread[agent.id], .message)
        XCTAssertEqual(unseen, [ObjectIdentifier(window)])
        watch.windowCameForward(of: ObjectIdentifier(window))
        XCTAssertTrue(watch.unread.isEmpty)
        XCTAssertFalse(watch.hasUnread)
        watch.stop()
        await hermes.stop()
    }

    private func waitUntil(_ condition: () async throws -> Bool) async throws {
        for _ in 0..<500 {
            if try await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Nothing happened in five seconds")
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func add() { lock.withLock { count += 1 } }
}

private final class RoomGateway: HermesGatewayAttaching, HermesGatewayDialing, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: JSONValue] = ["client.capabilities": .object([:]), "runtime.describe": .object([:])]
    private var dropped: Set<String> = []
    private var asked: [String] = []
    private var sockets: [RoomSocket] = []

    func answer(_ method: String, _ value: JSONValue) { lock.withLock { answers[method] = value } }
    func dropsOn(_ method: String) { lock.withLock { _ = dropped.insert(method) } }
    func calls(_ method: String) -> Int { lock.withLock { asked.filter { $0 == method }.count } }

    func attach(profile: String?, mode: HermesGatewayAttachMode) async -> HermesGatewayAttachOutcome {
        guard let url = URL(string: "ws://127.0.0.1:9119/api/ws"), let endpoint = HermesGatewayEndpoint(url: url, protocols: [
            HermesGatewayEndpoint.protocolName, HermesGatewayEndpoint.ticketPrefix + "ticket"]) else { return .notRunning }
        return .attached(endpoint)
    }

    func dial(_ endpoint: HermesGatewayEndpoint) async throws -> any HermesGatewaySocket {
        let socket = RoomSocket(self)
        lock.withLock { sockets.append(socket) }
        socket.deliver(Self.event("gateway.ready", nil, .object([:])))
        return socket
    }

    private static func event(_ type: String, _ session: String?, _ payload: JSONValue) -> JSONValue {
        var params: [String: JSONValue] = ["type": .string(type), "payload": payload]
        if let session { params["session_id"] = .string(session) }
        return .object(["jsonrpc": .string("2.0"), "method": .string("event"), "params": .object(params)])
    }

    func push(event type: String, session: String, payload: JSONValue = .object([:])) {
        let frame = Self.event(type, session, payload)
        lock.withLock { sockets }.forEach { $0.deliver(frame) }
    }

    func push(request id: String, method: String, params: JSONValue) {
        let frame = JSONValue.object(["jsonrpc": .string("2.0"), "id": .string(id), "method": .string(method), "params": params])
        lock.withLock { sockets }.forEach { $0.deliver(frame) }
    }

    func take(_ frame: JSONValue, from socket: RoomSocket) {
        guard let method = frame["method"]?.stringValue, let id = frame["id"] else { return }
        let (answer, drops) = lock.withLock {
            asked.append(method)
            return (answers[method], dropped.contains(method))
        }
        if drops { return socket.close() }
        let result: (String, JSONValue) = answer.map { ("result", $0) }
            ?? ("error", .object(["code": .integer(-32000), "message": .string("refused")]))
        socket.deliver(.object(["jsonrpc": .string("2.0"), "id": id, result.0: result.1]))
    }
}

private final class RoomSocket: HermesGatewaySocket, @unchecked Sendable {
    private let frames: AsyncThrowingStream<String, Error>
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private let gateway: RoomGateway

    init(_ gateway: RoomGateway) {
        self.gateway = gateway
        (frames, continuation) = AsyncThrowingStream<String, Error>.makeStream()
    }

    var selectedProtocol: String? { HermesGatewayEndpoint.protocolName }

    func send(_ text: String) async throws {
        gateway.take(try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)), from: self)
    }

    func deliver(_ frame: JSONValue) {
        if let data = try? JSONEncoder().encode(frame) { continuation.yield(String(decoding: data, as: UTF8.self)) }
    }

    func receive() async throws -> String {
        for try await text in frames { return text }
        throw HermesGatewayError.closed
    }

    func close() { continuation.finish(throwing: HermesGatewayError.closed) }
}
