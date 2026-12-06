import Foundation
import YardletLidSleep

let executable = (Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])).resolvingSymlinksInPath()
let appBundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
guard let appIdentifier = Bundle(url: appBundle)?.bundleIdentifier else {
    FileHandle.standardError.write(Data("yardlet-lid-helper: not inside a Yardlet bundle\n".utf8))
    exit(1)
}

@MainActor final class LidHelper: NSObject, NSXPCListenerDelegate {
    private let guardian = LidSleepGuard(setting: SystemSleepDisabledSetting(), record: SleepDisabledRecordFile(),
                                         conditions: PowerConditions.current)
    private let listener: NSXPCListener
    private var nextClient = 0
    private var clients: Set<LidSleepGuard.Client> = []
    private var powerCheck: DispatchSourceTimer?
    private var idleExit: DispatchWorkItem?
    private var termination: DispatchSourceSignal?
    private var thermalObserver: NSObjectProtocol?

    init(appIdentifier: String, requirement: String) {
        listener = NSXPCListener(machServiceName: LidSleepHelperIdentity.label(appIdentifier: appIdentifier))
        super.init()
        listener.setConnectionCodeSigningRequirement(requirement)
        listener.delegate = self
    }

    func run() {
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.guardian.stop() }
            exit(0)
        }
        termination.resume()
        self.termination = termination
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.guardian.powerChanged() }
        }
        guardian.start()
        listener.resume()
        changed()
    }

    nonisolated func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let client = DispatchQueue.main.sync {
            MainActor.assumeIsolated { () -> LidSleepGuard.Client in
                nextClient += 1
                clients.insert(nextClient)
                idleExit?.cancel()
                return nextClient
            }
        }
        connection.exportedInterface = NSXPCInterface(with: LidSleepHelperProtocol.self)
        connection.exportedObject = Session(client: client, helper: self)
        let ended: @Sendable () -> Void = { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.disconnect(client) } }
        }
        connection.invalidationHandler = ended
        connection.interruptionHandler = ended
        connection.resume()
        return true
    }

    func set(_ client: LidSleepGuard.Client, keepsAwake: Bool) -> Bool {
        guard clients.contains(client) else { return false }
        let holding = guardian.set(client, keepsAwake: keepsAwake)
        changed()
        return holding
    }

    private func disconnect(_ client: LidSleepGuard.Client) {
        guard clients.remove(client) != nil else { return }
        guardian.disconnect(client)
        changed()
    }

    private func changed() {
        if guardian.wantsPowerChecks, powerCheck == nil {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now() + 60, repeating: 60)
            timer.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.guardian.powerChanged() } }
            timer.resume()
            powerCheck = timer
        } else if !guardian.wantsPowerChecks, let timer = powerCheck {
            timer.cancel()
            powerCheck = nil
        }
        idleExit?.cancel()
        guard clients.isEmpty, guardian.isIdle else { return }
        let exitWhenIdle = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.clients.isEmpty, self.guardian.isIdle else { return }
                exit(0)
            }
        }
        idleExit = exitWhenIdle
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: exitWhenIdle)
    }
}

final class Session: NSObject, LidSleepHelperProtocol, @unchecked Sendable {
    private let client: LidSleepGuard.Client
    private weak var helper: LidHelper?

    init(client: LidSleepGuard.Client, helper: LidHelper) {
        self.client = client
        self.helper = helper
    }

    func setKeepsAwake(_ keepsAwake: Bool, reply: @escaping @Sendable (Bool) -> Void) {
        let client = client
        DispatchQueue.main.async { [weak helper] in
            MainActor.assumeIsolated { reply(helper?.set(client, keepsAwake: keepsAwake) ?? false) }
        }
    }
}

MainActor.assumeIsolated {
    guard let requirement = LidSleepHelperIdentity.peerRequirement(identifier: appIdentifier) else { exit(1) }
    let helper = LidHelper(appIdentifier: appIdentifier, requirement: requirement)
    helper.run()
    withExtendedLifetime(helper) { dispatchMain() }
}
