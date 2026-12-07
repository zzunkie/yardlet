import AppKit
import Darwin
import Foundation
import Security
import YardletAgentTools

@MainActor
final class MacComputerUseHelper: ComputerUseDriving {
    static let bundlePath = "Contents/Helpers/\(ComputerUseWire.helperName).app"
    static let connectPatience: Duration = .seconds(15)

    private let helperURL: URL
    private var connection: ComputerUseHelperConnection?
    private var connecting: Task<ComputerUseHelperConnection, any Error>?
    private var nextID: UInt64 = 1

    init(helperURL: URL = Bundle.main.bundleURL.appending(path: bundlePath, directoryHint: .isDirectory)) {
        self.helperURL = helperURL
    }

    func apps() async throws -> ComputerUseApps {
        guard case let .apps(apps) = try await send(.apps) else { throw Self.unexpected }
        return apps
    }

    func windows(of pid: Int32) async throws -> [ComputerUseWindow] {
        guard case let .windows(windows) = try await send(.windows(pid: pid)) else { throw Self.unexpected }
        return windows
    }

    func snapshot(of pid: Int32, window: UInt32, limit: Int) async throws -> ComputerUseTree {
        guard case let .snapshot(tree) = try await send(.snapshot(pid: pid, window: window, limit: limit)) else {
            throw Self.unexpected
        }
        return tree
    }

    func screenshot(of pid: Int32, window: UInt32, longestEdge: Int,
                    region: ComputerUseRect?) async throws -> ComputerUseCapture {
        let command = ComputerUseRequest.Command.screenshot(pid: pid, window: window, longestEdge: longestEdge,
                                                            region: region)
        guard case let .screenshot(capture) = try await send(command) else { throw Self.unexpected }
        return capture
    }

    func stop() {
        connecting?.cancel()
        connecting = nil
        connection?.end()
        connection = nil
    }

    private static let unexpected = ComputerUseHelperFailure(.failed, "the helper gave an unexpected answer")

    private func send(_ command: ComputerUseRequest.Command) async throws -> ComputerUseResponse.Outcome {
        for attempt in 0..<2 {
            let connection = try await connected()
            let id = nextID
            nextID += 1
            do {
                let outcome = try await connection.send(ComputerUseRequest(id: id, command: command))
                if case let .failed(failure) = outcome { throw failure }
                return outcome
            } catch ComputerUseHelperConnection.Ended.beforeAnswer where attempt == 0 {
                if self.connection === connection { self.connection = nil }
                continue
            } catch is ComputerUseHelperConnection.Ended {
                if self.connection === connection { self.connection = nil }
                throw ComputerUseHelperFailure(.unavailable, "the helper ended")
            }
        }
        throw ComputerUseHelperFailure(.unavailable, "the helper ended")
    }

    private func connected() async throws -> ComputerUseHelperConnection {
        if let connection, connection.isOpen { return connection }
        connection = nil
        if let connecting { return try await connecting.value }
        let helperURL = helperURL
        let task = Task { @MainActor in try await Self.launch(helperURL) }
        connecting = task
        defer { connecting = nil }
        let opened = try await task.value
        connection = opened
        return opened
    }

    private static func launch(_ helperURL: URL) async throws -> ComputerUseHelperConnection {
        guard FileManager.default.fileExists(atPath: helperURL.appending(path: "Contents/Info.plist")
            .path(percentEncoded: false)) else {
            throw ComputerUseHelperFailure(.unavailable, "the helper is missing from this Yardlet; reinstall Yardlet")
        }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(helperURL as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else {
            throw ComputerUseHelperFailure(.unavailable, "the helper's signature cannot be read; reinstall Yardlet")
        }
        let listener = try ComputerUseHelperListener()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = false
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [ComputerUseWire.socketArgument, listener.path]
        let running: NSRunningApplication
        do {
            running = try await NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration)
        } catch {
            listener.close()
            throw ComputerUseHelperFailure(.unavailable, "macOS did not open the helper: \(error.localizedDescription)")
        }
        let expected = running.processIdentifier
        let patience = connectPatience
        let accepted = await Task.detached(priority: .userInitiated) {
            listener.accept(from: expected, requirement: requirement, within: patience)
        }.value
        listener.close()
        guard let accepted else {
            if !running.isTerminated { running.forceTerminate() }
            throw ComputerUseHelperFailure(.unavailable, "the helper did not connect to Yardlet")
        }
        return ComputerUseHelperConnection(descriptor: accepted, process: expected)
    }
}

final class ComputerUseHelperListener: @unchecked Sendable {
    let path: String
    private let folder: String
    private var descriptor: Int32

    init() throws {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else {
            throw ComputerUseHelperFailure(.unavailable, "this Mac has no temporary folder for the helper")
        }
        let temporary = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        folder = "\(temporary)\(ComputerUseWire.helperName) \(getpid())-\(UInt32.random(in: 0...UInt32.max))"
        path = folder + "/socket"
        guard mkdir(folder, 0o700) == 0 else {
            throw ComputerUseHelperFailure(.unavailable, "the helper's folder cannot be made")
        }
        descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard descriptor >= 0, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close()
            throw ComputerUseHelperFailure(.unavailable, "the helper's socket path is too long")
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, Darwin.listen(descriptor, 4) == 0 else {
            close()
            throw ComputerUseHelperFailure(.unavailable, "the helper's socket cannot be opened")
        }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    }

    func accept(from process: pid_t, requirement: SecRequirement, within patience: Duration) -> Int32? {
        let deadline = ContinuousClock.now + patience
        while ContinuousClock.now < deadline {
            let left = deadline - ContinuousClock.now
            var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
            let waited = poll(&ready, 1, Int32(max(1, left.components.seconds * 1_000
                + left.components.attoseconds / 1_000_000_000_000_000)))
            if waited < 0, errno == EINTR { continue }
            guard waited > 0 else { return nil }
            let connection = Darwin.accept(descriptor, nil, nil)
            guard connection >= 0 else { continue }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            if Self.peer(connection) == process, Self.runs(requirement, connection) { return connection }
            Darwin.close(connection)
        }
        return nil
    }

    func close() {
        if descriptor >= 0 {
            Darwin.close(descriptor)
            descriptor = -1
        }
        unlink(path)
        rmdir(folder)
    }

    private static func peer(_ connection: Int32) -> pid_t? {
        var process: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        return getsockopt(connection, SOL_LOCAL, LOCAL_PEERPID, &process, &length) == 0 ? process : nil
    }

    private static func runs(_ requirement: SecRequirement, _ connection: Int32) -> Bool {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        guard getsockopt(connection, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: withUnsafeBytes(of: &token) { Data($0) }] as CFDictionary,
                                             [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}

final class ComputerUseHelperConnection: @unchecked Sendable {
    enum Ended: Error {
        case beforeAnswer
        case timedOut
    }

    static let answerPatience: TimeInterval = 45

    private let descriptor: Int32
    private let process: pid_t
    private let lock = NSLock()
    private var open = true
    private var waiting: [UInt64: CheckedContinuation<ComputerUseResponse.Outcome, any Error>] = [:]

    init(descriptor: Int32, process: pid_t) {
        self.descriptor = descriptor
        self.process = process
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let thread = Thread { [self] in read() }
        thread.name = "\(ComputerUseWire.helperName) answers"
        thread.start()
    }

    var isOpen: Bool {
        lock.withLock { open }
    }

    func send(_ request: ComputerUseRequest) async throws -> ComputerUseResponse.Outcome {
        let body = try JSONEncoder().encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            guard open else {
                lock.unlock()
                continuation.resume(throwing: Ended.beforeAnswer)
                return
            }
            waiting[request.id] = continuation
            let written = write(ComputerUseWire.frame(body))
            lock.unlock()
            guard written else {
                finish(request.id, with: .failure(Ended.beforeAnswer))
                return
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.answerPatience) { [weak self] in
                self?.finish(request.id, with: .failure(ComputerUseHelperFailure(.timedOut, "the helper took too long")))
            }
        }
    }

    func end() {
        lock.lock()
        let wasOpen = open
        if open, let body = try? JSONEncoder().encode(ComputerUseRequest(id: 0, command: .quit)) {
            _ = write(ComputerUseWire.frame(body))
        }
        open = false
        let pending = waiting
        waiting = [:]
        lock.unlock()
        pending.values.forEach { $0.resume(throwing: Ended.beforeAnswer) }
        guard wasOpen else { return }
        shutdown(descriptor, SHUT_RDWR)
        let process = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if let helper = NSRunningApplication(processIdentifier: process), !helper.isTerminated,
               helper.bundleIdentifier?.hasSuffix(ComputerUseWire.helperIdentifierSuffix) == true {
                helper.forceTerminate()
            }
        }
    }

    private func write(_ data: Data) -> Bool {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(descriptor, bytes.baseAddress! + offset, bytes.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return false }
                offset += written
            }
            return true
        }
    }

    private func finish(_ id: UInt64, with result: Result<ComputerUseResponse.Outcome, any Error>) {
        lock.lock()
        let continuation = waiting.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume(with: result)
    }

    private func readExactly(_ count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        let complete = data.withUnsafeMutableBytes { bytes -> Bool in
            while offset < count {
                let got = Darwin.read(descriptor, bytes.baseAddress! + offset, count - offset)
                if got < 0, errno == EINTR { continue }
                guard got > 0 else { return false }
                offset += got
            }
            return true
        }
        return complete ? data : nil
    }

    private func read() {
        while let header = readExactly(4), let length = ComputerUseWire.length(ofHeader: header),
              let body = readExactly(length) {
            guard let response = try? JSONDecoder().decode(ComputerUseResponse.self, from: body) else { continue }
            finish(response.id, with: .success(response.outcome))
        }
        lock.lock()
        open = false
        let pending = waiting
        waiting = [:]
        lock.unlock()
        Darwin.close(descriptor)
        pending.values.forEach { $0.resume(throwing: Ended.beforeAnswer) }
    }
}
