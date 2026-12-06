import Foundation

struct RemoteHostDiscovery: Sendable {
    typealias Found = @MainActor @Sendable ([String]) -> Void

    var watch: @MainActor @Sendable (_ discoveryID: String, _ found: @escaping Found) -> @MainActor @Sendable () -> Void
}
