import Foundation
import YardletRemote

enum HostLookup {
    static let patience: Duration = .seconds(5)

    @Sendable static func resolves(_ host: String) async -> Bool {
        let answer = Answer()
        return await withCheckedContinuation { continuation in
            answer.wait(continuation)
            Task.detached { answer.give(!RemoteAddressSelection.resolvedAddresses(of: host).isEmpty) }
            Task.detached {
                try? await Task.sleep(for: patience)
                answer.give(false)
            }
        }
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        func wait(_ continuation: CheckedContinuation<Bool, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        func give(_ value: Bool) {
            let waiting = lock.withLock {
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: value)
        }
    }
}
