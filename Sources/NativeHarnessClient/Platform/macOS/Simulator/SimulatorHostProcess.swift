import CryptoKit
import Darwin
import Foundation
import IOSurface
import YardletSimulatorHostProtocol
import YardletSurfacePort

final class SimulatorHostProcess: @unchecked Sendable {
    static var bundledExecutable: URL {
        bundledExecutable(in: Bundle.main)
    }

    static func bundledExecutable(in bundle: Bundle) -> URL {
        guard bundle.bundleURL.pathExtension != "app", let executable = bundle.executableURL else {
            return bundle.bundleURL.appending(
                path: "Contents/Helpers/Yardlet Simulator Host.app/Contents/MacOS/Yardlet Simulator Host")
        }
        return executable.deletingLastPathComponent().appending(path: "YardletSimulatorHost")
    }

    let processIdentifier: Int32
    let frameRouter = SimulatorFrameRouter()
    var rejectedSurfaceMessages: Int { surfaces.rejectedMessages }

    private let input: FileHandle
    private let writer = DispatchQueue(label: "Yardlet simulator host commands", qos: .userInteractive)
    private let output: FileHandle
    private let surfaces: SimulatorSurfaceReceiver
    private let exitSource: DispatchSourceProcess
    private let lock = NSLock()
    private var ended = false

    init(executable: URL, developerDirectory: URL, log: URL?, idleExit: Duration? = nil,
         events: @escaping @MainActor (_ processID: Int32, _ events: [SimulatorHostEvent]) -> Void,
         exited: @escaping @MainActor (_ processID: Int32, _ reason: String) -> Void) throws {
        var generator = SystemRandomNumberGenerator()
        let token = (0..<Int(YardletSurfaceTokenLength)).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let nonce = (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
        let portName = "\(Bundle.main.bundleIdentifier ?? YardletProduct.bundleIdentifier).simulator-host.\(getpid()).\(nonce)"
        var port: mach_port_t = 0
        let checkIn = yardlet_surface_port_check_in(portName, &port)
        guard checkIn == KERN_SUCCESS else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "Mach bootstrap check-in failed (\(checkIn))"])
        }
        let surfaces = SimulatorSurfaceReceiver(port: port, token: token)
        self.surfaces = surfaces

        var arguments = ["--developer-dir", developerDirectory.path(percentEncoded: false)]
        if let idleExit {
            let (seconds, attoseconds) = idleExit.components
            arguments += ["--idle-exit", String(Double(seconds) + Double(attoseconds) / 1e18)]
        }
        var environment = ProcessInfo.processInfo.environment
        environment["YARDLET_SIMULATOR_HOST_PORT"] = portName
        environment["YARDLET_SIMULATOR_HOST_TOKEN"] = token.map { String(format: "%02x", $0) }.joined()
        environment["CFFIXED_USER_HOME"] = nil
        if let home = getpwuid(getuid())?.pointee.pw_dir { environment["HOME"] = String(cString: home) }

        let commands = Pipe.childInput()
        let eventPipe = Pipe()
        let logHandle = log.flatMap(Self.logHandle(at:))
        let child: pid_t
        do {
            let launch = try SimulatorHostSandbox.launch(executable: try DisclaimedSpawn.runnable(executable), arguments: arguments,
                                                         developerDirectory: developerDirectory, surfacePort: portName)
            child = try DisclaimedSpawn.run(
                executable: launch.executable, arguments: launch.arguments, environment: environment,
                standardInput: commands.fileHandleForReading.fileDescriptor,
                standardOutput: eventPipe.fileHandleForWriting.fileDescriptor,
                standardError: logHandle?.fileDescriptor)
        } catch {
            surfaces.close()
            throw error
        }
        try? commands.fileHandleForReading.close()
        try? eventPipe.fileHandleForWriting.close()
        try? logHandle?.close()
        processIdentifier = child
        surfaces.setHostProcessID(child)
        input = commands.fileHandleForWriting
        output = eventPipe.fileHandleForReading

        let router = frameRouter
        let decoder = EventDecoder()
        let end = EndOfHelper { reason in DispatchQueue.main.async { MainActor.assumeIsolated { exited(child, reason) } } }
        output.readChunks({ data in
            guard let decoded = try? decoder.decode(data) else { return }
            var forMain: [SimulatorHostEvent] = []
            for event in decoded {
                switch event {
                case .frame(let frame):
                    if let surface = surfaces.surface(for: frame) { router.route(frame, surface: surface) }
                    continue
                case .detached(let device, _), .deviceFailed(let device, _):
                    surfaces.forget(device: device)
                    router.forgetLatestFrame(of: device)
                default:
                    break
                }
                forMain.append(event)
            }
            guard !forMain.isEmpty else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { events(child, forMain) } }
        }, atEnd: { end.outputEnded() })

        exitSource = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .global(qos: .utility))
        exitSource.setEventHandler { [weak self] in
            var status: Int32 = 0
            waitpid(child, &status, 0)
            self?.exitSource.cancel()
            self?.markEnded()
            end.exited((status & 0x7f) == 0 ? "exit status \((status >> 8) & 0xff)" : "signal \(status & 0x7f)")
        }
        exitSource.resume()
    }

    var isRunning: Bool { lock.withLock { !ended } }

    func send(_ command: SimulatorHostCommand) {
        guard isRunning, let data = try? SimulatorHostFraming.frame(command) else { return }
        writer.async { [self] in
            do {
                try input.write(contentsOf: data)
            } catch {
                terminate()
            }
        }
    }

    func terminate() {
        guard isRunning else { return }
        kill(processIdentifier, SIGTERM)
    }

    private func markEnded() {
        lock.withLock { ended = true }
        frameRouter.removeAll()
        surfaces.close()
        writer.async { [input] in try? input.close() }
    }

    private static func logHandle(at url: URL) -> FileHandle? {
        let path = url.path(percentEncoded: false)
        let fileManager = FileManager.default
        try? fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fileManager.attributesOfItem(atPath: path))?[.size] as? Int, size > 2_000_000 {
            try? fileManager.removeItem(atPath: path)
        }
        if !fileManager.fileExists(atPath: path) { fileManager.createFile(atPath: path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return nil }
        _ = try? handle.seekToEnd()
        return handle
    }

    private final class EndOfHelper: @unchecked Sendable {
        private let lock = NSLock()
        private var outputDone = false
        private var reason: String?
        private let report: @Sendable (String) -> Void

        init(report: @escaping @Sendable (String) -> Void) {
            self.report = report
        }

        func outputEnded() {
            let reason: String? = lock.withLock {
                outputDone = true
                return self.reason
            }
            if let reason { report(reason) }
        }

        func exited(_ reason: String) {
            let done = lock.withLock {
                self.reason = reason
                return outputDone
            }
            if done { report(reason) }
        }
    }

    private final class EventDecoder: @unchecked Sendable {
        private var reader = SimulatorHostFraming.Reader()
        private let decoder = JSONDecoder()

        func decode(_ data: Data) throws -> [SimulatorHostEvent] {
            try reader.append(data).compactMap { try? decoder.decode(SimulatorHostEvent.self, from: $0) }
        }
    }
}

enum DisclaimedSpawn {
    private typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
    private static let disclaim: Disclaim? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim")
        .map { unsafeBitCast($0, to: Disclaim.self) }

    static var isAvailable: Bool { disclaim != nil }

    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private static let responsible: Responsible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Responsible.self) }

    static func responsibleProcess(for process: pid_t) -> pid_t? {
        responsible.map { $0(process) }.flatMap { $0 > 0 ? $0 : nil }
    }

    static func runnable(_ executable: URL, fileManager: FileManager = .default) throws -> URL {
        let resolved = executable.resolvingSymlinksInPath()
        let path = resolved.path(percentEncoded: false)
        let home = String(cString: getpwuid(getuid())!.pointee.pw_dir)
        let protected = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents"].map { "\(home)/\($0)/" } + ["/Volumes/"]
        guard protected.contains(where: { path.hasPrefix($0) }) else { return executable }
        let components = resolved.pathComponents
        let bundleEnd = (components.lastIndex { $0.hasSuffix(".app") } ?? components.count - 1) + 1
        let source = URL(fileURLWithPath: NSString.path(withComponents: Array(components[..<bundleEnd])))
        let digest = SHA256.hash(data: Data(path.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        let folder = fileManager.temporaryDirectory.appending(path: "Yardlet Simulator Host \(digest)", directoryHint: .isDirectory)
        let copy = folder.appending(path: source.lastPathComponent)
        let copiedExecutable = components[bundleEnd...].reduce(copy) { $0.appending(path: $1) }
        let stampFile = folder.appending(path: "source")
        let attributes = try fileManager.attributesOfItem(atPath: path)
        let stamp = "\((attributes[.size] as? Int) ?? 0) \((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        if (try? String(contentsOf: stampFile, encoding: .utf8)) != stamp
            || !fileManager.isExecutableFile(atPath: copiedExecutable.path(percentEncoded: false)) {
            try? fileManager.removeItem(at: folder)
            try fileManager.createDirectory(at: folder, withIntermediateDirectories: true)
            try fileManager.copyItem(at: source, to: copy)
            try stamp.write(to: stampFile, atomically: true, encoding: .utf8)
        }
        return copiedExecutable
    }

    static func run(executable: URL, arguments: [String], environment: [String: String],
                    standardInput: Int32, standardOutput: Int32, standardError: Int32?) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        posix_spawnattr_init(&attributes)
        posix_spawn_file_actions_init(&actions)
        defer {
            posix_spawnattr_destroy(&attributes)
            posix_spawn_file_actions_destroy(&actions)
        }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        guard let disclaim, disclaim(&attributes, 1) == 0 else {
            throw CocoaError(.featureUnsupported, userInfo: [NSLocalizedDescriptionKey: "this macOS cannot start a process responsible for itself"])
        }
        posix_spawn_file_actions_adddup2(&actions, standardInput, STDIN_FILENO)
        posix_spawn_file_actions_adddup2(&actions, standardOutput, STDOUT_FILENO)
        if let standardError {
            posix_spawn_file_actions_adddup2(&actions, standardError, STDERR_FILENO)
        } else {
            posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        }
        let path = executable.path(percentEncoded: false)
        let argv = ([path] + arguments).map { strdup($0) } + [nil]
        let envp = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var child: pid_t = 0
        let status = posix_spawn(&child, path, &actions, &attributes, argv, envp)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
        return child
    }
}
