import Dispatch
import Foundation
import Glibc
import YardletAgentTools
import YardletRemote

@MainActor
final class LinuxHost {
    let model: AppModel
    let remote: RemoteControlService
    let name: String
    let reach: RemoteLinuxListener.Reach
    private var control: UnixSocketListener?
    private var harnessesFound: Task<Void, Never>?
    private lazy var signIn = LinuxHostSignIn(model: model)
    private var isStopping = false

    private init(name: String, reach: RemoteLinuxListener.Reach) {
        self.name = name
        self.reach = reach
        model = AppModel.live()
        remote = RemoteControlService.live(model: model, name: name, reach: reach)
        model.remoteControl = remote
    }

    static func run(name: String?, reach: RemoteLinuxListener.Reach) -> Never {
        LinuxSignals.absorb(SIGPIPE)
        let lock: HostLock
        do {
            lock = try HostLock.acquire()
        } catch {
            HostOutput.error("\(error)")
            exit(1)
        }
        let host = LinuxHost(name: name ?? LinuxHostName.current, reach: reach)
        host.watchSignals()
        Task { await host.start(lock: lock) }
        RunLoop.main.add(Timer(timeInterval: 86_400, repeats: true) { _ in }, forMode: .default)
        RunLoop.main.add(Timer(timeInterval: 30, repeats: true) { _ in
            UserDefaults.yardlet.synchronize()
            MainActor.assumeIsolated { host.remote.retryIfKeysUnread() }
        }, forMode: .default)
        while true { RunLoop.main.run() }
    }

    private func start(lock: HostLock) async {
        if let problem = model.bootstrapError { HostOutput.error(problem) }
        let newestRuntimes = Task { await model.runtimeSelections.findNewest() }
        harnessesFound = newestRuntimes
        await model.restoreIndex(waitsForTitles: false)
        if model.hasRestoredIndex {
            Task {
                await newestRuntimes.value
                await model.continueWorkInterruptedByRestart()
            }
            Task {
                await newestRuntimes.value
                model.startScheduledTasks()
            }
        }
        await remote.start()
        remote.setEnabled(true)
        do {
            control = try UnixSocketListener(path: LinuxHostPaths.controlSocket()) { [self] call, _ in
                await answer(call)
            }
        } catch {
            HostOutput.error("The control socket could not open, so `yardlet host status` and `pair` cannot reach this host: \(error)")
        }
        await newestRuntimes.value
        HostOutput.line("Yardlet host \(LinuxHostVersion.current) is running as \(name) (process \(getpid())).")
        HostOutput.line("Data: \(LinuxHostPaths.dataRootLocation().path(percentEncoded: false))")
        let found = model.runtimeSelections.connectedDescriptors.map(\.displayName)
        HostOutput.line("Harnesses: \(found.isEmpty ? "none found on the PATH" : found.joined(separator: ", "))")
        HostOutput.line("Pair a device with `yardlet host pair`.")
        _ = lock
    }

    private func watchSignals() {
        LinuxSignals.handle([SIGINT, SIGTERM, SIGHUP], on: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    private func stop() {
        guard !isStopping else { return }
        isStopping = true
        HostOutput.line("Stopping…")
        DispatchQueue.global().asyncAfter(deadline: .now() + 20) { exit(1) }
        Task {
            model.followUps.stopForQuit()
            model.recordWorkForRestart(trigger: .quit)
            control?.stop()
            await remote.shutdown()
            await model.shutdown()
            UserDefaults.yardlet.synchronize()
            exit(0)
        }
    }

    private func answer(_ call: Data) async -> Data {
        let reply: HostControlReply
        if let request = try? JSONDecoder.hostControl.decode(HostControlRequest.self, from: call) {
            reply = await answer(request)
        } else {
            reply = .failure("The request could not be read.")
        }
        return (try? JSONEncoder.hostControl.encode(reply)) ?? Data()
    }

    private func answer(_ request: HostControlRequest) async -> HostControlReply {
        switch request.command {
        case .status:
            await harnessesFound?.value
            return HostControlReply(status: status())
        case .pair:
            await remote.startPairing()
            let reach = remote.reach
            let relayUp = reach.relay == .connected || reach.relay == .connecting
            guard reach.direct || relayUp, let pairing = currentPairing, pairing.link != nil else {
                remote.cancelPairing()
                return .failure(reach.directFailure.map { "The remote cannot pair yet: \($0)" }
                    ?? "The remote cannot pair yet: neither a direct path nor the relay is ready.")
            }
            return HostControlReply(pairing: pairing)
        case .cancelPairing:
            remote.cancelPairing()
            return HostControlReply()
        case .addProject:
            guard let path = request.path, path.hasPrefix("/") else { return .failure("Give the project's folder.") }
            let folder = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path(percentEncoded: false), isDirectory: &isDirectory),
                  isDirectory.boolValue else { return .failure("\(path) is not a folder.") }
            model.projects.ensureProject(forRoot: folder)
            model.projects.persistNow()
            return HostControlReply(projects: projects())
        case .projects:
            return HostControlReply(projects: projects())
        case .login, .loginState, .cancelLogin, .checkAccount:
            guard let name = request.harness, let descriptor = LinuxHostSignIn.harness(named: name) else {
                return .failure("No harness is called \(request.harness ?? "that"). "
                    + "Name one of: \(HarnessCatalog.builtIns.map(\.executableName).joined(separator: ", ")).")
            }
            switch request.command {
            case .login: return await signIn.start(descriptor)
            case .cancelLogin:
                await signIn.cancel(descriptor)
                return HostControlReply()
            case .checkAccount: return await signIn.check(descriptor)
            default: return signIn.state(descriptor)
            }
        }
    }

    private var currentPairing: HostStatus.Pairing? {
        guard remote.pairing != nil || remote.pairedDeviceName != nil else { return nil }
        return HostStatus.Pairing(link: remote.pairing?.url?.absoluteString, expiresAt: remote.pairing?.expiresAt,
                                  pairedDevice: remote.pairedDeviceName)
    }

    private func projects() -> [HostStatus.Project] {
        model.projects.projects.filter { !$0.isHidden }.map {
            HostStatus.Project(name: $0.name, folder: $0.primaryRoot.path(percentEncoded: false))
        }
    }

    private func status() -> HostStatus {
        let reach = remote.reach
        let direct: String
        var port: UInt16?
        switch remote.secureState {
        case .stopped: direct = "stopped"
        case .starting: direct = "starting"
        case let .ready(ready):
            direct = "ready"
            port = ready
        case .failed: direct = "failed"
        }
        var relay: String?
        var relayFailure: String?
        switch reach.relay {
        case nil: relay = nil
        case .off?: relay = "off"
        case .connecting?: relay = "connecting"
        case .connected?: relay = "connected"
        case let .failed(message)?:
            relay = "failed"
            relayFailure = message
        }
        let devices = remote.devices.map { device in
            HostStatus.Device(name: device.name, platform: device.platform,
                              connected: remote.connectedDeviceIDs.contains(device.id),
                              path: remote.connectedPaths[device.id]?.rawValue, lastSeenAt: device.lastSeenAt)
        }
        let harnesses = HarnessCatalog.builtIns.map { descriptor in
            let runtime = model.runtimeSelections.selectedURL(for: descriptor.id)
            return HostStatus.Harness(id: descriptor.id.rawValue, name: descriptor.displayName,
                                      runtime: runtime?.path(percentEncoded: false),
                                      account: runtime == nil ? nil : signIn.account(descriptor.id)?.snapshot?.state.rawValue)
        }
        return HostStatus(
            version: LinuxHostVersion.current, processID: getpid(), name: name,
            dataFolder: LinuxHostPaths.dataRootLocation().path(percentEncoded: false),
            remote: HostStatus.Remote(enabled: remote.isEnabled, listensOn: self.reach.rawValue,
                                      keys: LinuxRemoteIdentityStore.live(folder: LinuxHostPaths.remoteFolder()).place,
                                      keysUnread: remote.identity == nil,
                                      direct: direct, port: port,
                                      directFailure: reach.directFailure,
                                      addresses: remote.directHosts, relay: relay, relayFailure: relayFailure),
            devices: devices, harnesses: harnesses, projects: projects(),
            tasks: model.store.sessions.count, runningTasks: model.activeLocalSessions.count,
            pairing: currentPairing)
    }
}

struct HostLock {
    enum Failure: Error, CustomStringConvertible {
        case running(Int32?)
        case failed(String)

        var description: String {
            switch self {
            case let .running(pid?): "A Yardlet host is already running for this account (process \(pid))."
            case .running(nil): "A Yardlet host is already running for this account."
            case let .failed(message): message
            }
        }
    }

    let descriptor: Int32

    static func acquire() throws -> HostLock {
        do { _ = try LinuxHostPaths.dataRoot() } catch {
            throw Failure.failed("The data folder could not be made: \(error)")
        }
        let path = LinuxHostPaths.lockFile()
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Failure.failed("\(path) could not be opened: \(String(cString: strerror(errno)))") }
        var lock = wholeFile(F_WRLCK)
        guard fcntl(descriptor, F_SETLK, &lock) == 0 else {
            let holder = holder(of: descriptor)
            close(descriptor)
            throw Failure.running(holder)
        }
        let text = "\(getpid())\n"
        _ = ftruncate(descriptor, 0)
        _ = text.withCString { pwrite(descriptor, $0, strlen($0), 0) }
        return HostLock(descriptor: descriptor)
    }

    static func runningProcessID() -> Int32? {
        let descriptor = open(LinuxHostPaths.lockFile(), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        return holder(of: descriptor)
    }

    private static func holder(of descriptor: Int32) -> Int32? {
        var lock = wholeFile(F_WRLCK)
        guard fcntl(descriptor, F_GETLK, &lock) == 0, lock.l_type != Int16(F_UNLCK) else { return nil }
        return lock.l_pid
    }

    private static func wholeFile(_ type: Int32) -> flock {
        var lock = flock()
        lock.l_type = Int16(type)
        lock.l_whence = Int16(SEEK_SET)
        lock.l_start = 0
        lock.l_len = 0
        return lock
    }
}

enum HostOutput {
    static func line(_ text: String) {
        print(text)
        fflush(nil)
    }

    static func error(_ text: String) {
        FileHandle.standardError.write(Data((text + "\n").utf8))
    }
}
