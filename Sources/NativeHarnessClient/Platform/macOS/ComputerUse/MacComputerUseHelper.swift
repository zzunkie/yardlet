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
    private var generation = 0
    private var nextID: UInt64 = 1

    init(helperURL: URL = Bundle.main.bundleURL.appending(path: bundlePath, directoryHint: .isDirectory)) {
        self.helperURL = helperURL
    }

    func apps() async throws -> ComputerUseApps {
        guard case let .apps(apps) = try await send(.apps) else { throw Self.unexpected }
        return apps
    }

    func windows(of app: ComputerUseApp) async throws -> [ComputerUseWindow] {
        guard case let .windows(windows) = try await send(.windows(pid: app.pid, bundleID: app.bundleID)) else {
            throw Self.unexpected
        }
        return windows
    }

    func snapshot(of app: ComputerUseApp, window: UInt32, limit: Int) async throws -> ComputerUseTree {
        let command = ComputerUseRequest.Command.snapshot(pid: app.pid, bundleID: app.bundleID, window: window,
                                                          limit: limit)
        guard case let .snapshot(tree) = try await send(command) else { throw Self.unexpected }
        return tree
    }

    func screenshot(of app: ComputerUseApp, window: UInt32, longestEdge: Int,
                    region: ComputerUseRect?) async throws -> ComputerUseCapture {
        let command = ComputerUseRequest.Command.screenshot(pid: app.pid, bundleID: app.bundleID, window: window,
                                                            longestEdge: longestEdge, region: region)
        guard case let .screenshot(capture) = try await send(command) else { throw Self.unexpected }
        return capture
    }

    func stop() {
        generation += 1
        connecting?.cancel()
        connecting = nil
        connection?.end()
        connection = nil
    }

    private static let unexpected = ComputerUseHelperFailure(.failed, "the helper gave an unexpected answer")
    private static let stopped = ComputerUseHelperFailure(.unavailable, "Computer Use was turned off")

    private func send(_ command: ComputerUseRequest.Command) async throws -> ComputerUseResponse.Outcome {
        let started = generation
        for attempt in 0..<2 {
            guard generation == started else { throw Self.stopped }
            let connection = try await connected()
            let id = nextID
            nextID += 1
            do {
                let outcome = try await connection.send(ComputerUseRequest(id: id, command: command))
                if case let .failed(failure) = outcome { throw failure }
                return outcome
            } catch is ComputerUseHelperConnection.Ended {
                if self.connection === connection { self.connection = nil }
                guard generation == started else { throw Self.stopped }
                guard attempt == 0 else { throw ComputerUseHelperFailure(.unavailable, "the helper ended") }
            }
        }
        throw ComputerUseHelperFailure(.unavailable, "the helper ended")
    }

    private func connected() async throws -> ComputerUseHelperConnection {
        if let connection, connection.isOpen { return connection }
        connection = nil
        let started = generation
        let task = connecting ?? Task { @MainActor [helperURL] in try await Self.launch(helperURL) }
        connecting = task
        let opened: ComputerUseHelperConnection
        do {
            opened = try await task.value
        } catch {
            if generation == started, connecting == task { connecting = nil }
            throw error
        }
        if connecting == task { connecting = nil }
        guard generation == started else {
            opened.end()
            throw Self.stopped
        }
        if let connection, connection.isOpen, connection !== opened {
            opened.end()
            return connection
        }
        connection = opened
        return opened
    }

    static func helperRequirement() throws -> SecRequirement {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let information = information as? [String: Any],
              let identifier = information[kSecCodeInfoIdentifier as String] as? String else {
            throw ComputerUseHelperFailure(.unavailable, "Yardlet's own signature cannot be read")
        }
        let text = ComputerUseWire.requirement(identifier: identifier + ComputerUseWire.helperIdentifierSuffix,
                                               team: information[kSecCodeInfoTeamIdentifier as String] as? String)
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else {
            throw ComputerUseHelperFailure(.unavailable, "the helper's requirement cannot be made")
        }
        return requirement
    }

    private static func launch(_ helperURL: URL) async throws -> ComputerUseHelperConnection {
        guard FileManager.default.fileExists(atPath: helperURL.appending(path: "Contents/Info.plist")
            .path(percentEncoded: false)) else {
            throw ComputerUseHelperFailure(.unavailable, "the helper is missing from this Yardlet; reinstall Yardlet")
        }
        let requirement = try helperRequirement()
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(helperURL as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate), requirement) == errSecSuccess else {
            throw ComputerUseHelperFailure(.unavailable, "the helper's signature does not match Yardlet's; reinstall Yardlet")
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
        guard !Task.isCancelled else {
            listener.close()
            running.forceTerminate()
            throw stopped
        }
        let patience = connectPatience
        nonisolated(unsafe) let peerRequirement = requirement
        let accepted = await withTaskCancellationHandler {
            await Task.detached(priority: .userInitiated) {
                listener.accept(from: expected, requirement: peerRequirement, within: patience)
            }.value
        } onCancel: {
            listener.cancel()
        }
        listener.close()
        guard let accepted, !Task.isCancelled else {
            if let accepted { Darwin.close(accepted) }
            if !running.isTerminated { running.forceTerminate() }
            throw Task.isCancelled ? stopped : ComputerUseHelperFailure(.unavailable, "the helper did not connect to Yardlet")
        }
        return ComputerUseHelperConnection(descriptor: accepted, process: expected)
    }
}

final class ComputerUseHelperListener: @unchecked Sendable {
    let path: String
    private let folder: String
    private let lock = NSLock()
    private var descriptor: Int32
    private var cancelled = false

    init() throws {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else {
            throw ComputerUseHelperFailure(.unavailable, "this Mac has no temporary folder for the helper")
        }
        let temporary = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        folder = "\(temporary)ycu-\(getpid())-\(String(UInt32.random(in: 0...UInt32.max), radix: 36))"
        path = folder + "/s"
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

    func cancel() {
        lock.withLock { cancelled = true }
    }

    func accept(from process: pid_t, requirement: SecRequirement, within patience: Duration) -> Int32? {
        let deadline = ContinuousClock.now + patience
        while ContinuousClock.now < deadline {
            let (listening, stop) = lock.withLock { (descriptor, cancelled) }
            guard !stop, listening >= 0, kill(process, 0) == 0 || errno == EPERM else { return nil }
            var ready = pollfd(fd: listening, events: Int16(POLLIN), revents: 0)
            let waited = poll(&ready, 1, 200)
            if waited < 0, errno == EINTR { continue }
            guard waited >= 0 else { return nil }
            guard waited > 0 else { continue }
            let connection = Darwin.accept(listening, nil, nil)
            guard connection >= 0 else { continue }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            if Self.peer(connection) == process, Self.runs(requirement, connection) { return connection }
            Darwin.close(connection)
        }
        return nil
    }

    func close() {
        let closing = lock.withLock { () -> Int32 in
            let current = descriptor
            descriptor = -1
            return current
        }
        if closing >= 0 { Darwin.close(closing) }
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
    struct Ended: Error {}

    static let answerPatience: TimeInterval = 45

    private let reading: Int32
    private let process: pid_t
    private let lock = NSLock()
    private var descriptor: Int32
    private var waiting: [UInt64: CheckedContinuation<ComputerUseResponse.Outcome, any Error>] = [:]

    init(descriptor: Int32, process: pid_t) {
        self.descriptor = descriptor
        reading = descriptor
        self.process = process
        var on: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let thread = Thread { [self] in read() }
        thread.name = "\(ComputerUseWire.helperName) answers"
        thread.start()
    }

    var isOpen: Bool {
        lock.withLock { descriptor >= 0 && !ending }
    }

    private var ending = false

    func send(_ request: ComputerUseRequest) async throws -> ComputerUseResponse.Outcome {
        let body = try JSONEncoder().encode(request)
        return try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            guard descriptor >= 0, !ending else {
                lock.unlock()
                continuation.resume(throwing: Ended())
                return
            }
            waiting[request.id] = continuation
            let written = write(ComputerUseWire.frame(body), to: descriptor)
            lock.unlock()
            guard written else {
                finish(request.id, with: .failure(Ended()))
                return
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.answerPatience) { [weak self] in
                guard let self,
                      finish(request.id, with: .failure(ComputerUseHelperFailure(.timedOut, "the helper took too long")))
                else { return }
                end()
            }
        }
    }

    func end() {
        lock.lock()
        let wasOpen = descriptor >= 0 && !ending
        if wasOpen {
            ending = true
            if let body = try? JSONEncoder().encode(ComputerUseRequest(id: 0, command: .quit)) {
                _ = write(ComputerUseWire.frame(body), to: descriptor)
            }
            shutdown(descriptor, SHUT_RDWR)
        }
        let pending = waiting
        waiting = [:]
        lock.unlock()
        pending.values.forEach { $0.resume(throwing: Ended()) }
        guard wasOpen else { return }
        let process = process
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if let helper = NSRunningApplication(processIdentifier: process), !helper.isTerminated,
               helper.bundleIdentifier?.hasSuffix(ComputerUseWire.helperIdentifierSuffix) == true {
                helper.forceTerminate()
            }
        }
    }

    private func write(_ data: Data, to descriptor: Int32) -> Bool {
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

    @discardableResult
    private func finish(_ id: UInt64, with result: Result<ComputerUseResponse.Outcome, any Error>) -> Bool {
        lock.lock()
        let continuation = waiting.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume(with: result)
        return continuation != nil
    }

    private func readExactly(_ count: Int) -> Data? {
        var data = Data(count: count)
        var offset = 0
        let complete = data.withUnsafeMutableBytes { bytes -> Bool in
            while offset < count {
                let got = Darwin.read(reading, bytes.baseAddress! + offset, count - offset)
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
        let closing = descriptor
        descriptor = -1
        let pending = waiting
        waiting = [:]
        lock.unlock()
        if closing >= 0 { Darwin.close(closing) }
        pending.values.forEach { $0.resume(throwing: Ended()) }
    }
}
