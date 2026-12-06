import Foundation
import Observation
import ServiceManagement
import YardletLidSleep

@MainActor @Observable final class LidSleepHelper {
    enum Status: Equatable {
        case unavailable
        case off
        case needsApproval
        case ready
    }

    private(set) var status: Status
    private(set) var hasLoadedStatus: Bool
    private(set) var isKeepingAwake = false
    @ObservationIgnored var keepingAwakeChanged: (@MainActor () -> Void)?
    @ObservationIgnored var statusChanged: (@MainActor () -> Void)?
    @ObservationIgnored private let backend: any LidSleepHelperBackend
    @ObservationIgnored private var wanted = false
    @ObservationIgnored private var statusReads = 0

    init(backend: any LidSleepHelperBackend, readsStatusOnInit: Bool = false) {
        self.backend = backend
        if readsStatusOnInit {
            status = .off
            hasLoadedStatus = false
        } else {
            status = backend.status()
            hasLoadedStatus = true
        }
        backend.answered = { [weak self] holding in self?.helperAnswered(holding) }
        if readsStatusOnInit {
            refreshStatus()
        }
    }

    static func live() -> LidSleepHelper {
        let backend = ServiceManagementLidSleepHelper()
        return LidSleepHelper(backend: backend, readsStatusOnInit: backend.isInstalled)
    }

    func refreshStatus(changed: (@MainActor () -> Void)? = nil) {
        statusReads += 1
        let read = statusReads
        Task {
            let status = await backend.readStatus()
            guard read == statusReads else { return }
            let wasLoaded = self.hasLoadedStatus
            let didChange = status != self.status
            self.status = status
            self.hasLoadedStatus = true
            guard !wasLoaded || didChange else { return }
            changed?()
            statusChanged?()
        }
    }

    func turnOn(opensSettings: Bool) {
        guard status != .unavailable else { return }
        hasLoadedStatus = true
        if status == .off {
            backend.register()
            statusReads += 1
            status = backend.status()
        }
        if opensSettings, status == .needsApproval { backend.openSystemSettings() }
    }

    func turnOff() {
        wanted = false
        backend.disconnect()
        helperAnswered(false)
        guard status != .unavailable else { return }
        if !hasLoadedStatus {
            statusReads += 1
            let read = statusReads
            let backend = self.backend
            Task { [self] in
                let loaded = await backend.readStatus()
                guard read == self.statusReads else { return }
                self.status = loaded
                self.hasLoadedStatus = true
                guard loaded == .ready || loaded == .needsApproval else { return }
                backend.unregister { self.refreshStatus() }
            }
            return
        }
        guard status != .off else { return }
        backend.unregister { [weak self] in self?.refreshStatus() }
    }

    func openSystemSettings() { backend.openSystemSettings() }

    func keepAwake(_ keepsAwake: Bool) {
        let keepsAwake = keepsAwake && status == .ready
        guard keepsAwake != wanted else { return }
        wanted = keepsAwake
        backend.send(keepsAwake: keepsAwake)
    }

    func renew() {
        guard wanted else { return }
        backend.send(keepsAwake: true)
    }

    private func helperAnswered(_ holding: Bool) {
        let holding = holding && wanted
        guard holding != isKeepingAwake else { return }
        isKeepingAwake = holding
        keepingAwakeChanged?()
    }
}

@MainActor protocol LidSleepHelperBackend: AnyObject {
    var answered: (@MainActor (Bool) -> Void)? { get set }
    func status() -> LidSleepHelper.Status
    func readStatus() async -> LidSleepHelper.Status
    func register()
    func unregister(done: @escaping @MainActor () -> Void)
    func openSystemSettings()
    func send(keepsAwake: Bool)
    func disconnect()
}

extension LidSleepHelperBackend {
    func readStatus() async -> LidSleepHelper.Status { status() }
}

@MainActor final class ServiceManagementLidSleepHelper: LidSleepHelperBackend {
    var answered: (@MainActor (Bool) -> Void)?
    private let label: String?
    private let requirement: String?
    private let service: SMAppService?
    private let plistName: String?
    private var connection: NSXPCConnection?
    private var wanted = false

    var isInstalled: Bool { plistName != nil }

    init(bundle: Bundle = .main) {
        let identifier = bundle.bundleIdentifier
        let label = identifier.map { LidSleepHelperIdentity.label(appIdentifier: $0) }
        guard !QABackground.isOn, let identifier, let label,
              let requirement = LidSleepHelperIdentity.peerRequirement(identifier: label),
              FileManager.default.fileExists(atPath: bundle.bundleURL
                .appending(path: "Contents/Library/LaunchDaemons")
                .appending(path: LidSleepHelperIdentity.plistName(appIdentifier: identifier)).path) else {
            self.label = nil
            self.requirement = nil
            service = nil
            plistName = nil
            return
        }
        self.label = label
        self.requirement = requirement
        let plistName = LidSleepHelperIdentity.plistName(appIdentifier: identifier)
        self.plistName = plistName
        service = SMAppService.daemon(plistName: plistName)
    }

    func status() -> LidSleepHelper.Status {
        service.map { Self.status(of: $0) } ?? .unavailable
    }

    func readStatus() async -> LidSleepHelper.Status {
        guard let plistName else { return .unavailable }
        return await Task.detached(priority: .utility) {
            Self.status(of: SMAppService.daemon(plistName: plistName))
        }.value
    }

    private nonisolated static func status(of service: SMAppService) -> LidSleepHelper.Status {
        switch service.status {
        case .enabled: return .ready
        case .requiresApproval: return .needsApproval
        case .notRegistered, .notFound: return .off
        @unknown default: return .unavailable
        }
    }

    func register() { try? service?.register() }

    func unregister(done: @escaping @MainActor () -> Void) {
        guard let service else { return done() }
        service.unregister { _ in Task { @MainActor in done() } }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }

    func send(keepsAwake: Bool) {
        wanted = keepsAwake
        guard let label, let requirement, keepsAwake || connection != nil else {
            answered?(false)
            return
        }
        let connection = connection ?? connect(label, requirement: requirement)
        let id = ObjectIdentifier(connection)
        let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] _ in
            Task { @MainActor in self?.reply(false, on: id) }
        } as? LidSleepHelperProtocol
        proxy?.setKeepsAwake(keepsAwake) { [weak self] holding in
            Task { @MainActor in self?.reply(holding, on: id) }
        }
    }

    func disconnect() {
        wanted = false
        connection?.invalidate()
        connection = nil
    }

    private func connect(_ label: String, requirement: String) -> NSXPCConnection {
        let connection = NSXPCConnection(machServiceName: label, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: LidSleepHelperProtocol.self)
        connection.setCodeSigningRequirement(requirement)
        let id = ObjectIdentifier(connection)
        connection.interruptionHandler = { [weak self] in
            Task { @MainActor in self?.ended(id, again: true) }
        }
        connection.invalidationHandler = { [weak self] in
            Task { @MainActor in self?.ended(id, again: false) }
        }
        connection.resume()
        self.connection = connection
        return connection
    }

    private func reply(_ holding: Bool, on id: ObjectIdentifier) {
        guard let connection, ObjectIdentifier(connection) == id else { return }
        answered?(holding)
        if !wanted { disconnect() }
    }

    private func ended(_ id: ObjectIdentifier, again: Bool) {
        guard let connection, ObjectIdentifier(connection) == id else { return }
        answered?(false)
        if !again {
            self.connection = nil
        } else if wanted {
            send(keepsAwake: true)
        }
    }
}
