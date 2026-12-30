import Foundation
import Synchronization
import YardletRemote

enum HostLookup {
    static let patience: Duration = .seconds(5)
    private static let looksAtOnce = 2

    private struct Lookup {
        let id = UUID()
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

    private enum Join {
        case answered(Bool)
        case joined
        case started(UUID)
    }

    static func resolves(_ host: String, within patience: Duration,
                         lookUp: @escaping @Sendable (String) -> Bool) async -> Bool {
        await withCheckedContinuation { continuation in
            let join: Join = lookups.withLock { lookups in
                if let running = lookups[host] {
                    if let answer = running.answer { return .answered(answer) }
                    lookups[host]?.waiting.append(continuation)
                    return .joined
                }
                let lookup = Lookup(waiting: [continuation])
                lookups[host] = lookup
                return .started(lookup.id)
            }
            switch join {
            case let .answered(answer): continuation.resume(returning: answer)
            case .joined: break
            case let .started(id):
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds(patience)) {
                    finish(host, id, found: false, isDone: false)
                }
                queue.addOperation { finish(host, id, found: lookUp(host), isDone: true) }
            }
        }
    }

    static func waiters(on host: String) -> Int {
        lookups.withLock { $0[host]?.waiting.count ?? 0 }
    }

    private static func finish(_ host: String, _ id: UUID, found: Bool, isDone: Bool) {
        let waiting = lookups.withLock { lookups -> [CheckedContinuation<Bool, Never>] in
            guard let lookup = lookups[host], lookup.id == id, isDone || lookup.answer == nil else { return [] }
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
