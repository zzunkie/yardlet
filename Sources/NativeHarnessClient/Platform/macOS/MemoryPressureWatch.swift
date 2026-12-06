import Foundation

enum MemoryPressureWatch {
    static func start(_ handler: @escaping @MainActor () -> Void) -> AnyObject? {
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler {
            MainActor.assumeIsolated { handler() }
        }
        source.resume()
        return source
    }
}
