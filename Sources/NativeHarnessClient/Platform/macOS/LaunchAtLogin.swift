import Foundation
import Observation
import ServiceManagement

@MainActor @Observable final class LaunchAtLogin {
    enum Status: Equatable, Sendable {
        case unavailable
        case off
        case on
        case needsApproval
    }

    private(set) var status: Status
    @ObservationIgnored private let backend: (any LaunchAtLoginBackend)?
    @ObservationIgnored private var reads = 0

    init(backend: (any LaunchAtLoginBackend)?) {
        self.backend = backend
        status = backend == nil ? .unavailable : .off
        refresh()
    }

    static func live(bundle: Bundle = .main) -> LaunchAtLogin {
        LaunchAtLogin(backend: bundle.bundleURL.pathExtension == "app" && !QABackground.isOn ? MainAppLoginItem() : nil)
    }

    var isOn: Bool? { status == .unavailable ? nil : status != .off }

    func refresh() {
        guard let backend else { return }
        reads += 1
        let read = reads
        Task {
            let status = await backend.status()
            guard read == reads else { return }
            self.status = status
        }
    }

    func set(_ isOn: Bool) -> String? {
        guard let backend else { return L10n.string("Not available in this copy of Yardlet") }
        reads += 1
        do {
            if isOn { try backend.register() } else { try backend.unregister() }
        } catch {
            refresh()
            return error.localizedDescription
        }
        status = isOn ? .on : .off
        refresh()
        return nil
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

protocol LaunchAtLoginBackend: Sendable {
    func status() async -> LaunchAtLogin.Status
    func register() throws
    func unregister() throws
}

struct MainAppLoginItem: LaunchAtLoginBackend {
    func status() async -> LaunchAtLogin.Status {
        await Task.detached(priority: .utility) {
            switch SMAppService.mainApp.status {
            case .enabled: LaunchAtLogin.Status.on
            case .requiresApproval: .needsApproval
            case .notRegistered, .notFound: .off
            @unknown default: .unavailable
            }
        }.value
    }

    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}
