import Crypto
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Synchronization
import WinSDK

struct WindowsOAuthUserAgent: OAuthUserAgent {
    var confirmation: @MainActor @Sendable (ConnectorSignInConfirmation) async -> Bool
    var bringForward: @MainActor @Sendable () -> Void

    func startLoopback(port: UInt16?, state: String) async throws -> any OAuthLoopbackReceiving {
        try WindowsOAuthLoopback.start(port: port, state: state, onCallback: bringForward)
    }

    func open(_ url: URL) async -> Bool {
        guard ConnectorOAuth.isSignInPage(url) else { return false }
#if DEBUG
        if ProcessInfo.processInfo.environment["YARDLET_CONNECTOR_QA_FOLLOW_SIGN_IN"] == "1" {
            Task.detached { _ = try? await URLSession(configuration: .ephemeral).data(from: url) }
            return true
        }
#endif
        return await WindowsBrowser.openSignInPage(url)
    }

    func confirm(_ confirmation: ConnectorSignInConfirmation) async -> Bool {
        await self.confirmation(confirmation)
    }

    static func sha256(_ data: Data) -> Data {
        Data(SHA256.hash(data: data))
    }
}

final class WindowsOAuthLoopback: OAuthLoopbackReceiving, @unchecked Sendable {
    struct Failure: Error, LocalizedError {
        var call: String
        var code: Int32
        var advice: String?

        var errorDescription: String? {
            advice ?? L10n.format("Yardlet couldn't get ready for the browser's sign-in: %@",
                                  WindowsErrorWords.sentence(DWORD(bitPattern: code)))
        }
    }

    private static let held = Mutex<Set<UInt16>>([])

    let redirectURI: URL
    private let port: UInt16
    private let state: String
    private let listening: SOCKET
    private let arrived: HANDLE
    private let stopped: HANDLE
    private let onCallback: @MainActor @Sendable () -> Void
    private let lock = NSLock()
    private let finished = DispatchSemaphore(value: 0)
    private let answers = DispatchGroup()
    private let free = DispatchSemaphore(value: 16)
    private var stopping = false
    private var outcome: Result<URL, Error>?
    private var waiters: [Foundation.UUID: CheckedContinuation<URL, Error>] = [:]

    private init(listening: SOCKET, arrived: HANDLE, stopped: HANDLE, port: UInt16, state: String,
                 onCallback: @escaping @MainActor @Sendable () -> Void) {
        self.listening = listening
        self.arrived = arrived
        self.stopped = stopped
        self.port = port
        self.state = state
        self.onCallback = onCallback
        redirectURI = OAuthLoopbackRequest.redirectURI(port: port)
    }

    deinit {
        CloseHandle(arrived)
        CloseHandle(stopped)
    }

    static func start(port fixedPort: UInt16? = nil, state: String,
                      onCallback: @escaping @MainActor @Sendable () -> Void = {}) throws -> WindowsOAuthLoopback {
        guard WindowsSockets.isStarted else { throw Failure(call: "WSAStartup", code: WSAGetLastError()) }
        let socket = WSASocketW(AF_INET, SOCK_STREAM, IPPROTO_TCP.rawValue, nil, 0, DWORD(WSA_FLAG_NO_HANDLE_INHERIT))
        guard socket != INVALID_SOCKET else { throw Failure(call: "socket", code: WSAGetLastError()) }
        func failure(_ call: String) -> Failure {
            let failure = Failure(call: call, code: WSAGetLastError())
            closesocket(socket)
            return failure
        }
        var exclusive: Int32 = 1
        let optioned = withUnsafeBytes(of: &exclusive) {
            setsockopt(socket, SOL_SOCKET, ~SO_REUSEADDR, $0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count))
        }
        guard optioned == 0 else { throw failure("SO_EXCLUSIVEADDRUSE") }
        var address = sockaddr_in()
        address.sin_family = ADDRESS_FAMILY(AF_INET)
        address.sin_port = (fixedPort ?? 0).bigEndian
        _ = inet_pton(AF_INET, "127.0.0.1", &address.sin_addr)
        let bound = withUnsafePointer(to: address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, Int32(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0 else {
            var refused = failure("bind")
            if let fixedPort, [WSAEADDRINUSE, WSAEACCES].contains(refused.code) { refused.advice = advice(onTaken: fixedPort) }
            throw refused
        }
        guard listen(socket, 8) == 0 else { throw failure("listen") }
        var local = sockaddr_in()
        var length = Int32(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &length) }
        }
        guard named == 0 else { throw failure("getsockname") }
        guard let arrived = CreateEventW(nil, true, false, nil) else { throw failure("CreateEvent") }
        guard let stopped = CreateEventW(nil, true, false, nil) else {
            defer { CloseHandle(arrived) }
            throw failure("CreateEvent")
        }
        let loopback = WindowsOAuthLoopback(listening: socket, arrived: arrived, stopped: stopped,
                                            port: UInt16(bigEndian: local.sin_port), state: state, onCallback: onCallback)
        guard WSAEventSelect(socket, arrived, Int32(FD_ACCEPT)) == 0 else { throw failure("WSAEventSelect") }
        held.withLock { _ = $0.insert(loopback.port) }
        let thread = Thread { loopback.serve() }
        thread.name = "Yardlet connector sign-in"
        thread.start()
        return loopback
    }

    private static func advice(onTaken port: UInt16) -> String {
        guard !held.withLock({ $0.contains(port) }) else {
            return L10n.string("Another sign-in is still waiting for the browser. Finish or cancel it, then try again.")
        }
        return L10n.format(
            "Port %@ is in use by another app or by another person signed in to this PC, and this sign-in needs it. Close that app or restart the PC, then try again.", String(port))
    }

    func callback() async throws -> URL {
        let id = Foundation.UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if let outcome {
                        continuation.resume(with: outcome)
                    } else {
                        waiters[id] = continuation
                    }
                }
            }
        } onCancel: {
            lock.withLock { waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }

    func stop() {
        let first = lock.withLock {
            defer { stopping = true }
            return !stopping
        }
        finish(.failure(CancellationError()))
        SetEvent(stopped)
        if first { _ = finished.wait(timeout: .now() + 2) }
    }

    private func finish(_ result: Result<URL, Error>) {
        let pending: [CheckedContinuation<URL, Error>] = lock.withLock {
            guard outcome == nil else { return [] }
            outcome = result
            defer { waiters.removeAll() }
            return Array(waiters.values)
        }
        pending.forEach { $0.resume(with: result) }
    }

    private func serve() {
        defer {
            closesocket(listening)
            answers.wait()
            Self.held.withLock { _ = $0.remove(port) }
            finished.signal()
        }
        while !lock.withLock({ stopping }) {
            let events: [HANDLE?] = [stopped, arrived]
            guard WaitForMultipleObjects(DWORD(events.count), events, false, INFINITE) != WAIT_FAILED else {
                finish(.failure(Failure(call: "WaitForMultipleObjects", code: Int32(bitPattern: GetLastError()))))
                return
            }
            ResetEvent(arrived)
            let connection = accept(listening, nil, nil)
            guard connection != INVALID_SOCKET else { continue }
            var waits: u_long = 0
            guard WSAEventSelect(connection, nil, 0) == 0, ioctlsocket(connection, FIONBIO, &waits) == 0 else {
                closesocket(connection)
                continue
            }
            guard free.wait(timeout: .now()) == .success else {
                closesocket(connection)
                continue
            }
            answers.enter()
            let thread = Thread { [self] in
                answer(connection)
                closesocket(connection)
                free.signal()
                answers.leave()
            }
            thread.name = "Yardlet connector sign-in answer"
            thread.start()
        }
    }

    private func answer(_ connection: SOCKET) {
        var buffer = Data()
        var chunk = [CChar](repeating: 0, count: 16 * 1024)
        var head: String?
        while head == nil, buffer.count <= OAuthLoopbackRequest.headLimit, isReady(connection) {
            let read = recv(connection, &chunk, Int32(chunk.count), 0)
            guard read > 0 else { return }
            buffer.append(contentsOf: chunk[..<Int(read)].map { UInt8(bitPattern: $0) })
            head = OAuthLoopbackRequest.head(in: buffer)
        }
        guard let head else { return }
        let answer = OAuthLoopbackRequest.answer(head: head, state: state)
        send(answer.response, on: connection)
        _ = shutdown(connection, SD_SEND)
        guard let url = answer.callback else { return }
        finish(.success(url))
        let onCallback = onCallback
        Task { @MainActor in onCallback() }
    }

    private func isReady(_ connection: SOCKET) -> Bool {
        for _ in 0..<100 where !lock.withLock({ stopping }) {
            var polled = [WSAPOLLFD(fd: connection, events: SHORT(POLLRDNORM), revents: 0)]
            if WSAPoll(&polled, 1, 50) != 0 { return true }
        }
        return false
    }

    private func send(_ data: Data, on connection: SOCKET) {
        var bytes = data.map { CChar(bitPattern: $0) }
        var sent = 0
        while sent < bytes.count {
            let count = bytes.withUnsafeMutableBufferPointer { pointer in
                WinSDK.send(connection, pointer.baseAddress! + sent, Int32(pointer.count - sent), 0)
            }
            guard count > 0 else { return }
            sent += Int(count)
        }
    }
}
