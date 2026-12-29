import Foundation

final class RemoteFileLine: @unchecked Sendable {
    static let maxAtOnce = 4

    private let queue = DispatchQueue(label: "yardlet.remote.files", qos: .userInitiated, attributes: .concurrent)
    private let lock = NSLock()
    private var waiting: [(place: String, work: @Sendable () -> Void)] = []
    private var busy: Set<String> = []

    func add(_ place: String, _ work: @escaping @Sendable () -> Void) {
        lock.withLock {
            waiting.append((place, work))
            startNext()
        }
    }

    private func startNext() {
        while busy.count < Self.maxAtOnce, let index = waiting.firstIndex(where: { !busy.contains($0.place) }) {
            let next = waiting.remove(at: index)
            busy.insert(next.place)
            queue.async { [self] in
                next.work()
                lock.withLock {
                    busy.remove(next.place)
                    startNext()
                }
            }
        }
    }
}
