import Foundation
import Synchronization
import YardletRemote

enum HostLookup {
    static let patience: Duration = .seconds(5)
    private static let looksAtOnce = 2

    private struct Lookup {
        var answer: Bool?
        var waiting: [CheckedContinuation<Bool, Never>] = []
    }

    private static let lookups = Mutex<[String: Lookup]>([:])
    private static let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = looksAtOnce
        queue.qualityOfService = .utility
        return queue
    }()

    @Sendable static func resolves(_ host: String) async -> Bool {
        await resolves(host, within: patience) { !RemoteAddressSelection.resolvedAddresses(of: $0).isEmpty }
    }

    static func resolves(_ host: String, within patience: Duration,
                         lookUp: @escaping @Sendable (String) -> Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            let known: Bool?? = lookups.withLock { lookups in
                if let running = lookups[host] {
                    if let answer = running.answer { return .some(answer) }
                    lookups[host]?.waiting.append(continuation)
                    return .some(nil)
                }
                lookups[host] = Lookup(waiting: [continuation])
                return nil
            }
            switch known {
            case let .some(.some(answer)): return continuation.resume(returning: answer)
            case .some(.none): return
            case .none: break
            }
            let timeout = DispatchWorkItem { finish(host, found: false, isDone: false) }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds(patience), execute: timeout)
            queue.addOperation {
                let found = lookUp(host)
                timeout.cancel()
                finish(host, found: found, isDone: true)
            }
        }
    }

    static func waiters(on host: String) -> Int {
        lookups.withLock { $0[host]?.waiting.count ?? 0 }
    }

    private static func finish(_ host: String, found: Bool, isDone: Bool) {
        let waiting = lookups.withLock { lookups -> [CheckedContinuation<Bool, Never>] in
            guard let lookup = lookups[host] else { return [] }
            if isDone {
                lookups[host] = nil
            } else {
                lookups[host]?.answer = found
                lookups[host]?.waiting = []
            }
            return lookup.waiting
        }
        for continuation in waiting { continuation.resume(returning: found) }
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
