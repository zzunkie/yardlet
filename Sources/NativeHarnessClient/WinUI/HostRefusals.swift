import Foundation
import Observation
import YardletRemote

@MainActor @Observable
final class HostRefusals {
    private(set) var notice: String?
    private(set) var order = 0
    @ObservationIgnored private var generation = 0

    func tell(_ error: RemoteError?, host: String, isConnected: @escaping @MainActor () -> Bool) {
        generation += 1
        if error == RemoteHostModel.notConnected { clearOnceConnected(isConnected, generation) }
        order = LocalRefusals.nextOrder()
        let words = RemoteHostModel.message(for: error, host: host)
        notice = words.contains(host) ? words : L10n.format("%@: %@", host, words)
    }

    func clear() {
        generation += 1
        if notice != nil { notice = nil }
    }

    private func clearOnceConnected(_ isConnected: @escaping @MainActor () -> Bool, _ told: Int) {
        _ = withObservationTracking(isConnected) { [weak self] in
            Task { @MainActor in
                guard let self, self.generation == told else { return }
                if isConnected() { self.clear() } else { self.clearOnceConnected(isConnected, told) }
            }
        }
    }
}
