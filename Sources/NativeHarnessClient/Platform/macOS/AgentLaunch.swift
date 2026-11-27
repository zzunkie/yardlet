import Darwin
import Foundation
import Security

enum AgentLaunch {
    static let helperPath = "Contents/Helpers/Yardlet Agents.app/Contents/MacOS/Yardlet Agents"

    static let helper = helper(in: Bundle.main.bundleURL)

    static func helper(in bundle: URL) -> URL? {
        guard bundle.pathExtension.lowercased() == "app" || MacCodeSigning.hasTeam != false else { return nil }
        return bundle.appending(path: helperPath)
    }

    static func run(_ process: Process, helper: URL?) throws {
        guard let helper else {
            try process.run()
            return
        }
        guard let program = process.executableURL else { throw POSIXError(.ENOENT) }
        let path = program.path(percentEncoded: false)
        guard access(path, X_OK) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES) }
        let launch = try JSONEncoder().encode(AgentHostLaunches.Launch(
            executable: path, arguments: process.arguments ?? [],
            environment: process.environment ?? ProcessInfo.processInfo.environment,
            directory: (process.currentDirectoryURL ?? URL(filePath: FileManager.default.currentDirectoryPath))
                .path(percentEncoded: false)))
        var code: SecStaticCode?
        var requirement: SecRequirement?
        guard SecStaticCodeCreateWithPath(helper as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else {
            throw POSIXError(.EBADEXEC)
        }
        try AgentHostLaunches.shared.listen()
        process.executableURL = helper
        process.arguments = ["--host"]
        process.environment = [:]
        process.currentDirectoryURL = URL(filePath: "/")
        try AgentHostLaunches.shared.start(launch, for: requirement) {
            try process.run()
            return process.processIdentifier
        }
    }
}

final class AgentHostLaunches: @unchecked Sendable {
    struct Launch: Codable {
        var executable: String
        var arguments: [String]
        var environment: [String: String]
        var directory: String
    }

    static let shared = AgentHostLaunches()

    private let condition = NSCondition()
    private var launches: [pid_t: (launch: Data, helper: SecRequirement, started: ContinuousClock.Instant)] = [:]
    private var starting = 0
    private var listener: Int32 = -1
    private let patience = Duration.seconds(10)

    static func socketPath(for process: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { return nil }
        let folder = String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return "\(folder)Yardlet Agents \(process).socket"
    }

    func listen() throws {
        condition.lock()
        defer { condition.unlock() }
        guard listener < 0 else { return }
        guard let path = Self.socketPath(for: getpid()) else { throw POSIXError(.ENOENT) }
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard descriptor >= 0, bytes.count < MemoryLayout.size(ofValue: address.sun_path) else {
            if descriptor >= 0 { close(descriptor) }
            throw POSIXError(.ENAMETOOLONG)
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        unlink(path)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, Darwin.listen(descriptor, 64) == 0 else {
            let code = errno
            close(descriptor)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        listener = descriptor
        let thread = Thread { [self] in accept(on: descriptor) }
        thread.name = "Yardlet Agents launches"
        thread.start()
        let folder = URL(filePath: path).deletingLastPathComponent()
        Task.detached(priority: .utility) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            where name.hasPrefix("Yardlet Agents ") && name.hasSuffix(".socket") {
                guard let process = pid_t(name.dropFirst("Yardlet Agents ".count).dropLast(".socket".count)),
                      process != getpid(), kill(process, 0) != 0, errno == ESRCH else { continue }
                unlink(folder.appending(path: name).path(percentEncoded: false))
            }
        }
    }

    func start(_ launch: Data, for helper: SecRequirement, with start: () throws -> pid_t) throws {
        condition.lock()
        starting += 1
        condition.unlock()
        defer {
            condition.lock()
            starting -= 1
            condition.broadcast()
            condition.unlock()
        }
        let process = try start()
        condition.lock()
        let now = ContinuousClock.now
        launches = launches.filter { now - $0.value.started < patience }
        launches[process] = (launch, helper, now)
        condition.unlock()
    }

    private func accept(on listener: Int32) {
        while true {
            let connection = Darwin.accept(listener, nil, nil)
            guard connection >= 0 else {
                if errno == EINTR || errno == ECONNABORTED { continue }
                return
            }
            _ = fcntl(connection, F_SETFD, FD_CLOEXEC)
            DispatchQueue.global(qos: .userInitiated).async { [self] in answer(connection) }
        }
    }

    private func answer(_ connection: Int32) {
        defer { close(connection) }
        var on: Int32 = 1
        setsockopt(connection, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        var wait = timeval(tv_sec: Int(patience.components.seconds), tv_usec: 0)
        setsockopt(connection, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(connection, SOL_SOCKET, SO_SNDTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
        var process: pid_t = 0
        var length = socklen_t(MemoryLayout<pid_t>.size)
        var info = proc_bsdinfo()
        guard getsockopt(connection, SOL_LOCAL, LOCAL_PEERPID, &process, &length) == 0, process > 0,
              proc_pidinfo(process, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0,
              pid_t(info.pbi_ppid) == getpid() else { return }
        let deadline = Date.now.addingTimeInterval(TimeInterval(patience.components.seconds))
        condition.lock()
        while launches[process] == nil, starting > 0, condition.wait(until: deadline) {}
        let recorded = launches.removeValue(forKey: process)
        condition.unlock()
        guard let recorded, ContinuousClock.now - recorded.started < patience,
              runs(recorded.helper, connection) else { return }
        let launch = recorded.launch
        var ask: UInt8 = 0
        guard read(connection, &ask, 1) == 1 else { return }
        launch.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = write(connection, bytes.baseAddress! + offset, bytes.count - offset)
                if written < 0, errno == EINTR { continue }
                guard written > 0 else { return }
                offset += written
            }
        }
    }

    private func runs(_ requirement: SecRequirement, _ connection: Int32) -> Bool {
        var token = audit_token_t()
        var length = socklen_t(MemoryLayout<audit_token_t>.size)
        var code: SecCode?
        guard getsockopt(connection, SOL_LOCAL, LOCAL_PEERTOKEN, &token, &length) == 0,
              SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributeAudit: withUnsafeBytes(of: &token) { Data($0) }] as CFDictionary,
                                             [], &code) == errSecSuccess, let code else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
}
