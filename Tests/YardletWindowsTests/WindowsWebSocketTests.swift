import Foundation
import FoundationNetworking
import WinSDK
import XCTest
@testable import YardletRemote

final class WindowsWebSocketTests: XCTestCase {
    func testAnOpenQuietSocketLeavesTheProcessIdle() async throws {
        let server = try LoopbackWebSocketServer { _, _ in }
        defer { server.stop() }
        let socket = Self.socket(to: server)
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await socket.send(.data(Data([1])))
        try await Task.sleep(for: .milliseconds(200))
        let before = Self.controlCalls()
        try await Task.sleep(for: .seconds(1))
        XCTAssertLessThan(Self.controlCalls() - before, 10_000)
    }

    func testMessagesComeBackWholeAndInOrder() async throws {
        let server = try LoopbackWebSocketServer { event, reply in
            if case let .binary(data) = event { reply(RemoteWebSocket.frame(.binary, data)) }
        }
        defer { server.stop() }
        let socket = Self.socket(to: server)
        defer { socket.cancel(with: .goingAway, reason: nil) }
        let messages = [0, 1, 125, 126, 4_096, 60_000, 65_000].map { size in Data((0..<size).map { UInt8(truncatingIfNeeded: $0) }) }
        for message in messages { try await socket.send(.data(message)) }
        for message in messages {
            guard case let .data(data) = try await socket.receive() else { return XCTFail("Expected a binary message") }
            XCTAssertEqual(data, message)
        }
    }

    func testAReceiverThatFallsBehindGetsEveryMessageInOrder() async throws {
        let count = 40, size = 256 * 1024
        let server = try LoopbackWebSocketServer { event, reply in
            guard case .binary = event else { return }
            for index in 0..<count { reply(RemoteWebSocket.frame(.binary, Data(repeating: UInt8(index), count: size))) }
        }
        defer { server.stop() }
        let socket = Self.socket(to: server)
        defer { socket.cancel(with: .goingAway, reason: nil) }
        XCTAssertGreaterThan(count * size, RemoteClientWebSocket.heldByteLimit)
        try await socket.send(.data(Data([1])))
        try await Task.sleep(for: .milliseconds(500))
        for index in 0..<count {
            guard case let .data(data) = try await socket.receive() else { return XCTFail("Expected a binary message") }
            XCTAssertEqual(data.count, size)
            XCTAssertEqual(data.first, UInt8(index))
        }
    }

    func testCancellingAPausedSocketStillHearsTheServersClose() async throws {
        let server = try LoopbackWebSocketServer { event, reply in
            switch event {
            case .binary: for _ in 0..<40 { reply(RemoteWebSocket.frame(.binary, Data(count: 256 * 1024))) }
            case .close: reply(RemoteWebSocket.closeFrame(1000))
            default: break
            }
        }
        defer { server.stop() }
        weak var freed: RemoteClientWebSocket?
        do {
            let socket = Self.socket(to: server)
            freed = socket
            try await socket.send(.data(Data([1])))
            try await Task.sleep(for: .milliseconds(500))
            socket.cancel(with: .goingAway, reason: nil)
        }
        let cancelled = Date()
        try await server.waitForClose(1001)
        while freed != nil, Date().timeIntervalSince(cancelled) < 10 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertLessThan(Date().timeIntervalSince(cancelled), 4)
    }

    func testAPeerThatOnlyPingsIsLetGoAtTheUnsentLimit() {
        let channel = RemoteWinsockChannel(socket: INVALID_SOCKET, host: "192.0.2.1", path: .local, poke: {})
        channel.queue(Data(count: RemoteProtocol.maxUnsentBytes))
        XCTAssertFalse(channel.isClosing)
        channel.queue(Data([0]))
        XCTAssertTrue(channel.isClosing)
    }

    func testAMessageInFragmentsAroundAPingIsOneMessage() async throws {
        let server = try LoopbackWebSocketServer { event, reply in
            guard case .binary = event else { return }
            reply(Data([0x01, 3]) + Data("one".utf8) + RemoteWebSocket.frame(.ping, Data("p".utf8)) + Data([0x80, 3]) + Data("two".utf8))
        }
        defer { server.stop() }
        let socket = Self.socket(to: server)
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await socket.send(.data(Data([1])))
        guard case let .string(text) = try await socket.receive() else { return XCTFail("Expected a text message") }
        XCTAssertEqual(text, "onetwo")
    }

    func testAMessageOverTheLimitEndsTheSocket() async throws {
        let server = try LoopbackWebSocketServer { event, reply in
            if case .binary = event { reply(RemoteWebSocket.frame(.binary, Data(count: 2_000))) }
        }
        defer { server.stop() }
        let socket = Self.socket(to: server, maximumMessageSize: 1_000)
        try await socket.send(.data(Data([1])))
        await Self.assertEnds(socket)
        try await server.waitForClose(1009)
    }

    func testTheServersCloseCodeIsKept() async throws {
        let server = try LoopbackWebSocketServer { event, reply in
            if case .binary = event { reply(RemoteWebSocket.closeFrame(1008)) }
        }
        defer { server.stop() }
        let socket = Self.socket(to: server)
        try await socket.send(.data(Data([1])))
        await Self.assertEnds(socket)
        XCTAssertEqual(socket.closeCode, .policyViolation)
    }

    func testACloseCodeOfYardletsOwnIsKept() async throws {
        let server = try LoopbackWebSocketServer { event, reply in
            if case .binary = event { reply(RemoteWebSocket.closeFrame(RemoteCloseCode.idle.rawValue)) }
        }
        defer { server.stop() }
        let socket = Self.socket(to: server)
        try await socket.send(.data(Data([1])))
        await Self.assertEnds(socket)
        XCTAssertEqual(socket.closeNumber, Int(RemoteCloseCode.idle.rawValue))
    }

    func testCancellingTellsTheServerAndFreesTheSocketOnceItAnswers() async throws {
        let server = try LoopbackWebSocketServer { event, reply in
            if case .close = event { reply(RemoteWebSocket.closeFrame(1000)) }
        }
        defer { server.stop() }
        let seconds = try await Self.secondsUntilFreedAfterCancelling(server)
        XCTAssertLessThan(seconds, 2)
    }

    func testCancellingFreesTheSocketOfAServerThatNeverAnswersTheClose() async throws {
        let server = try LoopbackWebSocketServer { _, _ in }
        defer { server.stop() }
        let seconds = try await Self.secondsUntilFreedAfterCancelling(server)
        XCTAssertLessThan(seconds, 8)
    }

    func testAServerThatNeverAnswersEndsAtTheTimeout() async throws {
        let server = try LoopbackWebSocketServer(answers: false) { _, _ in }
        defer { server.stop() }
        let started = Date()
        await Self.assertEnds(Self.socket(to: server, timeout: 0.5))
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testARequestsHeadersAndProtocolsReachTheServer() async throws {
        let server = try LoopbackWebSocketServer(selects: "second") { event, reply in
            if case .binary = event { reply(RemoteWebSocket.frame(.text, Data("hello".utf8))) }
        }
        defer { server.stop() }
        var request = URLRequest(url: try XCTUnwrap(URL(string: "ws://127.0.0.1:\(server.port)/room?key=1")), timeoutInterval: 60)
        request.setValue("Made-Up", forHTTPHeaderField: "X-Check")
        let socket = RemoteRequestWebSocket(request, protocols: ["first", "second"], maximumMessageSize: 1_024)
        socket.resume()
        defer { socket.cancel(with: .goingAway, reason: nil) }
        try await socket.send(.data(Data([1])))
        guard case let .string(text) = try await socket.receive() else { return XCTFail("Expected a text message") }
        XCTAssertEqual(text, "hello")
        XCTAssertEqual(socket.selectedProtocol, "second")
        let head = server.head.components(separatedBy: "\r\n")
        XCTAssertEqual(head.first, "GET /room?key=1 HTTP/1.1")
        XCTAssertTrue(head.contains("X-Check: Made-Up"))
        XCTAssertTrue(head.contains("Sec-WebSocket-Protocol: first, second"))
        XCTAssertNil(RemoteClientWebSocket.head(["X-Check": "one\r\nX-Other: two"]))
    }

    func testAConnectionThatStoppedAnsweringIsTriedAgainSoonAfterItIsAsked() async throws {
        let host = SilencedHost(answersAfter: nil)
        let server = try LoopbackWebSocketServer { host.handle($0, $1) }
        defer { server.stop() }
        let (connection, states) = await Self.connection(to: server, host: host)
        guard await states.next(where: { if case .connected = $0 { true } else { false } }) else { return XCTFail("Not connected") }
        let asked = ContinuousClock.now
        await connection.askWhetherOpen()
        guard await states.next(where: { if case .waiting = $0 { true } else { false } }) else { return XCTFail("Not closed") }
        XCTAssertGreaterThan(ContinuousClock.now - asked, .milliseconds(900))
        XCTAssertLessThan(ContinuousClock.now - asked, .seconds(10))
        guard await states.next(where: { $0 == .connecting }) else { return XCTFail("Not tried again") }
        XCTAssertLessThan(ContinuousClock.now - asked, .seconds(20), "the retry waited for the usual pause of 60 s")
        await connection.stop()
    }

    func testAConnectionThatAnswersLateIsKept() async throws {
        let host = SilencedHost(answersAfter: 0.4)
        let server = try LoopbackWebSocketServer { host.handle($0, $1) }
        defer { server.stop() }
        let (connection, states) = await Self.connection(to: server, host: host)
        guard await states.next(where: { if case .connected = $0 { true } else { false } }) else { return XCTFail("Not connected") }
        await connection.askWhetherOpen()
        try await Task.sleep(for: .seconds(2))
        let isOpen = await connection.send(id: "later", .ping)
        XCTAssertTrue(isOpen)
        XCTAssertGreaterThanOrEqual(host.pings, 1)
        await connection.stop()
    }

    private static func connection(to server: LoopbackWebSocketServer,
                                   host: SilencedHost) async -> (RemoteHostConnection, ConnectionStates) {
        var timing = RemoteHostConnection.Timing()
        timing.answerLimit = 1
        timing.backoff = [60]
        let connection = RemoteHostConnection(
            target: RemoteHostTarget(hostKey: host.key.publicKey, direct: ["127.0.0.1:\(server.port)"]),
            clientKey: RemoteKeyPair.generate(), hello: RemoteHandshakeHello(name: "Check", platform: "windows"), timing: timing)
        let states = ConnectionStates(connection.inbound)
        await connection.start()
        return (connection, states)
    }

    func testAddressesReadAsHostPortAndTarget() throws {
        func address(_ text: String) throws -> RemoteClientWebSocket.Address? {
            RemoteClientWebSocket.Address(try XCTUnwrap(URL(string: text)))
        }
        let relay = try XCTUnwrap(address("wss://relay.example.test/v1/rooms/a%20b/host?x=1"))
        XCTAssertEqual(relay.host, "relay.example.test")
        XCTAssertEqual(relay.port, 443)
        XCTAssertEqual(relay.target, "/v1/rooms/a%20b/host?x=1")
        XCTAssertTrue(relay.isSecure)
        let direct = try XCTUnwrap(address("ws://[fd00::1]:47616"))
        XCTAssertEqual(direct.host, "[fd00::1]")
        XCTAssertEqual(direct.port, 47616)
        XCTAssertEqual(direct.target, "/")
        XCTAssertFalse(direct.isSecure)
        XCTAssertNil(try address("https://relay.example.test/"))
        XCTAssertEqual(try address("wss://한글.example/v1")?.host, "xn--bj0bj06e.example")
    }

    func testOnlyAddressesOnTheInternetGoThroughTheSystemsProxy() throws {
        func follows(_ text: String) throws -> Bool? {
            RemoteClientWebSocket.Address(try XCTUnwrap(URL(string: text)))?.followsProxy
        }
        for text in ["wss://relay.example.test/v1", "wss://93.184.216.34/", "wss://[2606:2800:220:1::1]/"] {
            XCTAssertEqual(try follows(text), true, text)
        }
        for text in ["wss://localhost:8443/", "wss://127.0.0.1/", "wss://[::1]/", "wss://192.168.0.4/", "wss://100.100.1.2/",
                     "wss://[fd00::1]/", "wss://office-pc/", "wss://office.local/", "wss://office.tail1.ts.net/",
                     "ws://relay.example.test/"] {
            XCTAssertEqual(try follows(text), false, text)
        }
    }

    func testAProxyThatWantsASignInIsNamedWhenTheDirectWayFailsToo() {
        XCTAssertEqual(RemoteClientWebSocket.ending("Not reached", proxyWantsSignIn: true), RemoteRelayClient.proxyWantsSignIn)
        XCTAssertEqual(RemoteClientWebSocket.ending("Not reached", proxyWantsSignIn: false), "Not reached")
    }

    func testASlowSearchForAProxyLeavesTimeForTheDirectWay() {
        for timeout in [RemoteHostConnection.Timing().relayTimeout, RemoteRelayClient.silenceLimit, 60] {
            let limit = RemoteClientWebSocket.detectionLimit(within: timeout)
            XCTAssertGreaterThan(limit, 2)
            XCTAssertGreaterThan(timeout - limit, limit)
        }
    }

    private static func socket(to server: LoopbackWebSocketServer, maximumMessageSize: Int = 1 << 20,
                               timeout: TimeInterval = 10) -> RemoteClientWebSocket {
        let url = URL(string: "ws://127.0.0.1:\(server.port)/")!
        let socket = RemoteClientWebSocket.connecting(to: url, maximumMessageSize: maximumMessageSize, timeout: timeout)
        socket.resume()
        return socket
    }

    private static func secondsUntilFreedAfterCancelling(_ server: LoopbackWebSocketServer) async throws -> TimeInterval {
        weak var freed: RemoteClientWebSocket?
        do {
            let socket = Self.socket(to: server)
            freed = socket
            try await socket.send(.data(Data([1])))
            socket.cancel(with: .goingAway, reason: nil)
            await assertEnds(socket)
            XCTAssertEqual(socket.closeCode, .goingAway)
        }
        let cancelled = Date()
        try await server.waitForClose(1001)
        while freed != nil, Date().timeIntervalSince(cancelled) < 10 { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertNil(freed)
        return Date().timeIntervalSince(cancelled)
    }

    private static func assertEnds(_ socket: RemoteClientWebSocket, line: UInt = #line) async {
        do {
            _ = try await socket.receive()
            XCTFail("Expected the socket to end", line: line)
        } catch {}
    }

    private static func controlCalls() -> UInt64 {
        var counters = IO_COUNTERS()
        _ = GetProcessIoCounters(GetCurrentProcess(), &counters)
        return counters.OtherOperationCount
    }
}

private actor ConnectionStates {
    private var seen: [RemoteHostConnection.State] = []

    init(_ inbound: AsyncStream<RemoteHostConnection.Inbound>) {
        Task { [weak self] in
            for await case let .state(state) in inbound { await self?.add(state) }
        }
    }

    private func add(_ state: RemoteHostConnection.State) { seen.append(state) }

    func next(where matches: @Sendable (RemoteHostConnection.State) -> Bool) async -> Bool {
        for _ in 0..<1_500 {
            if let index = seen.firstIndex(where: matches) {
                seen.removeFirst(index + 1)
                return true
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
}

private final class SilencedHost: @unchecked Sendable {
    let key = RemoteKeyPair.generate()
    private let answersAfter: TimeInterval?
    private let lock = NSLock()
    private var ciphers: (send: RemoteNoiseCipher, receive: RemoteNoiseCipher)?
    private var asked = 0

    var pings: Int { lock.withLock { asked } }

    init(answersAfter: TimeInterval?) {
        self.answersAfter = answersAfter
    }

    func handle(_ event: RemoteWebSocketReader.Event, _ reply: (Data) -> Void) {
        guard case let .binary(frame) = event else { return }
        lock.withLock {
            guard var ciphers else { return greet(frame, reply) }
            defer { self.ciphers = ciphers }
            asked += 1
            guard let answersAfter, (try? ciphers.receive.decrypt(frame)) != nil else { return }
            Thread.sleep(forTimeInterval: answersAfter)
            let answer = Data(#"{"re":"ping-1","ok":true}"#.utf8)
            for frame in (try? RemoteNoiseFraming.seal(answer, with: &ciphers.send)) ?? [] {
                reply(RemoteWebSocket.frame(.binary, frame))
            }
        }
    }

    private func greet(_ frame: Data, _ reply: (Data) -> Void) {
        guard var noise = try? RemoteNoiseHandshake(role: .responder, localStatic: key),
              (try? noise.readMessage1(frame)) != nil,
              let greeting = try? noise.writeMessage2(payload: Data(RemoteJSON.string(RemoteHandshakeReply(ok: true)).utf8))
        else { return }
        ciphers = noise.split()
        reply(RemoteWebSocket.frame(.binary, greeting))
    }
}

private final class LoopbackWebSocketServer: @unchecked Sendable {
    typealias Handler = @Sendable (RemoteWebSocketReader.Event, (Data) -> Void) -> Void

    struct Failure: Error {
        var step: String
    }

    let port: UInt16
    private let listener: SOCKET
    private let lock = NSLock()
    private let serving = DispatchGroup()
    private var accepted: SOCKET?
    private var closeCodes: [UInt16?] = []
    private let selected: String?
    private var asked = ""

    var head: String { lock.withLock { asked } }

    init(answers: Bool = true, selects selected: String? = nil, handler: @escaping Handler) throws {
        self.selected = selected
        var data = WSADATA()
        guard WSAStartup(0x0202, &data) == 0 else { throw Failure(step: "WSAStartup") }
        listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_addr.S_un.S_addr = UInt32(0x7F00_0001).bigEndian
        var size = Int32(MemoryLayout<sockaddr_in>.size)
        let listener = listener
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, size) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &size) == 0
            }
        }
        guard bound else { throw Failure(step: "listen") }
        port = UInt16(bigEndian: address.sin_port)
        guard answers else { return }
        serving.enter()
        Thread.detachNewThread { [self] in
            serve(handler)
            serving.leave()
        }
    }

    func stop() {
        closesocket(listener)
        lock.withLock { if let accepted { _ = shutdown(accepted, SD_BOTH) } }
        XCTAssertEqual(serving.wait(timeout: .now() + 5), .success)
    }

    func waitForClose(_ code: UInt16) async throws {
        for _ in 0..<150 {
            if lock.withLock({ closeCodes.contains(code) }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw Failure(step: "no close frame with \(code)")
    }

    private func serve(_ handler: Handler) {
        let client = accept(listener, nil, nil)
        guard client != INVALID_SOCKET else { return }
        lock.withLock { accepted = client }
        defer {
            lock.withLock {
                accepted = nil
                closesocket(client)
            }
        }
        func reply(_ data: Data) {
            _ = data.withUnsafeBytes { WinSDK.send(client, $0.bindMemory(to: CChar.self).baseAddress, Int32(data.count), 0) }
        }
        var received = Data()
        var isOpen = false
        var reader = RemoteWebSocketReader()
        var buffer = [CChar](repeating: 0, count: 64 * 1024)
        while true {
            let count = recv(client, &buffer, Int32(buffer.count), 0)
            guard count > 0 else { return }
            var bytes = Data(buffer[..<Int(count)].map { UInt8(bitPattern: $0) })
            if !isOpen {
                received += bytes
                guard case let .accepted(response, rest) = RemoteWebSocket.open(received) else { continue }
                lock.withLock { asked = String(decoding: received, as: UTF8.self) }
                reply(selected.map { Data("\(String(decoding: response.dropLast(2), as: UTF8.self))Sec-WebSocket-Protocol: \($0)\r\n\r\n".utf8) }
                      ?? response)
                isOpen = true
                bytes = rest
            }
            for event in reader.read(bytes) {
                if case let .close(code) = event { lock.withLock { closeCodes.append(code) } }
                handler(event, reply)
            }
        }
    }
}
