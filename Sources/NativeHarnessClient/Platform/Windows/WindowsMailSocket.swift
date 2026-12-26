import Foundation
@_spi(WinRTInternal) @preconcurrency import UWP
@_spi(WinRTInternal) @preconcurrency import WindowsFoundation
import WinSDK

struct LiveMailSockets: MailSocketOpening {
    static let isSupported = true

    func open(host: String, port: Int, tls: Bool) async throws -> any MailSocket {
        let socket = try WindowsMailSocket(host: host)
        do {
            try await socket.connect(port: port, tls: tls && !isPlainTest(host))
        } catch {
            socket.close()
            throw error
        }
        return socket
    }

    private func isPlainTest(_ host: String) -> Bool {
#if DEBUG
        host == "127.0.0.1" && ProcessInfo.processInfo.environment["YARDLET_MAIL_QA_PLAIN"] == "1"
#else
        false
#endif
    }
}

final class WindowsMailSocket: MailSocket, @unchecked Sendable {
    struct Limits: Sendable {
        var connecting = Swift.Duration.seconds(30)
        var reading = Swift.Duration.seconds(120)
        var writing = Swift.Duration.seconds(60)
    }

    static let pieceSize = 65_536
    private static let usesCOM = {
        var cookie: CO_MTA_USAGE_COOKIE?
        return CoIncrementMTAUsage(&cookie) >= 0
    }()

    private let host: HostName
    private let socket: StreamSocket
    private let limits: Limits
    private let calls = MailStreamCalls()
    private let lock = NSLock()
    private var isClosed = false
    private var input: AnyIInputStream?
    private var output: AnyIOutputStream?

    init(host: String, limits: Limits = Limits()) throws {
        guard Self.usesCOM else { throw MailSocketFailure.unreachable(Self.words(CO_E_NOTINITIALIZED)) }
        do {
            let names: __ABI_Windows_Networking.IHostNameFactory = try RoGetActivationFactory("Windows.Networking.HostName")
            self.host = HostName(fromAbi: try names.CreateHostName(host))
        } catch {
            throw MailSocketFailure.unreachable(Self.words(Self.result(WSAHOST_NOT_FOUND)))
        }
        socket = StreamSocket()
        self.limits = limits
    }

    func connect(port: Int, tls: Bool) async throws {
        try await perform(within: limits.connecting) { [self] in
            try await socket.connectAsync(host, String(port), tls ? .tls12 : .plainSocket)?.get()
            try takeStreams()
        }
    }

    func startTLS() async throws {
        try await perform(within: limits.connecting) { [self] in
            try await socket.upgradeToSslAsync(.tls12, host)?.get()
            try takeStreams()
        }
    }

    func read() async throws -> Data {
        try await perform(within: limits.reading) { [self] in
            let size = UInt32(Self.pieceSize)
            guard let input = lock.withLock({ input }),
                  let filled = try await input.readAsync(UWP.Buffer(size), size, .partial)?.get() else {
                throw MailSocketFailure.closed
            }
            return withExtendedLifetime(filled) { Data([UInt8](filled.data)) }
        }
    }

    func write(_ data: Data) async throws {
        var rest = data[...]
        while !rest.isEmpty {
            let piece = [UInt8](rest.prefix(Self.pieceSize))
            rest = rest.dropFirst(piece.count)
            try await perform(within: limits.writing) { [self] in
                let buffer = UWP.Buffer(UInt32(piece.count))
                guard let output = lock.withLock({ output }), let bytes = try buffer.buffer else {
                    throw MailSocketFailure.closed
                }
                UnsafeMutableRawBufferPointer(start: bytes, count: piece.count).copyBytes(from: piece)
                buffer.length = UInt32(piece.count)
                guard try await output.writeAsync(buffer)?.get() == UInt32(piece.count) else { throw MailSocketFailure.closed }
            }
        }
    }

    func close() {
        calls.close()
        lock.withLock {
            guard !isClosed else { return }
            isClosed = true
            input = nil
            output = nil
            try? socket.close()
        }
    }

    private func takeStreams() throws {
        try lock.withLock {
            guard !isClosed else { throw MailSocketFailure.closed }
            input = socket.inputStream
            output = socket.outputStream
        }
    }

    private func perform<Value: Sendable>(
        within limit: Swift.Duration, _ work: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try await calls.perform(onCancel: close) { finish in
            let clock = Task {
                guard (try? await Task.sleep(for: limit)) != nil else { return }
                finish(.failure(MailSocketFailure.timedOut))
            }
            Task {
                do {
                    finish(.success(try await work()))
                } catch {
                    finish(.failure(Self.failure(error)))
                }
                clock.cancel()
            }
        }
    }

    static func failure(_ error: any Swift.Error) -> any Swift.Error {
        guard let code = (error as? WindowsFoundation.Error)?.hr else { return error }
        switch code {
        case result(WSAETIMEDOUT): return MailSocketFailure.timedOut
        case result(WSAECONNRESET), result(WSAECONNABORTED), result(WSAENOTCONN), result(ERROR_OPERATION_ABORTED), closed, aborted:
            return MailSocketFailure.closed
        default: return MailSocketFailure.unreachable(words(code))
        }
    }

    private static let closed = HRESULT(bitPattern: 0x8000_0013)
    private static let aborted = HRESULT(bitPattern: 0x8000_4004)

    private static func result<Code: BinaryInteger>(_ code: Code) -> HRESULT {
        HRESULT(bitPattern: 0x8007_0000 | UInt32(truncatingIfNeeded: code))
    }

    private static func words(_ code: HRESULT) -> String {
        switch code {
        case result(WSAHOST_NOT_FOUND), result(WSANO_DATA), result(WSATRY_AGAIN), result(WSAENETUNREACH), result(WSAENETDOWN):
            return L10n.string("The server couldn't be found. Check your internet connection.")
        case result(WSAECONNREFUSED), result(WSAEHOSTUNREACH): return L10n.string("Couldn't connect to the server.")
        default: break
        }
        let code = DWORD(bitPattern: code)
        switch code {
        case 0x800B_0101, 0x8009_0328:
            return L10n.string("The server's certificate has expired, or the date and time of this PC are wrong.")
        case 0x800B_0100...0x800B_01FF, 0x8009_0300...0x8009_03FF, 0x8009_2000...0x8009_20FF:
            return L10n.string("A secure connection to the server couldn't be made.")
        default: return L10n.format("The connection failed: %@", WindowsErrorWords.of(code) ?? "0x" + String(code, radix: 16))
        }
    }
}
