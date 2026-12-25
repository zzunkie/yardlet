import Foundation

final class StateFileWriter: @unchecked Sendable {
    typealias Write = @Sendable () throws -> Void
    typealias Done = @MainActor @Sendable (Bool) -> Void

    static let shared = StateFileWriter()

    private enum Target: Hashable {
        case file(URL)
        case preference(ObjectIdentifier, String)
    }

    private struct Waiting {
        var write: Write
        var done: [Done]
        var failures = 0
    }

    private let queue = DispatchQueue(label: "Yardlet.stateFiles", qos: .utility)
    private let lock = NSLock()
    private var waiting: [Target: Waiting] = [:]
    private var failed: [Target: Waiting] = [:]
    private let retryDelay: TimeInterval?

    #if os(Windows)
    static let usualRetryDelay: TimeInterval? = 5
    #else
    static let usualRetryDelay: TimeInterval? = nil
    #endif
    static let longestRetryDelay: TimeInterval = 60

    init(retryDelay: TimeInterval? = usualRetryDelay) {
        self.retryDelay = retryDelay
    }

    func write(_ file: URL, done: Done? = nil, _ write: @escaping Write) {
        hand(write, to: .file(file.standardizedFileURL), done: done)
    }

    func write(_ key: String, in defaults: UserDefaults, _ write: @escaping Write) {
        hand(write, to: .preference(ObjectIdentifier(defaults), key), done: nil)
    }

    private func hand(_ write: @escaping Write, to key: Target, done: Done?) {
        let queued = lock.withLock {
            let queued = waiting[key] != nil
            failed[key] = nil
            waiting[key] = Waiting(write: write, done: (waiting[key]?.done ?? []) + (done.map { [$0] } ?? []))
            return queued
        }
        guard !queued else { return }
        queue.async { [self] in run(key) }
    }

    private func run(_ key: Target) {
        guard let next = lock.withLock({ waiting.removeValue(forKey: key) }) else { return }
        let saved = (try? next.write()) != nil
        if !saved { tryLater(next, key) }
        guard !next.done.isEmpty else { return }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { for done in next.done { done(saved) } }
        }
    }

    private func tryLater(_ write: Waiting, _ key: Target) {
        guard let retryDelay else { return }
        let failures = write.failures + 1
        lock.withLock {
            if waiting[key] == nil { failed[key] = Waiting(write: write.write, done: write.done, failures: failures) }
        }
        let delay = min(retryDelay * pow(2, Double(failures - 1)), max(retryDelay, Self.longestRetryDelay))
        queue.asyncAfter(deadline: .now() + delay) { [self] in tryAgain(key, failures: failures) }
    }

    private func tryAgain(_ key: Target, failures: Int? = nil) {
        let isDue = lock.withLock {
            guard let write = failed[key], failures == nil || write.failures == failures else { return false }
            failed[key] = nil
            waiting[key] = write
            return true
        }
        if isDue { run(key) }
    }

    func finish() {
        queue.sync {
            for key in lock.withLock({ Array(failed.keys) }) { tryAgain(key) }
        }
    }

    func giveUp(in folder: URL) {
        let folder = folder.standardizedFileURL.path(percentEncoded: false)
        lock.withLock {
            failed = failed.filter { key, _ in
                guard case let .file(file) = key else { return true }
                return !PathRules.current.isStrictlyInside(file.path(percentEncoded: false), folder: folder)
            }
        }
    }

    func flush() {
        queue.sync {}
    }

    func flushed() async {
        let queue = queue
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            queue.async { done.resume() }
        }
    }
}
