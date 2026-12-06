import Foundation

@MainActor
final class NativeSurfaceResourceRegistry {
    static let shared = NativeSurfaceResourceRegistry()

    private final class WeakResource {
        weak var value: (any NativeSurfaceResource)?

        init(_ value: any NativeSurfaceResource) {
            self.value = value
        }
    }

    private var resources: [ObjectIdentifier: WeakResource] = [:]

    func register(_ resource: any NativeSurfaceResource) {
        resources[ObjectIdentifier(resource)] = WeakResource(resource)
        pruneReleasedResources()
    }

    func stopAll() {
        pruneReleasedResources()
        for resource in resources.values.compactMap(\.value) {
            resource.terminateForApplicationShutdown()
        }
        pruneReleasedResources()
    }

    private func pruneReleasedResources() {
        resources = resources.filter { $0.value.value != nil }
    }
}

@MainActor
protocol NativeSurfaceResource: AnyObject {
    func stop()
    func terminateForApplicationShutdown()
}
