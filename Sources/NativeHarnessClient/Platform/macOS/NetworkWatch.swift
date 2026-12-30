import Foundation
import Network

@MainActor final class NetworkWatch {
    private var monitor: NWPathMonitor?

    func start(reporting model: AppModel) {
        guard monitor == nil else { return }
        model.continuations.resolvesHost = HostLookup.resolves
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak model] path in
            let isSatisfied = path.status == .satisfied
            Task { @MainActor in model?.networkPathChanged(isSatisfied: isSatisfied) }
        }
        monitor.start(queue: DispatchQueue(label: "yardlet.network.paths"))
        self.monitor = monitor
    }

    func stop() {
        monitor?.cancel()
        monitor = nil
    }
}
