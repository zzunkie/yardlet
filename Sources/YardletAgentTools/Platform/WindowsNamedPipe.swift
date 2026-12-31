#if os(Windows)
import Foundation
import WinSDK

package enum WindowsNamedPipe {
    package static let namespace = #"\\.\pipe\"#

    package static func endpoint(prefix: String) -> String {
        "\(namespace)\(prefix)\(GetCurrentProcessId())-\(UUID().uuidString)"
    }

    package static func exchange(path: String, request: Data, timeout: TimeInterval, maximumReplyLength: Int,
                                 server: Int32? = nil, isOwn: Bool = false) throws -> Data {
        let pipe = try connect(path: path, timeout: timeout)
        defer { pipe.close() }
        guard !isOwn || WindowsPrivateFolder.isOwnedByThisUser(pipe.handle) else {
            throw UnixSocketError.unexpectedPeer(path)
        }
        if let server {
            var holder: ULONG = 0
            guard GetNamedPipeServerProcessId(pipe.handle, &holder), Int32(bitPattern: holder) == server else {
                throw UnixSocketError.unexpectedPeer(path)
            }
        }
        let milliseconds = PipeHandle.milliseconds(timeout)
        try pipe.write(AgentToolFraming.frame(body: request), timeout: milliseconds)
        return try pipe.readFrame(maximumLength: maximumReplyLength, timeout: milliseconds)
    }

    static func connect(path: String, timeout: TimeInterval) throws -> PipeHandle {
        let deadline = Date().addingTimeInterval(min(timeout, 10))
        while true {
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING),
                            DWORD(FILE_FLAG_OVERLAPPED) | securityQualityOfService, nil)
            }
            if let handle, handle != INVALID_HANDLE_VALUE { return PipeHandle(handle: handle) }
            let code = Int32(bitPattern: GetLastError())
            switch code {
            case ERROR_FILE_NOT_FOUND, ERROR_PATH_NOT_FOUND:
                throw UnixSocketError.system("connect", ENOENT)
            case ERROR_PIPE_BUSY:
                let left = deadline.timeIntervalSinceNow
                guard left > 0 else { throw UnixSocketError.system("connect", ECONNREFUSED) }
                _ = path.withCString(encodedAs: UTF16.self) { WaitNamedPipeW($0, max(1, DWORD(min(left, 1) * 1000))) }
            default:
                throw UnixSocketError.windows("connect", DWORD(bitPattern: code))
            }
        }
    }

    private static let securityQualityOfService = DWORD(SECURITY_SQOS_PRESENT) | 0x0001_0000

    static func words(_ code: DWORD) -> String? {
        let english: DWORD = 0x0409
        return words(code, language: english) ?? words(code, language: 0)
    }

    private static func words(_ code: DWORD, language: DWORD) -> String? {
        var text = [WCHAR](repeating: 0, count: 512)
        let flags = DWORD(FORMAT_MESSAGE_FROM_SYSTEM) | DWORD(FORMAT_MESSAGE_IGNORE_INSERTS) | DWORD(FORMAT_MESSAGE_MAX_WIDTH_MASK)
        let count = FormatMessageW(flags, nil, code, language, &text, DWORD(text.count), nil)
        let words = String(decoding: text.prefix(Int(count)), as: UTF16.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? nil : words
    }

    static func currentUserSID() -> String? {
        var token: HANDLE?
        guard OpenProcessToken(GetCurrentProcess(), DWORD(TOKEN_QUERY), &token), let token else { return nil }
        defer { CloseHandle(token) }
        var size: DWORD = 0
        _ = GetTokenInformation(token, TokenUser, nil, 0, &size)
        guard size > 0 else { return nil }
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: 16)
        defer { buffer.deallocate() }
        guard GetTokenInformation(token, TokenUser, buffer, size, &size) else { return nil }
        let user = buffer.assumingMemoryBound(to: TOKEN_USER.self).pointee
        var text: LPWSTR?
        guard ConvertSidToStringSidW(user.User.Sid, &text), let text else { return nil }
        defer { LocalFree(UnsafeMutableRawPointer(text)) }
        return String(decodingCString: text, as: UTF16.self)
    }
}

final class PipeHandle: @unchecked Sendable {
    let handle: HANDLE

    init(handle: HANDLE) {
        self.handle = handle
    }

    func close() {
        CloseHandle(handle)
    }

    static let forever = DWORD.max

    static func milliseconds(_ interval: TimeInterval) -> DWORD {
        DWORD(max(1, min(interval * 1000, Double(UInt32.max - 1))))
    }

    func write(_ data: Data, timeout: DWORD) throws {
        var offset = 0
        while offset < data.count {
            let chunk = DWORD(min(data.count - offset, 1 << 20))
            let written = try data.withUnsafeBytes { buffer in
                try transfer(timeout: timeout, call: "send") { overlapped in
                    WriteFile(handle, buffer.baseAddress! + offset, chunk, nil, overlapped)
                }
            }
            offset += Int(written)
        }
    }

    func readFrame(maximumLength: Int, timeout: DWORD) throws -> Data {
        let header = try readExactly(4, timeout: timeout)
        let length = AgentToolFraming.length(ofHeader: header)
        guard length <= maximumLength else { throw UnixSocketError.system("frame length", EMSGSIZE) }
        return try readExactly(length, timeout: timeout)
    }

    func readExactly(_ count: Int, timeout: DWORD) throws -> Data {
        var data = Data(count: count)
        var offset = 0
        while offset < count {
            let chunk = DWORD(min(count - offset, 1 << 20))
            let received = try data.withUnsafeMutableBytes { buffer in
                try transfer(timeout: timeout, call: "recv") { overlapped in
                    ReadFile(handle, buffer.baseAddress! + offset, chunk, nil, overlapped)
                }
            }
            guard received > 0 else { throw UnixSocketError.closed }
            offset += Int(received)
        }
        return data
    }

    enum ClientMove {
        case none, spoke, hungUp
    }

    func nextMove(timeout: DWORD, until stop: HANDLE? = nil) -> ClientMove {
        guard let operation = PendingOperation() else { return .none }
        defer { operation.release() }
        let byte = UnsafeMutablePointer<UInt8>.allocate(capacity: 1)
        defer { byte.deallocate() }
        if ReadFile(handle, byte, 1, nil, operation.overlapped) { return .spoke }
        let code = GetLastError()
        guard code == DWORD(ERROR_IO_PENDING) else { return Self.meansHungUp(code) ? .hungUp : .none }
        var events: [HANDLE?] = [operation.event]
        if let stop { events.append(stop) }
        let woke = events.withUnsafeBufferPointer {
            WaitForMultipleObjects(DWORD($0.count), $0.baseAddress, false, timeout)
        }
        if woke != 0 {
            CancelIoEx(handle, operation.overlapped)
        }
        var done: DWORD = 0
        if GetOverlappedResult(handle, operation.overlapped, &done, true) { return .spoke }
        return Self.meansHungUp(GetLastError()) ? .hungUp : .none
    }

    static func meansHungUp(_ code: DWORD) -> Bool {
        code == DWORD(ERROR_BROKEN_PIPE) || code == DWORD(ERROR_PIPE_NOT_CONNECTED) || code == DWORD(ERROR_NO_DATA)
    }

    private func transfer(timeout: DWORD, call: String,
                          _ start: (UnsafeMutablePointer<OVERLAPPED>) -> Bool) throws -> DWORD {
        guard let operation = PendingOperation() else {
            throw UnixSocketError.windows(call, GetLastError())
        }
        defer { operation.release() }
        var done: DWORD = 0
        if !start(operation.overlapped) {
            let code = GetLastError()
            if Self.meansHungUp(code) { throw UnixSocketError.closed }
            guard code == DWORD(ERROR_IO_PENDING) else { throw UnixSocketError.windows(call, code) }
            if WaitForSingleObject(operation.event, timeout) != 0 {
                CancelIoEx(handle, operation.overlapped)
                _ = GetOverlappedResult(handle, operation.overlapped, &done, true)
                throw UnixSocketError.system(call, EAGAIN)
            }
        }
        guard GetOverlappedResult(handle, operation.overlapped, &done, false) else {
            let failure = GetLastError()
            if Self.meansHungUp(failure) { throw UnixSocketError.closed }
            throw UnixSocketError.windows(call, failure)
        }
        return done
    }
}

private struct PendingOperation {
    let overlapped: UnsafeMutablePointer<OVERLAPPED>
    let event: HANDLE

    init?() {
        guard let event = CreateEventW(nil, true, false, nil) else { return nil }
        self.event = event
        overlapped = .allocate(capacity: 1)
        overlapped.initialize(to: OVERLAPPED())
        overlapped.pointee.hEvent = event
    }

    func release() {
        overlapped.deinitialize(count: 1)
        overlapped.deallocate()
        CloseHandle(event)
    }
}

package final class WindowsNamedPipeListener: @unchecked Sendable {
    package typealias Handler = @Sendable (Data, Int32?) async -> Data

    package let path: String
    private let handler: Handler
    private let cancelsOnHangUp: Bool
    private let stopEvent: HANDLE
    private let security: PSECURITY_DESCRIPTOR
    private let lock = NSLock()
    private var isStopped = false

    package init(path: String, cancelsOnHangUp: Bool = false, handler: @escaping Handler) throws {
        guard path.hasPrefix(WindowsNamedPipe.namespace) else { throw UnixSocketError.pathTooLong(path) }
        guard let sid = WindowsNamedPipe.currentUserSID() else {
            throw UnixSocketError.windows("security", GetLastError())
        }
        var descriptor: PSECURITY_DESCRIPTOR?
        let made = "O:\(sid)D:P(A;;GA;;;\(sid))".withCString(encodedAs: UTF16.self) {
            ConvertStringSecurityDescriptorToSecurityDescriptorW($0, 1, &descriptor, nil)
        }
        guard made, let descriptor else { throw UnixSocketError.windows("security", GetLastError()) }
        let first: HANDLE
        do {
            first = try Self.makeInstance(path: path, security: descriptor, first: true)
        } catch {
            LocalFree(descriptor)
            throw error
        }
        guard let stopEvent = CreateEventW(nil, true, false, nil) else {
            CloseHandle(first)
            LocalFree(descriptor)
            throw UnixSocketError.windows("event", GetLastError())
        }
        self.path = path
        self.handler = handler
        self.cancelsOnHangUp = cancelsOnHangUp
        self.stopEvent = stopEvent
        security = descriptor
        let firstInstance = UncheckedHandle(value: first)
        let thread = Thread { [self] in acceptLoop(first: firstInstance.value) }
        thread.name = "Yardlet agent tool listener"
        thread.start()
    }

    deinit {
        stop()
    }

    package func stop() {
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped else { return }
        isStopped = true
        SetEvent(stopEvent)
    }

    private var stopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isStopped
    }

    private static func makeInstance(path: String, security: PSECURITY_DESCRIPTOR, first: Bool) throws -> HANDLE {
        var attributes = SECURITY_ATTRIBUTES(nLength: DWORD(MemoryLayout<SECURITY_ATTRIBUTES>.size),
                                             lpSecurityDescriptor: security, bInheritHandle: false)
        var mode = DWORD(PIPE_ACCESS_DUPLEX) | DWORD(FILE_FLAG_OVERLAPPED)
        if first { mode |= DWORD(FILE_FLAG_FIRST_PIPE_INSTANCE) }
        let pipeMode = DWORD(PIPE_TYPE_BYTE) | DWORD(PIPE_READMODE_BYTE) | DWORD(PIPE_WAIT) | DWORD(PIPE_REJECT_REMOTE_CLIENTS)
        let handle = path.withCString(encodedAs: UTF16.self) {
            CreateNamedPipeW($0, mode, pipeMode, 255, 64 * 1024, 64 * 1024, 0, &attributes)
        }
        guard let handle, handle != INVALID_HANDLE_VALUE else {
            throw UnixSocketError.windows("bind", GetLastError())
        }
        return handle
    }

    private func acceptLoop(first: HANDLE?) {
        var next: HANDLE? = first
        while !stopped {
            guard let instance = next ?? (try? Self.makeInstance(path: path, security: security, first: false)) else {
                if WaitForSingleObject(stopEvent, 250) == 0 { break }
                continue
            }
            next = nil
            let connected = waitForClient(instance)
            if !stopped { next = try? Self.makeInstance(path: path, security: security, first: false) }
            guard connected else {
                CloseHandle(instance)
                continue
            }
            var client: ULONG = 0
            let peer: Int32? = GetNamedPipeClientProcessId(instance, &client) ? Int32(bitPattern: client) : nil
            serve(PipeHandle(handle: instance), peer: peer)
        }
        if let next { CloseHandle(next) }
        CloseHandle(stopEvent)
        LocalFree(security)
    }

    private func waitForClient(_ instance: HANDLE) -> Bool {
        guard let operation = PendingOperation() else { return false }
        defer { operation.release() }
        if ConnectNamedPipe(instance, operation.overlapped) { return true }
        switch Int32(bitPattern: GetLastError()) {
        case ERROR_PIPE_CONNECTED:
            return true
        case ERROR_IO_PENDING:
            let events: [HANDLE?] = [operation.event, stopEvent]
            let woke = events.withUnsafeBufferPointer {
                WaitForMultipleObjects(DWORD($0.count), $0.baseAddress, false, PipeHandle.forever)
            }
            var done: DWORD = 0
            guard woke == 0 else {
                CancelIoEx(instance, operation.overlapped)
                _ = GetOverlappedResult(instance, operation.overlapped, &done, true)
                return false
            }
            return GetOverlappedResult(instance, operation.overlapped, &done, false)
        default:
            return false
        }
    }

    private func serve(_ pipe: PipeHandle, peer: Int32?) {
        let handler = handler
        let cancelsOnHangUp = cancelsOnHangUp
        DispatchQueue.global(qos: .userInitiated).async {
            guard let call = try? pipe.readFrame(maximumLength: AgentToolFraming.maximumCallLength, timeout: 30_000) else {
                pipe.close()
                return
            }
            let work = Task.detached { await handler(call, peer) }
            let watch = cancelsOnHangUp ? PipeHangUpWatch(pipe) { work.cancel() } : nil
            Task.detached {
                let reply = await work.value
                await watch?.end()
                try? pipe.write(AgentToolFraming.frame(body: reply), timeout: 30_000)
                _ = pipe.nextMove(timeout: 30_000)
                pipe.close()
            }
        }
    }
}

private final class PipeHangUpWatch: @unchecked Sendable {
    private let finished = DispatchGroup()
    private let stop: HANDLE?

    init(_ pipe: PipeHandle, onHangUp: @escaping @Sendable () -> Void) {
        let stop = CreateEventW(nil, true, false, nil)
        self.stop = stop
        guard stop != nil else { return }
        let finished = finished
        finished.enter()
        let stopEvent = UncheckedHandle(value: stop)
        DispatchQueue.global(qos: .userInitiated).async {
            if pipe.nextMove(timeout: PipeHandle.forever, until: stopEvent.value) != .none { onHangUp() }
            finished.leave()
        }
    }

    func end() async {
        if let stop { SetEvent(stop) }
        let finished = finished
        await withCheckedContinuation { continuation in
            finished.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
        }
        if let stop { CloseHandle(stop) }
    }
}

private struct UncheckedHandle: @unchecked Sendable {
    let value: HANDLE?
}

package enum WindowsProcessStatus {
    private static let stillActive: DWORD = 259

    package static func hasExited(_ process: Int32) -> Bool {
        guard let handle = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(bitPattern: process)) else {
            return GetLastError() == DWORD(ERROR_INVALID_PARAMETER)
        }
        defer { CloseHandle(handle) }
        var code: DWORD = 0
        guard GetExitCodeProcess(handle, &code) else { return false }
        return code != stillActive
    }
}
#endif
