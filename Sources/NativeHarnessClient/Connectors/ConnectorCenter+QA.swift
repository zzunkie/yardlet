#if DEBUG
import Foundation

extension ConnectorCenter {
    func followQARequest(in environment: [String: String] = ProcessInfo.processInfo.environment) {
        if environment["YARDLET_CONNECTOR_QA_REMOVE_ALL"] == "1" {
            connectors.map(\.id).forEach(remove)
        }
        guard let request = environment["YARDLET_CONNECTOR_QA_ADD"], !request.isEmpty else { return }
        let parts = request.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, let url = URL(string: parts[1]) else { return }
        if let existing = connectors.first(where: { $0.serverURL == url }) {
            if existing.status != .connected { connect(existing.id) }
        } else {
            Task {
                guard let record = try? await add(name: parts[0], serverURL: url) else { return }
                connect(record.id)
            }
        }
    }
}
#endif
