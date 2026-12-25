import Dispatch
import Foundation

final class ProcessExit: @unchecked Sendable {
    private static let deadlines = DispatchQueue(label: "Yardlet process exit deadlines")

    private let lock = NSLock()
    private var hasEnded = false
    private var waiters: [Int: @Sendable () -> Void] = [:]
    private var nextWaiter = 0

    init(running process: Process, asAgent: Bool = false) throws {
        let handler = process.terminationHandler
        process.terminationHandler = { [self] process in
            handler?(process)
            end()
        }
        do {
            try NativeProcessTree.run(process, asAgent: asAgent)
        } catch {
            process.terminationHandler = handler
            throw error
        }
    }

    func wait(timeout: Duration) async -> Bool {
        await withCheckedContinuation { continuation in
            guard let id = addWaiter({ continuation.resume(returning: true) }) else {
                return continuation.resume(returning: true)
            }
            Self.deadlines.asyncAfter(deadline: .now() + Self.seconds(timeout)) { [self] in
                if removeWaiter(id) { continuation.resume(returning: false) }
            }
        }
    }

    func waitBlockingThread(timeout: Duration) -> Bool {
        let semaphore = DispatchSemaphore(value: 0)
        guard let id = addWaiter({ semaphore.signal() }) else { return true }
        if semaphore.wait(timeout: .now() + Self.seconds(timeout)) == .success { return true }
        if removeWaiter(id) { return false }
        semaphore.wait()
        return true
    }

    func whenEnded(after delay: Duration, _ action: @escaping @Sendable () -> Void) {
        let schedule: @Sendable () -> Void = {
            Self.deadlines.asyncAfter(deadline: .now() + Self.seconds(delay), execute: action)
        }
        if addWaiter(schedule) == nil { schedule() }
    }

    private func addWaiter(_ waiter: @escaping @Sendable () -> Void) -> Int? {
        lock.lock()
        defer { lock.unlock() }
        guard !hasEnded else { return nil }
        let id = nextWaiter
        nextWaiter += 1
        waiters[id] = waiter
        return id
    }

    private func removeWaiter(_ id: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return waiters.removeValue(forKey: id) != nil
    }

    private func end() {
        lock.lock()
        hasEnded = true
        let ended = waiters.values
        waiters.removeAll()
        lock.unlock()
        for waiter in ended { waiter() }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let (seconds, attoseconds) = duration.components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}
